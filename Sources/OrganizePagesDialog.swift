import PDFKit
import SwiftUI
import UniformTypeIdentifiers

/// Organize & Combine Pages: on one side the files whose pages are laid out, beside them the
/// thumbnails of them all, to move, rotate, delete and insert pages, and on the other side a large
/// preview of the page chosen among them. On the Mac it is a window of
/// its own (`OrganizePagesWindow`), so that files can be combined with no document open; on iOS a
/// sheet. Where there is no room for both sides (iPhone), the files and the pages are parts to
/// switch between, without the preview.
struct OrganizePagesDialog: View {
    @Bindable var session: OrganizePagesSession
    /// The open documents offered to add.
    let openDocuments: () -> [OpenDocumentChoice]
    /// Closes the window or sheet, told where the pages were saved.
    let done: (URL) -> Void

    private enum Part: String, CaseIterable, Identifiable {
        case pages = "Pages"
        case files = "Files"
        var id: Self { self }
    }

    @State private var part: Part = .pages
    @State private var isChoosingFiles = false
    @State private var isEmptyPagesDropTarget = false
    /// The file chosen in the list.
    @State private var chosenFile: UUID?
    /// The file the person is asked about before it is replaced.
    @State private var fileToReplace: OrganizePagesSession.ReplaceableFile?
    #if os(iOS)
    /// The new PDF, waiting for the place it is saved in.
    @State private var fileToSave: ExportedFile?
    @State private var canUndo = false
    @State private var canRedo = false
    @State private var isConfirmingClose = false
    /// The width of the sheet.
    @State private var width: CGFloat = 0
    @Environment(\.dismiss) private var dismiss
    #endif

    /// Whether the files and the pages fit side by side.
    private var isWide: Bool {
        #if os(iOS)
        width >= 700
        #else
        true
        #endif
    }

    var body: some View {
        frame
            .overlay { if session.isReading || session.isSaving { ProgressView() } }
            .choosesFiles(isPresented: $isChoosingFiles) { session.add(files: $0) }
            #if os(iOS)
            .background {
                Color.clear.fileExporter(isPresented: Binding(presenting: $fileToSave), document: fileToSave,
                                         contentType: .pdf, defaultFilename: fileToSave?.name) { result in
                    fileToSave = nil
                    switch result {
                    case let .success(url):
                        session.markKept()
                        done(url)
                    case let .failure(error):
                        session.notice = error.localizedDescription
                    }
                }
            }
            #endif
            // The file panels of the thumbnails' own tools and menu.
            .modifier(PageFilePanels(model: session.model, isOnTop: true))
            .noticeAlert("Organize & Combine Pages", message: $session.notice)
            .background { Color.clear.noticeAlert("Page Edit Failed", message: Bindable(session.model).editFailure) }
            .background {
                Color.clear.alert(Text("Replace “\(fileToReplace?.name ?? "")”?"), isPresented: Binding(presenting: $fileToReplace),
                                  presenting: fileToReplace) { file in
                    Button("Replace", role: .destructive) {
                        Task { if await session.replace(file) { done(file.url) } }
                    }
                    Button("Cancel", role: .cancel) {}
                } message: { file in
                    if file.isProtected {
                        Text("The file gets the pages laid out here, and what was in it is lost. It will no longer be protected by its password and permissions.")
                    } else {
                        Text("The file gets the pages laid out here, and what was in it is lost.")
                    }
                }
            }
    }

    // MARK: Layout

    @ViewBuilder
    private var frame: some View {
        #if os(macOS)
        content.frame(minWidth: 940, minHeight: 480)
        #else
        content
            .toolbar {
                // The Mac has them in the Edit menu.
                ToolbarItemGroup(placement: .primaryAction) {
                    Button("Undo", systemImage: "arrow.uturn.backward") { session.undoManager.undo() }.disabled(!canUndo)
                    Button("Redo", systemImage: "arrow.uturn.forward") { session.undoManager.redo() }.disabled(!canRedo)
                }
            }
            .filesDialogSheet("Organize & Combine Pages", width: $width) {
                if session.hasUnkeptChanges { isConfirmingClose = true } else { dismiss() }
            }
            .modifier(UndoAvailability(undoManager: session.undoManager, canUndo: $canUndo, canRedo: $canRedo))
            .background {
                Color.clear.alert("Close Without Saving the Pages?", isPresented: $isConfirmingClose) {
                    Button("Close Without Saving", role: .destructive) { dismiss() }
                    Button("Cancel", role: .cancel) {}
                } message: {
                    Text("What was done here is lost. The files and the document stay as they are.")
                }
            }
        #endif
    }

