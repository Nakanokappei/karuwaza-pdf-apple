#if os(macOS)
import PDFKit
import XCTest
@testable import KaruwazaPDF

/// Page Content in the Layers panel: what the content of a page is made of.
@MainActor
final class PageContentTreeTests: XCTestCase {
    /// The document of the page, which does not keep it.
    private var file: PDFFileDocument?

    /// A page with this content. /X is a drawing that holds /Y, which has no resources of its own, draws a picture of
    /// the page's and itself; /I is a picture; /L names a layer, and /M what depends on one.
    /// `fonts` are further fonts by name, as the PDF writes them, and `more` the objects from 11 on they need.
    private func page(_ content: String, fonts: String = "", more: [String] = []) throws -> PDFPage {
        func stream(_ entries: String, _ content: String) -> String { "<< \(entries) /Length \(content.utf8.count) >>\nstream\n\(content)\nendstream" }
        let data = Fixtures.handWrittenPDF(objects: [
            "<< /Type /Catalog /Pages 2 0 R /OCProperties << /OCGs [9 0 R] /D << /Order [9 0 R] >> >> >>",
            "<< /Type /Pages /Kids [3 0 R] /Count 1 >>",
            """
            << /Type /Page /Parent 2 0 R /MediaBox [0 0 200 200] /Contents 4 0 R /Resources << /Font << /F 5 0 R \(fonts) >>
            /XObject << /X 6 0 R /Y 7 0 R /I 8 0 R >> /Properties << /L 9 0 R /M 10 0 R >> >> >>
            """,
            stream("", content),
            "<< /Type /Font /Subtype /Type1 /BaseFont /Helvetica >>",
            stream("/Type /XObject /Subtype /Form /BBox [0 0 50 50] /Resources << /XObject << /Inner 7 0 R >> >>", "0 0 5 5 re f /Inner Do EMC"),
            stream("/Type /XObject /Subtype /Form /BBox [0 0 50 50]", "/P BMC /I Do /Y Do"),
            stream("/Type /XObject /Subtype /Image /Width 2 /Height 1 /ColorSpace /DeviceGray /BitsPerComponent 8", "ab"),
            "<< /Type /OCG /Name <FEFF914D7BA1> >>",
            "<< /Type /OCMD /OCGs [9 0 R] >>",
        ] + more)
        file = try Fixtures.open(data).2
        return try XCTUnwrap(file?.pdf.page(at: 0))
    }

    /// The tree in one line, such as "P(text) paths 2".
    private func written(_ parts: [PageContentPart]) -> String {
        parts.map { part in
            let name = switch part.kind {
            case let .container(tag): tag
            case let .pdfLayer(name): "layer \(name)"
            case .drawing: "drawing"
            case .text: "text"
            case let .image(width, height): "image \(width)x\(height)"
            case let .paths(count): "paths \(count)"
            case .gradient: "gradient"
            }
            return part.parts.isEmpty ? name : "\(name)(\(written(part.parts)))"
        }.joined(separator: " ")
    }

    private func tree(_ content: String) throws -> String {
        try written(PageContentTree(of: XCTUnwrap(page(content).pageRef)).parts)
    }

    func testTheTopmostIsFirstAndContainersNest() throws {
        XCTAssertEqual(try tree("/Artifact BMC 0 0 5 5 re f EMC /Sect << /MCID 0 >> BDC /P << /MCID 1 >> BDC BT /F 9 Tf (a) Tj ET EMC 0 0 m 9 9 l S EMC"),
                       "Sect(paths 1 P(text)) Artifact(paths 1)")
    }

    func testWhatFollowsItsLikeIsOneRow() throws {
        XCTAssertEqual(try tree("BT /F 9 Tf (a) Tj [(b) 3 (c)] TJ ET BT /F 9 Tf (d) Tj ET 0 0 5 5 re f 0 0 5 5 re S 0 0 5 5 re W n /I Do 0 0 5 5 re B"),
                       "paths 1 image 2x1 paths 2 text")
    }

    func testDrawingsHoldTheirParts() throws {
        // The EMC in /X closes nothing of the page, and the P that /Y leaves open ends with it.
        XCTAssertEqual(try tree("/Figure BMC /X Do /I Do EMC"), "Figure(image 2x1 drawing(drawing(P(drawing image 2x1)) paths 1))")
    }

