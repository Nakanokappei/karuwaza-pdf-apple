import os
import PDFKit
import SwiftUI
import UniformTypeIdentifiers

/// The file a window edits: the PDF as PDFKit parsed it. Page edits change `pdf` in place,
/// and saving writes it out again, or keeps the file as read where it can (FileAsRead.swift).
/// Unchecked Sendable: `pdf` is touched only on the main thread, where the views edit it and
/// SwiftUI takes the snapshot; the background write sees only the snapshot's bytes.
final class PDFFileDocument: ReferenceFileDocument, @unchecked Sendable {
    static let readableContentTypes: [UTType] = [.pdf]

    /// The parsed PDF the window shows and edits.
    private(set) var pdf: PDFDocument
    /// The bytes as read, saved back while the document is still locked by its password.
    private var originalData: Data
    /// True for an open file that something else overwrote with content that is no PDF. The
    /// window keeps showing the pages from before; see `DocumentView.showOrAskAboutChangedFile`.
    private(set) var isUnreadable = false
    /// When the file stopped being what was read before. That is when this was read, or earlier if
    /// it may have changed unseen before (see `fileMayHaveChanged`): changes made here were lost
    /// from it then already.
    private(set) var changedAt = Date.now
    /// Since when files may have changed without this app seeing it, by name, until they are read
    /// again. Files are read on any thread.
    private static let changedSince = OSAllocatedUnfairLock<[String: Date]>(initialState: [:])
    /// What Save does about passwords, set by the window's Password Protection sheet.
    private(set) var passwordProtection = PasswordProtectionSetting()
    /// Which changes made in the window have reached the file, for when it changes elsewhere.
    var unsavedChanges = UnsavedChanges()

    /// A new, empty document; pages come in through Insert Pages.
    init() {
        pdf = PDFDocument()
        originalData = Data()
    }

    /// A file as read: its bytes, and the PDF in them.
    private init(pdf: PDFDocument, contents: Data) {
        self.pdf = pdf
        originalData = contents
        passwordProtection.isAES256 = pdf.isEncrypted && PDFDocument.usesAES256(contents)
        passwordProtection.allowsContentChanges = !pdf.isEncrypted || PDFDocument.allowsContentChanges(contents)
    }

    /// An open file whose bytes are no PDF any more.
    convenience init(unreadableContents: Data) {
        self.init(pdf: PDFDocument(), contents: unreadableContents)
        isUnreadable = true
    }

    convenience init(configuration: ReadConfiguration) throws {
        try self.init(contents: configuration.file.regularFileContents, filename: configuration.file.filename)
    }

    /// A file as read from disk, by SwiftUI (iOS) or by the Mac's `NSDocument`
    /// (`TabbedDocument`): its bytes, or nil when it is no regular file, and its name.
    convenience init(contents: Data?, filename: String?) throws {
        // The page objects in it are taken up to be edited (PageObjectFile.swift).
        let edited = contents.map(PageObjectFile.liftedOut)
        guard let contents, let edited, let parsed = Self.parsedPDF(from: edited) else {
            #if os(iOS)
            // A window already shows this file, which something else has made unreadable. Refused
            // now, UIKit would close the document under the window (see `isOpenInWindow`), so
            // the window gets to know of it instead and asks the person.
            if Self.isOpenInWindow(fileNamed: filename) {
                self.init(unreadableContents: contents ?? Data())
                return
            }
            #endif
            // A file PDFKit cannot parse is refused here, so no window opens on it. On the Mac a
            // window that has it open stays as it was, and AppKit tells the person.
            if let name = filename { Self.fileMayHaveChanged(named: name, since: .now) }
            throw CocoaError(.fileReadCorruptFile)
        }
        self.init(pdf: parsed, contents: contents)
        parsed.fileAsRead = FileAsRead(contents: edited, original: contents)
        // A file without pages has nothing to lose.
        parsed.fileAsRead?.mayBeWrittenAnew = contents == Self.emptyPDFData
        if let name = filename,
           let changedSince = Self.changedSince.withLock({ $0.removeValue(forKey: name) }) {
            changedAt = changedSince
        }
    }

    /// Notes that the file of this name may have changed without this app seeing it: it could not be
    /// read, or the app was away. The next version read counts as changed since then. The earliest
    /// time stays until that read.
    static func fileMayHaveChanged(named name: String, since time: Date) {
        changedSince.withLock { $0[name] = min($0[name] ?? time, time) }
    }

    /// The PDF in a file's bytes, or nil when PDFKit cannot parse them.
    static func parsedPDF(from contents: Data) -> PDFDocument? {
        // Quartz refuses a PDF with no pages, so the file Save writes for one is recognised here.
        if contents == emptyPDFData { return PDFDocument() }
        return PDFDocument(contents: contents)
    }

