import PDFKit
import SwiftUI

/// The passwords and permissions Password Protection writes into the saved file.
/// What PDFKit can and cannot do decides the shape of this type:
/// - PDFKit encrypts only when it is given an owner (permissions) password, so an open
///   password alone is also written as the permissions password; whoever opens the file
///   then has every permission.
/// - The two passwords must differ: PDFKit gives the open password full rights when both
///   are the same, which would make the restrictions meaningless.
/// - Permissions are a request that PDF apps are expected to honour. Only an open password
///   keeps the content itself from being read.
struct PasswordSettings: Equatable {
    /// Asked for before the document opens; empty for none.
    var openPassword = ""
    /// Needed to print, copy or edit beyond what is allowed, and to change the protection;
    /// empty for none.
    var permissionsPassword = ""
    var allowsPrinting = true
    var allowsCopying = true
    var allowsEditing = true

    /// The permissions the document gives right now, with no passwords: PDFKit reports the
    /// rights of whoever opened it, which a permissions password widens to everything.
    init(permissionsOf document: PDFDocument) {
        allowsPrinting = document.allowsPrinting
        allowsCopying = document.allowsCopying
        // Editing in this app means changing pages (assembly) and annotations (commenting) as
        // well as the contents, and PDFKit refuses each on its own, so it counts as allowed only
        // when all three are. A file may forbid just some, as nta_fuyou_2024.pdf forbids
        // assembly and comments while allowing changes.
        allowsEditing = document.allowsDocumentChanges && document.allowsDocumentAssembly
            && document.allowsCommenting
    }

    init(openPassword: String = "", permissionsPassword: String = "",
         allowsPrinting: Bool = true, allowsCopying: Bool = true, allowsEditing: Bool = true) {
        self.openPassword = openPassword
        self.permissionsPassword = permissionsPassword
        self.allowsPrinting = allowsPrinting
        self.allowsCopying = allowsCopying
        self.allowsEditing = allowsEditing
    }

    /// True when anything is not allowed.
    var restrictsAnything: Bool { !(allowsPrinting && allowsCopying && allowsEditing) }

    /// True when there is something to protect with and the passwords can work together.
    var isValid: Bool {
        // At least one password, and two different ones when both are given.
        guard !openPassword.isEmpty || !permissionsPassword.isEmpty else { return false }
        return openPassword.isEmpty || permissionsPassword.isEmpty || openPassword != permissionsPassword
    }

    /// The permissions written into the file, as PDFKit's bit mask. Reading aloud for
    /// accessibility is always left allowed, so a screen reader can still read a document whose
    /// copying is restricted. PDFAccessPermissions comes into Swift as a plain enum, not an
    /// option set, so its raw values are combined by hand.
    var accessPermissions: UInt {
        func bits(_ permissions: PDFAccessPermissions...) -> UInt {
            permissions.reduce(0) { $0 | $1.rawValue }
        }
        var mask = bits(.allowsContentAccessibility)
        if allowsPrinting { mask |= bits(.allowsLowQualityPrinting, .allowsHighQualityPrinting) }
        if allowsCopying { mask |= bits(.allowsContentCopying) }
        // Editing covers the page contents, page order, comments and form fields alike.
        if allowsEditing {
            mask |= bits(.allowsDocumentChanges, .allowsDocumentAssembly, .allowsCommenting, .allowsFormFieldEntry)
        }
        return mask
    }

    /// The options PDFKit encrypts with when it writes the document.
    var writeOptions: [PDFDocumentWriteOption: Any] {
        var options: [PDFDocumentWriteOption: Any] = [:]
        // With no permissions password the open password stands in for it, as PDFKit needs
        // one to encrypt, and nothing is restricted once the document is open.
        if permissionsPassword.isEmpty {
            options[.userPasswordOption] = openPassword
            options[.ownerPasswordOption] = openPassword
            return options
        }
        options[.ownerPasswordOption] = permissionsPassword
        options[.accessPermissionsOption] = accessPermissions
        // Without an open password anyone can open the file, within the permissions.
        if !openPassword.isEmpty { options[.userPasswordOption] = openPassword }
        return options
    }
}