    func testAPictureInTheContentItself() throws {
        XCTAssertEqual(try tree("q 9 0 0 9 0 0 cm BI /W 2 /H 1 /CS /G /BPC 8 ID ab EI Q 0 0 5 5 re f"), "paths 1 image 2x1")
    }

    func testAContainerOfALayerHasTheLayersName() throws {
        XCTAssertEqual(try tree("/OC /L BDC 0 0 5 5 re f EMC /OC /M BDC EMC /Span /L BDC EMC"), "Span OC layer 配管(paths 1)")
    }

    func testMarksThatDoNotMatch() throws {
        XCTAssertEqual(try tree("EMC /A BMC /B BMC 0 0 5 5 re f EMC"), "A(B(paths 1))")
        XCTAssertEqual(try tree(""), "")
    }

    // MARK: The place

    /// The areas of the parts on the top level, the topmost first.
    private func areas(_ content: String) throws -> [CGRect?] {
        try PageContentTree(of: XCTUnwrap(page(content).pageRef)).parts.map(\.area)
    }

    func testThePlacesOfPathsAndPictures() throws {
        XCTAssertEqual(try areas("10 20 30 40 re f /I Do 5 5 m 50 5 l S q 2 0 0 2 10 0 cm 20 0 0 30 5 5 cm /I Do Q 90 90 m 80 80 70 60 50 50 c f"),
                       [CGRect(x: 50, y: 50, width: 40, height: 40), CGRect(x: 20, y: 10, width: 40, height: 60),
                        CGRect(x: 5, y: 5, width: 45, height: 0), CGRect(x: 0, y: 0, width: 1, height: 1), CGRect(x: 10, y: 20, width: 30, height: 40)])
        XCTAssertEqual(try areas("0 0 10 10 re f 50 60 10 10 re f"), [CGRect(x: 0, y: 0, width: 60, height: 70)], "one row, one frame")
    }

    func testWhatIsClippedAwayDoesNotCount() throws {
        XCTAssertEqual(try areas("q 10 10 20 20 re W n 100 0 0 100 0 0 cm /I Do Q 100 0 0 100 0 0 cm /I Do 0 0 1 1 re f"),
                       [CGRect(x: 0, y: 0, width: 100, height: 100), CGRect(x: 0, y: 0, width: 100, height: 100), CGRect(x: 10, y: 10, width: 20, height: 20)])
        XCTAssertEqual(try areas("10 10 20 20 re W n 50 50 5 5 re f"), [.null])
        let page = try page("10 10 20 20 re W n 50 50 5 5 re f"), part = try XCTUnwrap(PageContentTree(of: XCTUnwrap(page.pageRef)).parts.first)
        XCTAssertNil(ViewerModel.place(of: part, on: page))
    }

    func testThePlacesOfDrawingsAndContainers() throws {
        // /X draws a square of 5, and a P with a picture in a corner of it. Its clip and space end with it.
        XCTAssertEqual(try areas("q 2 0 0 2 100 100 cm /X Do Q 0 0 3 3 re f"), [CGRect(x: 0, y: 0, width: 3, height: 3), CGRect(x: 100, y: 100, width: 100, height: 100)])
        XCTAssertEqual(try areas("/A BMC 0 0 3 3 re f /B BMC 10 10 3 3 re f EMC EMC"), [CGRect(x: 0, y: 0, width: 13, height: 13)])
        XCTAssertEqual(try areas("/A BMC 0 0 3 3 re f BT /None 9 Tf (a) Tj ET EMC"), [nil], "without its font the place of text is not known")
    }

    // MARK: Text

    /// The words of the texts on the top level, the lowest first.
    private func words(_ content: String, fonts: String = "", more: [String] = []) throws -> [String?] {
        try PageContentTree(of: XCTUnwrap(page(content, fonts: fonts, more: more).pageRef)).parts.reversed().compactMap {
            if case let .text(words) = $0.kind { .some(words) } else { nil }
        }
    }

    private func table(_ content: String) -> String { "<< /Length \(content.utf8.count) >>\nstream\n\(content)\nendstream" }

    func testWordsThatLieTogetherAreOneText() throws {
        XCTAssertEqual(try words("BT /F 10 Tf 12 TL 20 180 Td (First) Tj 24 0 Td (line) Tj -24 -12 Td [(sec) 20 (ond) -300 (one)] TJ (third) ' ET"), ["First line second one third"])
        XCTAssertEqual(try words("BT /F 10 Tf 20 180 Td (Here) Tj 0 -100 Td (there) Tj ET"), ["Here", "there"])
        let long = try XCTUnwrap(words("BT /F 1 Tf (\(String(repeating: "word ", count: 500))) Tj ET").first ?? nil)
        XCTAssertEqual(long.count, 200)
    }

