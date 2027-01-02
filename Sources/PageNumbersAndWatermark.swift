import CoreText
import PDFKit
import SwiftUI

/// What Page Numbers & Watermark adds to each page.
enum PageNumbersAndWatermarkKind: String, CaseIterable, Identifiable {
    case pageNumbers
    /// One line of text at the top (header) or bottom (footer) of the page.
    case headerFooter
    /// Large, faint text across the middle of the page, at an angle.
    case watermark

    var id: Self { self }

    var title: LocalizedStringKey {
        switch self {
        case .pageNumbers: "Page Numbers"
        case .headerFooter: "Header & Footer"
        case .watermark: "Watermark"
        }
    }

    /// The title of the progress while the text is added.
    var progressTitle: LocalizedStringKey {
        switch self {
        case .pageNumbers: "Adding Page Numbers"
        case .headerFooter: "Adding Header & Footer"
        case .watermark: "Adding Watermark"
        }
    }

    /// The name of the undo step.
    var actionName: String {
        switch self {
        case .pageNumbers: String(localized: "Add Page Numbers")
        case .headerFooter: String(localized: "Add Header & Footer")
        case .watermark: String(localized: "Add Watermark")
        }
    }
}

/// How a page number is written; N is the number of pages in the document.
enum PageNumberFormat: String, CaseIterable, Identifiable {
    /// "1"
    case number
    /// "1 / N"
    case numberOfTotal
    /// "- 1 -"
    case dashed

    var id: Self { self }

    /// The page number as written on the page; pages count from 1.
    func text(pageNumber: Int, pageCount: Int) -> String {
        switch self {
        case .number: "\(pageNumber)"
        case .numberOfTotal: "\(pageNumber) / \(pageCount)"
        case .dashed: "- \(pageNumber) -"
        }
    }
}

/// Where page numbers and headers or footers go on the page as it is shown.
enum PageTextPosition: String, CaseIterable, Identifiable {
    case topLeft, topCenter, topRight, bottomLeft, bottomCenter, bottomRight

    var id: Self { self }

    var title: LocalizedStringKey {
        switch self {
        case .topLeft: "Top Left"
        case .topCenter: "Top Center"
        case .topRight: "Top Right"
        case .bottomLeft: "Bottom Left"
        case .bottomCenter: "Bottom Center"
        case .bottomRight: "Bottom Right"
        }
    }

    var isTop: Bool { [.topLeft, .topCenter, .topRight].contains(self) }
}

/// Which pages get the text.
enum PagesToMark: String, CaseIterable, Identifiable {
    case allPages
    /// The pages picked in the thumbnails; offered only when there are any.
    case selectedPages
    /// Ranges typed as in Split File, such as "2-10".
    case pageRanges

    var id: Self { self }

    var title: LocalizedStringKey {
        switch self {
        case .allPages: "All Pages"
        case .selectedPages: "Selected Pages"
        case .pageRanges: "Page Ranges"
        }
    }
}

/// What Page Numbers & Watermark is asked to do, set in its sheet.
struct PageNumbersAndWatermarkOptions: Identifiable {
    let id = UUID()
    var kind: PageNumbersAndWatermarkKind = .pageNumbers
    var pages: PagesToMark = .allPages
    /// The ranges typed for Page Ranges.
    var pageRanges = ""
    var format: PageNumberFormat = .numberOfTotal
    var position: PageTextPosition = .bottomCenter
    /// The text of a header, footer or watermark.
    var text = ""
    var fontSize: CGFloat = 12
    var color = CGColor(gray: 0, alpha: 1)
    /// 0...1, applied on top of the colour.
    var opacity: Double = 1
    /// The watermark's angle in degrees, counterclockwise from the page's bottom edge.
    var angle: Double = 45