/// What Save does about passwords, set in the Password Protection sheet.
enum PasswordProtection: Equatable {
    /// Saves the document as it was opened: PDFKit keeps the encryption it was opened with.
    case unchanged
    /// Saves the document without any password.
    case removed
    /// Saves the document with these passwords and permissions.
    case protected(PasswordSettings)

    /// The bytes Save writes for the document. Nil when PDFKit cannot write it.
    /// `asOpened` is the protection the document was opened with, written again when PDFKit
    /// drops it; see ProtectionAsOpened.
    func savedData(of document: PDFDocument, asOpened: ProtectionAsOpened? = nil) -> Data? {
        switch self {
        case .unchanged:
            // PDFKit keeps the older kinds of encryption as they were, but not AES-256: opened
            // without its permissions password, the document is written with no encryption at all,
            // open password and restrictions included; given that password later, it is written
            // with every permission allowed. So an AES-256 document is written with the protection
            // it was opened with, which is kept only for those.
            guard let asOpened else { return document.writtenAnew() }
            return document.writtenAnew(options: asOpened.writeOptions)
        case .removed:
            // PDFKit keeps the encryption of a document it read encrypted, and no write option
            // turns it off, so the pages are written from an unencrypted copy instead.
            guard document.isEncrypted else { return document.writtenAnew() }
            return Self.unencryptedCopy(of: document).writtenAnew()
        case let .protected(settings):
            return document.writtenAnew(options: settings.writeOptions)
        }
    }

    /// A new, unencrypted document holding copies of the pages, the bookmarks and the
    /// Document Info. Copied links and bookmarks lose the page they lead to, so each is pointed
    /// at the copy of its page again.
    private static func unencryptedCopy(of source: PDFDocument) -> PDFDocument {
        let copy = PDFDocument()
        // Copies, because a page belongs to one document at a time and the window keeps its own.
        for index in 0..<source.pageCount {
            guard let page = source.page(at: index)?.copy() as? PDFPage else { continue }
            copy.insert(page, at: copy.pageCount)
        }
        // The same place on the copy of the page the destination led to.
        func copied(_ destination: PDFDestination?) -> PDFDestination? {
            guard let destination, let page = destination.page else { return nil }
            let index = source.index(for: page)
            guard index != NSNotFound, let copiedPage = copy.page(at: index) else { return nil }
            return PDFDestination(page: copiedPage, at: destination.point)
        }
        // Links: a page's copied annotations come in the same order as the originals.
        for index in 0..<min(source.pageCount, copy.pageCount) {
            guard let original = source.page(at: index), let copiedPage = copy.page(at: index) else { continue }
            for (originalLink, copiedLink) in zip(original.annotations, copiedPage.annotations) {
                if let destination = copied(originalLink.destination) { copiedLink.destination = destination }
                if let goTo = originalLink.action as? PDFActionGoTo, let destination = copied(goTo.destination) {
                    copiedLink.action = PDFActionGoTo(destination: destination)
                }
            }
        }
        // The source's own bookmarks stay with the window.
        copy.outlineRoot = source.outlineRoot?.copy(leadingTo: copied)
        copy.documentAttributes = source.documentAttributes
        return copy
    }
}

/// The protection an AES-256 document was opened with, kept so Save can write it again, as
/// PDFKit would drop it (see PasswordProtection.savedData). The passwords stay in memory only.
struct ProtectionAsOpened: Equatable {
    /// The password typed to open the document; empty when it opened without one.
    var openPassword = ""
    /// The permissions password, when it was typed in this window; nil when it is not known.
    var permissionsPassword: String?
    /// What the document allowed as it opened, in PDFKit's bit mask.
    var accessPermissions: UInt

