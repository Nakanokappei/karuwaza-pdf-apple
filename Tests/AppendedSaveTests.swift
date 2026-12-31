import PDFKit
import XCTest
@testable import KaruwazaPDF

/// Save keeps what the file holds: the bytes as read stay, and an edit of Document Info is added
/// after them. The other edits are still written by PDFKit, which loses information; those losses
/// are expected here, so that a change to them shows.
@MainActor
final class AppendedSaveTests: XCTestCase {
    private let fixtures = [("table", InformationFixture.withTable), ("streams", InformationFixture.withStreams)]

    private func saved(_ file: PDFFileDocument) throws -> Data { try file.snapshot(contentType: .pdf) }

    func testTheFixtureHoldsItsInformation() throws {
        for (name, contents) in fixtures {
            let missing = try InformationFixture.missing(in: contents)
            XCTAssertEqual(missing, [], name)
        }
    }

    func testAnUnchangedDocumentIsSavedAsItWasRead() throws {
        for (name, contents) in fixtures {
            let (_, _, file) = try Fixtures.open(contents)
            let data = try saved(file)
            XCTAssertEqual(data, contents, name)
        }
    }

    func testDocumentInfoIsAddedAfterTheBytesAsRead() throws {
        for (name, contents) in fixtures {
            let (model, undoManager, file) = try Fixtures.open(contents)
            model.documentMode = .editing
            var info = model.documentInfo
            info.title = "請求書 (2026) \\"
            info.author = "作者"
            info.subject = "A (subject"
            info.keywords = "invoice, 請求"
            Fixtures.asOneStep(undoManager) { model.setDocumentInfo(info) }

            let data = try saved(file)
            XCTAssertTrue(data.starts(with: contents), name)
            XCTAssertGreaterThan(data.count, contents.count, name)
            let missing = try InformationFixture.missing(in: data)
            XCTAssertEqual(missing, [], name)
            let reread = try XCTUnwrap(PDFDocument(data: data))
            XCTAssertEqual(DocumentInfo(attributes: reread.documentAttributes ?? [:]), info, name)

            // Saved again without another change, the edit is in the file once, not twice.
            let again = try saved(file)
            XCTAssertLessThanOrEqual(abs(again.count - data.count), 2, name)

            // Taking the edit back gives the file as it was read.
            undoManager.undo()
            let undone = try saved(file)
            XCTAssertEqual(undone, contents, name)
        }
    }

    /// The version before stays in a file that is added to, so a field that was emptied is not saved
    /// that way: its text has to be gone. The sheet says beforehand that the file is written anew.
    func testAnEmptiedFieldIsGoneFromTheFile() throws {
        for (name, contents) in fixtures {
            let (model, undoManager, file) = try Fixtures.open(contents)
            model.documentMode = .editing
            var info = model.documentInfo
            XCTAssertFalse(model.savingRewritesFile(with: info), name)
            info.title = "Other"
            XCTAssertFalse(model.savingRewritesFile(with: info), name)
            info.author = " "
            XCTAssertTrue(model.savingRewritesFile(with: info), name)
            Fixtures.asOneStep(undoManager) { model.setDocumentInfo(info) }
            let data = try saved(file)
            XCTAssertFalse(data.starts(with: contents), name)
            let reread = try XCTUnwrap(PDFDocument(data: data))
            XCTAssertEqual(DocumentInfo(attributes: reread.documentAttributes ?? [:]).author, "", name)
        }
    }

    /// A file without an information dictionary gets one.
    func testDocumentInfoIsAddedToAFileWithNone() throws {
        let contents = Fixtures.handWrittenPDF(objects: [
            "<< /Type /Catalog /Pages 2 0 R >>", "<< /Type /Pages /Kids [3 0 R] /Count 1 >>",
            "<< /Type /Page /Parent 2 0 R /MediaBox [0 0 300 200] >>",
        ])
        let data = try XCTUnwrap(AppendedSave.data(appending: ["Title": "New"], to: contents))
        XCTAssertTrue(data.starts(with: contents))
        XCTAssertEqual(PDFDocument(data: data)?.documentAttributes?[PDFDocumentAttribute.titleAttribute] as? String, "New")
    }

