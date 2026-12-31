import PDFKit
import XCTest
@testable import KaruwazaPDF

/// The warning about what a save leaves out of a PDF, and that it really does.
@MainActor
final class SaveLossesTests: XCTestCase {
    /// A page with entries of its own, and more in the catalog.
    private func document(catalog: String = "", page: String = "", objects: [String] = []) throws -> PDFDocument {
        try XCTUnwrap(PDFDocument(data: Fixtures.handWrittenPDF(objects: [
            "<< /Type /Catalog /Pages 2 0 R \(catalog) >>", "<< /Type /Pages /Kids [3 0 R] /Count 1 >>",
            "<< /Type /Page /Parent 2 0 R /MediaBox [0 0 300 200] \(page) >>"] + objects)))
    }

    private let script = "<< /S /JavaScript /JS (1) >>"

    func testEachIsFoundAndIsGoneOnceSaved() throws {
        let file = "<< /Type /Filespec /F (a.txt) /EF << /F 4 0 R >> >>"
        let attached = ["<< /Type /EmbeddedFile /Length 5 >>\nstream\nhello\nendstream"]
        let cases: [(SaveLoss, PDFDocument)] = [
            (.attachedFiles, try document(catalog: "/Names << /EmbeddedFiles << /Names [(a.txt) \(file)] >> >>", objects: attached)),
            (.attachedFiles, try document(page: "/Annots [<< /Type /Annot /Subtype /FileAttachment /Rect [10 10 30 30] /FS \(file) >>]", objects: attached)),
            (.scripts, try document(catalog: "/Names << /JavaScript << /Names [(a) \(script)] >> >>")),
            (.scripts, try document(catalog: "/OpenAction \(script)")),
            (.scripts, try document(page: "/Annots [<< /Type /Annot /Subtype /Widget /FT /Tx /T (a) /Rect [10 10 90 30] /AA << /K \(script) >> >>]")),
            (.layers, try document(catalog: "/OCProperties << /OCGs [4 0 R] /D << /OFF [4 0 R] >> >>", objects: ["<< /Type /OCG /Name (a) >>"])),
            (.multimedia, try document(page: "/Annots [<< /Type /Annot /Subtype /Screen /Rect [10 10 30 30] /A << /S /Rendition >> >>]")),
            (.xfaForm, try document(catalog: "/AcroForm << /Fields [] /XFA 4 0 R >>", objects: ["<< /Length 4 >>\nstream\n<a/>\nendstream"])),
            (.pageLabels, try document(catalog: "/PageLabels << /Nums [0 << /S /r >>] >>")),
            (.readingDirection, try document(catalog: "/ViewerPreferences << /Direction /R2L >>")),
            (.accessibilityTags, try document(catalog: "/StructTreeRoot << /Type /StructTreeRoot >>")),
            (.conformance, try document(catalog: "/OutputIntents [<< /Type /OutputIntent /S /GTS_PDFA1 >>]")),
            (.otherAppsData, try document(page: "/PieceInfo << /App << /Private 1 >> >>")),
        ]
        XCTAssertEqual(Set(cases.map(\.0)), Set(SaveLoss.allCases), "every kind is tried")
        for (loss, document) in cases {
            XCTAssertEqual(SaveLoss.all(in: document), [loss])
            let saved = try PDFObjects(XCTUnwrap(document.dataRepresentation()))
            // Two kinds leave an empty annotation behind; the others leave nothing that would be found.
            guard loss != .multimedia, loss != .attachedFiles else {
                XCTAssertTrue(saved.objects.values.allSatisfy { $0.dictionary?["Type"]?.name != "EmbeddedFile" && $0.dictionary?["A"] == nil })
                continue
            }
            let again = try XCTUnwrap(document.dataRepresentation().flatMap(PDFDocument.init(data:)))
            XCTAssertEqual(SaveLoss.all(in: again), [], "\(loss) is kept by this system: it need not be warned of")
        }
    }

    func testTheWindowNamesThemAsItOpens() throws {
        let (model, _) = Fixtures.model(for: try document(catalog: "/ViewerPreferences << /Direction /R2L >> /OpenAction \(script)"))
        model.showOpeningNotices()
        let notice = try XCTUnwrap(model.saveLossNotice)
        XCTAssertTrue(notice.contains(SaveLoss.scripts.name) && notice.contains(SaveLoss.readingDirection.name))
        XCTAssertFalse(notice.contains(SaveLoss.layers.name))
    }

    /// Nothing is said of a plain file, nor of labels that only count the pages.
    func testAPlainFileSaysNothing() throws {
        for document in [Fixtures.document(pages: [{ Fixtures.drawText("a", in: $0) }]), try document(catalog: "/PageLabels << /Nums [0 << /S /D >>] >>")] {
            let (model, _) = Fixtures.model(for: document)
            model.showOpeningNotices()
            XCTAssertNil(model.saveLossNotice)
        }
    }
}
