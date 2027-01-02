import PDFKit
import SwiftUI
import UniformTypeIdentifiers

/// Which pages the OCR dialog reads: all pages are those of every file in the list, the others are
/// of the file chosen in it.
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
final class OCRSession: FilesSession {
    // MARK: What to read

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

    var shownPageIndex: Int { chosenID.flatMap { shownPageIndices[$0] } ?? 0 }
    private var shownPageIndices: [SourceFile.ID: Int] = [:]
    /// The page shown, straightened, as areas are marked on it. Nil while it is being made.
    private(set) var preview: (page: PDFPage, picture: StraightenedPicture)?

    // MARK: What was read

    /// One page that was read.
    struct ReadPage: Identifiable {
        let id = UUID()
        let sourceID: SourceFile.ID
        let page: PDFPage
        /// Its place in the document when it was read, counted from 0.
        let index: Int
        let content: OCRPage
    }

    private(set) var progress: PageProgress?
    @ObservationIgnored private(set) var reading: Task<Void, Never>?
    /// What was read last, in the order it was read.
    private var results: [ReadPage] = []
    /// Another one each time pages were read, for the dialog to show the text.
    private(set) var lastReading: UUID?
    /// What was read of the files in the list, in their order.
    var readPages: [ReadPage] { sources.flatMap { source in results.filter { $0.sourceID == source.id } } }
    var format: OCRTextFormat = .plainText
    /// True while the person is asked whether to change to Editing to embed the text.
    var isAskingToEdit = false

    private static let primaryLanguageKey = "OCRPrimaryLanguage"
    private static let otherLanguagesKey = "OCROtherLanguages"

    init(source: SourceFile? = nil) {
        let supported = OCRReading.supportedLanguages
        // At first the languages the person has set for the system, and English, which is on many pages.
        let preferred = Self.supportedLanguages(among: Locale.preferredLanguages, supported: supported)
        let primary = UserDefaults.standard.string(forKey: Self.primaryLanguageKey)
            .flatMap { supported.contains($0) ? $0 : nil } ?? preferred.first ?? "en-US"
        primaryLanguage = primary
        otherLanguages = Set(UserDefaults.standard.stringArray(forKey: Self.otherLanguagesKey)?.filter(supported.contains)
                             ?? (preferred + ["en-US"]).filter { $0 != primary })
        super.init()
        if let source { add(source) }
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

    /// The first file is read as its window shows it, and with others all of them are.
    override func add(_ source: SourceFile) {
        super.add(source)
        shownPageIndices[source.id] = source.model?.currentPageIndex ?? 0
        if sources.count == 1 {
            pages = source.model == nil ? .allPages : .currentPage
        } else if pages == .currentPage {
            // Whoever adds a file wants it read too.
            pages = .allPages
        }
    }

    override func choose(_ id: SourceFile.ID?) {
        let before = chosenID
        super.choose(id)
        if chosenID != before { preview = nil }
    }

    /// Takes a file off the list, with what was marked on it and read of it.
    override func remove(_ id: SourceFile.ID) {
        guard let source = sources.first(where: { $0.id == id }) else { return }
        super.remove(id)
        for page in (0..<source.document.pageCount).compactMap(source.document.page) { areas[ObjectIdentifier(page)] = nil }
        results.removeAll { $0.sourceID == id }
        shownPageIndices[id] = nil
    }

    /// Of the file chosen.
    var pageCount: Int { source?.pageCount ?? 0 }

    /// The pages of the chosen file to read, counted from 0, or why the typed ranges cannot be used.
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
        reading == nil && !pagesToRead.isEmpty
    }

    private var pagesToRead: [(source: SourceFile, index: Int, page: PDFPage)] {
        func listed(_ source: SourceFile, _ indices: [Int]) -> [(source: SourceFile, index: Int, page: PDFPage)] {
            indices.compactMap { index in source.document.page(at: index).map { (source, index, $0) } }
        }
        if pages == .allPages { return sources.flatMap { listed($0, Array(0..<$0.pageCount)) } }
        guard let source, case let .success(indices) = pageIndices else { return [] }
        return listed(source, indices)
    }

    // MARK: The page shown and its areas

