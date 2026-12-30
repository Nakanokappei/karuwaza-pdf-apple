import PDFKit
import XCTest
@testable import KaruwazaPDF

/// Export Text: the file holds each page's text in page order, and pages without text in the
/// file are left out and reported.
@MainActor
final class TextExportTests: XCTestCase {
    /// Pages come in page order, one part each; a scanned page is an empty part and its number
    /// is reported once the file has been saved.
    func testPagesInOrderAndScannedPageLeftOut() throws {
        let document = Fixtures.document(pages: [
            { Fixtures.drawText("first", in: $0) },
            { Fixtures.drawPicture(in: $0) },
            { Fixtures.drawText("third", in: $0) },
        ])
        let (model, _) = Fixtures.model(for: document)

        model.exportText()
        let file = try XCTUnwrap(model.exportedFile, "the save panel opens")
        let text = try XCTUnwrap(String(data: file.data, encoding: .utf8))
        let parts = text.components(separatedBy: DocumentText.pageSeparator)

        XCTAssertEqual(parts.count, document.pageCount, "one part per page, so part N is page N")
        XCTAssertTrue(parts[0].contains("first"))
        XCTAssertTrue(parts[1].isEmpty, "the scanned page gives no text")
        XCTAssertTrue(parts[2].contains("third"))

        XCTAssertNil(model.textExportNotice, "nothing is shown while the save panel is up")
        model.finishFileExport(saved: true)
        let notice = try XCTUnwrap(model.textExportNotice, "the left-out page is reported")
        XCTAssertTrue(notice.contains("2"))
    }

    /// The saved file gets the ".txt" extension, which the save panel takes from the content type.
    func testExportedTextFileHasTxtExtension() throws {
        let document = Fixtures.document(pages: [{ Fixtures.drawText("first", in: $0) }])
        let (model, _) = Fixtures.model(for: document)

        model.exportText()
        let file = try XCTUnwrap(model.exportedFile, "the save panel opens")

        XCTAssertEqual(file.contentType.preferredFilenameExtension, "txt")
    }

    /// A document whose pages are all scans opens no save panel and says why.
    func testDocumentWithoutTextIsReportedInsteadOfSaved() {
        let document = Fixtures.document(pages: [{ Fixtures.drawPicture(in: $0) }])
        let (model, _) = Fixtures.model(for: document)

        model.exportText()

        XCTAssertNil(model.exportedFile)
        XCTAssertNotNil(model.textExportNotice)
    }
}
