import PDFKit
import SwiftUI

/// Compress PDF: on one side the files, beside them how they are compressed, and on the other side the
/// pages, to compare before and after. On the Mac it is a window (`FilesDialogWindow`), on iOS a sheet. Where
/// there is no room for all (iPhone), they are parts to switch between.
struct CompressPDFDialog: View {
    @Bindable var session: CompressPDFSession
    /// The open documents offered to add.
    let openDocuments: () -> [OpenDocumentChoice]
    /// Closes the window or sheet, told where one new file was saved.
    let done: (URL?) -> Void

    private enum Part: String, CaseIterable, Identifiable {
        case files = "Files"
        case settings = "Settings"
        case page = "Page"
        var id: Self { self }
    }

    private enum Version: String, CaseIterable, Identifiable {
        case before = "Before"
        case after = "After"
        var id: Self { self }
    }

    @State private var part: Part = .settings
    @State private var version: Version = .after
    @State private var isChoosingFiles = false
    @State private var isDropTarget = false
    @State private var isConfirmingReplace = false
    @State private var isChoosingImages = false
    /// The new files, waiting for the place they are saved in.
    @State private var filesToSave: [ExportedFile] = []
    /// The chosen file as it was.
    @State private var original: PDFDocument?
    #if os(iOS)
    /// One new file, waiting for its place and name.
    @State private var fileToSave: ExportedFile?
    /// The width of the sheet.
    @State private var width: CGFloat = 0
    #endif

    private var isWide: Bool {
        #if os(iOS)
        width >= 700
        #else
        true
        #endif
    }

    /// Whether the files have room beside the settings, rather than above them.
    private var hasRoomForFiles: Bool {
        #if os(iOS)
        width >= 940
        #else
        true
        #endif
    }

    var body: some View {
        frame
            .overlay {
                if let progress = session.progress {
                    PageProgressView(title: "Compressing", progress: progress, detail: session.compressedName, cancel: session.cancelCompressing)
                } else if session.isSaving {
                    ProgressView()
                }
            }
            .sheet(isPresented: $isChoosingImages) { DiscardImagesSheet(session: session) }
            .choosesFiles(isPresented: $isChoosingFiles) { session.add(files: $0) }
            .task(id: session.chosenID) {
                original = nil
                guard let source = session.source, let made = await session.original(of: source), !Task.isCancelled else { return }
                original = made.document
            }
            // Shows what was made of the settings.
            .onChange(of: session.outcomes.isEmpty) { _, isEmpty in if !isEmpty { version = .after } }
            .onDisappear { session.cancelCompressing() }
            .background {
                Color.clear.fileExporter(isPresented: Binding(get: { !filesToSave.isEmpty }, set: { if !$0 { filesToSave = [] } }),
                                         documents: filesToSave, contentType: .pdf) { result in
                    filesToSave = []
                    switch result {
                    case .success: done(nil)
                    case let .failure(error): session.notice = error.localizedDescription
                    }
                }
            }
            #if os(iOS)
            .background {
                Color.clear.fileExporter(isPresented: Binding(presenting: $fileToSave), document: fileToSave,
                                         contentType: .pdf, defaultFilename: fileToSave?.name) { result in
                    fileToSave = nil
                    switch result {
                    case let .success(url): done(url)
                    case let .failure(error): session.notice = error.localizedDescription
                    }
                }
            }
            #endif
            .noticeAlert("Compress PDF", message: $session.notice)
            .background {
                let files = session.replaceableFiles
                Color.clear.alert(files.count == 1 ? Text("Replace “\(files[0].url.lastPathComponent)”?") : Text("Replace \(files.count) Files?"),
                                  isPresented: $isConfirmingReplace) {
                    Button("Replace", role: .destructive) {
                        Task { if await session.save(files) { done(nil) } }
                    }
                    Button("Cancel", role: .cancel) {}
                } message: {
                    Text("The compressed version takes the place of the file. What was taken out of it cannot be brought back.")
                }
            }
    }

    // MARK: Layout

    @ViewBuilder
    private var frame: some View {
        #if os(macOS)
        content.frame(minWidth: 960, minHeight: 520)
        #else
        content.filesDialogSheet("Compress PDF", width: $width) { done(nil) }
        #endif
    }

