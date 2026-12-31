import PDFKit
import XCTest
@testable import KaruwazaPDF

/// Pages whose media box does not start at (0, 0). PDFKit moves the corner to 0 when it writes a
/// page, so a page drawn again from the written bytes has to be moved back: otherwise its content
/// is shifted against what is added to it, and Black Out leaves visible what it was to hide.
@MainActor
final class PageOriginTests: XCTestCase {
    /// One way a page can be placed in its boxes. Everything on it is measured from `origin`.
    private struct Layout: CustomStringConvertible {
        var origin: CGPoint
        var rotation = 0
        var isCropped = false

        func place(_ rect: CGRect) -> CGRect { rect.offsetBy(dx: origin.x, dy: origin.y) }
        var mediaBox: CGRect { place(Fixtures.pageBox) }
        var cropBox: CGRect { isCropped ? place(CGRect(x: 40, y: 30, width: 200, height: 140)) : mediaBox }
        /// A blue box on the page, the thing to hide.
        var secret: CGRect { place(CGRect(x: 100, y: 80, width: 40, height: 30)) }
        /// A green box that has to stay.
        var kept: CGRect { place(CGRect(x: 180, y: 60, width: 20, height: 50)) }
        var description: String { "origin \(origin), turned \(rotation)\(isCropped ? ", cropped" : "")" }
    }

    /// Corners at zero, above it, below it and far up a page; each turned and cropped.
    private let layouts: [Layout] = [CGPoint.zero, CGPoint(x: 30, y: 30), CGPoint(x: -20, y: -45), CGPoint(x: 12, y: 700)]
        .flatMap { origin in
            [0, 90, 180, 270].flatMap { rotation in
                [false, true].map { Layout(origin: origin, rotation: rotation, isCropped: $0) }
            }
        }

    // MARK: - Helpers

    /// The file of a page laid out so, written by hand: PDFKit would move its corner to 0.
    private func file(_ layout: Layout) -> Data {
        func numbers(_ box: CGRect) -> String { "\(box.minX) \(box.minY) \(box.maxX) \(box.maxY)" }
        func fill(_ box: CGRect) -> String { "\(box.minX) \(box.minY) \(box.width) \(box.height) re f" }
        let content = "0 0 1 rg \(fill(layout.secret)) 0 0.6 0 rg \(fill(layout.kept))"
        return Fixtures.handWrittenPDF(objects: [
            "<< /Type /Catalog /Pages 2 0 R >>",
            "<< /Type /Pages /Kids [3 0 R] /Count 1 >>",
            "<< /Type /Page /Parent 2 0 R /MediaBox [\(numbers(layout.mediaBox))] /CropBox [\(numbers(layout.cropBox))]"
                + " /Rotate \(layout.rotation) /Contents 4 0 R /Resources << >> >>",
            "<< /Length \(content.utf8.count) >>\nstream\n\(content)\nendstream",
        ])
    }

    private func document(_ layout: Layout) throws -> PDFDocument {
        let document = try XCTUnwrap(PDFDocument(data: file(layout)))
        XCTAssertEqual(document.page(at: 0)?.bounds(for: .mediaBox), layout.mediaBox, "the page keeps its corner when opened")
        return document
    }

    /// An empty page laid out so, in a file whose contents may be changed but not annotated. The box is
    /// written over the one in the file, in the same number of bytes, so its corner is in whole points.
    private func documentWithoutAnnotations(_ layout: Layout) throws -> PDFDocument {
        var data = RestrictedFixture.allowingContentChanges
        let written = "[ 0.0 0.0 300 200 ]"
        let box = layout.mediaBox
        let numbers = [box.minX, box.minY, box.maxX, box.maxY].map { String(Int($0)) }.joined(separator: " ")
        data.replaceSubrange(try XCTUnwrap(data.range(of: Data(written.utf8))),
                             with: Data("[\(numbers)]".padding(toLength: written.count, withPad: " ", startingAt: 0).utf8))
        let document = try XCTUnwrap(PDFDocument(data: data))
        let page = try XCTUnwrap(document.page(at: 0))
        XCTAssertEqual(page.bounds(for: .mediaBox), layout.mediaBox)
        page.rotation = layout.rotation
        page.setBounds(layout.cropBox, for: .cropBox)
        return document
    }

    /// The same page in a file Quartz encrypts, which keeps the corner where it is too.
    private func encryptedFile(_ layout: Layout, _ protection: [CFString: Any]) throws -> Data {
        let data = NSMutableData()
        var box = layout.mediaBox
        let context = try XCTUnwrap(CGContext(consumer: try XCTUnwrap(CGDataConsumer(data: data as CFMutableData)),
                                              mediaBox: &box, protection as CFDictionary))
        context.beginPDFPage(nil)
        context.setFillColor(red: 0, green: 0, blue: 1, alpha: 1)
        context.fill(layout.secret)
        context.setFillColor(red: 0, green: 0.6, blue: 0, alpha: 1)
        context.fill(layout.kept)
        context.endPDFPage()
        context.closePDF()
        return data as Data
    }