    /// Fresh settings for a kind, keeping the pages chosen. A watermark starts large, grey and
    /// faint; a header starts at the top.
    func reset(to kind: PageNumbersAndWatermarkKind) -> Self {
        var options = Self(kind: kind, pages: pages, pageRanges: pageRanges, text: text)
        switch kind {
        case .pageNumbers: break
        case .headerFooter: options.position = .topCenter
        case .watermark:
            options.fontSize = 60
            options.color = CGColor(gray: 0.5, alpha: 1)
            options.opacity = 0.3
        }
        return options
    }

    /// The text to write on a page, or nil when there is nothing to write.
    func text(pageNumber: Int, pageCount: Int) -> String? {
        // Page numbers need no typing; a header or watermark without text has nothing to add.
        if kind == .pageNumbers { return format.text(pageNumber: pageNumber, pageCount: pageCount) }
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }
}

/// Draws the text of Page Numbers & Watermark onto a page being redrawn.
enum PageNumbersAndWatermark {
    /// The gap between a header or footer and the edge of the page as shown, in points (about 1 cm).
    static let margin: CGFloat = 28

    /// Writes the text onto the page in the context, placed as the page is shown (turned and
    /// cropped), over whatever was drawn before. The text is real text, so it can be found and copied.
    @MainActor
    static func draw(_ text: String, with options: PageNumbersAndWatermarkOptions, on page: PDFPage, in context: CGContext) {
        let shown = PageRedraw.shownSize(of: page)
        let font = options.kind == .watermark
            ? PageFont.heavy(size: options.fontSize)
            : PageFont.regular(size: options.fontSize)
        let line = CTLineCreateWithAttributedString(NSAttributedString(string: text, attributes: [
            .init(kCTFontAttributeName as String): font,
            .init(kCTForegroundColorAttributeName as String): options.color,
        ]))
        var ascent: CGFloat = 0, descent: CGFloat = 0
        let width = CTLineGetTypographicBounds(line, &ascent, &descent, nil)

        context.saveGState()
        context.concatenate(PageRedraw.shownSpace(of: page))
        context.setAlpha(options.opacity)
        // A watermark is centred and turned about the middle of the page; the others sit in a corner or
        // the middle of the top or bottom edge, inside the margin.
        if options.kind == .watermark {
            context.translateBy(x: shown.width / 2, y: shown.height / 2)
            context.rotate(by: options.angle * .pi / 180)
            context.textPosition = CGPoint(x: -width / 2, y: (descent - ascent) / 2)
        } else {
            let x: CGFloat = switch options.position {
            case .topLeft, .bottomLeft: margin
            case .topCenter, .bottomCenter: (shown.width - width) / 2
            case .topRight, .bottomRight: shown.width - margin - width
            }
            let y = options.position.isTop ? shown.height - margin - ascent : margin + descent
            context.textPosition = CGPoint(x: x, y: y)
        }
        CTLineDraw(line, context)
        context.restoreGState()
    }
}

extension ViewerModel {
    /// True when Page Numbers & Watermark can be used: where the document can be changed and has pages.
    var canAddPageNumbersAndWatermark: Bool {
        canEditDocument && pageCount > 0
    }

    /// Opens the sheet of Page Numbers & Watermark, on the picked pages when there are any.
    func requestPageNumbersAndWatermark() {
        // The text goes in by swapping pages, so a document that forbids page changes is turned
        // down before the sheet is filled in, as Black Out is.
        guard !isLocked, pageCount > 0, permitsChangingPages() else { return }
        endFormFieldTyping()
        pageNumbersAndWatermarkOptions = PageNumbersAndWatermarkOptions(
            pages: selectedPageIndices.isEmpty ? .allPages : .selectedPages)
    }

    /// The pages the options ask for (zero-based, in page order), or why typed ranges cannot be used.
    func pageIndices(for options: PageNumbersAndWatermarkOptions) -> Result<[Int], PageRangeError> {
        switch options.pages {
        case .allPages:
            return .success(Array(0..<pageCount))
        case .selectedPages:
            return .success(pageIndicesForActions)
        case .pageRanges:
            // Read as Split File reads them, so both understand the same ranges.
            do {
                let runs = try SplitFile.parsePageRanges(options.pageRanges, pageCount: pageCount)
                return .success(runs.flatMap { $0 }.sorted())
            } catch {
                return .failure(error)
            }
        }
    }