    private var content: some View {
        VStack(spacing: 0) {
            if isWide {
                HStack(spacing: 0) {
                    files.frame(width: 250)
                    Divider()
                    pagesAndPreview
                }
            } else {
                Picker("View", selection: $part) {
                    ForEach(Part.allCases) { Text(LocalizedStringKey($0.rawValue)).tag($0) }
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .padding(10)
                switch part {
                case .pages: pages
                case .files: files
                }
            }
            Divider()
            footer
        }
    }

    // MARK: Files

    private var files: some View {
        FileListPane(rows: session.listedFiles.map { .init(id: $0.id, name: $0.name, pageCount: $0.pageCount) }, chosen: $chosenFile,
                     openFiles: { openDocuments().filter { !session.lists($0) } }, addOpenFile: { session.add($0) },
                     chooseFiles: { isChoosingFiles = true }, addDropped: { session.add(files: $0) }, move: session.moveFiles) { id in
            session.listedFiles.first { $0.id == id }.map(session.remove)
        }
        // Shows where the pages of the file begin.
        .onChange(of: chosenFile) { _, chosen in
            guard let file = session.listedFiles.first(where: { $0.id == chosen }) else { return }
            session.model.goToPage(index: file.firstPageIndex)
        }
    }

    // MARK: Pages

    /// The pages with the preview of the chosen one beside them, where there are pages and room.
    @ViewBuilder
    private var pagesAndPreview: some View {
        #if os(macOS)
        if session.hasPages {
            // The line between them can be dragged.
            HSplitView {
                pages.frame(minWidth: 320, maxWidth: .infinity, maxHeight: .infinity)
                    .layoutPriority(1)
                // It starts at its least width, the rest being for the pages.
                PagePreview(model: session.model).frame(minWidth: 360, maxWidth: .infinity, maxHeight: .infinity)
            }
        } else {
            pages
        }
        #else
        pages
        if session.hasPages, width >= 900 {
            Divider()
            PagePreview(model: session.model).frame(width: (width - 250) * 0.45)
        }
        #endif
    }

    @ViewBuilder
    private var pages: some View {
        if session.hasPages {
            ThumbnailList(model: session.model, isPageGrid: true, dropFiles: { session.add(files: $0, inGap: $1) })
        } else {
            ContentUnavailableView {
                Label("No Pages", systemImage: "doc.on.doc")
            } description: {
                Text("Add the PDFs and images whose pages you want to put in order, or drop them here.")
            } actions: {
                Button("Choose File…") { isChoosingFiles = true }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .contentShape(.rect)
            .takesDroppedFiles(isTargeted: $isEmptyPagesDropTarget) { session.add(files: $0) }
        }
    }

    // MARK: What becomes of the pages

    private var footer: some View {
        // On an iPhone the buttons do not fit beside one another in every language.
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 12) {
                Spacer(minLength: 0)
                doneButtons
            }
            VStack(spacing: 10) { doneButtons }
        }
        .padding(12)
    }

    @ViewBuilder
    private var doneButtons: some View {
        Group {
            replaceButton
            Button("Save As…") { saveAsNewFile() }
                .buttonStyle(.borderedProminent)
                .disabled(!session.hasPages)
        }
        .disabled(session.isSaving)
    }

    /// Asks before it replaces the one file, or has one of several chosen first.
    @ViewBuilder
    private var replaceButton: some View {
        let files = session.replaceableFiles
        if files.count > 1 {
            Menu("Replace") {
                ForEach(files) { file in
                    Button { fileToReplace = file } label: { Text(verbatim: file.name) }
                }
            }
            .fixedSize()
        } else {
            Button("Replace…") { fileToReplace = files.first }
                .disabled(files.isEmpty)
        }
    }

    private func saveAsNewFile() {
        guard let file = session.newPDF() else { return }
        #if os(macOS)
        Task {
            guard let url = await FilesDialogWindow.placeToSave(file) else { return }
            if await session.save(file.data, to: url) { done(url) }
        }
        #else
        fileToSave = file
        #endif
    }
}

/// The page chosen among the thumbnails, as large as the room beside them allows.
private struct PagePreview: View {
    let model: ViewerModel
    @State private var picture: Image?
    @State private var size: CGSize = .zero