    /// True when anything was not allowed as the document opened.
    var restrictsAnything: Bool {
        PDFDocument.allAccessPermissions & ~accessPermissions != 0
    }

    /// The options that write the same protection again. An unknown permissions password is
    /// replaced by a random one nobody knows, which keeps the restrictions in force; the
    /// original permissions password then no longer lifts them in the saved file.
    var writeOptions: [PDFDocumentWriteOption: Any] {
        var options: [PDFDocumentWriteOption: Any] = [
            .ownerPasswordOption: permissionsPassword ?? "karuwaza-\(UUID().uuidString)",
            // Quartz reads a file that allows document changes as allowing page assembly and
            // comments too, so writing back the bit it reported would widen the rights. Written
            // without it, each of the 256 masks Quartz writes reads back as it was (checked by
            // writing and reading each). Quartz always allows reading for accessibility, so a
            // file that forbade that alone comes back allowing it, as Password Protection does.
            .accessPermissionsOption: accessPermissions & ~PDFAccessPermissions.allowsDocumentChanges.rawValue,
        ]
        if !openPassword.isEmpty { options[.userPasswordOption] = openPassword }
        return options
    }
}

extension PDFDocument {
    /// Every permission PDFKit reports, as its bit mask.
    static let allAccessPermissions: UInt = [
        PDFAccessPermissions.allowsLowQualityPrinting, .allowsHighQualityPrinting, .allowsDocumentChanges,
        .allowsDocumentAssembly, .allowsContentCopying, .allowsContentAccessibility, .allowsCommenting,
        .allowsFormFieldEntry,
    ].reduce(0) { $0 | $1.rawValue }

    /// True when the file's bytes use AES-256 encryption (the AESV3 crypt filter), the kind
    /// PDFKit cannot write again without the permissions password. The encryption dictionary
    /// itself is never encrypted, and everything else in an encrypted file is, so the name
    /// appears in plain bytes only there.
    static func usesAES256(_ contents: Data) -> Bool {
        contents.range(of: Data("/AESV3".utf8)) != nil
    }

    /// True when the permissions written in an encrypted file's bytes allow its contents to be
    /// changed (bit 4 of /P). PDFKit cannot tell: it reports one and the same mask for a file that
    /// allows that and for one that only lets pages be put in another order (bit 11), and its
    /// `allowsDocumentChanges` is true even when only the form may be filled in. False when no
    /// permissions are found, so that nothing is taken for allowed.
    static func allowsContentChanges(_ contents: Data) -> Bool {
        // The encryption dictionary is an object of its own or lies in the trailer, always in
        // plain bytes. It is the one with /Filter /Standard, so /P is looked for around that name.
        guard let filter = contents.range(of: Data("/Standard".utf8)) else { return false }
        let object = Data("obj".utf8)
        let start = contents.range(of: object, options: .backwards, in: contents.startIndex..<filter.lowerBound)?
            .upperBound ?? contents.startIndex
        let end = contents.range(of: object, in: filter.upperBound..<contents.endIndex)?.lowerBound ?? contents.endIndex
        // Latin 1 takes any byte, as the password entries beside /P are binary.
        guard let text = String(data: contents[start..<end], encoding: .isoLatin1),
              let entry = text.firstMatch(of: /\/P\s*(-?\d+)/), let permissions = Int64(entry.1) else { return false }
        return permissions & 0x8 != 0
    }
}

/// The Password Protection a window's file is saved with. The window's model changes it and
/// the file reads it when it saves, so both hold this same object.
/// Unchecked Sendable: it is touched only on the main thread, where the sheet changes it and
/// SwiftUI takes the save snapshot.
final class PasswordProtectionSetting: @unchecked Sendable {
    var protection: PasswordProtection = .unchanged
    /// The protection an AES-256 document was opened with; nil for any other document, whose
    /// protection PDFKit keeps by itself.
    var asOpened: ProtectionAsOpened?
    /// True when the file was read with AES-256 encryption; see PDFDocument.usesAES256.
    var isAES256 = false
    /// False when the file's permissions, as read, forbid changing its contents; see
    /// PDFDocument.allowsContentChanges.
    var allowsContentChanges = true