    /// Redraws the pages the options ask for with the text written on them, as one undo step,
    /// and closes the sheet. Pages are redrawn rather than given annotations, so other apps show
    /// and print the text at its opacity and angle, and it cannot be moved or deleted as a comment.
    /// The pages are drawn a page at a time, so the window keeps answering; `onProgress` is told
    /// how many are done. Cancelling the task leaves the document and the undo stack as they
    /// were and the sheet open.
    func addPageNumbersAndWatermark(_ options: PageNumbersAndWatermarkOptions,
                                    onProgress: (PageProgress) -> Void = { _ in }) async {
        guard canAddPageNumbersAndWatermark, case let .success(indices) = pageIndices(for: options) else { return }
        let total = pageCount
        // Pages with nothing to write (a header left empty) are not redrawn.
        let texts = Dictionary(indices.compactMap { index -> (Int, String)? in
            options.text(pageNumber: index + 1, pageCount: total).map { (index, $0) }
        }, uniquingKeysWith: { first, _ in first })
        guard !texts.isEmpty else { return }
        let pages = texts.keys.sorted().compactMap { document.page(at: $0) }
        var progress = PageProgress(finishedPages: 0, totalPages: pages.count)
        onProgress(progress)
        let sources = await PageRedraw.sources(for: pages, in: document)
        let redrawn = await PageRedraw.redraw(sources, onPageDrawn: {
            progress.finishedPages += 1
            onProgress(progress)
        }, drawing: { source, context in
            // The original content as it is, then the text over it.
            source.draw(in: context)
            let index = document.index(for: source.page)
            if let text = texts[index] {
                PageNumbersAndWatermark.draw(text, with: options, on: source.page, in: context)
            }
        })
        // Cancelled: nothing has changed, and the sheet stays for another try or Cancel.
        guard !Task.isCancelled else { return }
        pageNumbersAndWatermarkOptions = nil
        guard let redrawn else {
            editFailure = String(localized: "The text could not be added to the pages.")
            return
        }
        replacePages(redrawn, for: sources.map(\.page), actionName: options.kind.actionName)
    }
}

/// The sheet of Page Numbers & Watermark: what to add, to which pages, and how it looks.
struct PageNumbersAndWatermarkSheet: View {
    let model: ViewerModel
    @State private var options: PageNumbersAndWatermarkOptions
    @AppStorage(TextSizeUnit.key) private var textSizeUnit = TextSizeUnit.points
    /// How far adding has got, while it runs.
    @State private var progress: PageProgress?
    /// Adding the text, kept so Cancel can stop it.
    @State private var adding: Task<Void, Never>?

    init(model: ViewerModel, options: PageNumbersAndWatermarkOptions) {
        self.model = model
        _options = State(initialValue: options)
    }

