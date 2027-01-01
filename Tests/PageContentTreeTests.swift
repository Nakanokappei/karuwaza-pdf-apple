#if os(macOS)
import PDFKit
import XCTest
@testable import KaruwazaPDF

/// Page Content in the Layers panel: what the content of a page is made of.
@MainActor
final class PageContentTreeTests: XCTestCase {
    /// A page with this content. /X is a drawing that holds /Y, which has no resources of its own, draws a picture of
    /// the page's and itself; /I is a picture; /L names a layer, and /M what depends on one.
    private func page(_ content: String) throws -> PDFPage {
        func stream(_ entries: String, _ content: String) -> String { "<< \(entries) /Length \(content.utf8.count) >>\nstream\n\(content)\nendstream" }
        let data = Fixtures.handWrittenPDF(objects: [
            "<< /Type /Catalog /Pages 2 0 R /OCProperties << /OCGs [9 0 R] /D << /Order [9 0 R] >> >> >>",
            "<< /Type /Pages /Kids [3 0 R] /Count 1 >>",
            """
            << /Type /Page /Parent 2 0 R /MediaBox [0 0 200 200] /Contents 4 0 R /Resources << /Font << /F 5 0 R >>
            /XObject << /X 6 0 R /Y 7 0 R /I 8 0 R >> /Properties << /L 9 0 R /M 10 0 R >> >> >>
            """,
            stream("", content),
            "<< /Type /Font /Subtype /Type1 /BaseFont /Helvetica >>",
            stream("/Type /XObject /Subtype /Form /BBox [0 0 50 50] /Resources << /XObject << /Inner 7 0 R >> >>", "0 0 5 5 re f /Inner Do EMC"),
            stream("/Type /XObject /Subtype /Form /BBox [0 0 50 50]", "/P BMC /I Do /Y Do"),
            stream("/Type /XObject /Subtype /Image /Width 2 /Height 1 /ColorSpace /DeviceGray /BitsPerComponent 8", "ab"),
            "<< /Type /OCG /Name <FEFF914D7BA1> >>",
            "<< /Type /OCMD /OCGs [9 0 R] >>",
        ])
        return try XCTUnwrap(Fixtures.open(data).2.pdf.page(at: 0))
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