    /// The first page as shown now and as shown once the document is saved and read again.
    private func pictures(of document: PDFDocument) throws -> [(state: String, picture: Picture)] {
        let saved = try XCTUnwrap(document.dataRepresentation().flatMap(PDFDocument.init(data:)))
        return [("now", try Picture(of: try XCTUnwrap(document.page(at: 0)))),
                ("saved", try Picture(of: try XCTUnwrap(saved.page(at: 0))))]
    }

    /// An area of the page's own space on the page as shown, measured from its bottom left.
    private func shown(_ area: CGRect, on page: PDFPage) -> CGRect {
        area.applying(PageRedraw.shownSpace(of: page).inverted())
    }

    /// How many pixels are blue, as the secret is.
    private func bluePixels(in picture: Picture) -> Int {
        stride(from: 0, to: picture.pixels.count, by: 4).count {
            picture.pixels[$0 + 2] > 120 && picture.pixels[$0] < 90 && picture.pixels[$0 + 1] < 90
        }
    }

    /// How many pixels outside `area` (as shown) differ by more than the smoothing of an edge.
    private func differences(_ one: Picture, _ other: Picture, outside area: CGRect) -> Int {
        guard one.width == other.width, one.height == other.height else { return .max }
        var count = 0
        for y in 0..<one.height {
            for x in 0..<one.width {
                let point = CGPoint(x: (CGFloat(x) + 0.5) / Picture.scale, y: (CGFloat(one.height - y) - 0.5) / Picture.scale)
                guard !area.contains(point) else { continue }
                let start = (y * one.width + x) * 4
                if (0..<3).contains(where: { abs(Int(one.pixels[start + $0]) - Int(other.pixels[start + $0])) > 150 }) { count += 1 }
            }
        }
        return count
    }

    /// Blacks out the secret and checks that it is gone, that the black is where it was marked,
    /// and that the rest of the page is where it was.
    private func assertBlackOutHidesTheSecret(in document: PDFDocument, _ layout: Layout, _ message: String) throws {
        let page = try XCTUnwrap(document.page(at: 0))
        let before = try Picture(of: page)
        XCTAssertGreaterThan(bluePixels(in: before), 4000, "\(message): the secret is there to begin with")
        let area = layout.secret.insetBy(dx: -4, dy: -4)
        let shownArea = shown(area, on: page)
        let (model, undoManager) = Fixtures.model(for: document)
        model.startBlackOut()
        model.blackOutAreas = [BlackOutArea(page: page, rect: area)]
        Fixtures.asOneStep(undoManager) { model.blackOut() }
        XCTAssertFalse(document.page(at: 0) === page, message)

        for (state, picture) in try pictures(of: document) {
            XCTAssertEqual(bluePixels(in: picture), 0, "\(message), \(state): nothing of the secret is left")
            let black = picture.darkBox(in: CGRect(x: 0, y: 0, width: 1000, height: 1000))
            XCTAssertTrue(shownArea.insetBy(dx: -1, dy: -1).contains(black) && black.insetBy(dx: -1, dy: -1).contains(shownArea),
                          "\(message), \(state): black at \(black), marked at \(shownArea)")
            // The page is a picture now, so a corner of the green box may be smoothed otherwise.
            XCTAssertLessThan(differences(before, picture, outside: shownArea.insetBy(dx: -1, dy: -1)), 5,
                              "\(message), \(state): the rest of the page stays where it was")
        }
    }

    // MARK: - Tests

    func testBlackOutLeavesNothingOfWhatItHides() throws {
        for layout in layouts {
            try assertBlackOutHidesTheSecret(in: try document(layout), layout, "\(layout)")
        }
    }

    /// With an open password the written bytes cannot be read back, so the page is drawn from
    /// PDFKit's own reading, whose corner has not moved.
    func testAPageDrawnFromPDFKitsReadingIsNotMoved() throws {
        for origin in [CGPoint.zero, CGPoint(x: 30, y: 30)] {
            let layout = Layout(origin: origin)
            let data = try encryptedFile(layout, [kCGPDFContextUserPassword: "open", kCGPDFContextOwnerPassword: "owner"])
            let document = try XCTUnwrap(PDFDocument(data: data))
            XCTAssertTrue(document.unlock(withPassword: "owner"))
            XCTAssertEqual(document.page(at: 0)?.bounds(for: .mediaBox), layout.mediaBox)
            XCTAssertNil(PageRedraw.fileDrawings(of: document), "the written bytes can be read: this would show nothing")
            let page = try XCTUnwrap(document.page(at: 0))
            let before = try Picture(of: page)
            let sources = PageRedraw.sources(for: [page], in: document)
            let redrawn = try XCTUnwrap(PageRedraw.redraw(sources) { source, context in source.draw(in: context) })
            let after = try Picture(of: try XCTUnwrap(redrawn.pages.first))
            XCTAssertEqual(differences(before, after, outside: .null), 0, "\(layout)")
        }
    }