    private var content: some View {
        VStack(spacing: 0) {
            if isWide {
                HStack(spacing: 0) {
                    if hasRoomForFiles {
                        files.frame(width: 260)
                        Divider()
                    }
                    VStack(spacing: 0) {
                        if !hasRoomForFiles {
                            files.frame(height: 260)
                            Divider()
                        }
                        settings
                    }
                    .frame(width: 320)
                    Divider()
                    pages
                        .takesDroppedFiles(isTargeted: $isDropTarget) { session.add(files: $0) }
                }
            } else {
                Picker("View", selection: $part) {
                    ForEach(Part.allCases) { Text(LocalizedStringKey($0.rawValue)).tag($0) }
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .padding(10)
                switch part {
                case .files: files
                case .settings: settings
                case .page: pages
                }
            }
            Divider()
            footer
        }
    }

    // MARK: Files

    private var files: some View {
        FileListPane(rows: session.sources.map { .init(id: $0.id, name: $0.name, pageCount: $0.pageCount, detail: session.sizes(of: $0.id)) },
                     session: session, openDocuments: openDocuments, isChoosingFiles: $isChoosingFiles)
    }

    // MARK: Settings

    private var settings: some View {
        Form {
            Section {
                Picker("Resolution", selection: $session.settings.resolutionPpi) {
                    Text("Unchanged").tag(Int?.none)
                    ForEach(CompressionSettings.resolutionsPpi, id: \.self) { Text("\($0) ppi").tag(Int?.some($0)) }
                }
                Toggle("Convert PNG and the Like to JPEG", isOn: $session.settings.convertsToJPEG)
                Picker("JPEG Quality", selection: $session.settings.jpegQuality) {
                    ForEach(CompressionSettings.JPEGQuality.allCases) { Text(LocalizedStringKey($0.rawValue)).tag($0) }
                }
            } header: {
                Text("Images")
            } footer: {
                if let ppi = session.settings.resolutionPpi {
                    Text("Images above \(Int(Double(ppi) * CompressionSettings.excess)) ppi are reduced. An image is changed only where that makes it smaller.")
                } else {
                    Text("An image is changed only where that makes it smaller.")
                }
            }
            Section {
                LabeledContent("Images") {
                    Button(session.settings.discardedImages.isEmpty ? "Choose…" : "\(session.settings.discardedImages.count) Chosen…") { isChoosingImages = true }
                        .disabled(session.sources.isEmpty)
                }
                Toggle("Annotations", isOn: $session.settings.discardsAnnotations)
                Toggle("Bookmarks", isOn: $session.settings.discardsBookmarks)
                Toggle("Document Info", isOn: $session.settings.discardsDocumentInfo)
            } header: {
                Text("Discard")
            } footer: {
                Text("Always discarded: unused and duplicate objects, embedded thumbnails, attached files, scripts, accessibility tags, layers and the private data of other apps.")
            }
            if session.hasSignedFiles {
                Section {
                    Label("The digital signature in a file is no longer valid once it is compressed.", systemImage: "exclamationmark.triangle")
                }
            }
        }
        .formStyle(.grouped)
    }

    // MARK: Pages

    /// The version shown; before anything was made there is only one.
    private var shownDocument: PDFDocument? {
        let after = session.chosenID.flatMap { session.outcomes[$0]?.compressed?.document }
        return version == .after ? after ?? original : original
    }

    private var pages: some View {
        VStack(spacing: 0) {
            if session.sources.isEmpty {
                ContentUnavailableView {
                    Label("No Files", systemImage: "arrow.down.right.and.arrow.up.left")
                } description: {
                    Text("Add the PDFs you want to make smaller, or drop them here.")
                } actions: {
                    Button("Choose File…") { isChoosingFiles = true }
                }
            } else {
                if session.chosenID.flatMap({ session.outcomes[$0]?.compressed }) != nil {
                    Picker("Version", selection: $version) {
                        ForEach(Version.allCases) { Text(LocalizedStringKey($0.rawValue)).tag($0) }
                    }
                    .pickerStyle(.segmented)
                    .labelsHidden()
                    .fixedSize()
                    .padding(10)
                }
                if let shownDocument {
                    ComparedPages(document: shownDocument)
                } else {
                    ProgressView().frame(maxWidth: .infinity, maxHeight: .infinity)
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    // MARK: What becomes of the files

    private var footer: some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 12) {
                Spacer(minLength: 0)
                buttons
            }
            VStack(spacing: 10) { buttons }
        }
        .padding(12)
    }

    /// The next step stands out: first compressing, then saving.
    @ViewBuilder
    private var buttons: some View {
        let files = session.compressedFiles
        Group {
            if session.canCompress {
                Button("Compress") { session.compress() }.buttonStyle(.borderedProminent).keyboardShortcut(.defaultAction)
            } else {
                Button("Compress") {}.disabled(true)
            }
            Button("Replace…") { isConfirmingReplace = true }.disabled(session.replaceableFiles.isEmpty)
            if files.isEmpty || session.canCompress {
                Button("Save As…") { saveAsNew(files) }.disabled(files.isEmpty)
            } else {
                Button("Save As…") { saveAsNew(files) }.buttonStyle(.borderedProminent)
            }
        }
        .disabled(session.isSaving || session.compressing != nil)
    }

    /// One is given a name, several are put into a folder.
    private func saveAsNew(_ files: [ExportedFile]) {
        guard files.count == 1, let file = files.first else { return filesToSave = files }
        #if os(macOS)
        Task {
            guard let url = await FilesDialogWindow.placeToSave(file) else { return }
            if await session.save([(url, file.data)]) { done(url) }
        }
        #else
        fileToSave = file
        #endif
    }
}

/// The pages of a file, to look at closely. Another version of the file is shown at the same place and size.
private struct ComparedPages {
    let document: PDFDocument

    @MainActor
    private func makeView() -> PDFView {
        let view = PDFView()
        view.autoScales = true
        // Links are not followed and forms not filled in here.
        view.isInMarkupMode = true
        return view
    }

    /// Not within SwiftUI's update: a view that takes another document gives up the keyboard, which SwiftUI
    /// would have to follow in the midst of it. On iOS the app then never comes out of it.
    @MainActor
    private func update(_ view: PDFView) {
        Task { show(in: view) }
    }

    @MainActor
    private func show(in view: PDFView) {
        guard view.document !== document else { return }
        let place = view.currentDestination, scale = view.autoScales ? nil : view.scaleFactor
        let pageIndex = place?.page.flatMap { view.document?.index(for: $0) }
        view.document = document
        if let scale { view.scaleFactor = scale }
        guard let place, let pageIndex, let page = document.page(at: pageIndex) else { return }
        view.go(to: PDFDestination(page: page, at: place.point))
    }
}

#if os(macOS)
extension ComparedPages: NSViewRepresentable {
    func makeNSView(context: Context) -> PDFView { makeView() }
    func updateNSView(_ view: PDFView, context: Context) { update(view) }
}
#else
extension ComparedPages: UIViewRepresentable {
    func makeUIView(context: Context) -> PDFView { makeView() }
    func updateUIView(_ view: PDFView, context: Context) { update(view) }
}
#endif

/// The Compress PDF command, shared by the toolbar, the File menu and the iOS page menu.
struct CompressPDFButton: View {
    /// The document it starts with; on the Mac it opens without one as well.
    let model: ViewerModel?

    var body: some View {
        #if os(macOS)
        Button("Compress PDF…", systemImage: "arrow.down.right.and.arrow.up.left") { show() }
        #else
        Button("Compress PDF…", systemImage: "arrow.down.right.and.arrow.up.left") { model?.isCompressing = true }
            .disabled(model == nil || model?.isLocked == true)
        #endif
    }

    #if os(macOS)
    private func show() {
        let session = CompressPDFSession()
        FilesDialogWindow.show(String(localized: "Compress PDF")) { close in
            CompressPDFDialog(session: session, openDocuments: OpenDocumentChoice.all) { savedURL in
                close()
                // A window that has the file open goes on showing what it showed.
                if let savedURL, NSDocumentController.shared.document(for: savedURL) == nil { MacAppDelegate.openDocument(at: savedURL) }
            }
            // Only once it is there: a protected document is refused, and an alert that is up from the start is not shown.
            .task { if session.sources.isEmpty { model.flatMap(OpenDocumentChoice.of)?.choose { session.add(SourceFile($0)) } } }
        }
    }
    #endif
}

#if os(iOS)
/// Compress PDF as a sheet of the document screen. Keeps the session for as long as it is up.
struct CompressPDFSheet: View {
    let model: ViewerModel
    @State private var session = CompressPDFSession()
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        CompressPDFDialog(session: session, openDocuments: { [OpenDocumentChoice.of(model)] }) { _ in dismiss() }
            .task { if session.sources.isEmpty { OpenDocumentChoice.of(model).choose { session.add(SourceFile($0)) } } }
    }
}
#endif