    var body: some View {
        let pages = model.pageIndices(for: options)
        SheetFrame("Page Numbers & Watermark", confirm: "Add", minimumSize: CGSize(width: 400, height: 420),
                   isConfirmDisabled: !isUsable(pages) || adding != nil, isCancelDisabled: adding != nil,
                   onConfirm: add) {
            Form {
                Picker("Add", selection: Binding(get: { options.kind }, set: { options = options.reset(to: $0) })) {
                    ForEach(PageNumbersAndWatermarkKind.allCases) { Text($0.title).tag($0) }
                }
                Section {
                    Picker("Pages", selection: $options.pages) {
                        // Selected Pages means something only when pages are picked.
                        ForEach(PagesToMark.allCases.filter { $0 != .selectedPages || !model.selectedPageIndices.isEmpty }) {
                            Text($0.title).tag($0)
                        }
                    }
                    if options.pages == .pageRanges {
                        TextField("Page Ranges", text: $options.pageRanges, prompt: Text(verbatim: "1-3, 5"))
                            .pageRangesInput()
                        if case let .failure(error) = pages {
                            PageRangeMessage(error: error, typed: options.pageRanges)
                        }
                    }
                }
                Section {
                    // Page numbers are counted; the other kinds write what is typed.
                    if options.kind == .pageNumbers {
                        Picker("Format", selection: $options.format) {
                            ForEach(PageNumberFormat.allCases) { format in
                                Text(verbatim: format.text(pageNumber: 1, pageCount: model.pageCount)).tag(format)
                            }
                        }
                    } else {
                        TextField("Text", text: $options.text, prompt: Text(options.kind == .watermark ? "CONFIDENTIAL" : "Text"))
                    }
                    // A watermark sits in the middle at an angle; the others at an edge.
                    if options.kind == .watermark {
                        LabeledContent("Angle") {
                            // Side by side: on iOS the value would otherwise wrap under the slider.
                            HStack {
                                Slider(value: $options.angle, in: -90...90, step: 15)
                                Text(verbatim: "\(Int(options.angle))°").monospacedDigit().frame(minWidth: 44, alignment: .trailing)
                            }
                        }
                    } else {
                        Picker("Position", selection: $options.position) {
                            ForEach(PageTextPosition.allCases) { Text($0.title).tag($0) }
                        }
                    }
                }
                Section {
                    UnitStepper(title: "Font Size: \(textSizeUnit.description(ofPoints: options.fontSize))",
                                value: Binding(get: { Double(options.fontSize) }, set: { options.fontSize = $0 }),
                                step: 2 * Double(textSizeUnit.points), range: 6...200)
                    ColorPicker("Color", selection: $options.color, supportsOpacity: false)
                    LabeledContent("Opacity") {
                        HStack {
                            Slider(value: $options.opacity, in: 0.1...1, step: 0.1)
                            Text(verbatim: "\(Int((options.opacity * 100).rounded()))%").monospacedDigit()
                                .frame(minWidth: 44, alignment: .trailing)
                        }
                    }
                }
            }
            .formStyle(.grouped)
            // The settings cannot change under the pages being drawn.
            .disabled(adding != nil)
            .overlay {
                if let progress {
                    PageProgressView(title: options.kind.progressTitle, progress: progress) { adding?.cancel() }
                }
            }
        }
        // Only the progress's Cancel stops adding; a swipe would leave it running unseen.
        .interactiveDismissDisabled(adding != nil)
        // The window closing, or the sheet stepping aside, stops adding with nothing changed.
        .onDisappear { adding?.cancel() }
    }

    /// Adds the text with its progress over the sheet. The model closes the sheet when done; a
    /// cancelled add leaves the sheet as it was.
    private func add() {
        adding = Task {
            await model.addPageNumbersAndWatermark(options) { progress = $0 }
            progress = nil
            adding = nil
        }
    }

    /// Add is offered only when there are pages to add to and something to write on them.
    private func isUsable(_ pages: Result<[Int], PageRangeError>) -> Bool {
        guard case let .success(indices) = pages, let first = indices.first else { return false }
        return options.text(pageNumber: first + 1, pageCount: model.pageCount) != nil
    }
}

/// The Page Numbers & Watermark command, shared by the File menu and the iOS page menu.
struct PageNumbersAndWatermarkButton: View {
    let model: ViewerModel

    var body: some View {
        Button("Page Numbers & Watermark…", systemImage: "number.square") { model.requestPageNumbersAndWatermark() }
            .disabled(!model.canAddPageNumbersAndWatermark)
    }
}

/// Adds Page Numbers & Watermark to the File menu of the focused window, after the export items.
struct PageNumbersAndWatermarkCommands: Commands {
    @MenuViewerModel private var model

    var body: some Commands {
        CommandGroup(after: .importExport) {
            // Without a focused document there are no pages to add to.
            if let model {
                PageNumbersAndWatermarkButton(model: model)
            } else {
                Button("Page Numbers & Watermark…") {}.disabled(true)
            }
        }
    }
}