    /// What becomes of the protection of an AES-256 document once PDFKit writes the whole file anew: AES-128, the
    /// strongest kind Quartz can write, and a new permissions password when the original is not known. Nil for
    /// any other document, and when Password Protection was changed.
    var noticeForNewFile: String? {
        guard isAES256, protection == .unchanged else { return nil }
        let weakerEncryption = String(localized: "The saved file is encrypted with AES-128 instead of AES-256.")
        // A new permissions password matters only when the file restricts something, and not
        // once the original was entered.
        guard let asOpened, asOpened.permissionsPassword == nil,
              asOpened.restrictsAnything else { return weakerEncryption }
        return weakerEncryption + " " + String(localized: "It keeps the restrictions, but the original permissions password does not lift them. To keep that password, enter it in Password Protection before you save.")
    }

    /// The bytes Save writes for the document.
    func savedData(of document: PDFDocument) -> Data? {
        protection.savedData(of: document, asOpened: asOpened)
    }
}

extension ViewerModel {
    /// What Save will do about passwords.
    var passwordProtection: PasswordProtection {
        _ = revision
        return passwordProtectionSetting.protection
    }

    /// What the document allows now, for the status bar: as it opened, or everything once its
    /// permissions password was given.
    var permissionsNow: PasswordSettings {
        _ = revision
        return PasswordSettings(permissionsOf: document)
    }

    /// True when the protection may be changed: the document is open, and either has no
    /// protection or was given its permissions password.
    var canChangePasswordProtection: Bool {
        _ = revision
        return !isLocked && (!document.isEncrypted || document.permissionsStatus == .owner)
    }

    /// Tries the permissions password of a protected document, which allows its protection to
    /// be changed; returns false when the password does not give those rights.
    func unlockPermissions(password: String) -> Bool {
        // PDFKit accepts any password for a document without an open password, only without
        // owner rights, so the rights are what tells.
        let isUnlocked = document.unlock(withPassword: password) && document.permissionsStatus == .owner
        // Save keeps this password if it has to write the protection again.
        if isUnlocked { passwordProtectionSetting.asOpened?.permissionsPassword = password }
        revision += 1
        return isUnlocked
    }

    /// Sets what Save does about passwords, as one undoable step; the document is marked
    /// edited, and nothing is written until it is saved. The passwords stay in memory only.
    func setPasswordProtection(_ protection: PasswordProtection) {
        let previous = passwordProtectionSetting.protection
        guard canChangePasswordProtection, modePermitsEditingDocument(), protection != previous else { return }
        passwordProtectionSetting.protection = protection
        // Undo puts the previous setting back, and its own undo (Redo) sets this one again.
        // Whether the file is written anew is asked of this setting (`PDFFileDocument.isOnlyWrittenAnew`).
        registerUndo(actionName: String(localized: "Password Protection"), isAddedToFile: true) { $0.setPasswordProtection(previous) }
    }

    /// What the Password Protection sheet starts with: the protection Save will write, so the
    /// switches and permissions show what the document has now. The passwords of a document
    /// opened protected are not known, so they are left for the person to type again.
    var passwordChoicesForSheet: PasswordChoices {
        switch passwordProtection {
        case .removed:
            return PasswordChoices()
        case let .protected(settings):
            // A setting made earlier in this window, passwords included, to adjust it.
            return PasswordChoices(settings: settings,
                                   requiresOpenPassword: !settings.openPassword.isEmpty,
                                   restrictsPermissions: !settings.permissionsPassword.isEmpty)
        case .unchanged:
            // The protection the file came with: an encrypted file that opened without a
            // password has a permissions password, and so has one that restricts anything.
            guard document.isEncrypted else { return PasswordChoices() }
            let asOpened = permissionsAsOpened ?? PasswordSettings()
            return PasswordChoices(settings: asOpened,
                                   requiresOpenPassword: wasOpenedWithPassword,
                                   restrictsPermissions: !wasOpenedWithPassword || asOpened.restrictsAnything)
        }
    }

