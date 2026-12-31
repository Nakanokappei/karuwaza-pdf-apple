import PDFKit
import XCTest
@testable import KaruwazaPDF

/// Save adds what was filled into a form after the bytes of the file as read. A text that was taken out is
/// never left in it.
@MainActor
final class AppendedFormsTests: XCTestCase {
    private func saved(_ file: PDFFileDocument) throws -> Data { try file.snapshot(contentType: .pdf) }

    private static func look(_ content: String) -> String {
        "<< /Type /XObject /Subtype /Form /BBox [0 0 20 20] /Length \(content.utf8.count) >>\nstream\n\(content)\nendstream"
    }

    /// One of each kind of field, on a page whose corner is not at zero: a text with its look in rich text, two
    /// radio buttons, a check box, a choice that stores other texts than it shows, a text on two places, one
    /// within a named group, and a list.
    private static func objects(form: String = "") -> [String] {
        let field = "/Type /Annot /Subtype /Widget /DA (/F1 12 Tf 0 g)"
        return [
            """
            << /Type /Catalog /Pages 2 0 R /KZCatalog (kept) /AcroForm << /Fields [6 0 R 7 0 R 10 0 R 11 0 R 12 0 R 15 0 R 17 0 R]
            /DA (/F1 12 Tf 0 g) /DR << /Font << /F1 5 0 R >> >> \(form) >> >>
            """,
            "<< /Type /Pages /Kids [3 0 R 4 0 R] /Count 2 >>",
            """
            << /Type /Page /Parent 2 0 R /MediaBox [100 100 500 500]
            /Annots [6 0 R 8 0 R 9 0 R 10 0 R 11 0 R 13 0 R 14 0 R 16 0 R 17 0 R] >>
            """,
            "<< /Type /Page /Parent 2 0 R /MediaBox [0 0 300 300] >>", "<< /Type /Font /Subtype /Type1 /BaseFont /Helvetica >>",
            "<< \(field) /FT /Tx /T (Name) /TU (Your name) /V (old) /RV (<p>old</p>) /DV (default) /Rect [120 440 300 460] /KZ (kept) >>",
            "<< /FT /Btn /Ff 49152 /T (Size) /V /Small /Kids [8 0 R 9 0 R] /KZ (kept) >>",
            "<< \(field) /Parent 7 0 R /AS /Small /Rect [120 400 140 420] /AP << /N << /Small 18 0 R /Off 19 0 R >> >> >>",
            "<< \(field) /Parent 7 0 R /AS /Off /Rect [160 400 180 420] /AP << /N << /Large 18 0 R /Off 19 0 R >> >> >>",
            "<< \(field) /FT /Btn /T (Agree) /V /Off /AS /Off /Rect [200 400 220 420] /AP << /N << /Ja#20wohl 18 0 R /Off 19 0 R >> >> >>",
            "<< \(field) /FT /Ch /Ff 131072 /T (Color) /Opt [[(r) (Red)] [(b) (Blue)]] /V (r) /I [0] /Rect [120 360 220 380] >>",
            "<< /FT /Tx /T (Twice) /V (old) /DA (/F1 12 Tf 0 g) /Kids [13 0 R 14 0 R] >>",
            "<< \(field) /Parent 12 0 R /Rect [120 320 220 340] >>", "<< \(field) /Parent 12 0 R /Rect [240 320 340 340] >>",
            "<< /T (Person) /Kids [16 0 R] >>",
            "<< \(field) /Parent 15 0 R /FT /Tx /T (Age) /V (1) /Rect [120 280 220 300] >>",
            "<< \(field) /FT /Ch /T (List) /Opt [(One) (Two) (Three)] /V (One) /I [0] /Rect [120 200 220 260] >>",
            look("0 0 1 rg 0 0 20 20 re f"), look("1 0 0 rg 9 9 2 2 re f"),
        ]
    }

    private static let contents = Fixtures.handWrittenPDF(objects: objects())

    private func fields(of document: PDFDocument?, page: Int = 0) throws -> [PDFAnnotation] {
        let document = try XCTUnwrap(document)
        // Without its document a field does not find its choices any more.
        addTeardownBlock { withExtendedLifetime(document) {} }
        return try XCTUnwrap(document.page(at: page)).annotations.filter { $0.type == "Widget" }
    }

    private func fillIn(_ fields: [PDFAnnotation]) {
        fields[0].widgetStringValue = "新 new"
        fields[2].buttonWidgetState = .onState
        fields[3].buttonWidgetState = .onState
        fields[4].widgetStringValue = "Blue"
        fields[5].widgetStringValue = "both"
        fields[7].widgetStringValue = "42"
        fields[8].widgetStringValue = "Two"
    }

    private func entry(_ key: String, of number: Int, in data: Data) throws -> String? {
        try XCTUnwrap(PDFStructure(data)).dictionary(of: .init(number: number, generation: 0))?[key].map { String(decoding: $0, as: UTF8.self) }
    }

