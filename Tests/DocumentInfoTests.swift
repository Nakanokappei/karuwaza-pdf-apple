import PDFKit
import XCTest
@testable import KaruwazaPDF

/// Document Info edits are written into the saved file, and Undo puts the old fields back.
@MainActor
final class DocumentInfoTests: XCTestCase {
    func testEditedInfoIsSavedAndUndoRestoresIt() throws {
        let document = Fixtures.document(pages: [{ _ in }])
        let (model, undoManager) = Fixtures.model(for: document)
        let original = model.documentInfo

        var edited = original
        edited.title = "請求書 2026"
        edited.author = "Karuwaza"
        edited.keywords = "invoice, 2026"
        Fixtures.asOneStep(undoManager) { model.setDocumentInfo(edited) }

        // The edit must survive being written out and read back, as Save does.
        let saved = try XCTUnwrap(PDFDocument(data: try XCTUnwrap(document.dataRepresentation())))
        let reread = DocumentInfo(attributes: saved.documentAttributes ?? [:])
        XCTAssertEqual(reread, edited)
        XCTAssertNotEqual(reread, original)

        undoManager.undo()
        XCTAssertEqual(model.documentInfo, original)
        undoManager.redo()
        XCTAssertEqual(model.documentInfo, edited)
    }
}