    /// A sentence on what Save will do about passwords, for the top of the sheet.
    var passwordProtectionSummary: LocalizedStringKey {
        switch passwordProtection {
        case .removed:
            return "The passwords will be removed when you save."
        case let .protected(settings):
            // Which passwords the saved file will ask for.
            if settings.permissionsPassword.isEmpty {
                return "When you save, the document will need a password to open."
            } else if settings.openPassword.isEmpty {
                return "When you save, the document will restrict printing, copying or editing."
            } else {
                return "When you save, the document will need a password to open and will restrict printing, copying or editing."
            }
        case .unchanged:
            // Describe the document as it was opened.
            if !document.isEncrypted {
                return "This document is not protected by a password."
            } else if wasOpenedWithPassword {
                return "This document needs a password to open."
            } else {
                return "This document has a permissions password."
            }
        }
    }
}

/// The Password Protection sheet's switches and settings.
struct PasswordChoices {
    var settings = PasswordSettings()
    var requiresOpenPassword = false
    var restrictsPermissions = false
}

/// The Password Protection sheet: set an open password and a permissions password with what
/// it allows, or remove the protection. Changes take effect when the document is saved.
struct PasswordProtectionSheet: View {
    let model: ViewerModel
    @State private var settings = PasswordSettings()
    @State private var requiresOpenPassword = false
    @State private var restrictsPermissions = false
    @State private var openPasswordAgain = ""
    @State private var permissionsPasswordAgain = ""
    /// The permissions password typed to change a protected document's protection.
    @State private var currentPermissionsPassword = ""
    @State private var wasPermissionsPasswordRejected = false
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        SheetFrame("Password Protection", confirm: "Set Protection", minimumSize: CGSize(width: 420, height: 520),
                   isConfirmDisabled: !canSetProtection) {
            model.setPasswordProtection(.protected(chosenSettings))
            dismiss()
        } content: {
            Form {
                Section {
                    Text(model.passwordProtectionSummary)
                }
                // A protected document's protection can be changed only with its permissions password.
                if !model.canChangePasswordProtection {
                    permissionsUnlockSection
                } else {
                    openPasswordSection
                    permissionsSection
                    // Removing is offered whenever the saved file would otherwise be protected.
                    if isProtectedOnSave {
                        Section {
                            Button("Remove Protection", role: .destructive) {
                                model.setPasswordProtection(.removed)
                                dismiss()
                            }
                        }
                    }
                }
            }
            .formStyle(.grouped)
            // Start from the protection the document has, not from an unprotected blank.
            .onAppear(perform: showCurrentProtection)
            // Unlocking with the permissions password reveals the switches; they show the same.
            .onChange(of: model.canChangePasswordProtection) { _, _ in showCurrentProtection() }
        }
    }

    /// Asks for the permissions password before the protection can be changed.
    private var permissionsUnlockSection: some View {
        Section {
            SecureField("Permissions Password", text: $currentPermissionsPassword)
                .onSubmit(unlockPermissions)
            Button("Unlock", action: unlockPermissions)
                .disabled(currentPermissionsPassword.isEmpty)
        } footer: {
            // Say why nothing else can be changed, and whether the last try failed.
            if wasPermissionsPasswordRejected {
                Text("The password is incorrect.")
            } else {
                Text("Enter the permissions password to change or remove the protection.")
            }
        }
    }

    /// The open password, typed twice so a typing mistake cannot lock the document for good.
    private var openPasswordSection: some View {
        Section {
            Toggle("Require a Password to Open", isOn: $requiresOpenPassword)
            if requiresOpenPassword {
                SecureField("Open Password", text: $settings.openPassword)
                SecureField("Verify", text: $openPasswordAgain)
            }
        } footer: {
            if requiresOpenPassword, isMismatched(settings.openPassword, openPasswordAgain) {
                Text("The passwords do not match.")
            }
        }
    }

    /// The permissions password and what it allows without it.
    private var permissionsSection: some View {
        Section {
            Toggle("Restrict Printing, Copying and Editing", isOn: $restrictsPermissions)
            if restrictsPermissions {
                SecureField("Permissions Password", text: $settings.permissionsPassword)
                SecureField("Verify", text: $permissionsPasswordAgain)
                Toggle("Allow Printing", isOn: $settings.allowsPrinting)
                Toggle("Allow Copying Text and Images", isOn: $settings.allowsCopying)
                Toggle("Allow Editing", isOn: $settings.allowsEditing)
            }
        } footer: {
            // Explain the passwords' limits, which come from the PDF format and PDFKit.
            VStack(alignment: .leading, spacing: 4) {
                if restrictsPermissions, isMismatched(settings.permissionsPassword, permissionsPasswordAgain) {
                    Text("The passwords do not match.")
                }
                if requiresOpenPassword, restrictsPermissions, !settings.openPassword.isEmpty,
                   settings.openPassword == settings.permissionsPassword {
                    Text("The open password and the permissions password must be different.")
                }
                Text("Restrictions are honoured by PDF apps but do not hide the content: only an open password keeps others from reading it. With an open password alone, anyone who opens the document may print, copy and edit it.")
            }
        }
    }

    /// The settings as chosen, with the password of a switched-off section left out.
    private var chosenSettings: PasswordSettings {
        var chosen = settings
        if !requiresOpenPassword { chosen.openPassword = "" }
        if !restrictsPermissions {
            chosen.permissionsPassword = ""
            chosen.allowsPrinting = true
            chosen.allowsCopying = true
            chosen.allowsEditing = true
        }
        return chosen
    }

    /// True when the chosen passwords are complete, typed the same twice and can work together.
    private var canSetProtection: Bool {
        let chosen = chosenSettings
        // Each switched-on section needs its password, typed the same both times.
        if requiresOpenPassword, chosen.openPassword.isEmpty || chosen.openPassword != openPasswordAgain { return false }
        if restrictsPermissions,
           chosen.permissionsPassword.isEmpty || chosen.permissionsPassword != permissionsPasswordAgain { return false }
        return chosen.isValid
    }

    /// True when the saved file would be protected if nothing else were changed here.
    private var isProtectedOnSave: Bool {
        switch model.passwordProtection {
        case .removed: false
        case .protected: true
        case .unchanged: model.document.isEncrypted
        }
    }

    /// True once the second typing has started and differs from the first.
    private func isMismatched(_ password: String, _ again: String) -> Bool {
        !again.isEmpty && password != again
    }

    /// Sets the switches, passwords and permissions to what Save would write now; a password
    /// already chosen in this window is filled in twice, as it was typed and verified.
    private func showCurrentProtection() {
        let choices = model.passwordChoicesForSheet
        settings = choices.settings
        requiresOpenPassword = choices.requiresOpenPassword
        restrictsPermissions = choices.restrictsPermissions
        openPasswordAgain = choices.settings.openPassword
        permissionsPasswordAgain = choices.settings.permissionsPassword
    }

    private func unlockPermissions() {
        wasPermissionsPasswordRejected = !model.unlockPermissions(password: currentPermissionsPassword)
        currentPermissionsPassword = ""
    }
}

/// The Password Protection command, shared by the File menu and the iOS page menu.
struct PasswordProtectionButton: View {
    let model: ViewerModel

    var body: some View {
        Button("Password Protection…", systemImage: "lock") { model.isShowingPasswordProtection = true }
            .disabled(model.isLocked)
    }
}
