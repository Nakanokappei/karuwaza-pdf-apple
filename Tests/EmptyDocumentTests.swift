import PDFKit
import XCTest
@testable import KaruwazaPDF

/// A new document saved before it has any pages (iOS saves a new document at once) must open
/// again with no pages, not with the blank page Quartz writes for an empty PDFDocument.
@MainActor
final class EmptyDocumentTests: XCTestCase {
    func testNewDocumentSavedAndReopenedHasNoPages() throws {
        let newDocument = PDFFileDocument()
        let saved = try newDocument.savedData(keepingFile: false)

        // The saved file opens, and it opens as empty as the document that was saved.
        let reopened = try XCTUnwrap(PDFFileDocument.parsedPDF(from: saved))
        XCTAssertEqual(reopened.pageCount, newDocument.pdf.pageCount)
    }
}
