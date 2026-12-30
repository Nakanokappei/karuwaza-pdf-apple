import PDFKit
import SwiftUI

// Several files of the Lounge combined into one PDF: the sheet that asks for their order, and the combining.

/// The files about to be combined, while the person is asked for their order.
struct FilesToCombine: Identifiable {
    let id = UUID()
    let files: [OpenedFile]
}

extension LoungeView {
    /// Opens the PDF that files were combined into, once its sheet is gone: no document opens under one.
    func openOnePDF() {
        guard let url = savedOnePDF else { return }
        savedOnePDF = nil
        #if os(macOS)
        // The window takes no new tab while the sheet is still going.
        guard let window = search.view?.window?.windowController as? TabbedWindowController else { return openDocument(url) }
        window.afterSheet { openDocument(url) }
        #else
        endSelecting()
        if #available(iOS 18.0, *) {
            openDocument(url)
        } else {
            documentListFileName = url.deletingPathExtension().lastPathComponent
        }
        #endif
    }
}

/// Asks for the order in which files become one PDF, combines them, and asks where to save it. It begins with
/// the order they have in the Lounge.
struct LoungeOnePDFSheet: View {
    @State var files: [OpenedFile]
    /// Told where the PDF was saved, before the sheet goes away.
    let saved: (URL) -> Void
    /// The combining, while it goes on.
    @State private var combining: Task<Void, Never>?
    /// What was made, while the person chooses where to save it.
    @State private var onePDF: ExportedFile?
    @State private var failure: String?
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        SheetFrame("Combine into One PDF", confirm: "Combine", minimumSize: CGSize(width: 420, height: 360),
                   isConfirmDisabled: combining != nil, onConfirm: combine) {
            List {
                Section {
                    ForEach(files) { file in
                        row(of: file)
                            #if os(macOS)
                            // Also without dragging: for the keyboard and VoiceOver, which says of actions that they
                            // are there, but not of a menu.
                            .contextMenu { moveButtons(file) }
                            .accessibilityActions { moveButtons(file) }
                            #endif
                    }
                    .onMove { files.move(fromOffsets: $0, toOffset: $1) }
                } footer: {
                    Text("Drag the files into the order their pages should have. The files themselves stay as they are.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
            #if os(iOS)
            // Shows the handles to drag by.
            .environment(\.editMode, .constant(.active))
            #endif
            .disabled(combining != nil)
            .overlay {
                // Large files, or those that have to be downloaded first, take a while.
                if combining != nil { ProgressView() }
            }
        }
        .fileExporter(isPresented: Binding(presenting: $onePDF), document: onePDF, contentType: .pdf, defaultFilename: onePDF?.name) { result in
            switch result {
            case let .success(url):
                saved(url)
                dismiss()
            case let .failure(error):
                failure = error.localizedDescription
            }
        }
        // The Lounge's words for its panel that asks for a file not found would show in this one as well.
        .fileDialogMessage(nil)
        .alert("The Files Could Not Be Combined", isPresented: Binding(presenting: $failure), presenting: failure) { _ in
            Button("OK") {}
        } message: { Text(verbatim: $0) }
        .onDisappear { combining?.cancel() }
    }

    private func row(of file: OpenedFile) -> some View {
        HStack(spacing: 10) {
            FirstPagePicture(file: file, isMissing: false)
            VStack(alignment: .leading, spacing: 2) {
                Text(verbatim: file.name)
                Text(verbatim: file.folder.name)
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            .lineLimit(1)
            .truncationMode(.middle)
        }
        .accessibilityElement(children: .combine)
    }

    #if os(macOS)
    @ViewBuilder
    private func moveButtons(_ file: OpenedFile) -> some View {
        moveButton("Move Up", file, by: -1)
        moveButton("Move Down", file, by: 1)
    }

    private func moveButton(_ title: LocalizedStringKey, _ file: OpenedFile, by step: Int) -> some View {
        let index = files.firstIndex { $0.id == file.id } ?? 0
        return Button(title) { files.swapAt(index, index + step) }
            .disabled(!files.indices.contains(index + step))
    }
    #endif

    private func combine() {
        combining = Task {
            defer { combining = nil }
            let files = files
            // Not on the main thread, which an open document needs to save its changes meanwhile.
            let reading = Task.detached { try OnePDF.data(of: files) }
            do {
                let data = try await withTaskCancellationHandler { try await reading.value } onCancel: { reading.cancel() }
                // Not the name of one of the files, which the PDF would then be saved over.
                onePDF = ExportedFile(data: data, name: String(localized: "\(files[0].name) and \(files.count - 1) More"), contentType: .pdf)
            } catch is CancellationError {
            } catch {
                failure = error.localizedDescription
            }
        }
    }
}

/// Makes one PDF of several, as Insert Pages does with the pages of other files.
enum OnePDF {
    /// Every page of the files, in their order. A file that cannot be read, or that needs a password, stops it:
    /// its pages would be missing without anyone noticing. Each file gets a bookmark with its name, and the
    /// bookmarks it had are nested in that.
    nonisolated static func data(of files: [OpenedFile]) throws -> Data {
        let combined = PDFDocument(), bookmarks = PDFOutline()
        var unreadable: [String] = []
        for file in files {
            try Task.checkCancellation()
            guard let url = OpenHistory.location(of: file), let source = url.withSecurityScopedAccess({ read(url) }), !source.isLocked else {
                unreadable.append(file.name)
                continue
            }
            let pages = source.pageCopies
            for page in pages { combined.insert(page, at: combined.pageCount) }
            guard let first = pages.first else { continue }
            let bookmark = source.outlineRoot?.copy { destination in
                guard let destination, let page = destination.page else { return nil }
                let index = source.index(for: page)
                return pages.indices.contains(index) ? PDFDestination(page: pages[index], at: destination.point) : nil
            } ?? PDFOutline()
            bookmark.label = file.name
            bookmark.destination = PDFDestination(topOf: first)
            // Closed, so that the files are seen at a glance.
            bookmark.isOpen = false
            bookmarks.insertChild(bookmark, at: bookmarks.numberOfChildren)
        }
        combined.outlineRoot = bookmarks
        guard unreadable.isEmpty else { throw UnreadablePDFsError(fileNames: unreadable) }
        guard combined.pageCount > 0, let data = combined.dataRepresentation() else { throw ShortcutsActions.Failure.notWritten }
        return data
    }

    /// Reads a file in turn with whoever else has it open, so that a document open here saves its changes
    /// first and they are in what is read.
    private nonisolated static func read(_ url: URL) -> PDFDocument? {
        var document: PDFDocument?
        NSFileCoordinator().coordinate(readingItemAt: url, error: nil) { document = PDFDocument(url: $0) }
        return document
    }
}