    func testThePlaceOfText() throws {
        // Helvetica leaves its widths to the reader: a is 0.556 wide.
        func check(_ content: String, _ expected: CGRect, line: UInt = #line) throws {
            let area = try XCTUnwrap(areas(content).first ?? nil)
            for (is_, should) in [(area.minX, expected.minX), (area.minY, expected.minY), (area.width, expected.width), (area.height, expected.height)] {
                XCTAssertEqual(is_, should, accuracy: 0.05, line: line)
            }
        }
        try check("BT /F 10 Tf 50 60 Td (aa) Tj ET", CGRect(x: 50, y: 57.5, width: 11.12, height: 10))
        try check("BT /F 10 Tf 2 Tc 200 Tz 50 60 Td (aa) Tj ET", CGRect(x: 50, y: 57.5, width: 26.24, height: 10))
        try check("2 0 0 2 0 0 cm BT /F 5 Tf 0 1 -1 0 30 20 Tm (aa) Tj ET", CGRect(x: 52.5, y: 40, width: 10, height: 11.12))
        // The size belongs to what q keeps.
        try check("/F 10 Tf q /F 90 Tf Q BT 50 60 Td (aa) Tj ET", CGRect(x: 50, y: 57.5, width: 11.12, height: 10))
        try check("50 50 5 50 re W n BT /F 10 Tf 50 60 Td (aa) Tj ET", CGRect(x: 50, y: 57.5, width: 5, height: 10))
    }

    func testWordsFromTheEncodingOfTheFont() throws {
        let fonts = "/D << /Type /Font /Subtype /TrueType /BaseFont /A /Encoding << /BaseEncoding /WinAnsiEncoding /Differences [65 /eacute /uni3042 /g12] >> /FirstChar 65 /Widths [500 500 500 500] >>"
        XCTAssertEqual(try words("BT /D 9 Tf (ABCD\\223) Tj ET", fonts: fonts), ["éあ\u{FFFD}D“"])
        XCTAssertEqual(try words("BT /D 9 Tf (CC) Tj ET", fonts: fonts), [nil], "a name that says nothing")
    }

    func testWordsFromTheTableOfTheFont() throws {
        let map = "/CMapName /X def 1 begincodespacerange <0000> <FFFF> endcodespacerange 1 beginbfchar <0003> <65E5672C> endbfchar 2 beginbfrange <0010> <0012> <0041> <0020> <0021> [<8A9E> <D83DDE00>] endbfrange"
        let fonts = "/T << /Type /Font /Subtype /Type0 /BaseFont /A /Encoding /Identity-H /ToUnicode 11 0 R /DescendantFonts [<< /Type /Font /Subtype /CIDFontType2 /BaseFont /A /DW 900 /W [3 [2000] 16 18 500] >>] >>"
        let content = "BT /T 10 Tf 20 60 Td <0003001000120020002100FF> Tj ET"
        XCTAssertEqual(try words(content, fonts: fonts, more: [table(map)]), ["日本AC語😀\u{FFFD}"])
        let area = try XCTUnwrap(PageContentTree(of: XCTUnwrap(page(content, fonts: fonts, more: [table(map)]).pageRef)).parts.first?.area)
        XCTAssertEqual(area.width, 20 + 5 + 5 + 27, accuracy: 0.01)
    }

    func testJapaneseFontsThatAreNotInTheFile() throws {
        func font(_ encoding: String) -> String {
            "/J << /Type /Font /Subtype /Type0 /BaseFont /Ryumin-Light /Encoding /\(encoding) /DescendantFonts [<< /Type /Font /Subtype /CIDFontType0 /BaseFont /Ryumin-Light /CIDSystemInfo << /Registry (Adobe) /Ordering (Japan1) /Supplement 2 >> >>] >>"
        }
        XCTAssertEqual(try words("BT /J 9 Tf <93FA967B41> Tj ET", fonts: font("90ms-RKSJ-H")), ["日本A"])
        XCTAssertEqual(try words("BT /J 9 Tf <65E5672C> Tj ET", fonts: font("UniJIS-UTF16-H")), ["日本"])
        XCTAssertEqual(try words("BT /J 9 Tf <0022034B0CD40E8A0108> Tj ET", fonts: font("Identity-H")), ["Aあ日本A"], "by Adobe's numbers")
        XCTAssertEqual(try words("BT /J 9 Tf <0022034B> Tj ET", fonts: font("Identity-H").replacingOccurrences(of: "Japan1", with: "Identity")), [nil])
        // Vertical text goes down from its place.
        let page = try page("BT /J 10 Tf 100 150 Td <93FA967B> Tj ET", fonts: font("90ms-RKSJ-V"))
        XCTAssertEqual(PageContentTree(of: try XCTUnwrap(page.pageRef)).parts.first?.area, CGRect(x: 95, y: 130, width: 10, height: 20))
    }