    /// Adding to an encrypted file is not possible yet; unchanged, it is still saved as it was read.
    func testAnEncryptedFileIsNotAddedTo() throws {
        let settings = PasswordSettings(permissionsPassword: "owner", allowsPrinting: false)
        let contents = try XCTUnwrap(PasswordProtection.protected(settings).savedData(of: Fixtures.document(pages: [{ _ in }])))
        XCTAssertNil(AppendedSave.data(appending: ["Title": "x"], to: contents))
        let (_, _, file) = try Fixtures.open(contents)
        let data = try saved(file)
        XCTAssertEqual(data, contents)
    }

    func testAnAppendedFileCanBeAppendedToAgain() throws {
        for (name, contents) in fixtures {
            var data = contents
            for title in ["One", "Two", "Three"] {
                let (model, undoManager, file) = try Fixtures.open(data)
                model.documentMode = .editing
                var info = model.documentInfo
                info.title = title
                Fixtures.asOneStep(undoManager) { model.setDocumentInfo(info) }
                let next = try saved(file)
                XCTAssertTrue(next.starts(with: data), name)
                let reread = try XCTUnwrap(PDFDocument(data: next))
                XCTAssertEqual(DocumentInfo(attributes: reread.documentAttributes ?? [:]).title, title, name)
                data = next
            }
            let missing = try InformationFixture.missing(in: data)
            XCTAssertEqual(missing, [], name)
        }
    }

    /// An edit that cannot be appended yet must reach the file, also together with one that can.
    func testOtherEditsAreNeverLeftOut() throws {
        let (model, undoManager, file) = try Fixtures.open(InformationFixture.withTable)
        model.documentMode = .editing
        var info = model.documentInfo
        info.title = "After"
        Fixtures.asOneStep(undoManager) { model.setDocumentInfo(info) }
        Fixtures.asOneStep(undoManager) { model.apply(.rotate(pageIndices: [0], degrees: 90), actionName: "Rotate") }
        let data = try saved(file)
        let reread = try XCTUnwrap(PDFDocument(data: data))
        XCTAssertEqual(reread.page(at: 0)?.rotation, 90)
        XCTAssertEqual(DocumentInfo(attributes: reread.documentAttributes ?? [:]).title, "After")
        // What this save loses today. Once page edits are appended too, this has to go.
        let missing = try InformationFixture.missing(in: data)
        XCTAssertFalse(missing.isEmpty, "Page edits keep the information now: check that it is all there instead")
    }

    /// PDFKit puts typing in a form field into the document by itself, without the app's edits.
    func testTypingInAFormFieldIsNeverLeftOut() throws {
        let (_, _, file) = try Fixtures.open(InformationFixture.withTable)
        let field = try XCTUnwrap(file.pdf.page(at: 0)?.annotations.first { $0.type == "Widget" })
        field.widgetStringValue = "typed here"
        let data = try saved(file)
        let reread = try XCTUnwrap(PDFDocument(data: data)?.page(at: 0)?.annotations.first { $0.type == "Widget" })
        XCTAssertEqual(reread.widgetStringValue, "typed here")
    }

    /// Keep My Changes puts the window's document over a file that holds something else.
    func testAKeptVersionIsNotTakenForTheFileReadAgain() throws {
        let file = try PDFFileDocument(contents: InformationFixture.withTable, filename: nil)
        let mine = Fixtures.document(pages: [{ _ in }, { _ in }])
        file.takeContents(mine, passwordProtection: PasswordProtectionSetting())
        let data = try saved(file)
        XCTAssertEqual(PDFDocument(data: data)?.pageCount, 2)
    }

    /// Bytes that do not hold together are refused rather than guessed at, and never crash.
    func testDamagedFilesAreRefused() {
        for (_, contents) in fixtures {
            for length in stride(from: 0, to: contents.count, by: 37) {
                _ = AppendedSave.data(appending: ["Title": "x"], to: contents.prefix(length))
            }
            for place in stride(from: 9, to: contents.count, by: 11) {
                var damaged = contents
                damaged[place] = damaged[place] ^ 0x15
                _ = AppendedSave.data(appending: ["Title": "x"], to: damaged)
            }
        }
        XCTAssertNil(AppendedSave.data(appending: ["Title": "x"], to: Data("%PDF-1.7\nstartxref\n99999999999999999999\n%%EOF".utf8)))
        // Sections that point at each other.
        let looping = Data("%PDF-1.7\nxref\n0 0\ntrailer\n<< /Size 1 /Root 1 0 R /Info 4 0 R /Prev 9 >>\nstartxref\n9\n%%EOF".utf8)
        XCTAssertNil(AppendedSave.data(appending: ["Title": "x"], to: looping))
    }
}
