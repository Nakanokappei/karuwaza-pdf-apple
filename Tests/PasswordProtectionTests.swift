import PDFKit
import SwiftUI
import XCTest
@testable import KaruwazaPDF

/// Password Protection is written on Save: the open password guards the saved file, the
/// permissions password limits it, and removing the protection saves it unencrypted.
@MainActor
final class PasswordProtectionTests: XCTestCase {
    /// A made-up password, new for each test run.
    private func madeUpPassword() -> String { UUID().uuidString }

    func testSavedFileNeedsTheOpenPasswordAndUndoDropsIt() throws {
        let document = Fixtures.document(pages: [{ _ in }])
        let (model, undoManager) = Fixtures.model(for: document)
        let openPassword = madeUpPassword()
        let settings = PasswordSettings(openPassword: openPassword, permissionsPassword: madeUpPassword())
        Fixtures.asOneStep(undoManager) { model.setPasswordProtection(.protected(settings)) }

        // The saved bytes stay shut until the open password is given; a wrong one does not open them.
        let saved = try XCTUnwrap(model.passwordProtection.savedData(of: document))
        XCTAssertTrue(try XCTUnwrap(PDFDocument(data: saved)).isLocked)
        XCTAssertFalse(try XCTUnwrap(PDFDocument(data: saved)).unlock(withPassword: madeUpPassword()))
        XCTAssertTrue(try XCTUnwrap(PDFDocument(data: saved)).unlock(withPassword: openPassword))

        // Undo goes back to saving the document as it was: without a password.
        undoManager.undo()
        let unprotected = try XCTUnwrap(model.passwordProtection.savedData(of: document))
        XCTAssertFalse(try XCTUnwrap(PDFDocument(data: unprotected)).isEncrypted)
    }

    func testPermissionsPasswordRestrictsWhatIsNotAllowed() throws {
        let document = Fixtures.document(pages: [{ _ in }])
        let (model, undoManager) = Fixtures.model(for: document)
        let permissionsPassword = madeUpPassword()
        let settings = PasswordSettings(permissionsPassword: permissionsPassword,
                                        allowsPrinting: false, allowsCopying: true, allowsEditing: false)
        Fixtures.asOneStep(undoManager) { model.setPasswordProtection(.protected(settings)) }

        // Without an open password the file opens, but only with what was allowed.
        let saved = try XCTUnwrap(model.passwordProtection.savedData(of: document))
        let opened = try XCTUnwrap(PDFDocument(data: saved))
        XCTAssertFalse(opened.isLocked)
        XCTAssertFalse(opened.allowsPrinting)
        XCTAssertFalse(opened.allowsDocumentChanges)
        XCTAssertTrue(opened.allowsCopying)

        // The permissions password gives back every permission.
        XCTAssertTrue(opened.unlock(withPassword: permissionsPassword))
        XCTAssertTrue(opened.allowsPrinting)
        XCTAssertTrue(opened.allowsDocumentChanges)
    }

    /// A file that forbids page assembly and comments but not, in PDFKit's reading, document
    /// changes (as nta_fuyou_2024.pdf does) shows Allow Editing as off, since the app can change
    /// neither its pages nor its annotations. Reading only document changes showed it as on.
    func testSheetShowsEditingAsNotAllowedWhenPagesAndCommentsAreForbidden() throws {
        let restricted = Fixtures.restrictedLikeTheTaxForm(Fixtures.document(pages: [{ _ in }]))
        XCTAssertTrue(restricted.allowsDocumentChanges)
        XCTAssertFalse(restricted.allowsDocumentAssembly)
        XCTAssertFalse(restricted.allowsCommenting)
        let (model, _) = Fixtures.model(for: restricted)

        let choices = model.passwordChoicesForSheet
        XCTAssertTrue(choices.restrictsPermissions)
        XCTAssertFalse(choices.settings.allowsEditing)
        XCTAssertTrue(choices.settings.allowsPrinting)
    }

    /// The sheet starts from the document's own restrictions, even after the permissions
    /// password has lifted them for this window.
    func testSheetStartsFromTheRestrictionsTheFileCameWith() throws {
        let permissionsPassword = madeUpPassword()
        let protected = PasswordProtection.protected(
            PasswordSettings(permissionsPassword: permissionsPassword,
                             allowsPrinting: false, allowsCopying: true, allowsEditing: false))
        let plain = Fixtures.document(pages: [{ _ in }])
        let restricted = try XCTUnwrap(PDFDocument(data: try XCTUnwrap(protected.savedData(of: plain))))
        let (model, _) = Fixtures.model(for: restricted)
        XCTAssertTrue(model.unlockPermissions(password: permissionsPassword))

        let choices = model.passwordChoicesForSheet
        XCTAssertFalse(choices.requiresOpenPassword)
        XCTAssertTrue(choices.restrictsPermissions)
        XCTAssertFalse(choices.settings.allowsPrinting)
        XCTAssertFalse(choices.settings.allowsEditing)
        XCTAssertTrue(choices.settings.allowsCopying)
    }