    func testTablesThatMakeNoSense() {
        for text in ["", "beginbfrange <00>", "beginbfrange <0000> <FFFFFFFF> <0041>", "beginbfrange <05> <01> [", "begincodespacerange <> <>", "beginbfchar <41> <> <", "[[[]]] << >> %"] {
            let map = CharacterMap(Data(text.utf8))
            _ = map.codeLength(at: [65])
            _ = map.text(of: [65])
        }
    }

    // MARK: Framing

    func testFramingAndNotFraming() throws {
        let page = try page("0 0 5 5 re f /I Do"), parts = PageContentTree(of: try XCTUnwrap(page.pageRef)).parts
        let (model, undoManager) = Fixtures.model(for: try XCTUnwrap(page.document), mode: .viewing)
        model.frame(parts[0], on: page)
        XCTAssertEqual(model.framedContentPart?.part.id, parts[0].id)
        model.frame(parts[1], on: page)
        XCTAssertEqual(model.framedContentPart?.part.id, parts[1].id)
        model.frame(parts[1], on: page)
        XCTAssertNil(model.framedContentPart)
        XCTAssertFalse(undoManager.canUndo, "it is no edit")
    }

    func testALongContentIsCutOffAndSaysSo() throws {
        let drawing = try XCTUnwrap(page(String(repeating: "/P BMC 0 0 5 5 re f EMC ", count: 20)).pageRef)
        let all = PageContentTree(of: drawing, mostParts: 40)
        XCTAssertTrue(all.isComplete)
        XCTAssertEqual(all.parts.count, 20)
        let cut = PageContentTree(of: drawing, mostParts: 5)
        XCTAssertFalse(cut.isComplete)
        XCTAssertEqual(written(cut.parts), "P P(paths 1) P(paths 1)")
        XCTAssertFalse(PageContentTree(of: drawing, mostOperators: 10).isComplete)
    }

    /// An object drawn here is part of the page's content in the file, but is listed under Objects.
    func testObjectsAreNotListedTwice() async throws {
        let (model, undoManager, file) = try Fixtures.open(Fixtures.document(pages: [{ Fixtures.drawPicture(in: $0) }]).dataRepresentation()!)
        model.documentMode = .editing
        model.pick(PageObjectTool.rectangle)
        let before = await PageContentTree.read(try XCTUnwrap(file.pdf.page(at: 0)))
        XCTAssertFalse(before.parts.isEmpty)
        let (object, bounds) = try XCTUnwrap(model.drawnObject(on: XCTUnwrap(file.pdf.page(at: 0)), from: CGPoint(x: 20, y: 20), to: CGPoint(x: 90, y: 60)))
        let (annotation, holder) = try XCTUnwrap(object.stamp(bounds: bounds, color: .black))
        model.document.keepAlive(holder)
        let page = try XCTUnwrap(file.pdf.page(at: 0))
        Fixtures.asOneStep(undoManager) { model.apply(.add([PlacedAnnotation(annotation: annotation, page: page)]), actionName: "Add") }
        let saved = try file.savedData(keepingFile: false)

        let inFile = PageContentTree(of: try XCTUnwrap(PDFDocument(data: saved)?.page(at: 0)?.pageRef))
        XCTAssertNotEqual(written(inFile.parts), written(before.parts), "for any other app it is content")
        let (again, _, reopened) = try Fixtures.open(saved)
        XCTAssertEqual(again.layers(onPage: 0).map(\.group), [.objects])
        let here = await PageContentTree.read(try XCTUnwrap(reopened.pdf.page(at: 0)))
        XCTAssertEqual(written(here.parts), written(before.parts))
    }
}
#endif
