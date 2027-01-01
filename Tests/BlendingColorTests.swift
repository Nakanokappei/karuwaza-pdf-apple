import PDFKit
import XCTest
@testable import KaruwazaPDF

/// The colors of a page stay as they are when it is drawn again and when it is saved (BlendingColorFix.swift).
@MainActor
final class BlendingColorTests: XCTestCase {
    private static let multiply = "<< /BM /Multiply >>"

    /// A page with patches in RGB, gray and CMYK at the top, and one patch over another below. `state` is the graphics
    /// state among its resources, which the lower ones use.
    private static func data(state: String?, isUsed: Bool = true, group: String = "", inherits: Bool = false) -> Data {
        let colors = ["1 0 0 rg", "0 1 0 rg", "0 0 1 rg", "0.5 g", "0 1 1 0 k", "1 0 0 0 k", "0 0 0 1 k"]
        var content = colors.enumerated().map { "\($1) \(20 + $0 * 40) 150 30 30 re f" }.joined(separator: " ")
        if state != nil, isUsed { content += " q /G gs 1 1 0 rg 20 100 30 30 re f 0 1 1 rg 30 100 30 30 re f 0 0 1 0 k 100 100 30 30 re f 1 0 0 0 k 110 100 30 30 re f Q" }
        let resources = "/Resources << \(state.map { "/ExtGState << /G \($0) >>" } ?? "") >>"
        return Fixtures.handWrittenPDF(objects: [
            "<< /Type /Catalog /Pages 2 0 R >>", "<< /Type /Pages /Kids [3 0 R] /Count 1 \(inherits ? resources : "") >>",
            "<< /Type /Page /Parent 2 0 R /MediaBox [0 0 300 200] /Contents 4 0 R \(group) \(inherits ? "" : resources) >>",
            "<< /Length \(content.utf8.count) >>\nstream\n\(content)\nendstream",
        ])
    }

    /// The middle of each patch, and of where the tests draw something.
    private static let places = (0..<7).map { CGPoint(x: 35 + $0 * 40, y: 165) } + [25, 40, 55, 105, 120, 135].map { CGPoint(x: $0, y: 115) } + [drawn]
    private static let drawn = CGPoint(x: 255, y: 45)

    private func colors(_ page: PDFPage?) throws -> [[Int]] {
        let image = try XCTUnwrap(page?.picture(resolution: 72, showingAnnotations: true)), data = try XCTUnwrap(image.dataProvider?.data as Data?)
        return Self.places.map { place in
            let start = (image.height - 1 - Int(place.y)) * image.bytesPerRow + Int(place.x) * 4
            return (0..<3).map { Int(data[start + $0]) }
        }
    }

    private func assertSame(_ page: PDFPage?, _ expected: [[Int]], _ message: String, line: UInt = #line) throws {
        for (index, (color, other)) in zip(try colors(page), expected).enumerated() where zip(color, other).contains(where: { abs($0 - $1) > 2 }) {
            XCTFail("\(message): \(color) instead of \(other) at \(Self.places[index])", line: line)
        }
    }

    /// Added to the file, written anew, and written anew once more.
    private func assertSavedSame(_ file: PDFFileDocument, _ expected: [[Int]], _ message: String, line: UInt = #line) throws {
        let added = try XCTUnwrap(PDFDocument(data: try file.savedData(keepingFile: false)))
        try assertSame(added.page(at: 0), expected, "\(message), saved", line: line)
        let anew = try XCTUnwrap(file.pdf.writtenAnew().flatMap(PDFDocument.init(data:)))
        if anew.isLocked { _ = anew.unlock(withPassword: "") }
        try assertSame(anew.page(at: 0), expected, "\(message), written anew", line: line)
        try assertSame(anew.writtenAnew().flatMap(PDFDocument.init(data:))?.page(at: 0), expected, "\(message), anew twice", line: line)
    }

    private static let red = CGColor(srgbRed: 1, green: 0, blue: 0, alpha: 1)

    private func seal() throws -> FillInPicture {
        let context = try XCTUnwrap(CGContext.paper(width: 40, height: 40))
        context.setFillColor(Self.red)
        context.fill(CGRect(x: 0, y: 0, width: 40, height: 40))
        return FillInPicture(kind: .seal, image: try XCTUnwrap(context.makeImage()), largestSize: CGSize(width: 40, height: 40), showsPrint: true)
    }

