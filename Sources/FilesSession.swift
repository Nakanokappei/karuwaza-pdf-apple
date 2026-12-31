import PDFKit
import SwiftUI

/// A document that is open, or a file of its own, taken up in OCR or in Compress PDF.
@MainActor
struct SourceFile: Identifiable {
    let id = UUID()
    /// The name shown, and given to files made from it, without the extension.
    let name: String
    let document: PDFDocument
    /// The window's model of an open document, which text is embedded through as an undo step.
    var model: ViewerModel?
    /// Where the file is, if that is known.
    let fileURL: URL?
    /// Whether it is a PDF, rather than a picture made into one.
    let isPDF: Bool
    /// Whether that model is still the one its window shows. A document can be closed or read
    /// again from its file while the dialog is open on the Mac, and embedding would go nowhere.
    var isStillOpen: () -> Bool = { true }

    /// The document of a window.
    init(open model: ViewerModel, name: String? = nil, isStillOpen: @escaping () -> Bool = { true }) {
        self.name = name ?? model.documentName
        document = model.document
        fileURL = model.fileURL
        isPDF = true
        self.model = model
        self.isStillOpen = isStillOpen
    }

    init(_ open: OpenDocument) {
        self.init(open: open.model, name: open.name, isStillOpen: open.isStillOpen)
    }

    /// A PDF, or an image, whose pictures become the pages of a document. Nil when it is neither.
    init?(file: AddedFile) {
        name = (file.name as NSString).deletingPathExtension
        fileURL = file.url
        // PDFs first: ImageIO would also open a PDF, as a picture of its first page alone.
        if let pdf = PDFDocument(contents: file.data) {
            (document, isPDF) = (pdf, true)
        } else if let made = NewPages.pages(from: NewPages.pageImages(from: file.data)) {
            (document, isPDF) = (made.holder, false)
        } else {
            return nil
        }
    }

    @MainActor var pageCount: Int { model?.pageCount ?? document.pageCount }

    /// The size of the file it was read from. Nil when there is none, and for a picture.
    @MainActor var fileSizeBytes: Int? { isPDF ? fileURL?.fileSizeBytes.map(Int.init) : nil }
}

/// The list of files that OCR and Compress PDF have in common.
@MainActor
@Observable
class FilesSession {
    /// In the order of the list.
    private(set) var sources: [SourceFile] = []
    /// The one whose pages are shown.
    private(set) var chosenID: UUID?
    var source: SourceFile? { sources.first { $0.id == chosenID } }
    /// Something the person has to be told, shown in an alert.
    var notice: String?

    /// Adds a document or file to the list. The first one is chosen.
    func add(_ source: SourceFile) {
        sources.append(source)
        if sources.count == 1 { choose(source.id) }
    }

    /// Adds files chosen or dropped, each a document of its own, and names those that cannot be
    /// read. One that is in the list already is not taken twice.
    func add(files: [AddedFile]) {
        var unreadable: [String] = [], problems: [String] = []
        for file in files where file.url == nil || !sources.contains(where: { $0.fileURL?.standardizedFileURL == file.url?.standardizedFileURL }) {
            guard let source = SourceFile(file: file) else {
                unreadable.append(file.name)
                continue
            }
            if source.document.isLocked {
                problems.append(String(localized: "\(file.name) is locked with a password. Open it, enter the password, and choose it here as an open document."))
            } else {
                add(source)
            }
        }
        if !unreadable.isEmpty {
            problems.insert(String(localized: "These files could not be read as PDFs or images: \(unreadable.joined(separator: ", "))"), at: 0)
        }
        // Beside what adding one of them had to tell.
        if !problems.isEmpty { notice = (problems + [notice].compactMap { $0 }).joined(separator: "\n") }
    }

    /// Whether the list has this open document.
    func lists(_ open: OpenDocumentChoice) -> Bool {
        sources.contains { open.isOf($0.document, at: $0.fileURL) }
    }

    /// Shows the pages of a file in the list.
    func choose(_ id: SourceFile.ID?) {
        guard id != chosenID, id == nil || sources.contains(where: { $0.id == id }) else { return }
        chosenID = id
    }

    func moveSources(from offsets: IndexSet, to destination: Int) {
        sources.move(fromOffsets: offsets, toOffset: destination)
    }

    /// Takes a file off the list; the one that comes in its place is chosen.
    func remove(_ id: SourceFile.ID) {
        guard let index = sources.firstIndex(where: { $0.id == id }) else { return }
        sources.remove(at: index)
        if chosenID == id { choose(sources.isEmpty ? nil : sources[min(index, sources.count - 1)].id) }
    }
}

extension FileListPane {
    /// The list of such a session.
    init(rows: [Row], session: FilesSession, openDocuments: @escaping () -> [OpenDocumentChoice], isChoosingFiles: Binding<Bool>) {
        self.init(rows: rows, chosen: Binding(get: { session.chosenID }, set: { if let id = $0 { session.choose(id) } }),
                  openFiles: { openDocuments().filter { !session.lists($0) } }, addOpenFile: { session.add(SourceFile($0)) },
                  chooseFiles: { isChoosingFiles.wrappedValue = true }, addDropped: { session.add(files: $0) },
                  move: session.moveSources, remove: session.remove)
    }
}