    func testRemovingProtectionSavesAnUnencryptedFileWithItsLinksAndBookmarks() throws {
        // A two-page document whose link and bookmark lead to the second page, saved with both passwords.
        let plain = Fixtures.document(pages: [{ _ in }, { _ in }])
        let link = PDFAnnotation(bounds: CGRect(x: 20, y: 20, width: 40, height: 20), forType: .link, withProperties: nil)
        link.destination = PDFDestination(page: try XCTUnwrap(plain.page(at: 1)), at: .zero)
        try XCTUnwrap(plain.page(at: 0)).addAnnotation(link)
        let outline = PDFOutline()
        let bookmark = PDFOutline()
        bookmark.label = "Second"
        bookmark.destination = PDFDestination(page: try XCTUnwrap(plain.page(at: 1)), at: .zero)
        outline.insertChild(bookmark, at: 0)
        plain.outlineRoot = outline
        let openPassword = madeUpPassword()
        let permissionsPassword = madeUpPassword()
        let protected = PasswordProtection.protected(
            PasswordSettings(openPassword: openPassword, permissionsPassword: permissionsPassword))
        let encrypted = try XCTUnwrap(PDFDocument(data: try XCTUnwrap(protected.savedData(of: plain))))

        // Opened with the open password, the protection can change only after the permissions password.
        let (model, undoManager) = Fixtures.model(for: encrypted)
        XCTAssertTrue(model.unlock(password: openPassword))
        XCTAssertFalse(model.canChangePasswordProtection)
        XCTAssertFalse(model.unlockPermissions(password: madeUpPassword()))
        XCTAssertTrue(model.unlockPermissions(password: permissionsPassword))
        Fixtures.asOneStep(undoManager) { model.setPasswordProtection(.removed) }

        let saved = try XCTUnwrap(PDFDocument(data: try XCTUnwrap(model.passwordProtection.savedData(of: encrypted))))
        XCTAssertFalse(saved.isEncrypted)
        XCTAssertFalse(saved.isLocked)
        XCTAssertEqual(saved.pageCount, plain.pageCount)
        // The link and the bookmark still lead to the second page, not to wherever a lost
        // destination falls.
        let savedLink = try XCTUnwrap(saved.page(at: 0)?.annotations.first)
        let linkedPage = try XCTUnwrap(savedLink.destination?.page
                                       ?? (savedLink.action as? PDFActionGoTo)?.destination.page)
        XCTAssertEqual(saved.index(for: linkedPage), 1)
        let bookmarkedPage = try XCTUnwrap(saved.outlineRoot?.child(at: 0)?.destination?.page)
        XCTAssertEqual(saved.index(for: bookmarkedPage), 1)
    }

    /// A locked document opens ready for its password: what is typed goes into the field.
    func testPasswordFieldIsReadyToTypeInto() async throws {
        let (model, undoManager) = Fixtures.model(for: Fixtures.document(pages: [{ _ in }]))
        Fixtures.asOneStep(undoManager) {
            model.setPasswordProtection(.protected(PasswordSettings(openPassword: madeUpPassword())))
        }
        let saved = try XCTUnwrap(model.passwordProtection.savedData(of: model.document))
        let file = PDFFileDocument()
        file.takeContents(try XCTUnwrap(PDFDocument(data: saved)), passwordProtection: PasswordProtectionSetting())

        let window = KeyWindow(contentRect: CGRect(x: 0, y: 0, width: 500, height: 400), styleMask: .titled,
                               backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = NSHostingView(rootView: DocumentView(file: file, fileURL: nil))
        // Behind everything else, as the tests leave the screen to whoever is working on the Mac.
        window.orderBack(nil)
        defer { window.close() }

        // A field being typed into has the window's text editor as its first responder.
        for _ in 0..<40 where !(window.firstResponder is NSTextView) {
            try await Task.sleep(for: .milliseconds(50))
        }
        let editor = try XCTUnwrap(window.firstResponder as? NSTextView)
        XCTAssertTrue(editor.delegate is NSSecureTextField)
    }
}

/// Save keeps the protection of an AES-256 file, which PDFKit itself writes without any
/// encryption unless it was given the permissions password (Stage A item 14).
@MainActor
final class AES256ProtectionTests: XCTestCase {
    /// Print, copy and fill in forms, in the PDF's own P bits; no page changes or comments.
    private let printCopyAndForms: UInt32 = 1 << 2 | 1 << 4 | 1 << 8 | 1 << 11

    /// A window's model on the file's bytes, with the window's setting filled in as
    /// PDFFileDocument fills it when it reads a file.
    private func model(on data: Data) throws -> (ViewerModel, PDFDocument, PasswordProtectionSetting) {
        let document = try XCTUnwrap(PDFDocument(data: data))
        let setting = PasswordProtectionSetting()
        setting.isAES256 = PDFDocument.usesAES256(data)
        return (ViewerModel(document: document, passwordProtection: setting), document, setting)
    }

