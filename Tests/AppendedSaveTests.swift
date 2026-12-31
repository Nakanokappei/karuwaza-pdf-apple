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

    /// In every kind of protection, what is added is encrypted with the file's own key: the old entries and
    /// the new ones read back with either password, and neither can be read in the bytes.
    func testDocumentInfoIsAddedToEncryptedFiles() throws {
        for fixture in EncryptedFixture.files {
            let (kind, contents) = (fixture.kind, fixture.contents)
            let (model, undoManager, file) = try Fixtures.open(contents)
            if !fixture.openPassword.isEmpty {
                XCTAssertTrue(model.isLocked, kind)
                XCTAssertTrue(model.unlock(password: fixture.openPassword), kind)
            }
            let unchanged = try saved(file)
            XCTAssertEqual(unchanged, contents, kind)

            model.documentMode = .editing
            var info = model.documentInfo
            XCTAssertEqual(info.title, "Before", kind)
            info.title = "Secret title"
            info.subject = "秘密"
            XCTAssertFalse(model.savingRewritesFile(with: info), kind)
            Fixtures.asOneStep(undoManager) { model.setDocumentInfo(info) }
            let data = try saved(file)
            XCTAssertTrue(data.starts(with: contents), kind)
            for text in ["Secret title", "79D85BC6", "kept"] { XCTAssertNil(data.range(of: Data(text.utf8)), "\(kind): \(text)") }

            for password in [fixture.openPassword, EncryptedFixture.permissionsPassword] {
                let reread = try XCTUnwrap(PDFDocument(data: data))
                XCTAssertEqual(reread.isLocked, !fixture.openPassword.isEmpty, kind)
                // PDFKit takes any password for a file that opens without one.
                if reread.isLocked { XCTAssertFalse(reread.unlock(withPassword: "wrong"), kind) }
                XCTAssertTrue(password.isEmpty || reread.unlock(withPassword: password), kind)
                XCTAssertEqual(DocumentInfo(attributes: reread.documentAttributes ?? [:]), info, kind)
                let ownEntry = try text("KZInfo", in: data, password: password)
                XCTAssertEqual(ownEntry, "kept (one)", kind)
            }
        }
    }

    /// An entry of the information dictionary as Core Graphics reads it.
    private func text(_ key: String, in file: Data, password: String) throws -> String? {
        let document = try XCTUnwrap(CGPDFDocument(try XCTUnwrap(CGDataProvider(data: file as CFData))))
        XCTAssertTrue(document.unlockWithPassword(password))
        var string: CGPDFStringRef?
        guard let info = document.info, CGPDFDictionaryGetString(info, key, &string), let string else { return nil }
        return CGPDFStringCopyTextString(string) as String?
    }

    /// The permissions password of a file that does not allow changes lets its Document Info be changed. The
    /// file keeps its restrictions, both passwords and AES-256, all of which PDFKit would not.
    func testAddingKeepsTheProtection() throws {
        let contents = EncryptedFixture.restricted.contents
        let (model, undoManager, file) = try Fixtures.open(contents)
        XCTAssertFalse(model.permits(.editing))
        XCTAssertTrue(model.unlockPermissions(password: EncryptedFixture.permissionsPassword))
        model.choose(.editing)
        var info = model.documentInfo
        info.title = "After"
        Fixtures.asOneStep(undoManager) { model.setDocumentInfo(info) }
        let data = try saved(file)
        XCTAssertTrue(data.starts(with: contents))
        let reread = try XCTUnwrap(PDFDocument(data: data))
        XCTAssertFalse(PasswordSettings(permissionsOf: reread).allowsEditing)
        XCTAssertEqual(DocumentInfo(attributes: reread.documentAttributes ?? [:]).title, "After")
        XCTAssertTrue(reread.unlock(withPassword: EncryptedFixture.permissionsPassword))
        XCTAssertEqual(reread.permissionsStatus, .owner)
    }

    /// A file this app protected itself, which Quartz encrypts.
    func testDocumentInfoIsAddedToFilesQuartzEncrypted() throws {
        let document = Fixtures.document(pages: [{ _ in }])
        document.documentAttributes = [PDFDocumentAttribute.titleAttribute: "Before"]
        let settings = PasswordSettings(openPassword: "open", permissionsPassword: "owner")
        let contents = try XCTUnwrap(PasswordProtection.protected(settings).savedData(of: document))
        for password in ["open", "owner"] {
            let (model, undoManager, file) = try Fixtures.open(contents)
            XCTAssertTrue(model.unlock(password: password), password)
            model.documentMode = .editing
            var info = model.documentInfo
            info.title = "After"
            Fixtures.asOneStep(undoManager) { model.setDocumentInfo(info) }
            let data = try saved(file)
            XCTAssertTrue(data.starts(with: contents), password)
            let reread = try XCTUnwrap(PDFDocument(data: data))
            XCTAssertTrue(reread.unlock(withPassword: "open"))
            XCTAssertEqual(DocumentInfo(attributes: reread.documentAttributes ?? [:]).title, "After", password)
        }
    }

    func testAWrongPasswordAddsNothing() {
        for fixture in EncryptedFixture.files {
            XCTAssertNil(AppendedSave.data(appending: ["Title": "x"], to: fixture.contents, password: "wrong"), fixture.kind)
        }
    }

    /// Strings are written in many ways, and all of them are encrypted anew.
    func testStringsAreReadAsTheyAreWritten() throws {
        let written = Data("<< /A (a\\(b\\)\\101\\n(c)\\\nd) /B [<41 4> 1 0 R] /C#28 /D % (no)\n /E () >>".utf8)
        var strings: [Data] = []
        let changed = try XCTUnwrap(PDFScanner.rewriting(written, string: { text, _ in strings.append(text); return Data("(x)".utf8) },
                                                          reference: { reference, _ in Data("\(reference.number + 6) 0 R".utf8) }))
        XCTAssertEqual(strings, [Data("a(b)A\n(c)d".utf8), Data([0x41, 0x40]), Data()])
        XCTAssertEqual(String(decoding: changed, as: UTF8.self), "<< /A (x) /B [(x) 7 0 R] /C#28 /D % (no)\n /E (x) >>")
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
        let files = fixtures.map { ($1, "") } + EncryptedFixture.files.map { ($0.contents, $0.openPassword) }
        for (contents, password) in files {
            for length in stride(from: 0, to: contents.count, by: 37) {
                _ = AppendedSave.data(appending: ["Title": "x"], to: contents.prefix(length), password: password)
            }
            for place in stride(from: 9, to: contents.count, by: 11) {
                var damaged = contents
                damaged[place] = damaged[place] ^ 0x15
                _ = AppendedSave.data(appending: ["Title": "x"], to: damaged, password: password)
            }
        }
        XCTAssertNil(AppendedSave.data(appending: ["Title": "x"], to: Data("%PDF-1.7\nstartxref\n99999999999999999999\n%%EOF".utf8)))
        // Sections that point at each other.
        let looping = Data("%PDF-1.7\nxref\n0 0\ntrailer\n<< /Size 1 /Root 1 0 R /Info 4 0 R /Prev 9 >>\nstartxref\n9\n%%EOF".utf8)
        XCTAssertNil(AppendedSave.data(appending: ["Title": "x"], to: looping))
    }
}
