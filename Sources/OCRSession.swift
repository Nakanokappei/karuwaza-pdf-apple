import PDFKit
import SwiftUI
import UniformTypeIdentifiers

/// What the OCR dialog reads: a document that is open, or a file of its own.
@MainActor
struct OCRSource {
    /// The name shown, and given to files made from it, without the extension.
    let name: String
    let document: PDFDocument
    /// The window's model of an open document, which the text is embedded through as an undo step.
    var model: ViewerModel?
    /// Whether that model is still the one its window shows. A document can be closed or read
    /// again from its file while the dialog is open on the Mac, and embedding would go nowhere.
    var isStillOpen: () -> Bool = { true }

    /// The document of a window.
    init(open model: ViewerModel, name: String? = nil, isStillOpen: @escaping () -> Bool = { true }) {
        self.name = name ?? model.documentName
        document = model.document
        self.model = model
        self.isStillOpen = isStillOpen
    }

    init(_ open: OpenDocument) {
        self.init(open: open.model, name: open.name, isStillOpen: open.isStillOpen)
    }

    /// Why files cannot be read.
    enum Failure: LocalizedError {
        case unreadable(fileNames: [String])
        case locked(fileName: String)
        /// Several files are pages of one document only when they are all images.
        case severalPDFs

        var errorDescription: String? {
            switch self {
            case let .unreadable(names):
                String(localized: "These files could not be read as PDFs or images: \(names.joined(separator: ", "))")
            case let .locked(name):
                String(localized: "\(name) is locked with a password. Open it, enter the password, and choose it here as an open document.")
            case .severalPDFs:
                String(localized: "Choose one PDF, or one or more images.")
            }
        }
    }

    /// One PDF, or images that become the pages of a document in their order.
    init(files: [(name: String, data: Data)]) throws(Failure) {
        name = ((files.first?.name ?? "") as NSString).deletingPathExtension
        // PDFs first: ImageIO would also open a PDF, as a picture of its first page alone.
        let pdfs = files.compactMap { file in PDFDocument(data: file.data).map { (file.name, $0) } }
        if let (pdfName, pdf) = pdfs.first {
            guard files.count == 1 else { throw .severalPDFs }
            guard !pdf.isLocked else { throw .locked(fileName: pdfName) }
            document = pdf
            return
        }
        let images = files.map { NewPages.pageImages(from: $0.data) }
        let unreadable = zip(files, images).filter { $1.isEmpty }.map(\.0.name)
        guard unreadable.isEmpty, let made = NewPages.pages(from: images.flatMap { $0 }) else {
            throw .unreadable(fileNames: unreadable.isEmpty ? files.map(\.name) : unreadable)
        }
        document = made.holder
    }
}

/// Which pages the OCR dialog reads.
enum OCRPages: String, CaseIterable, Identifiable {
    /// The page the dialog shows, which for an open document is at first the one its window shows.
    case currentPage = "Current Page"
    case allPages = "All Pages"
    case pageRanges = "Page Ranges"

    var id: Self { self }
}

/// The state of the OCR dialog: what to read and how, and what was read.
@MainActor
@Observable
final class OCRSession {
    // MARK: What to read

    private(set) var source: OCRSource?
    var pages: OCRPages = .allPages
    /// The ranges typed for Page Ranges, such as "1-3, 4-8".
    var pageRanges = ""
    /// Changing it gives the pages another shape, so areas marked on them no longer fit.
    var straightening = Straightening() {
        didSet {
            guard straightening != oldValue else { return }
            areas = [:]
            preview = nil
        }
    }
    /// The language read best; kept for the next time.
    var primaryLanguage: String {
        didSet { UserDefaults.standard.set(primaryLanguage, forKey: Self.primaryLanguageKey) }
    }
    /// The further languages on the pages; kept as well.
    var otherLanguages: Set<String> {
        didSet { UserDefaults.standard.set(otherLanguages.sorted(), forKey: Self.otherLanguagesKey) }
    }

    /// The areas marked, by page. A page without any is read whole.
    private(set) var areas: [ObjectIdentifier: [OCRArea]] = [:]
    /// What the next area marked is for.
    var areaKind: OCRAreaKind = .text

    // MARK: The page shown

    private(set) var shownPageIndex = 0
    /// The page shown, straightened, as areas are marked on it. Nil while it is being made.
    private(set) var preview: (page: PDFPage, picture: StraightenedPicture)?

    // MARK: What was read

    /// One page that was read.
    struct ReadPage: Identifiable {
        let id = UUID()
        let page: PDFPage
        /// Its place in the document when it was read, counted from 0.
        let index: Int
        let content: OCRPage
    }

    private(set) var progress: PageProgress?
    @ObservationIgnored private(set) var reading: Task<Void, Never>?
    private(set) var readPages: [ReadPage] = []
    var format: OCRTextFormat = .plainText
    /// Something the person has to be told, shown in an alert.
    var notice: String?
    /// True while the person is asked whether to change to Editing to embed the text.
    var isAskingToEdit = false

    private static let primaryLanguageKey = "OCRPrimaryLanguage"
    private static let otherLanguagesKey = "OCROtherLanguages"