    func testWrittenAnew() throws {
        let cases: [(String, Data)] = [
            ("nothing see-through", Self.data(state: nil)), ("opacity", Self.data(state: "<< /ca 0.5 >>")), ("multiply", Self.data(state: Self.multiply)),
            ("a list of modes", Self.data(state: "<< /BM [/Multiply /Normal] >>")), ("not used", Self.data(state: Self.multiply, isUsed: false)),
            ("from the page tree", Self.data(state: Self.multiply, inherits: true)),
            ("soft mask", Self.data(state: "<< /SMask /None /BM /Darken >>")),
            ("group without colors", Self.data(state: Self.multiply, group: "/Group << /S /Transparency >>")),
            ("group in RGB", Self.data(state: Self.multiply, group: "/Group << /S /Transparency /CS /DeviceRGB >>")),
            ("group in CMYK", Self.data(state: Self.multiply, group: "/Group << /S /Transparency /CS /DeviceCMYK /I true >>")),
        ]
        for (name, data) in cases {
            let document = try XCTUnwrap(PDFDocument(data: data)), before = try colors(document.page(at: 0))
            let once = try XCTUnwrap(document.writtenAnew())
            try assertSame(PDFDocument(data: once)?.page(at: 0), before, name)
            try assertSame(PDFDocument(data: once)?.writtenAnew().flatMap(PDFDocument.init(data:))?.page(at: 0), before, "\(name), twice")
            // Another app on PDFKit, such as Preview, writes it without the fix.
            try assertSame(PDFDocument(data: once)?.dataRepresentation().flatMap(PDFDocument.init(data:))?.page(at: 0), before, "\(name), by PDFKit alone")
        }
    }

    /// Only what PDFKit chose is changed: without a blend mode, or with colors named by the page, the bytes are PDFKit's.
    func testOtherPagesAreLeftAlone() throws {
        for data in [Self.data(state: nil), Self.data(state: "<< /ca 0.5 >>"), Self.data(state: Self.multiply, group: "/Group << /S /Transparency /CS /DeviceCMYK >>")] {
            let document = try XCTUnwrap(PDFDocument(data: data)), written = try XCTUnwrap(document.dataRepresentation())
            XCTAssertEqual(BlendingColorFix.corrected(written, of: document), written)
        }
        let document = try XCTUnwrap(PDFDocument(data: Self.data(state: Self.multiply))), written = try XCTUnwrap(document.dataRepresentation())
        let corrected = BlendingColorFix.corrected(written, of: document)
        XCTAssertNotEqual(corrected, written, "PDFKit chooses other colors now: the fix may not be needed any more")
        XCTAssertEqual(corrected.count, written.count)
        // A file PDFKit wrote without the fix shows its colors as they are in it, and keeps them.
        let old = try XCTUnwrap(PDFDocument(data: written))
        try assertSame(old.writtenAnew().flatMap(PDFDocument.init(data:))?.page(at: 0), try colors(old.page(at: 0)), "written before")
    }

    func testPageNumbersAndWatermark() async throws {
        for state in [nil, "<< /ca 0.5 >>", Self.multiply] {
            for kind in PageNumbersAndWatermarkKind.allCases {
                let (model, undoManager, file) = try Fixtures.open(Self.data(state: state))
                model.documentMode = .editing
                let before = try colors(file.pdf.page(at: 0))
                var options = PageNumbersAndWatermarkOptions().reset(to: kind)
                // Small, in the middle of the page, where no patch is.
                (options.text, options.fontSize) = ("I", 8)
                await Fixtures.asOneStep(undoManager) { await model.addPageNumbersAndWatermark(options) }
                XCTAssertTrue(undoManager.canUndo)
                let name = "\(kind) on \(state ?? "nothing")"
                try assertSame(file.pdf.page(at: 0), before, name)
                try assertSavedSame(file, before, name)
            }
        }
    }