    private func assertFilledIn(_ data: Data, page: Int = 0, _ name: String = "") throws {
        let fields = try fields(of: PDFDocument(data: data), page: page)
        XCTAssertEqual(fields.map { $0.widgetFieldType == .button ? "\($0.buttonWidgetState.rawValue)" : $0.widgetStringValue },
                       ["新 new", "0", "1", "1", "Blue", "both", "both", "42", "Two"], name)
    }

    func testEveryKindOfFieldKeepsTheFile() throws {
        let (_, _, file) = try Fixtures.open(Self.contents)
        fillIn(try fields(of: file.pdf))
        let data = try saved(file)
        XCTAssertTrue(data.starts(with: Self.contents))
        try assertFilledIn(data)
        for (key, number, value) in [
            ("KZCatalog", 1, "(kept)"), ("KZ", 6, "(kept)"), ("DV", 6, "(default)"), ("TU", 6, "(Your name)"), ("RV", 6, nil),
            // Each value is where the file has it: with the field, not with the button on the page.
            ("V", 7, "/Large"), ("KZ", 7, "(kept)"), ("AS", 8, "/Off"), ("AS", 9, "/Large"), ("V", 9, nil),
            ("V", 10, "/Ja#20wohl"), ("AS", 10, "/Ja#20wohl"), ("AP", 10, "<< /N << /Ja#20wohl 18 0 R /Off 19 0 R >> >>"),
            // The stored text of the choice, not the one shown, and its place among the choices.
            ("V", 11, "(b)"), ("I", 11, "[1]"), ("V", 12, "(both)"), ("V", 13, nil),
            ("T", 16, "(Age)"), ("V", 16, "(42)"), ("V", 17, "(Two)"), ("I", 17, "[1]"),
        ] as [(String, Int, String?)] {
            let written = try entry(key, of: number, in: data)
            XCTAssertEqual(written, value, "\(key) of \(number)")
        }
        // It looks as it does when PDFKit writes the whole file.
        let ours = try XCTUnwrap(PDFDocument(data: data)?.page(at: 0)), theirs = try XCTUnwrap(file.pdf.dataRepresentation().flatMap(PDFDocument.init)?.page(at: 0))
        let looks = try [ours, theirs].map { page in
            try XCTUnwrap(NSBitmapImageRep(data: try XCTUnwrap(page.thumbnail(of: CGSize(width: 800, height: 800), for: .cropBox).tiffRepresentation)))
        }
        var different = 0, dark = 0
        for x in stride(from: 0, to: looks[0].pixelsWide, by: 2) {
            for y in stride(from: 0, to: looks[0].pixelsHigh, by: 2) {
                let colors = looks.map { $0.colorAt(x: x, y: y)?.usingColorSpace(.sRGB) }
                guard let a = colors[0], let b = colors[1] else { continue }
                if abs(a.redComponent - b.redComponent) + abs(a.blueComponent - b.blueComponent) > 0.4 { different += 1 }
                if a.redComponent < 0.4 { dark += 1 }
            }
        }
        XCTAssertGreaterThan(dark, 100)
        XCTAssertLessThan(different, 160)
    }

    func testChecksAreTakenBack() throws {
        let (_, _, file) = try Fixtures.open(Self.contents)
        let form = try fields(of: file.pdf)
        fillIn(form)
        let filled = try saved(file)
        let (_, _, again) = try Fixtures.open(filled)
        let boxes = try fields(of: again.pdf)
        boxes[3].buttonWidgetState = .offState
        let data = try saved(again)
        XCTAssertTrue(data.starts(with: filled))
        let value = try entry("V", of: 10, in: data), state = try entry("AS", of: 10, in: data)
        XCTAssertEqual([value, state], ["/Off", "/Off"])
        XCTAssertEqual(try fields(of: PDFDocument(data: data))[3].buttonWidgetState, .offState)
        // As it was in the file, nothing is added.
        boxes[3].buttonWidgetState = .onState
        let unchanged = try saved(again)
        XCTAssertEqual(unchanged, filled)
    }

    func testFieldsAreFilledInWithOtherChanges() throws {
        let (model, undoManager, file) = try Fixtures.open(Self.contents)
        model.documentMode = .editing
        let page = try XCTUnwrap(file.pdf.page(at: 0))
        let square = PDFAnnotation(bounds: CGRect(x: 300, y: 200, width: 40, height: 40), forType: .square, withProperties: nil)
        Fixtures.asOneStep(undoManager) { model.apply(.add([PlacedAnnotation(annotation: square, page: page)]), actionName: "Add") }
        Fixtures.asOneStep(undoManager) { model.apply(.move(from: [0], to: [1]), actionName: "Move") }
        Fixtures.asOneStep(undoManager) { model.addBookmarks(forPagesAt: [1]) }
        fillIn(try fields(of: file.pdf, page: 1))
        XCTAssertNil(model.savingNotice)
        let data = try saved(file)
        XCTAssertTrue(data.starts(with: Self.contents))
        try assertFilledIn(data, page: 1)
        let reread = try XCTUnwrap(PDFDocument(data: data))
        XCTAssertEqual(reread.page(at: 1)?.annotations.last?.type, "Square")
        XCTAssertEqual(reread.bookmarksHeading?.child(at: 0)?.destination?.page.map(reread.index), 1)
        let name = try entry("T", of: 6, in: data)
        XCTAssertEqual(name, "(Name)")
    }