    init(source: OCRSource? = nil) {
        let supported = OCRReading.supportedLanguages
        // At first the languages the person has set for the system, and English, which is on many pages.
        let preferred = Self.supportedLanguages(among: Locale.preferredLanguages, supported: supported)
        let primary = UserDefaults.standard.string(forKey: Self.primaryLanguageKey)
            .flatMap { supported.contains($0) ? $0 : nil } ?? preferred.first ?? "en-US"
        primaryLanguage = primary
        otherLanguages = Set(UserDefaults.standard.stringArray(forKey: Self.otherLanguagesKey)?.filter(supported.contains)
                             ?? (preferred + ["en-US"]).filter { $0 != primary })
        if let source { use(source) }
    }

    /// Those of the person's languages Vision reads, as Vision names them. The person's have a
    /// region ("ja-US"), so only language and script count.
    static func supportedLanguages(among preferred: [String], supported: [String]) -> [String] {
        func key(_ identifier: String) -> String {
            let language = Locale.Language(identifier: Locale.Language(identifier: identifier).maximalIdentifier)
            return "\(language.languageCode?.identifier ?? "")-\(language.script?.identifier ?? "")"
        }
        return preferred.compactMap { language in supported.first { key($0) == key(language) } }
    }

    /// The languages for Vision, the primary one first.
    var languages: [String] {
        [primaryLanguage] + OCRReading.supportedLanguages.filter { otherLanguages.contains($0) && $0 != primaryLanguage }
    }

    // MARK: Choosing what to read

    /// Takes up another document or file; what was marked and read belonged to the one before.
    func use(_ source: OCRSource) {
        reading?.cancel()
        self.source = source
        (areas, readPages, preview, pageRanges) = ([:], [], nil, "")
        pages = source.model == nil ? .allPages : .currentPage
        shownPageIndex = source.model?.currentPageIndex ?? 0
    }

    /// Takes up files chosen or dropped, or says why they cannot be read.
    func use(files: [(name: String, data: Data)]) {
        guard !files.isEmpty else { return }
        do {
            use(try OCRSource(files: files))
        } catch {
            notice = error.localizedDescription
        }
    }

    func use(files urls: [URL]) {
        use(files: urls.map(\.namedContents))
    }

    var pageCount: Int { source.map { $0.model?.pageCount ?? $0.document.pageCount } ?? 0 }

    /// The pages to read, counted from 0, or why the typed ranges cannot be used.
    var pageIndices: Result<[Int], PageRangeError> {
        switch pages {
        case .currentPage: return .success([min(shownPageIndex, max(pageCount - 1, 0))])
        case .allPages: return .success(Array(0..<pageCount))
        case .pageRanges:
            do {
                return .success(try SplitFile.parsePageRanges(pageRanges, pageCount: pageCount).flatMap { Array($0) })
            } catch {
                return .failure(error)
            }
        }
    }

    var canRead: Bool {
        guard reading == nil, pageCount > 0, case let .success(indices) = pageIndices else { return false }
        return !indices.isEmpty
    }

    // MARK: The page shown and its areas

    func showPage(at index: Int) {
        guard (0..<pageCount).contains(index), index != shownPageIndex else { return }
        shownPageIndex = index
        preview = nil
    }

    var shownPage: PDFPage? { source?.document.page(at: min(shownPageIndex, max(pageCount - 1, 0))) }

    /// Makes the picture of the page shown. Run again by the dialog whenever `previewKey` changes.
    func updatePreview() async {
        guard let page = shownPage, preview?.page !== page,
              let picture = await straightenedPicture(of: page), !Task.isCancelled else { return }
        preview = (page, picture)
    }

    /// Changes when another picture has to be shown.
    var previewKey: [AnyHashable] {
        [shownPage.map { AnyHashable(ObjectIdentifier($0)) } ?? AnyHashable(0), straightening.correctsDirection,
         straightening.correctsPerspective, straightening.correctsSkew, straightening.correctsCurvature]
    }

    /// The page as OCR reads it. Finer than Recognize Text's picture, for small print, with a
    /// limit for the size of large sheets.
    private func straightenedPicture(of page: PDFPage) async -> StraightenedPicture? {
        // Drawing the page uses PDFKit, so it stays on the main thread; the rest runs apart.
        guard let picture = TextRecognition.picture(of: page, resolution: 300, longestSidePx: 4000) else { return nil }
        let (straightening, languages) = (straightening, languages)
        return await Task.detached(priority: .userInitiated) {
            PageStraightening.straighten(picture, straightening, languages: languages)
        }.value
    }

    func areas(on page: PDFPage) -> [OCRArea] { areas[ObjectIdentifier(page)] ?? [] }

    /// Marks an area of the page shown. One too small to hold a letter is a slip of the hand.
    func mark(_ box: CGRect) {
        guard let page = preview?.page else { return }
        let box = box.intersection(CGRect(x: 0, y: 0, width: 1, height: 1))
        guard box.width > 0.01, box.height > 0.005 else { return }
        areas[ObjectIdentifier(page), default: []].append(OCRArea(box: box, kind: areaKind))
    }