    func testRecognizedText() throws {
        let (model, undoManager, file) = try Fixtures.open(Self.data(state: Self.multiply))
        model.documentMode = .editing
        let page = try XCTUnwrap(file.pdf.page(at: 0)), before = try colors(page)
        let line = RecognizedLine(text: "Read", normalizedBox: CGRect(x: 0.1, y: 0.1, width: 0.3, height: 0.1))
        let (originals, redrawn) = try TextRecognition.pagesWithTextLayer(for: [(page, [line])], in: file.pdf)
        Fixtures.asOneStep(undoManager) { model.replacePages(redrawn, for: originals, actionName: "Recognize Text") }
        try assertSame(file.pdf.page(at: 0), before, "open")
        try assertSavedSame(file, before, "text")
    }

    /// The print of a stamp is multiplied with the page, as an annotation and where it becomes part of the page.
    func testStamp() throws {
        for state in [nil, Self.multiply] {
            let (model, undoManager, file) = try Fixtures.open(Self.data(state: state))
            let page = try XCTUnwrap(file.pdf.page(at: 0)), before = try colors(page)
            XCTAssertEqual(model.fillInPlacement, .annotation)
            let picture = try seal()
            Fixtures.asOneStep(undoManager) { model.placePicture(picture, on: page, centeredAt: Self.drawn) }
            let expected = Array(before.dropLast()) + [[255, 0, 0]]
            try assertSame(page, expected, "placed")
            try assertSavedSame(file, expected, "placed on \(state ?? "nothing")")
        }
    }

    /// The same in an encrypted file, which allows no annotations.
    func testStampDrawnIntoThePage() throws {
        let (model, undoManager, file) = try Fixtures.open(RestrictedFixture.allowingContentChanges)
        XCTAssertEqual(model.fillInPlacement, .page)
        let picture = try seal(), expected = Array(try colors(file.pdf.page(at: 0)).dropLast()) + [[255, 0, 0]]
        for _ in 1...2 {
            let page = try XCTUnwrap(file.pdf.page(at: 0))
            Fixtures.asOneStep(undoManager) { model.drawPicture(picture, on: page, in: CGRect(x: 235, y: 25, width: 40, height: 40)) }
            XCTAssertFalse(file.pdf.page(at: 0) === page)
            try assertSame(file.pdf.page(at: 0), expected, "open")
        }
        let saved = try file.savedData(keepingFile: false)
        XCTAssertNotNil(saved.range(of: Data("/Encrypt".utf8)))
        try assertSavedSame(file, expected, "drawn")
    }

    /// What is drawn on a page for printing leaves the page's own colors in CMYK.
    func testDrawnOnAPageForPrinting() throws {
        let (model, undoManager, file) = try Fixtures.open(Self.data(state: Self.multiply, group: "/Group << /S /Transparency /CS /DeviceCMYK /I true >>"))
        model.documentMode = .editing
        let page = try XCTUnwrap(file.pdf.page(at: 0)), expected = Array(try colors(page).dropLast()) + [[255, 0, 0]]
        let source = try XCTUnwrap(PageRedraw.source(of: page)), picture = try seal()
        let redrawn = try XCTUnwrap(PageRedraw.redraw([source]) { source, context in
            source.draw(in: context)
            FillInPicture.draw(picture.image, showsPrint: true, in: CGRect(x: 235, y: 25, width: 40, height: 40), context: context)
        })
        Fixtures.asOneStep(undoManager) { model.replacePages(redrawn, for: [page], actionName: "Stamp") }
        try assertSame(file.pdf.page(at: 0), expected, "open")
        try assertSavedSame(file, expected, "drawn")
    }

    /// Black Out makes a picture of the page.
    func testBlackOut() throws {
        let document = try XCTUnwrap(PDFDocument(data: Self.data(state: Self.multiply))), page = try XCTUnwrap(document.page(at: 0))
        let before = try colors(page), source = try XCTUnwrap(PageRedraw.source(of: page))
        let picture = try XCTUnwrap(BlackOut.picture(of: source, crop: page.bounds(for: .cropBox), blackingOut: []))
        let redrawn = try XCTUnwrap(PageRedraw.redraw([source], keepingAnnotations: false) { $1.draw(picture, in: $0.page.bounds(for: .cropBox)) })
        // JPEG changes colors a little by itself.
        for (color, other) in zip(try colors(redrawn.pages[0]), before) { XCTAssertTrue(zip(color, other).allSatisfy { abs($0 - $1) < 8 }, "\(color) instead of \(other)") }
    }
}
