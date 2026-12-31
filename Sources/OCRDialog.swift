import PDFKit
import SwiftUI
import UniformTypeIdentifiers

/// The OCR dialog: on one side the files to read and how, on the other the page, to mark areas on,
/// and the text read. On the Mac it is a window of its own (`OCRWindow`), so that a file can be
/// read with no document open; on iOS a sheet. Where there is no room for both sides (iPhone),
/// the files and the settings are parts to switch to like the other two.
struct OCRDialog: View {
    @Bindable var session: OCRSession
    /// The open documents offered to add.
    let openDocuments: () -> [OpenDocumentChoice]

    private enum Part: String, CaseIterable, Identifiable {
        case files = "Files"
        case settings = "Settings"
        case page = "Page"
        case text = "Text"
        var id: Self { self }
    }

    @State private var part: Part = .settings
    @State private var isChoosingFiles = false
    @State private var isDropTarget = false
    /// What Save or Embed Text in PDF made, waiting for the save panel.
    @State private var fileToSave: ExportedFile?
    /// The PDFs of several files, waiting for the folder they are saved in.
    @State private var filesToSave: [ExportedFile] = []
    /// What there is to tell besides, once the panel is gone.
    @State private var noticeAfterSaving: String?
    #if os(iOS)
    /// The width of the sheet.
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
                    PageProgressView(title: "Reading Text", progress: progress, cancel: session.cancelReading)
                }
            }
            .task(id: session.previewKey) { await session.updatePreview() }
            // What was read is shown as soon as it is there.
            .onChange(of: session.lastReading) { part = .text }
            .onDisappear { session.cancelReading() }
            .choosesFiles(isPresented: $isChoosingFiles) { session.add(files: $0) }
            .background {
                Color.clear.fileExporter(isPresented: Binding(presenting: $fileToSave), document: fileToSave,
                                         contentType: fileToSave?.contentType ?? .plainText,
                                         defaultFilename: fileToSave?.name) { result in
                    fileToSave = nil
                    tellAfterSaving(result.map { _ in })
                }
            }
            .background {
                Color.clear.fileExporter(isPresented: Binding(get: { !filesToSave.isEmpty }, set: { if !$0 { filesToSave = [] } }),
                                         documents: filesToSave, contentType: .pdf) { result in
                    filesToSave = []
                    tellAfterSaving(result.map { _ in })
                }
            }
            .noticeAlert("OCR", message: $session.notice)
            .background {
                Color.clear.alert("Change to Editing?", isPresented: $session.isAskingToEdit) {
                    Button("Change and Embed") { save(session.embedTextInEditing()) }
                    Button("Cancel", role: .cancel) {}
                } message: {
                    Text("Text can be embedded in the document only in Editing.")
                }
            }
    }

    // MARK: Layout

    @ViewBuilder
    private var frame: some View {
        #if os(macOS)
        content.frame(minWidth: 960, minHeight: 520)
        #else
        content
            .toolbar { ToolbarItem(placement: .confirmationAction) { readButton } }
            .filesDialogSheet("OCR", width: $width) { dismiss() }
        #endif
    }

    @ViewBuilder
    private var content: some View {
        if isWide {
            HStack(spacing: 0) {
                if hasRoomForFiles {
                    files.frame(width: 240)
                    Divider()
                }
                VStack(spacing: 0) {
                    if !hasRoomForFiles {
                        files.frame(height: 260)
                        Divider()
                    }
                    settings
                    #if os(macOS)
                    HStack {
                        Spacer()
                        readButton
                    }
                    .padding()
                    #endif
                }
                .frame(width: 320)
                Divider()
                VStack(spacing: 0) {
                    partPicker([.page, .text])
                    if part == .text { text } else { page }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .takesDroppedFiles(isTargeted: $isDropTarget, isEnabled: session.reading == nil) { session.add(files: $0) }
            }
        } else {
            VStack(spacing: 0) {
                partPicker(Part.allCases)
                switch part {
                case .files: files
                case .settings: settings
                case .page: page
                case .text: text
                }
            }
        }
    }

    private func partPicker(_ parts: [Part]) -> some View {
        // With room for both sides the settings are always there, and the page is shown at first.
        Picker("View", selection: Binding(get: { parts.contains(part) ? part : .page }, set: { part = $0 })) {
            ForEach(parts) { Text(LocalizedStringKey($0.rawValue)).tag($0) }
        }
        .pickerStyle(.segmented)
        .labelsHidden()
        .padding(10)
    }

    private var readButton: some View {
        Button("Read Text") { session.read() }
            .keyboardShortcut(.defaultAction)
            .disabled(!session.canRead)
    }

    // MARK: Files

    private var files: some View {
        FileListPane(rows: session.sources.map { .init(id: $0.id, name: $0.name, pageCount: $0.pageCount) },
                     session: session, openDocuments: openDocuments, isChoosingFiles: $isChoosingFiles)
            .disabled(session.reading != nil)
    }

    // MARK: Settings

    private var settings: some View {
        Form {
            Section {
                Picker("Pages", selection: $session.pages) {
                    ForEach(OCRPages.allCases) { Text(LocalizedStringKey($0.rawValue)).tag($0) }
                }
                if session.pages == .pageRanges {
                    TextField("Page Ranges", text: $session.pageRanges, prompt: Text(verbatim: "1-3, 5"))
                        .pageRangesInput()
                    if case let .failure(error) = session.pageIndices {
                        PageRangeMessage(error: error, typed: session.pageRanges)
                    }
                }
            } footer: {
                if session.sources.count > 1 {
                    if session.pages == .allPages { Text("Every file in the list is read.") } else { Text("Only the file chosen in the list is read.") }
                }
            }
            Section {
                Picker("Primary Language", selection: $session.primaryLanguage) {
                    ForEach(languageChoices, id: \.self) { Text(verbatim: Self.name(ofLanguage: $0)).tag($0) }
                }
                LabeledContent("Other Languages") {
                    Menu(otherLanguagesTitle) {
                        ForEach(languageChoices.filter { $0 != session.primaryLanguage }, id: \.self) { language in
                            Toggle(isOn: Binding(get: { session.otherLanguages.contains(language) }, set: { isOn in
                                if isOn { session.otherLanguages.insert(language) } else { session.otherLanguages.remove(language) }
                            })) { Text(verbatim: Self.name(ofLanguage: language)) }
                        }
                    }
                }
            }
            Section("Straighten Before Reading") {
                Toggle("Skew", isOn: $session.straightening.correctsSkew)
                Toggle("Direction", isOn: $session.straightening.correctsDirection)
                Toggle("Perspective", isOn: $session.straightening.correctsPerspective)
                Toggle("Curvature", isOn: $session.straightening.correctsCurvature)
            }
        }
        .formStyle(.grouped)
    }

    /// The languages by name, in the order of the person's own language.
    private var languageChoices: [String] {
        OCRReading.supportedLanguages.sorted {
            Self.name(ofLanguage: $0).localizedStandardCompare(Self.name(ofLanguage: $1)) == .orderedAscending
        }
    }

    private static func name(ofLanguage identifier: String) -> String {
        Locale.current.localizedString(forIdentifier: identifier) ?? identifier
    }

    private var otherLanguagesTitle: String {
        let names = languageChoices.filter { session.otherLanguages.contains($0) && $0 != session.primaryLanguage }
            .map(Self.name(ofLanguage:))
        return names.isEmpty ? String(localized: "None") : names.formatted(.list(type: .and, width: .narrow))
    }

    // MARK: Page

    private var page: some View {
        VStack(spacing: 0) {
            if session.source == nil {
                ContentUnavailableView("Nothing to Read Yet", systemImage: "text.viewfinder",
                                       description: Text("Choose a PDF or images, or drop them here."))
            } else if session.pageCount == 0 {
                ContentUnavailableView("No Pages", systemImage: "doc")
            } else {
                HStack {
                    Picker("Read Area As", selection: $session.areaKind) {
                        ForEach(OCRAreaKind.allCases) { Text($0.title).tag($0) }
                    }
                    .pickerStyle(.segmented)
                    .fixedSize()
                    Spacer()
                    Button("Previous Page", systemImage: "chevron.left") { session.showPage(at: session.shownPageIndex - 1) }
                        .disabled(session.shownPageIndex == 0)
                    Text("\(session.shownPageIndex + 1) of \(session.pageCount)").monospacedDigit()
                    Button("Next Page", systemImage: "chevron.right") { session.showPage(at: session.shownPageIndex + 1) }
                        .disabled(session.shownPageIndex + 1 >= session.pageCount)
                }
                .labelStyle(.iconOnly)
                .padding(.horizontal, 10)
                if let preview = session.preview {
                    OCRAreaCanvas(session: session, picture: preview.picture.image, areas: session.areas(on: preview.page))
                        .padding(10)
                } else {
                    ProgressView().frame(maxWidth: .infinity, maxHeight: .infinity)
                }
                Text("Drag over the page to mark an area to read. A page without areas is read whole.")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .padding([.horizontal, .bottom], 10)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    // MARK: Text

    private var text: some View {
        VStack(spacing: 0) {
            Picker("Format", selection: $session.format) {
                ForEach(OCRTextFormat.allCases) { Text(LocalizedStringKey($0.rawValue)).tag($0) }
            }
            .pickerStyle(.segmented)
            .fixedSize()
            if session.hasText {
                ScrollView {
                    // Page by page, so that a long document is laid out only where it is looked at.
                    LazyVStack(alignment: .leading, spacing: 16) {
                        ForEach(session.readPages) { page in
                            VStack(alignment: .leading, spacing: 6) {
                                HStack {
                                    if session.sources.count > 1 {
                                        Text(verbatim: session.sources.first { $0.id == page.sourceID }?.name ?? "").lineLimit(1)
                                    }
                                    Text("Page \(page.index + 1)")
                                }
                                .font(.caption)
                                .foregroundStyle(.secondary)
                                Text(verbatim: session.format.text(of: page.content.blocks))
                                    .font(session.format == .markdown ? .body.monospaced() : .body)
                                    .textSelection(.enabled)
                                    .frame(maxWidth: .infinity, alignment: .leading)
                            }
                        }
                    }
                    .padding()
                }
            } else {
                ContentUnavailableView("No Text Read Yet", systemImage: "text.viewfinder")
            }
            Divider()
            // On an iPhone the three do not fit beside one another in every language.
            ViewThatFits(in: .horizontal) {
                HStack { textButtons }
                VStack { textButtons }
            }
            .disabled(!session.hasText)
            .padding(10)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    @ViewBuilder
    private var textButtons: some View {
        Button("Copy Text", systemImage: "doc.on.doc") { copy(session.text) }
        Button("Save Text…", systemImage: "square.and.arrow.down") { fileToSave = session.textFile }
        Button("Embed Text in PDF", systemImage: "doc.viewfinder") { save(session.embedText()) }
    }

    /// Shows the panel for the PDFs made: one is given a name, several are put into a folder.
    private func save(_ files: [ExportedFile]) {
        guard !files.isEmpty else { return }
        (noticeAfterSaving, session.notice) = (session.notice, nil)
        if files.count == 1 { fileToSave = files.first } else { filesToSave = files }
    }

    private func tellAfterSaving(_ result: Result<Void, any Error>) {
        if case let .failure(error) = result { session.notice = error.localizedDescription } else { session.notice = noticeAfterSaving }
        noticeAfterSaving = nil
    }

    private func copy(_ text: String) {
        #if os(macOS)
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
        #else
        UIPasteboard.general.string = text
        #endif
    }
}

extension OCRAreaKind {
    var title: LocalizedStringKey { LocalizedStringKey(rawValue) }

    var color: Color {
        switch self {
        case .text: .blue
        case .list: .green
        case .table: .orange
        }
    }
}

/// The straightened page with the areas marked on it, numbered in the order they are read. A drag
/// marks a new one; the button in an area's corner takes it away.
private struct OCRAreaCanvas: View {
    let session: OCRSession
    let picture: CGImage
    let areas: [OCRArea]
    /// The drag in progress, in view coordinates.
    @State private var dragged: CGRect?

    var body: some View {
        Image(decorative: picture, scale: 1)
            .resizable()
            .aspectRatio(contentMode: .fit)
            .border(.separator)
            .overlay {
                GeometryReader { geometry in
                    ForEach(Array(areas.enumerated()), id: \.element.id) { index, area in
                        mark(area, number: index + 1, in: place(area.box, in: geometry.size))
                    }
                    if let dragged {
                        Rectangle().path(in: dragged)
                            .stroke(session.areaKind.color, style: StrokeStyle(lineWidth: 1.5, dash: [5, 3]))
                    }
                }
            }
            .contentShape(.rect)
            .gesture(marking)
            .accessibilityElement(children: .contain)
            .accessibilityLabel("Page")
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background { sizeReader }
    }

    /// The size the picture is drawn at, which the drag is measured in.
    @State private var available: CGSize = .zero
    private var sizeReader: some View {
        Color.clear.onGeometryChange(for: CGSize.self) { $0.size } action: { available = $0 }
    }
    private var drawnSize: CGSize {
        let scale = min(available.width / CGFloat(picture.width), available.height / CGFloat(picture.height))
        return CGSize(width: CGFloat(picture.width) * scale, height: CGFloat(picture.height) * scale)
    }

    private var marking: some Gesture {
        DragGesture(minimumDistance: 4)
            .onChanged { drag in
                dragged = CGRect(from: drag.startLocation, to: drag.location)
            }
            .onEnded { _ in
                defer { dragged = nil }
                guard let dragged, drawnSize.width > 0, drawnSize.height > 0 else { return }
                // The view counts from the top, the area from the bottom.
                session.mark(CGRect(x: dragged.minX / drawnSize.width, y: 1 - dragged.maxY / drawnSize.height,
                                    width: dragged.width / drawnSize.width, height: dragged.height / drawnSize.height))
            }
    }

    private func place(_ box: CGRect, in size: CGSize) -> CGRect {
        CGRect(x: box.minX * size.width, y: (1 - box.maxY) * size.height,
               width: box.width * size.width, height: box.height * size.height)
    }

    private func mark(_ area: OCRArea, number: Int, in place: CGRect) -> some View {
        Rectangle()
            .fill(area.kind.color.opacity(0.12))
            .border(area.kind.color, width: 1.5)
            .overlay(alignment: .topLeading) {
                HStack(spacing: 2) {
                    Text(verbatim: "\(number)")
                    Text(area.kind.title)
                    Button("Remove Area", systemImage: "xmark.circle.fill") { session.remove(area) }
                        .labelStyle(.iconOnly)
                        .buttonStyle(.plain)
                }
                .font(.caption)
                .foregroundStyle(.white)
                .padding(.horizontal, 4)
                .padding(.vertical, 2)
                .background(area.kind.color)
                .fixedSize()
                // The tag stands on the frame, so that it does not hide the words being chosen;
                // only at the top edge of the page is there no room for that.
                .alignmentGuide(.top) { place.minY < $0.height ? $0[.top] : $0[.bottom] }
            }
            .frame(width: place.width, height: place.height)
            .offset(x: place.minX, y: place.minY)
    }
}

/// The OCR command, shared by the Edit menu and the iOS page menu.
struct OCRButton: View {
    /// The document the dialog starts with; on the Mac it opens without one as well.
    let model: ViewerModel?

    var body: some View {
        #if os(macOS)
        Button("OCR…", systemImage: "text.viewfinder") { OCRWindow.show(for: model) }
        #else
        Button("OCR…", systemImage: "text.viewfinder") { model?.isShowingOCR = true }
            .disabled(model == nil || model?.isLocked == true)
        #endif
    }
}

#if os(macOS)
/// The OCR dialog in the app's one window for such work.
@MainActor
enum OCRWindow {
    /// Brings the dialog up with the document of the window in front.
    static func show(for model: ViewerModel?) {
        let session = OCRSession()
        FilesDialogWindow.show(String(localized: "OCR")) { _ in
            OCRDialog(session: session, openDocuments: OpenDocumentChoice.all)
        }
        model.flatMap(OpenDocumentChoice.of)?.choose { session.add(SourceFile($0)) }
    }
}
#else
/// The OCR dialog as a sheet of the document screen. Keeps the session for as long as it is up.
struct OCRSheet: View {
    let model: ViewerModel
    @State private var session: OCRSession

    init(model: ViewerModel) {
        self.model = model
        _session = State(initialValue: OCRSession(source: SourceFile(open: model)))
    }

    var body: some View {
        OCRDialog(session: session) { [OpenDocumentChoice.of(model)] }
    }
}
#endif