    func remove(_ area: OCRArea) {
        guard let page = preview?.page else { return }
        areas[ObjectIdentifier(page)]?.removeAll { $0.id == area.id }
    }

    // MARK: Reading

    /// Reads the pages one after another. Cancel keeps the ones read before it out, as well as
    /// what was read the time before: nothing has changed then.
    func read() {
        guard canRead, let source, case let .success(indices) = pageIndices else { return }
        let pages = indices.compactMap { index in source.document.page(at: index).map { (index, $0) } }
        progress = PageProgress(finishedPages: 0, totalPages: pages.count)
        reading = Task {
            defer { (reading, progress) = (nil, nil) }
            var readPages: [ReadPage] = []
            var failure: (any Error)?
            for (index, page) in pages {
                // The picture shown is the one the areas were marked on, and need not be made again.
                let picture = if let preview, preview.page === page { Optional(preview.picture) } else { await straightenedPicture(of: page) }
                guard !Task.isCancelled else { return }
                let (areas, languages) = (areas(on: page), languages)
                do {
                    guard let picture else { throw CocoaError(.fileReadUnknown) }
                    let content = try await Task.detached(priority: .userInitiated) {
                        try await OCRReading.read(picture, areas: areas, languages: languages)
                    }.value
                    readPages.append(ReadPage(page: page, index: index, content: content))
                } catch {
                    failure = error
                }
                guard !Task.isCancelled else { return }
                progress?.finishedPages += 1
            }
            // A page that failed is told about, and does not take the others with it.
            if let failure {
                notice = String(localized: "\(pages.count - readPages.count) pages could not be read: \(failure.localizedDescription)")
            } else if readPages.allSatisfy(\.content.blocks.isEmpty) {
                notice = String(localized: "No text was found.")
            }
            self.readPages = readPages
        }
    }

    func cancelReading() { reading?.cancel() }

    /// Whether there is text to copy, save or embed.
    var hasText: Bool { readPages.contains { !$0.content.blocks.isEmpty } }

    /// All that was read, in the format chosen.
    var text: String { format.text(ofPages: readPages.map(\.content.blocks)) }

    var textFile: ExportedFile {
        // Plain text rather than UTF-8 plain text, which has no extension (see ViewerModel.exportText).
        ExportedFile(data: Data(text.utf8), name: source?.name ?? "", contentType: format == .markdown ? .markdown : .plainText)
    }

    // MARK: Embed Text in PDF

    /// Puts the text read into the open document as one undo step. Pages that have text of their
    /// own are left alone, as each word would be found twice on them.
    /// For a file, returns a PDF with the text in it, to be saved; the file itself is not changed.
    func embedText() -> ExportedFile? {
        guard let source else { return nil }
        let pages = readPages.filter { !$0.content.lines.isEmpty && TextRecognition.needsRecognition($0.page) }
        guard !pages.isEmpty else {
            notice = String(localized: "The pages already have text, so nothing was embedded.")
            return nil
        }
        guard let model = source.model else { return pdfWithText(of: pages, from: source) }
        guard source.isStillOpen(), pages.contains(where: { $0.page.document === model.document }) else {
            notice = String(localized: "The document was closed or changed after it was read. Read it again to embed its text.")
            return nil
        }
        // Only Editing changes pages. A document opens in Viewing, so the person is asked.
        if !model.canEditDocument, model.permits(.editing) {
            isAskingToEdit = true
            return nil
        }
        do {
            try PageEdit.checkAllowed(in: model.document)
        } catch {
            notice = error.localizedDescription
            return nil
        }
        guard model.canEditDocument, !model.isRecognizingText else { return nil }
        model.finishTextRecognition(with: pages.map { ($0.page, $0.content.lines) }, wasCancelled: false)
        notice = embeddedNotice(count: pages.count)
        return nil
    }

    /// Embeds after the person agreed to change to Editing.
    func embedTextInEditing() {
        source?.model?.choose(.editing)
        _ = embedText()
    }

    /// Says how many pages got text, and that the others kept their own.
    private func embeddedNotice(count: Int) -> String {
        let withOwnText = readPages.filter { !$0.content.lines.isEmpty }.count - count
        let embedded = String(localized: "Text was embedded in \(count) pages. Save the document to keep it.")
        return withOwnText == 0 ? embedded
            : embedded + "\n" + String(localized: "Pages that already had text were left as they are: \(withOwnText)")
    }

    private func pdfWithText(of pages: [ReadPage], from source: OCRSource) -> ExportedFile? {
        do {
            // On a copy, so that the pages can be read and embedded again with other settings.
            guard let data = source.document.dataRepresentation() else { throw ShortcutsActions.Failure.notWritten }
            let copy = try ShortcutsActions.openPDF(data, fileName: source.name)
            let read = pages.compactMap { page in copy.page(at: page.index).map { (page: $0, lines: page.content.lines) } }
            let withText = try ShortcutsActions.addRecognizedText(read, to: copy)
            return ExportedFile(data: withText, name: "\(source.name) OCR", contentType: .pdf)
        } catch {
            notice = error.localizedDescription
            return nil
        }
    }
}