    /// The file saved for a document with no pages: a catalog and an empty page tree.
    /// Quartz writes an empty PDFDocument as one blank Letter page, and iOS saves a new document
    /// as soon as it is made, so without this a new document would come back with a stray page.
    /// Other apps that read PDFs through Quartz cannot open this file either; it holds nothing.
    static let emptyPDFData: Data = {
        let objects = ["<< /Type /Catalog /Pages 2 0 R >>", "<< /Type /Pages /Kids [] /Count 0 >>"]
        // Header, then a comment of high bytes that marks the file as binary.
        var file = Data("%PDF-1.4\n".utf8)
        file.append(contentsOf: [0x25, 0xE2, 0xE3, 0xCF, 0xD3, 0x0A])
        // Each object, remembering where it starts for the cross-reference table.
        var offsets: [Int] = []
        for (index, object) in objects.enumerated() {
            offsets.append(file.count)
            file.append(Data("\(index + 1) 0 obj\n\(object)\nendobj\n".utf8))
        }
        let crossReferenceStart = file.count
        var tail = "xref\n0 \(objects.count + 1)\n0000000000 65535 f \n"
        // Every entry is exactly 20 bytes: a 10-digit offset, the generation and the in-use flag.
        for offset in offsets {
            let digits = String(offset)
            tail += String(repeating: "0", count: 10 - digits.count) + digits + " 00000 n \n"
        }
        tail += "trailer\n<< /Size \(objects.count + 1) /Root 1 0 R >>\nstartxref\n\(crossReferenceStart)\n%%EOF\n"
        file.append(Data(tail.utf8))
        return file
    }()

    /// Makes this document hold what another one holds: the person's own version of a file that
    /// was read again after it changed elsewhere, so that Save writes theirs.
    func takeContents(_ pdf: PDFDocument, passwordProtection: PasswordProtectionSetting) {
        self.pdf = pdf
        self.passwordProtection = passwordProtection
    }

    /// Makes this unreadable file hold what the window still shows from before, so that Save
    /// writes that. The bytes come along for a document still locked by its password.
    func takeContents(from previous: PDFFileDocument) {
        takeContents(previous.pdf, passwordProtection: previous.passwordProtection)
        originalData = previous.originalData
        isUnreadable = false
    }

    #if os(iOS)
    /// Whether a file being read is one that is open already, and so is read again.
    ///
    /// When reading again fails, UIKit (seen on iOS 26.2) closes the document while its window
    /// stays. What other apps save then goes unnoticed, and nothing edited here is saved. Only the
    /// file's name is known here, so it is compared with the documents that are open; one that is
    /// just being opened still counts as closed, and an unreadable file is refused for it.
    private static func isOpenInWindow(fileNamed name: String?) -> Bool {
        let sameName = NSFileCoordinator.filePresenters.lazy.compactMap { $0 as? UIDocument }
            .filter { $0.presentedItemURL?.lastPathComponent == name }
        // Files are read on any thread, while UIDocument is marked as main-actor only; its state
        // is a plain number, so it is read by its key.
        let states = sameName.compactMap { ($0.value(forKey: "documentState") as? NSNumber)?.uintValue }
            .map(UIDocument.State.init(rawValue:))
        return !states.isEmpty && !states.contains { $0.contains(.closed) }
    }
    #endif

    /// Whether Save has to write the whole file anew, over a file that is not to be written that way.
    var isOnlyWrittenAnew: Bool {
        guard !isUnreadable, !pdf.isLocked, let file = pdf.fileAsRead, !file.mayBeWrittenAnew else { return false }
        return passwordProtection.protection != .unchanged || !file.canBeKept(for: pdf)
    }
    /// What becomes of an AES-256 file when PDFKit has to write it anew, to be said before. Written here it stays as it is.
    var noticeForNewFile: String? {
        guard let notice = passwordProtection.noticeForNewFile,
              pdf.fileAsRead?.writtenAnew(for: pdf, protection: passwordProtection.protection) == nil else { return nil }
        return notice
    }
    /// Whether what was last saved was written anew.
    private(set) var wasWrittenAnew = false
    /// Whether PDFKit did that, as the file could not be read to the end here. What it does not know is lost then.
    private(set) var isWrittenByPDFKit = false

    /// What iOS saves by itself. A file that would be written anew is not saved: it stays as it is until the
    /// person closes the document, who is then asked for another name (DocumentClosing.swift).
    func snapshot(contentType: UTType) throws -> Data { try savedData(keepingFile: true) }