    /// Filling in and drawing on the page go together in Viewing.
    func testFieldsOfAPageDrawnAgainAreFilledIn() throws {
        let (model, undoManager, file) = try Fixtures.open(Self.contents)
        model.documentMode = .editing
        fillIn(try fields(of: file.pdf))
        let page = try XCTUnwrap(file.pdf.page(at: 0))
        let redrawn = try XCTUnwrap(PageRedraw.redraw(PageRedraw.sources(for: [page], in: file.pdf)) { $1.fill(CGRect(x: 400, y: 120, width: 30, height: 30)) })
        Fixtures.asOneStep(undoManager) { model.replacePages(redrawn, for: [page], actionName: "Redraw") }
        try fields(of: file.pdf)[0].widgetStringValue = "新 new"
        let data = try saved(file)
        XCTAssertTrue(data.starts(with: Self.contents))
        try assertFilledIn(data)
        let kept = try entry("KZ", of: 6, in: data)
        XCTAssertEqual(kept, "(kept)")
    }

    /// Many Japanese forms name the look of a checked box in Shift JIS, which PDFKit writes as something else.
    func testAStateThatIsNotASCIIKeepsItsName() throws {
        var contents = Fixtures.handWrittenPDF(objects: Self.objects().map { $0.replacingOccurrences(of: "/Ja#20wohl", with: "/XYXYXYXYXY") })
        let name = Data([0x2F, 0x83, 0x49, 0x83, 0x93, 0x23, 0x38, 0x31, 0x41, 0x41, 0x41])
        while let range = contents.range(of: Data("/XYXYXYXYXY".utf8)) { contents.replaceSubrange(range, with: name) }
        let (_, _, file) = try Fixtures.open(contents)
        try fields(of: file.pdf)[3].buttonWidgetState = .onState
        let data = try saved(file)
        XCTAssertTrue(data.starts(with: contents))
        XCTAssertNotNil(data[contents.count...].range(of: Data("/AS ".utf8) + name))
        XCTAssertNotNil(data[contents.count...].range(of: Data("/V ".utf8) + name))
        XCTAssertEqual(try fields(of: PDFDocument(data: data))[3].buttonWidgetState, .onState)
    }

    func testClearedTextIsGoneFromTheFile() throws {
        let secret = Self.objects().map { $0.replacingOccurrences(of: "(old)", with: "(secret)") }
        let contents = Fixtures.handWrittenPDF(objects: secret)
        let (model, undoManager, file) = try Fixtures.open(contents)
        model.documentMode = .viewing
        Fixtures.asOneStep(undoManager) { model.clearForm() }
        XCTAssertNotNil(model.savingNotice)
        let data = try saved(file)
        XCTAssertFalse(data.starts(with: contents))
        XCTAssertNil(data.range(of: Data("(secret)".utf8)))
        XCTAssertEqual(try fields(of: PDFDocument(data: data))[0].widgetStringValue ?? "", "")
        undoManager.undo()
        let undone = try saved(file)
        XCTAssertEqual(undone, contents)
    }

    /// A form that is in the file twice would say one thing here and another in other apps.
    func testAnXFAFormIsNotAddedTo() throws {
        let contents = Fixtures.handWrittenPDF(objects: Self.objects(form: "/XFA (<xdp/>)"))
        let (model, _, file) = try Fixtures.open(contents)
        model.documentMode = .viewing
        try fields(of: file.pdf)[0].widgetStringValue = "typed"
        model.showSavingNoticeForForm()
        XCTAssertNotNil(model.savingNotice)
        let data = try saved(file)
        XCTAssertFalse(data.starts(with: contents))
        XCTAssertEqual(try fields(of: PDFDocument(data: data))[0].widgetStringValue, "typed")
    }

    func testEmptyFieldsAreFilledInWithoutANotice() throws {
        let contents = Fixtures.handWrittenPDF(objects: Self.objects().map { $0.replacingOccurrences(of: "/V (old) /RV (<p>old</p>)", with: "") })
        let (model, _, file) = try Fixtures.open(contents)
        model.documentMode = .viewing
        try fields(of: file.pdf)[0].widgetStringValue = "typed (one)"
        model.showSavingNoticeForForm()
        XCTAssertNil(model.savingNotice)
        let data = try saved(file)
        XCTAssertTrue(data.starts(with: contents))
        XCTAssertEqual(try fields(of: PDFDocument(data: data))[0].widgetStringValue, "typed (one)")
    }

    /// The form in the file with everything in it, as a table and as streams.
    func testFillingInKeepsTheInformation() throws {
        for (name, contents) in [("table", InformationFixture.withTable), ("streams", InformationFixture.withStreams)] {
            let (_, _, file) = try Fixtures.open(contents)
            try fields(of: file.pdf)[0].widgetStringValue = "typed here"
            let data = try saved(file)
            XCTAssertTrue(data.starts(with: contents), name)
            let missing = try InformationFixture.missing(in: data)
            XCTAssertEqual(missing, [], name)
        }
    }
}