    var body: some View {
        VStack(spacing: 8) {
            // Takes all the room, whatever the shape of the page.
            Color.clear
                .overlay { picture?.resizable().scaledToFit().shadow(radius: 1) }
                .onGeometryChange(for: CGSize.self) { $0.size } action: { size = $0 }
            Text("\(model.currentPageIndex + 1) of \(model.pageCount)")
                .font(.caption)
                .monospacedDigit()
                .foregroundStyle(.secondary)
        }
        .padding(16)
        // Drawn again for another page, after an edit such as a rotation, and for a larger size.
        .task(id: [model.currentPageIndex, model.revision, Int(drawnSize.width), Int(drawnSize.height)]) {
            // Going through the pages with a key held down draws only the one it stops at.
            if picture != nil { try? await Task.sleep(for: .milliseconds(60)) }
            guard !Task.isCancelled, drawnSize != .zero else { return }
            picture = model.document.page(at: model.currentPageIndex)?.picture(within: drawnSize)
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text("Page Preview"))
        .accessibilityValue(Text("\(model.currentPageIndex + 1) of \(model.pageCount)"))
        .accessibilityAddTraits(.isImage)
    }

    /// The size the picture is drawn for, in steps, so that dragging the edge of the pane does not
    /// draw the page again at each point.
    private var drawnSize: CGSize {
        CGSize(width: (size.width / 200).rounded(.up) * 200, height: (size.height / 200).rounded(.up) * 200)
    }
}

/// The Organize & Combine Pages command, shared by the toolbar, the Page menu and the iOS page menu.
struct OrganizePagesButton: View {
    /// The document it starts with; on the Mac it opens without one as well.
    let model: ViewerModel?

    var body: some View {
        #if os(macOS)
        Button("Organize & Combine Pages…", systemImage: "square.grid.2x2") { OrganizePagesWindow.show(for: model) }
        #else
        Button("Organize & Combine Pages…", systemImage: "square.grid.2x2") { model?.isOrganizingPages = true }
            .disabled(model == nil || model?.isLocked == true)
        #endif
    }
}

#if os(macOS)
/// Organize & Combine Pages in the app's one window for such work.
@MainActor
enum OrganizePagesWindow {
    /// Brings the window up with the document of the window in front.
    static func show(for model: ViewerModel?) {
        let session = show()
        model.flatMap(OpenDocumentChoice.of)?.choose { session.add($0) }
    }

    /// Brings the window up with files of the Lounge.
    static func show(for files: [OpenedFile]) {
        let session = show()
        Task { await session.add(files) }
    }

    private static func show() -> OrganizePagesSession {
        let session = OrganizePagesSession()
        FilesDialogWindow.show(String(localized: "Organize & Combine Pages"), undoManager: session.undoManager,
                               mayClose: { mayClose($0, session) }) { close in
            OrganizePagesDialog(session: session, openDocuments: OpenDocumentChoice.all) { savedURL in
                close()
                // A window that has the file open goes on showing what it showed.
                if NSDocumentController.shared.document(for: savedURL) == nil { MacAppDelegate.openDocument(at: savedURL) }
            }
        }
        return session
    }

    private static func mayClose(_ window: NSWindow, _ session: OrganizePagesSession) -> Bool {
        guard session.hasUnkeptChanges else { return true }
        let alert = NSAlert()
        alert.messageText = String(localized: "Close Without Saving the Pages?")
        alert.informativeText = String(localized: "What was done here is lost. The files and the document stay as they are.")
        alert.addButton(withTitle: String(localized: "Cancel"))
        alert.addButton(withTitle: String(localized: "Close Without Saving")).hasDestructiveAction = true
        alert.beginSheetModal(for: window) { answer in
            if answer == .alertSecondButtonReturn { window.close() }
        }
        return false
    }
}
#else
/// Organize & Combine Pages as a sheet, of the document screen or of the Lounge. Keeps the session
/// for as long as it is up.
struct OrganizePagesSheet: View {
    /// The document of the screen, unless files of the Lounge are combined.
    private let model: ViewerModel?
    private let files: [OpenedFile]
    /// Told where the pages were saved, before the sheet goes away.
    private let saved: (URL) -> Void
    @State private var session = OrganizePagesSession()
    @State private var isFilled = false
    @Environment(\.dismiss) private var dismiss

    init(model: ViewerModel) {
        (self.model, files, saved) = (model, [], { _ in })
    }

    init(files: [OpenedFile], saved: @escaping (URL) -> Void) {
        (model, self.files, self.saved) = (nil, files, saved)
    }

    var body: some View {
        OrganizePagesDialog(session: session, openDocuments: { model.map { [OpenDocumentChoice.of($0)] } ?? [] }) { savedURL in
            saved(savedURL)
            dismiss()
        }
        .task {
            guard !isFilled else { return }
            isFilled = true
            if let model { OpenDocumentChoice.of(model).choose { session.add($0) } } else { await session.add(files) }
        }
    }
}
#endif
