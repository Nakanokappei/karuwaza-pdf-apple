import PDFKit
import SwiftUI
import UniformTypeIdentifiers

/// Organize & Combine Pages: on one side the files whose pages are laid out, on the other the
/// thumbnails of them all, to move, rotate, delete and insert pages. On the Mac it is a window of
/// its own (`OrganizePagesWindow`), so that files can be combined with no document open; on iOS a
/// sheet. Where there is no room for both sides (iPhone), they are parts to switch between.
struct OrganizePagesDialog: View {
    @Bindable var session: OrganizePagesSession
    /// The open documents offered to add.
    let openDocuments: () -> [OpenDocumentChoice]
    /// Closes the window or sheet, told where a new PDF was saved, or nil after applying the pages.
    let done: (URL?) -> Void

    private enum Part: String, CaseIterable, Identifiable {
        case pages = "Pages"
        case files = "Files"
        var id: Self { self }
    }

    @State private var part: Part = .pages
    @State private var isChoosingFiles = false
    @State private var isListDropTarget = false
    @State private var isEmptyPagesDropTarget = false
    /// The file chosen in the list.
    @State private var chosenFile: UUID?
    /// The new PDF, waiting for the save panel.
    @State private var fileToSave: ExportedFile?
    #if os(iOS)
    @State private var canUndo = false
    @State private var canRedo = false
    @State private var isConfirmingClose = false
    /// The width of the sheet, which counts as compact on an iPad however wide it is.
    @State private var width: CGFloat = 0
    @Environment(\.dismiss) private var dismiss
    #endif

    private var isWide: Bool {
        #if os(iOS)
        width >= 700
        #else
        true
        #endif
    }

    var body: some View {
        frame
            .overlay { if session.isReading { ProgressView() } }
            .background {
                Color.clear.fileImporter(isPresented: $isChoosingFiles, allowedContentTypes: [.pdf, .image],
                                         allowsMultipleSelection: true) { result in
                    if case let .success(urls) = result { session.add(files: urls) }
                }
            }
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
            // The file panels of the thumbnails' own tools and menu.
            .modifier(PageFilePanels(model: session.model, isOnTop: true))
            .noticeAlert("Organize & Combine Pages", message: $session.notice)
            .background { Color.clear.noticeAlert("Page Edit Failed", message: Bindable(session.model).editFailure) }
            .background {
                Color.clear.alert("Change to Editing?", isPresented: $session.isAskingToEdit) {
                    Button("Change and Apply") { if session.applyInEditing() { done(nil) } }
                    Button("Cancel", role: .cancel) {}
                } message: {
                    Text("Pages can be applied to the document only in Editing.")
                }
            }
    }

    // MARK: Layout

    @ViewBuilder
    private var frame: some View {
        #if os(macOS)
        content.frame(minWidth: 760, minHeight: 480)
        #else
        NavigationStack {
            content
                .navigationTitle("Organize & Combine Pages")
                .navigationBarTitleDisplayMode(.inline)
                // The document window's back button leaks into the sheet and does nothing there.
                .navigationBarBackButtonHidden()
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) {
                        Button("Close", systemImage: "xmark") {
                            if session.hasUnkeptChanges { isConfirmingClose = true } else { dismiss() }
                        }
                        .labelStyle(SheetButtonLabelStyle())
                    }
                    // The Mac has them in the Edit menu.
                    ToolbarItemGroup(placement: .primaryAction) {
                        Button("Undo", systemImage: "arrow.uturn.backward") { session.undoManager.undo() }.disabled(!canUndo)
                        Button("Redo", systemImage: "arrow.uturn.forward") { session.undoManager.redo() }.disabled(!canRedo)
                    }
                }
        }
        .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { width = $0 }
        // As large as an iPad's screen allows, for the files and the pages side by side.
        .loungeSheetSize()
        // A drag that moves a page must not pull the sheet down.
        .interactiveDismissDisabled()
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
                    pages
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
        VStack(spacing: 0) {
            List(selection: $chosenFile) {
                ForEach(session.listedFiles) { file in
                    row(of: file)
                }
                .onMove { session.moveFiles(from: $0, to: $1) }
            }
            // Shows where the pages of the file begin.
            .onChange(of: chosenFile) { _, chosen in
                guard let file = session.listedFiles.first(where: { $0.id == chosen }) else { return }
                session.model.goToPage(index: file.firstPageIndex)
            }
            #if os(iOS)
            // Shows the handles to drag by.
            .environment(\.editMode, .constant(.active))
            #endif
            Divider()
            addMenu
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(10)
        }
        .takesDroppedFiles(isTargeted: $isListDropTarget) { session.add(files: $0) }
    }

    private func row(of file: OrganizePagesSession.ListedFile) -> some View {
        HStack(spacing: 8) {
            Image(systemName: file.isTarget ? "doc.text.fill" : "doc")
                .foregroundStyle(.secondary)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                Text(verbatim: file.name)
                    .lineLimit(2)
                    .truncationMode(.middle)
                Group {
                    if file.isTarget { Text("Open Document, \(file.pageCount) Pages") } else { Text("\(file.pageCount) Pages") }
                }
                .font(.caption)
                .foregroundStyle(.secondary)
            }
            Spacer(minLength: 0)
            Button("Remove from List", systemImage: "minus.circle") { session.remove(file) }
                .labelStyle(.iconOnly)
                .buttonStyle(.borderless)
                .help(Text("Remove from List"))
        }
        .help(Text(verbatim: file.name))
        // Also without dragging: for the keyboard and VoiceOver.
        .contextMenu { moveButtons(file) }
        .accessibilityActions { moveButtons(file) }
    }

    @ViewBuilder
    private func moveButtons(_ file: OrganizePagesSession.ListedFile) -> some View {
        let count = session.listedFiles.count
        let index = session.listedFiles.firstIndex(of: file) ?? 0
        Button("Move Up") { session.moveFiles(from: [index], to: index - 1) }.disabled(index == 0)
        Button("Move Down") { session.moveFiles(from: [index], to: index + 2) }.disabled(index + 1 >= count)
    }

    private var addMenu: some View {
        Menu("Add", systemImage: "plus") {
            Button("Choose File…") { isChoosingFiles = true }
            let choices = openDocuments()
            if !choices.isEmpty {
                Section("Open Documents") {
                    ForEach(choices) { choice in
                        Button(choice.name) { choice.choose { session.add($0) } }
                    }
                }
            }
        }
        .fixedSize()
    }

    // MARK: Pages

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
        Button("Save as New PDF…") { fileToSave = session.newPDF() }
            .disabled(!session.hasPages)
        if let name = session.targetName {
            Button("Apply to Document") { if session.applyToDocument() { done(nil) } }
                .buttonStyle(.borderedProminent)
                .disabled(!session.hasUnkeptChanges)
                .help(Text("Gives “\(name)” these pages. Undo in its window takes it back."))
        }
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
/// The one window of Organize & Combine Pages.
@MainActor
enum OrganizePagesWindow {
    private static var window: NSWindow?
    private static var session = OrganizePagesSession()
    private static let delegate = Delegate()

