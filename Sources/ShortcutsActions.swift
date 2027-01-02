import AppIntents
import PDFKit
import UniformTypeIdentifiers

/// The menu commands the Shortcuts app can run on a PDF file without opening a window:
/// Rotate Left / Rotate Right, Insert Pages (which combines PDFs), Recognize Text and
/// Export Text. Each takes the bytes of a file and returns the bytes of the result.
///
/// The work itself is the same code the window's commands use (PageEdit and its permission
/// check, TextRecognition.read and pagesWithTextLayer, DocumentText); this only opens the
/// file, runs it on all pages, and writes the file again. Nothing here touches an open
/// window, its view or its focus: the document is a separate PDFDocument made from the bytes.
@MainActor
enum ShortcutsActions {
    /// Why a Shortcuts action could not make its file.
    enum Failure: LocalizedError {
        /// The file is not a PDF PDFKit can read.
        case notAPDF(fileName: String)
        /// The file needs its open password, which a shortcut cannot enter.
        case locked(fileName: String)
        /// PDFKit could not write the result.
        case notWritten
        /// The file came in encrypted but PDFKit wrote it without its encryption.
        case protectionNotKept

        var errorDescription: String? {
            switch self {
            case let .notAPDF(fileName):
                String(localized: "\(fileName) could not be read as a PDF.")
            case let .locked(fileName):
                String(localized: "\(fileName) is locked with a password. Open it in Karuwaza PDF, enter the password, and turn the password off in Password Protection to use it in a shortcut.")
            case .notWritten:
                String(localized: "The PDF could not be written.")
            case .protectionNotKept:
                String(localized: "The PDF's password protection could not be kept, so it was not changed. Open it in Karuwaza PDF to change it and set Password Protection again.")
            }
        }
    }

    /// The PDF in a file's bytes. A file that is not a PDF, or that needs its open password,
    /// is refused with the reason, as the shortcut has no way to ask for the password.
    static func openPDF(_ data: Data, fileName: String) throws(Failure) -> PDFDocument {
        guard let document = PDFFileDocument.parsedPDF(from: data) else { throw .notAPDF(fileName: fileName) }
        guard !document.isLocked else { throw .locked(fileName: fileName) }
        document.fileAsRead = FileAsRead(contents: data)
        return document
    }

    /// The bytes Save would write for the document, keeping the encryption and permissions it
    /// was read with (Save with Password Protection left as it is).
    static func savedData(of document: PDFDocument) throws(Failure) -> Data {
        // A document with no pages is saved as an empty page tree, as Save does.
        if document.pageCount == 0 { return PDFFileDocument.emptyPDFData }
        // With its changes added to the file, as Save does, or written anew here.
        if let file = document.fileAsRead, let data = file.savedData(of: document) ?? file.writtenAnew(for: document, protection: .unchanged) { return data }
        guard let data = PasswordProtection.unchanged.savedData(of: document) else { throw .notWritten }
        // PDFKit writes some encrypted files (AES-256 with only a permissions password) without
        // their encryption. A shortcut hands the file on unseen, so an unprotected copy of a
        // protected file is refused rather than returned.
        if document.isEncrypted, PDFDocument(data: data)?.isEncrypted != true { throw .protectionNotKept }
        // A document handed over by the app may have page objects.
        return PageObjectFile.drawnIntoPages(data)
    }

    /// Rotate Left or Rotate Right on every page.
    static func rotate(_ data: Data, fileName: String, direction: RotationDirection) throws -> Data {
        let document = try openPDF(data, fileName: fileName)
        let edit = PageEdit.rotate(pageIndices: Array(0..<document.pageCount), degrees: direction.degrees)
        _ = try edit.applyIfAllowed(to: document)
        return try savedData(of: document)
    }

    /// Insert Pages after the last page: every page of the other PDFs, in the order given, so the
    /// result is the PDFs combined into one. A file that cannot be read stops the whole action,
    /// rather than leaving its pages out without the shortcut noticing.
    static func insertPages(from sources: [(data: Data, fileName: String)], into data: Data, fileName: String) throws -> Data {
        let document = try openPDF(data, fileName: fileName)
        // Every file is read before anything is inserted, so the reason names all that failed.
        var pages: [PDFPage] = []
        var unreadable: [String] = []
        for source in sources {
            guard let sourceDocument = try? openPDF(source.data, fileName: source.fileName) else {
                unreadable.append(source.fileName)
                continue
            }
            pages += sourceDocument.pageCopies
        }
        guard unreadable.isEmpty else { throw UnreadablePDFsError(fileNames: unreadable) }
        let insertionIndices = Array(document.pageCount..<document.pageCount + pages.count)
        _ = try PageEdit.insert(pages: pages, at: insertionIndices).applyIfAllowed(to: document)
        return try savedData(of: document)
    }