    /// Recognize Text adds only invisible text: the page looks the same, and the text is where
    /// the line was read.
    func testRecognizedTextLeavesThePageAsItLooks() throws {
        for layout in layouts {
            let document = try document(layout)
            let page = try XCTUnwrap(document.page(at: 0))
            let before = try Picture(of: page)
            let line = RecognizedLine(text: "Scanned", normalizedBox: CGRect(x: 0.2, y: 0.4, width: 0.5, height: 0.1))
            let (model, undoManager) = Fixtures.model(for: document)
            Fixtures.asOneStep(undoManager) { model.finishTextRecognition(with: [(page, [line])], wasCancelled: false) }
            let redrawn = try XCTUnwrap(document.page(at: 0))
            XCTAssertFalse(redrawn === page, "\(layout)")

            let size = PageRedraw.shownSize(of: page)
            let found = shown(try XCTUnwrap(document.findString("Scanned", withOptions: []).first, "\(layout)").bounds(for: redrawn), on: redrawn)
            XCTAssertEqual(found.midX, size.width * 0.45, accuracy: 4, "\(layout)")
            XCTAssertEqual(found.midY, size.height * 0.45, accuracy: 6, "\(layout)")
            for (state, picture) in try pictures(of: document) {
                XCTAssertEqual(differences(before, picture, outside: .null), 0, "\(layout), \(state)")
            }
        }
    }

    /// Page Numbers & Watermark changes nothing but the place of its text.
    func testPageNumbersLeaveTheRestOfThePageAsItLooks() async throws {
        for layout in layouts {
            let document = try document(layout)
            let page = try XCTUnwrap(document.page(at: 0))
            let before = try Picture(of: page)
            let (model, undoManager) = Fixtures.model(for: document)
            await Fixtures.asOneStep(undoManager) {
                await model.addPageNumbersAndWatermark(PageNumbersAndWatermarkOptions(kind: .headerFooter, position: .bottomCenter,
                                                                                      text: "FOOTER"))
            }
            let redrawn = try XCTUnwrap(document.page(at: 0))
            let match = try XCTUnwrap(document.findString("FOOTER", withOptions: []).first, "\(layout)")
            let text = shown(match.bounds(for: redrawn), on: redrawn).insetBy(dx: -4, dy: -4)
            XCTAssertEqual(text.midX, PageRedraw.shownSize(of: page).width / 2, accuracy: 4, "\(layout)")
            XCTAssertLessThan(text.maxY, 60, "\(layout): at the bottom")
            for (state, picture) in try pictures(of: document) {
                XCTAssertFalse(picture.inkBox(in: text).isNull, "\(layout), \(state): the footer is drawn")
                XCTAssertEqual(differences(before, picture, outside: text), 0, "\(layout), \(state)")
            }
        }
    }

    /// A mark drawn into the page, as in a file that does not allow annotations, moves nothing else:
    /// an earlier one stays where it was put. Text and signatures are drawn in the same way.
    func testAMarkDrawnIntoThePageLeavesTheRestAsItLooks() throws {
        for layout in layouts {
            let document = try documentWithoutAnnotations(layout)
            let (model, undoManager) = Fixtures.model(for: document, mode: .viewing)
            XCTAssertEqual(model.fillInPlacement, .page)
            // The square's kind is the one that fills its whole area with ink.
            func mark(_ area: CGRect) throws -> (shownArea: CGRect, before: Picture) {
                let page = try XCTUnwrap(document.page(at: 0))
                let before = try Picture(of: page)
                model.annotationTool = try XCTUnwrap(AnnotationTool(rawValue: FillMark.fillSquare.rawValue))
                Fixtures.asOneStep(undoManager) {
                    model.fillIn(on: page, from: CGPoint(x: area.minX, y: area.minY), to: CGPoint(x: area.maxX, y: area.maxY))
                }
                XCTAssertFalse(document.page(at: 0) === page, "\(layout)")
                return (shown(area, on: page), before)
            }
            let earlier = try mark(layout.kept).shownArea
            let (marked, before) = try mark(layout.secret)
            for (state, picture) in try pictures(of: document) {
                for area in [earlier, marked] {
                    let ink = picture.inkBox(in: area.insetBy(dx: -6, dy: -6))
                    XCTAssertTrue(area.insetBy(dx: -1, dy: -1).contains(ink) && ink.insetBy(dx: -1, dy: -1).contains(area),
                                  "\(layout), \(state): ink at \(ink), marked at \(area)")
                }
                XCTAssertEqual(differences(before, picture, outside: marked.insetBy(dx: -1, dy: -1)), 0, "\(layout), \(state)")
            }
        }
    }
}