    /// Brings the window up with the document of the window in front. What is being done in it
    /// already stays, unless nothing would be lost.
    static func show(for model: ViewerModel?) {
        let choice = model.flatMap(OpenDocumentChoice.of)
        if !isOpen || (choice != nil && !session.hasUnkeptChanges) {
            begin()
            choice?.choose { [session] in session.add($0) }
        }
        window?.makeKeyAndOrderFront(nil)
    }

    /// Brings the window up with files of the Lounge, after the pages that are being worked on, if any.
    static func show(for files: [OpenedFile]) {
        if !isOpen || !session.hasUnkeptChanges { begin() }
        window?.makeKeyAndOrderFront(nil)
        Task { [session] in await session.add(files) }
    }

    private static var isOpen: Bool { window.map { $0.isVisible || $0.isMiniaturized } ?? false }

    /// Starts anew, in the window that is open or in one of its own.
    private static func begin() {
        let wasOpen = isOpen
        session = OrganizePagesSession()
        let window = window ?? makeWindow()
        let size = window.contentView?.frame.size
        window.contentViewController = NSHostingController(rootView: OrganizePagesDialog(session: session, openDocuments: OpenDocumentChoice.all) { savedURL in
            window.close()
            if let savedURL { MacAppDelegate.openDocument(at: savedURL) }
        })
        if wasOpen, let size {
            window.setContentSize(size)
        } else {
            window.setContentSize(CGSize(width: 1000, height: 680))
            window.center()
        }
        self.window = window
    }

    private static func makeWindow() -> NSWindow {
        let window = NSWindow(contentRect: .zero, styleMask: [.titled, .closable, .resizable, .miniaturizable],
                              backing: .buffered, defer: true)
        window.title = String(localized: "Organize & Combine Pages")
        window.isReleasedWhenClosed = false
        // It has nothing to come back to after the app was quit.
        window.isRestorable = false
        window.delegate = delegate
        return window
    }

    private final class Delegate: NSObject, NSWindowDelegate {
        /// Edit › Undo and Redo act on the pages laid out here.
        func windowWillReturnUndoManager(_ window: NSWindow) -> UndoManager? { session.undoManager }

        /// The menus would otherwise act on the document of the window behind this one.
        func windowDidBecomeMain(_ notification: Notification) {
            KeyDocumentWindow.shared.model = nil
            KeyDocumentWindow.shared.loungeSearch = nil
        }

        func windowShouldClose(_ sender: NSWindow) -> Bool {
            guard session.hasUnkeptChanges else { return true }
            let alert = NSAlert()
            alert.messageText = String(localized: "Close Without Saving the Pages?")
            alert.informativeText = String(localized: "What was done here is lost. The files and the document stay as they are.")
            alert.addButton(withTitle: String(localized: "Cancel"))
            alert.addButton(withTitle: String(localized: "Close Without Saving")).hasDestructiveAction = true
            alert.beginSheetModal(for: sender) { answer in
                if answer == .alertSecondButtonReturn { sender.close() }
            }
            return false
        }

        /// Lets go of the pages and the documents they came from.
        func windowWillClose(_ notification: Notification) {
            session = OrganizePagesSession()
            OrganizePagesWindow.window?.contentViewController = nil
        }
    }
}
#else
/// Organize & Combine Pages as a sheet, of the document screen or of the Lounge. Keeps the session
/// for as long as it is up.
struct OrganizePagesSheet: View {
    /// The document of the screen, unless files of the Lounge are combined.
    private let model: ViewerModel?
    private let files: [OpenedFile]
    /// Told where a new PDF was saved, before the sheet goes away.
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
            if let savedURL { saved(savedURL) }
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