    /// Recognize Text on all pages: the pages without text of their own are read and given an
    /// invisible text layer. When there is nothing to read or nothing is found, the file comes
    /// back as it was, so a shortcut can run it on any PDF before Export Text.
    static func recognizeText(in data: Data, fileName: String) async throws -> Data {
        let document = try openPDF(data, fileName: fileName)
        // Refused before the reading, which can take long, rather than after it.
        try PageEdit.checkAllowed(in: document)
        let pages = (0..<document.pageCount).compactMap { document.page(at: $0) }
            .filter(TextRecognition.needsRecognition)
        let readPages = await TextRecognition.read(pages)
        try Task.checkCancellation()
        return try addRecognizedText(readPages, to: document)
    }

    /// The second half of Recognize Text, apart from Vision so tests can hand it read pages:
    /// swaps in the pages with their text and writes the file.
    static func addRecognizedText(_ readPages: [(page: PDFPage, lines: [RecognizedLine])],
                                  to document: PDFDocument) throws -> Data {
        // Nothing read means nothing to change; the window says so in a notice instead.
        guard !readPages.isEmpty else { return try savedData(of: document) }
        let rebuilt = try TextRecognition.pagesWithTextLayer(for: readPages, in: document)
        let replacements = zip(rebuilt.originals, rebuilt.redrawn.pages).map { PageReplacement(old: $0, new: $1) }
        _ = try PageEdit.replace(replacements).applyIfAllowed(to: document)
        // The redrawn pages belong to the holder, which must outlive the write.
        return try withExtendedLifetime(rebuilt.redrawn.holder) { try savedData(of: document) }
    }

    /// Export Text: the text of every page as UTF-8, pages parted as the window's Export Text
    /// parts them. A PDF with no text on any page is refused, as the window refuses it.
    static func exportText(_ data: Data, fileName: String) throws -> Data {
        let document = try openPDF(data, fileName: fileName)
        let documentText = DocumentText(of: document)
        guard documentText.hasText else { throw NoTextError() }
        return Data(documentText.text.utf8)
    }

    /// Export Text found no text on any page.
    struct NoTextError: LocalizedError {
        var errorDescription: String? { DocumentText.noTextMessage }
    }

    /// The reason an action stopped, in the form the Shortcuts app shows.
    ///
    /// The errors above are LocalizedError, whose text Swift hands to NSError only on request
    /// inside this process; the error the Shortcuts app receives from the app loses it and reads
    /// "The operation couldn't be completed. (KaruwazaPDF.PageEditError error 0.)". App Intents
    /// shows an error's localizedStringResource instead, so each action rethrows its error as this.
    struct ShownError: Error, CustomLocalizedStringResourceConvertible {
        /// The reason, already in the user's language: it is the lookup key, and a key found in
        /// no table is shown as it is.
        let localizedStringResource: LocalizedStringResource

        init(reason: String) {
            localizedStringResource = LocalizedStringResource(stringLiteral: reason)
        }
    }

    /// Runs one action's work, turning any error but a cancellation into a ShownError with the
    /// error's own text, so every action reports its reason the same way.
    static func showingReason<Result>(_ work: () async throws -> Result) async throws -> Result {
        do {
            return try await work()
        } catch is CancellationError {
            // A stopped shortcut is not a failure to explain; Shortcuts handles it itself.
            throw CancellationError()
        } catch {
            throw ShownError(reason: error.localizedDescription)
        }
    }

    /// The file an action returns: what its work makes of the file it was given, under that file's name.
    static func file(madeFrom file: IntentFile, as type: UTType = .pdf, _ work: () async throws -> Data) async throws -> IntentFile {
        let data = try await showingReason(work)
        return IntentFile(data: data, filename: fileName(file.filename, withExtensionOf: type), type: type)
    }

    /// The name of a file made from another: the same name with a new extension.
    nonisolated static func fileName(_ fileName: String, withExtensionOf type: UTType) -> String {
        let base = (fileName as NSString).deletingPathExtension
        return "\(base.isEmpty ? String(localized: "Untitled") : base).\(type.preferredFilenameExtension ?? "pdf")"
    }
}