    func showPage(at index: Int) {
        guard (0..<pageCount).contains(index), index != shownPageIndex else { return }
        if let chosenID { shownPageIndices[chosenID] = index }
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
        guard canRead else { return }
        let pages = pagesToRead
        progress = PageProgress(finishedPages: 0, totalPages: pages.count)
        reading = Task {
            defer { (reading, progress) = (nil, nil) }
            var readPages: [ReadPage] = []
            var failure: (any Error)?
            for (source, index, page) in pages {
                // The picture shown is the one the areas were marked on, and need not be made again.
                let picture = if let preview, preview.page === page { Optional(preview.picture) } else { await straightenedPicture(of: page) }
                guard !Task.isCancelled else { return }
                let (areas, languages) = (areas(on: page), languages)
                do {
                    guard let picture else { throw CocoaError(.fileReadUnknown) }
                    let content = try await Task.detached(priority: .userInitiated) {
                        try await OCRReading.read(picture, areas: areas, languages: languages)
                    }.value
                    readPages.append(ReadPage(sourceID: source.id, page: page, index: index, content: content))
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
            results = readPages
            lastReading = UUID()
        }
    }

    func cancelReading() { reading?.cancel() }

    /// Whether there is text to copy, save or embed.
    var hasText: Bool { readPages.contains { !$0.content.blocks.isEmpty } }

    /// All that was read, in the format chosen.
    var text: String { format.text(ofPages: readPages.map(\.content.blocks)) }

    var textFile: ExportedFile {
        // Plain text rather than UTF-8 plain text, which has no extension (see ViewerModel.exportText).
        let read = sources.filter { source in results.contains { $0.sourceID == source.id } }
        let first = read.first?.name ?? "", name = read.count > 1 ? String(localized: "\(first) and \(read.count - 1) More") : first
        return ExportedFile(data: Data(text.utf8), name: name, contentType: format == .markdown ? .markdown : .plainText)
    }

    // MARK: Embed Text in PDF

    /// Puts the text read into the open documents, each as one undo step. Pages that have text of
    /// their own are left alone, as each word would be found twice on them.
    /// For files, returns PDFs with the text in them, to be saved; the files themselves are not changed.
    func embedText() -> [ExportedFile] {
        let toEmbed = pagesToEmbed
        guard !toEmbed.isEmpty else {
            notice = String(localized: "The pages already have text, so nothing was embedded.")
            return []
        }
        // Only Editing changes pages. A document opens in Viewing, so the person is asked.
        if toEmbed.contains(where: { source, _ in source.model.map { source.isStillOpen() && !$0.canEditDocument && $0.permits(.editing) } ?? false }) {
            isAskingToEdit = true
            return []
        }
        var notices: [String] = [], embeddedIn: Set<SourceFile.ID> = [], embeddedCount = 0
        for (source, pages) in toEmbed {
            guard let model = source.model else { continue }
            // With several files, it is told which one.
            func tell(_ problem: String) { notices.append(sources.count > 1 ? "\(source.name): \(problem)" : problem) }
            guard source.isStillOpen(), pages.contains(where: { $0.page.document === model.document }) else {
                tell(String(localized: "The document was closed or changed after it was read. Read it again to embed its text."))
                continue
            }
            do {
                try PageEdit.checkAllowed(in: model.document)
            } catch {
                tell(error.localizedDescription)
                continue
            }
            guard model.canEditDocument, !model.isRecognizingText else { continue }
            model.finishTextRecognition(with: pages.map { ($0.page, $0.content.lines) }, wasCancelled: false)
            embeddedIn.insert(source.id)
            embeddedCount += pages.count
        }
        if embeddedCount > 0 { notices.insert(embeddedNotice(count: embeddedCount, in: embeddedIn), at: 0) }
        if !notices.isEmpty { notice = notices.joined(separator: "\n") }
        return toEmbed.filter { $0.source.model == nil }.compactMap { pdfWithText(of: $0.pages, from: $0.source) }
    }

    /// What there is to embed, by file.
    private var pagesToEmbed: [(source: SourceFile, pages: [ReadPage])] {
        sources.compactMap { source in
            let pages = results.filter {
                $0.sourceID == source.id && !$0.content.lines.isEmpty && TextRecognition.needsRecognition($0.page)
            }
            return pages.isEmpty ? nil : (source, pages)
        }
    }

    /// Embeds after the person agreed to change to Editing.
    func embedTextInEditing() -> [ExportedFile] {
        for (source, _) in pagesToEmbed where source.isStillOpen() { source.model?.choose(.editing) }
        return embedText()
    }

    /// Says how many pages got text, and that the others kept their own.
    private func embeddedNotice(count: Int, in sources: Set<SourceFile.ID>) -> String {
        let withOwnText = results.filter { sources.contains($0.sourceID) && !$0.content.lines.isEmpty }.count - count
        let embedded = String(localized: "Text was embedded in \(count) pages. Save the document to keep it.")
        return withOwnText == 0 ? embedded
            : embedded + "\n" + String(localized: "Pages that already had text were left as they are: \(withOwnText)")
    }

    private func pdfWithText(of pages: [ReadPage], from source: SourceFile) -> ExportedFile? {
        do {
            // On a copy, so that the pages can be read and embedded again with other settings.
            // Anew, so that nothing is in it that was deleted from the document.
            guard let data = source.document.fileAsRead?.writtenAnew(for: source.document, protection: .unchanged) ?? source.document.writtenAnew() else { throw ShortcutsActions.Failure.notWritten }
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