    /// The bytes Save writes. `keepingFile` refuses to write the whole file anew.
    func savedData(keepingFile: Bool) throws -> Data {
        // Nothing is written over an unreadable file before the person has said so: by the time
        // of the write another app may have put a good version in its place.
        if isUnreadable { throw CocoaError(.fileWriteUnknown) }
        // A locked document cannot have been edited, so its bytes are saved unchanged.
        if pdf.isLocked {
            unsavedChanges.wereSaved()
            return originalData
        }
        // The file as it was read is kept where it can be, with changed annotations and Document Info added to it.
        let kept = passwordProtection.protection == .unchanged && pdf.pageCount > 0 ? pdf.fileAsRead?.savedData(of: pdf) : nil
        if keepingFile, kept == nil, let file = pdf.fileAsRead, !file.mayBeWrittenAnew {
            throw CocoaError(.fileWriteUnknown, userInfo: [
                NSLocalizedDescriptionKey: String(localized: "This PDF can only be saved under another name.")])
        }
        unsavedChanges.wereSaved()
        wasWrittenAnew = kept == nil
        // A document with no pages is saved as an empty page tree, which PDFKit cannot write.
        // A password set on it is not applied: there is nothing in the file for it to protect.
        if pdf.pageCount == 0 { return Self.emptyPDFData }
        if kept == nil, let data = pdf.fileAsRead?.writtenAnew(for: pdf, protection: passwordProtection.protection) {
            isWrittenByPDFKit = false
            return data
        }
        isWrittenByPDFKit = kept == nil
        guard let data = kept ?? passwordProtection.savedData(of: pdf) else {
            throw CocoaError(.fileWriteUnknown)
        }
        // Page objects become part of their pages in the file.
        let password = switch passwordProtection.protection {
        case .unchanged: pdf.fileAsRead?.password ?? ""
        case .removed: ""
        case let .protected(settings): settings.openPassword
        }
        return PageObjectFile.drawnIntoPages(data, password: password)
    }

    func fileWrapper(snapshot: Data, configuration: WriteConfiguration) throws -> FileWrapper {
        FileWrapper(regularFileWithContents: snapshot)
    }
}

/// A file made from the document and saved apart from it: the pages chosen in Extract Page
/// or a part of Split File (a PDF), the text of Export Text (plain text), or what OCR read
/// (plain text, Markdown or a PDF with the text in it).
struct ExportedFile: FileDocument {
    static let readableContentTypes: [UTType] = [.pdf, .plainText, .markdown]

    let data: Data
    /// Suggested file name, without the extension.
    let name: String
    /// What the file holds, which the save panel names and gives the extension of.
    let contentType: UTType

    init(data: Data, name: String, contentType: UTType) {
        self.data = data
        self.name = name
        self.contentType = contentType
    }

    init(configuration: ReadConfiguration) throws {
        // Only written, never opened; reading is required by FileDocument.
        throw CocoaError(.fileReadUnsupportedScheme)
    }

    func fileWrapper(configuration: WriteConfiguration) throws -> FileWrapper {
        let wrapper = FileWrapper(regularFileWithContents: data)
        // Split File saves several files at once with no name field, so each is named here.
        wrapper.preferredFilename = "\(name).\(contentType.preferredFilenameExtension ?? "pdf")"
        return wrapper
    }
}

extension UTType {
    /// Markdown, which the system knows but UniformTypeIdentifiers has no name for.
    static let markdown = UTType(filenameExtension: "md", conformingTo: .plainText) ?? .plainText
}

extension URL {
    /// Whether the file's contents are not on this device, as with one in iCloud Drive that was not downloaded.
    var isOnlyInCloud: Bool {
        var status = stat()
        if lstat(path, &status) == 0, status.st_flags & UInt32(SF_DATALESS) != 0 { return true }
        let values = try? resourceValues(forKeys: [.ubiquitousItemDownloadingStatusKey])
        return values?.ubiquitousItemDownloadingStatus == .notDownloaded
    }

    /// The path to compare with that of another file: iOS gives the path of the same file both with and without
    /// "/private" in front.
    var resolvedPath: String { resolvingSymlinksInPath().path }

    /// Whether both lead to one file that is there, also where the names differ only in case.
    func isSameFile(as other: URL) -> Bool {
        func identifier(_ url: URL) -> (any NSObjectProtocol)? {
            // Read anew, not as remembered by the URL.
            try? URL(fileURLWithPath: url.path).resourceValues(forKeys: [.fileResourceIdentifierKey]).fileResourceIdentifier
        }
        guard let one = identifier(self), let two = identifier(other) else { return false }
        return one.isEqual(two)
    }

    /// The size of the file on disk, in bytes. Nil when it is not there.
    var fileSizeBytes: Int64? {
        withSecurityScopedAccess { (try? resourceValues(forKeys: [.fileSizeKey]).fileSize).map(Int64.init) }
    }

    /// The file's name, and what is in it. One that cannot be read has no data, so that whoever looks
    /// into the data names it as unreadable.
    var namedContents: (name: String, data: Data) {
        (lastPathComponent, withSecurityScopedAccess { (try? Data(contentsOf: self)) ?? Data() })
    }

    /// Runs `body` with the file opened to this app. Files chosen in a picker, or kept as a
    /// bookmark, may live outside the sandbox until their access is asked for; a file inside it
    /// needs none, and `body` runs all the same. The access is given back when `body` returns.
    func withSecurityScopedAccess<Result>(_ body: () throws -> Result) rethrows -> Result {
        let isAccessing = startAccessingSecurityScopedResource()
        defer { if isAccessing { stopAccessingSecurityScopedResource() } }
        return try body()
    }

    /// The same for work that waits, such as drawing a file's thumbnail; it runs on the caller's actor.
    func withSecurityScopedAccess<Result>(isolation: isolated (any Actor)? = #isolation,
                                          _ body: () async throws -> Result) async rethrows -> Result {
        let isAccessing = startAccessingSecurityScopedResource()
        defer { if isAccessing { stopAccessingSecurityScopedResource() } }
        return try await body()
    }
}