/// Which way the Rotate Pages action turns the pages, named as the menu commands are.
enum RotationDirection: String, AppEnum {
    case left
    case right

    static let typeDisplayRepresentation: TypeDisplayRepresentation = "Direction"
    static let caseDisplayRepresentations: [RotationDirection: DisplayRepresentation] = [
        .left: "Rotate Left",
        .right: "Rotate Right",
    ]

    /// A quarter turn: counterclockwise for left, clockwise for right, as the menu commands turn.
    var degrees: Int { self == .left ? -90 : 90 }
}

// MARK: - The actions in the Shortcuts app

/// Rotate Left or Rotate Right on every page of a PDF; returns the rotated PDF.
struct RotatePagesIntent: AppIntent {
    static let title: LocalizedStringResource = "Rotate Pages"
    static let description = IntentDescription("Turns every page of the PDF a quarter turn, as Rotate Left or Rotate Right does, and returns the rotated PDF.")

    @Parameter(title: "PDF", supportedTypeIdentifiers: ["com.adobe.pdf"])
    var file: IntentFile

    @Parameter(title: "Direction", default: .right)
    var direction: RotationDirection

    static var parameterSummary: some ParameterSummary {
        Summary("\(\.$direction) every page of \(\.$file)")
    }

    @MainActor
    func perform() async throws -> some IntentResult & ReturnsValue<IntentFile> {
        .result(value: try await ShortcutsActions.file(madeFrom: file) {
            try ShortcutsActions.rotate(file.data, fileName: file.filename, direction: direction)
        })
    }
}

/// Insert Pages after the last page of a PDF from other PDFs, combining them into one PDF.
struct InsertPagesIntent: AppIntent {
    static let title: LocalizedStringResource = "Insert Pages"
    static let description = IntentDescription("Adds every page of the PDFs to insert after the last page of the PDF, combining them into one PDF.")

    @Parameter(title: "PDF", supportedTypeIdentifiers: ["com.adobe.pdf"])
    var file: IntentFile

    @Parameter(title: "PDFs to Insert", supportedTypeIdentifiers: ["com.adobe.pdf"])
    var filesToInsert: [IntentFile]

    static var parameterSummary: some ParameterSummary {
        Summary("Insert the pages of \(\.$filesToInsert) after the last page of \(\.$file)")
    }

    @MainActor
    func perform() async throws -> some IntentResult & ReturnsValue<IntentFile> {
        .result(value: try await ShortcutsActions.file(madeFrom: file) {
            try ShortcutsActions.insertPages(from: filesToInsert.map { ($0.data, $0.filename) },
                                             into: file.data, fileName: file.filename)
        })
    }
}

/// Recognize Text on every page of a PDF that has no text; returns the PDF with its text layer.
struct RecognizeTextIntent: AppIntent {
    static let title: LocalizedStringResource = "Recognize Text"
    static let description = IntentDescription("Reads the pages of the PDF that have no text, such as scans, and adds their text so it can be found, selected and copied. Returns the PDF.")

    @Parameter(title: "PDF", supportedTypeIdentifiers: ["com.adobe.pdf"])
    var file: IntentFile

    static var parameterSummary: some ParameterSummary {
        Summary("Recognize Text in \(\.$file)")
    }

    @MainActor
    func perform() async throws -> some IntentResult & ReturnsValue<IntentFile> {
        .result(value: try await ShortcutsActions.file(madeFrom: file) {
            try await ShortcutsActions.recognizeText(in: file.data, fileName: file.filename)
        })
    }
}

/// Export Text of a PDF; returns a UTF-8 text file named after the PDF.
struct ExportTextIntent: AppIntent {
    static let title: LocalizedStringResource = "Export Text"
    static let description = IntentDescription("Returns the text of every page of the PDF as a text file. Pages without text are left out; Recognize Text can read them first.")

    @Parameter(title: "PDF", supportedTypeIdentifiers: ["com.adobe.pdf"])
    var file: IntentFile

    static var parameterSummary: some ParameterSummary {
        Summary("Export Text of \(\.$file)")
    }

    @MainActor
    func perform() async throws -> some IntentResult & ReturnsValue<IntentFile> {
        .result(value: try await ShortcutsActions.file(madeFrom: file, as: .plainText) {
            try ShortcutsActions.exportText(file.data, fileName: file.filename)
        })
    }
}