    func testSaveKeepsTheRestrictionsOfAFileOpenedWithoutItsPermissionsPassword() throws {
        let permissionsPassword = UUID().uuidString
        let data = AES256Fixture.data(openPassword: "", permissionsPassword: permissionsPassword,
                                      permissions: printCopyAndForms)
        let (model, document, setting) = try model(on: data)
        let asOpened = document.accessPermissions.rawValue
        XCTAssertFalse(document.allowsDocumentAssembly)
        // The person is told, as the window appears, that the encryption will be weaker and the
        // permissions password new.
        model.showProtectionNoticeIfNeeded()
        let notice = try XCTUnwrap(model.protectionNotice)
        XCTAssertTrue(notice.contains("AES-128"))
        XCTAssertTrue(notice.contains("\n\n"), "the permissions password is told of as well")

        let saved = try XCTUnwrap(PDFDocument(data: try XCTUnwrap(setting.savedData(of: document))))
        XCTAssertTrue(saved.isEncrypted)
        // The same permissions, except that Quartz always allows reading for accessibility.
        let accessibility = PDFAccessPermissions.allowsContentAccessibility.rawValue
        XCTAssertEqual(saved.accessPermissions.rawValue | accessibility, asOpened | accessibility)
        XCTAssertFalse(saved.allowsDocumentAssembly)
        XCTAssertFalse(saved.allowsCommenting)
        XCTAssertTrue(saved.allowsFormFieldEntry)
        // The saved file has a permissions password nobody knows, not the original.
        XCTAssertTrue(saved.unlock(withPassword: permissionsPassword))
        XCTAssertNotEqual(saved.permissionsStatus, .owner)
    }

    func testSaveKeepsTheOpenPassword() throws {
        let openPassword = UUID().uuidString
        let data = AES256Fixture.data(openPassword: openPassword, permissionsPassword: UUID().uuidString,
                                      permissions: printCopyAndForms)
        let (model, document, setting) = try model(on: data)
        XCTAssertTrue(model.unlock(password: openPassword))
        // SwiftUI makes the window's model again when it re-creates the view, on the same
        // file, which is open by now.
        _ = ViewerModel(document: document, passwordProtection: setting)

        let saved = try XCTUnwrap(PDFDocument(data: try XCTUnwrap(setting.savedData(of: document))))
        XCTAssertTrue(saved.isLocked)
        XCTAssertFalse(saved.unlock(withPassword: UUID().uuidString))
        XCTAssertTrue(saved.unlock(withPassword: openPassword))
        XCTAssertFalse(saved.allowsDocumentAssembly)
    }

    /// Without restrictions there is no word on the permissions password, but the weaker encryption is
    /// told of all the same, once the document is open.
    func testWeakerEncryptionIsToldWithoutRestrictions() throws {
        let openPassword = UUID().uuidString
        let data = AES256Fixture.data(openPassword: openPassword, permissionsPassword: UUID().uuidString,
                                      permissions: 0xFFFF_FFFC)
        let (model, document, setting) = try model(on: data)
        model.showProtectionNoticeIfNeeded()
        XCTAssertNil(model.protectionNotice, "nothing to tell while the document is locked")

        XCTAssertTrue(model.unlock(password: openPassword))
        let notice = try XCTUnwrap(model.protectionNotice)
        XCTAssertTrue(notice.contains("AES-128"))
        XCTAssertFalse(notice.contains("\n\n"), "nothing is restricted")
        // What the notice says is what Save does.
        let saved = try XCTUnwrap(setting.savedData(of: document))
        XCTAssertFalse(PDFDocument.usesAES256(saved))
        XCTAssertNotNil(saved.range(of: Data("/AESV2".utf8)))
    }

    func testSaveKeepsThePermissionsPasswordEnteredInPasswordProtection() throws {
        let permissionsPassword = UUID().uuidString
        let data = AES256Fixture.data(openPassword: "", permissionsPassword: permissionsPassword,
                                      permissions: printCopyAndForms)
        let (model, document, setting) = try model(on: data)
        XCTAssertTrue(model.unlockPermissions(password: permissionsPassword))

        let saved = try XCTUnwrap(PDFDocument(data: try XCTUnwrap(setting.savedData(of: document))))
        XCTAssertTrue(saved.isEncrypted)
        XCTAssertFalse(saved.allowsDocumentAssembly)
        XCTAssertTrue(saved.unlock(withPassword: permissionsPassword))
        XCTAssertEqual(saved.permissionsStatus, .owner)
    }

    func testOlderEncryptionNeedsNoNotice() throws {
        // Quartz's own encryption (not AES-256), which PDFKit keeps on Save by itself.
        let restricted = Fixtures.restrictedLikeTheTaxForm(Fixtures.document(pages: [{ _ in }]))
        let data = try XCTUnwrap(restricted.dataRepresentation())
        let (model, _, setting) = try model(on: data)
        XCTAssertFalse(setting.isAES256)
        model.showProtectionNoticeIfNeeded()
        XCTAssertNil(model.protectionNotice)
    }
}

/// A window that takes itself for the key window. SwiftUI moves the focus only there, and the
/// real one belongs to the app in front, which the tests are not.
private final class KeyWindow: NSWindow {
    override var isKeyWindow: Bool { true }
}
