import PDFKit
import SwiftUI

/// How Split File cuts the document into parts.
enum SplitMode: String, CaseIterable, Identifiable {
    /// Ranges typed by the person, such as "1-3, 4-8".
    case pageRanges
    /// A part every N pages; the last part may be shorter.
    case everyNPages
    /// A part at each top-level bookmark.
    case eachBookmark

    var id: Self { self }

    var title: LocalizedStringKey {
        switch self {
        case .pageRanges: "Page Ranges"
        case .everyNPages: "Every N Pages"
        case .eachBookmark: "Each Bookmark"
        }
    }
}

/// One file Split File writes: a run of pages and the words that follow the document's name.
struct SplitFilePart: Equatable {
    /// Zero-based pages, in page order.
    let pageIndices: Range<Int>
    /// What follows the document's name in the file name: the pages ("1-3") or a bookmark's title.
    let label: String
}

/// Why typed page ranges cannot be used, worded for the options sheet.
enum PageRangeError: Error, Equatable {
    /// Nothing typed, or something that is not a page number or a range of them.
    case unreadable
    /// A range that ends before it starts, such as "5-3".
    case backwards(String)
    /// A page past the last page (or page 0).
    case outOfRange(page: Int, pageCount: Int)
    /// A page that two ranges both hold.
    case overlapping(page: Int)

    var message: String {
        switch self {
        case .unreadable:
            String(localized: "Enter page ranges such as 1-3, 4-8.")
        case let .backwards(range):
            String(localized: "The range \(range) ends before it starts.")
        case let .outOfRange(page, pageCount):
            String(localized: "Page \(page) is not in the document, which has \(pageCount) pages.")
        case let .overlapping(page):
            String(localized: "Page \(page) is in more than one range.")
        }
    }
}

/// The ways Split File finds its parts. Kept free of the window so the tests can call them.
enum SplitFile {
    /// Reads ranges such as "1-3, 4-8, 10" (one-based, as typed) into zero-based runs, in the
    /// order typed. Pages left out of every range are simply not written. What a Japanese
    /// keyboard types is read too: full-width digits, "、" for a comma, and the minus sign "−",
    /// "ー" or "〜" for the dash (the input method turns "-" into one of these).
    static func parsePageRanges(_ text: String, pageCount: Int) throws(PageRangeError) -> [Range<Int>] {
        var normalized = text.applyingTransform(.fullwidthToHalfwidth, reverse: false) ?? text
        // The transform turns "、" and "ー" into their half-width forms "､" and "ｰ".
        let dashes = ["ｰ", "−", "〜", "~", "‐", "‑", "–", "—", "―"]
        for (typed, meant) in [("､", ",")] + dashes.map({ ($0, "-") }) {
            normalized = normalized.replacingOccurrences(of: typed, with: meant)
        }
        let pieces = normalized.split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty }
        guard !pieces.isEmpty else { throw .unreadable }

        var runs: [Range<Int>] = []
        for piece in pieces {
            // A piece is one page ("5") or a range ("1-3"); anything else cannot be read.
            let ends = piece.split(separator: "-", omittingEmptySubsequences: false)
                .map { $0.trimmingCharacters(in: .whitespaces) }
            guard (1...2).contains(ends.count), let first = Int(ends[0]), let last = Int(ends.last!)
            else { throw .unreadable }
            guard first <= last else { throw .backwards(piece) }
            // Page 0 and pages past the end are named in the message by the page asked for.
            for page in [first, last] where page < 1 || page > pageCount {
                throw .outOfRange(page: page, pageCount: pageCount)
            }
            let run = (first - 1)..<last
            // Two ranges sharing a page would write that page twice; the first shared page is named.
            if let other = runs.first(where: { $0.overlaps(run) }) {
                throw .overlapping(page: max(other.lowerBound, run.lowerBound) + 1)
            }
            runs.append(run)
        }
        return runs
    }

    /// Runs of N pages from the start; the last run holds whatever is left.
    static func everyNPages(_ pagesPerFile: Int, pageCount: Int) -> [Range<Int>] {
        guard pagesPerFile > 0 else { return [] }
        return stride(from: 0, to: pageCount, by: pagesPerFile).map { start in
            start..<min(start + pagesPerFile, pageCount)
        }
    }

    /// One part per top-level bookmark, from its page up to the next bookmark's page. Bookmarks
    /// are taken in page order, as the parts are; a bookmark without a page, or on the same page
    /// as an earlier one, starts no part. Pages before the first bookmark become a part of their
    /// own, so every page is written once.
    static func bookmarkParts(of document: PDFDocument) -> [SplitFilePart] {
        let starts = bookmarkStarts(of: document)
        guard !starts.isEmpty else { return [] }
        var parts: [SplitFilePart] = []
        // Pages ahead of the first bookmark belong to no bookmark and are named by their pages.
        if let first = starts.first, first.pageIndex > 0 {
            parts.append(SplitFilePart(pageIndices: 0..<first.pageIndex, label: pagesLabel(0..<first.pageIndex)))
        }
        // Each bookmark runs until the next one starts, the last until the end of the document.
        for (offset, start) in starts.enumerated() {
            let end = offset + 1 < starts.count ? starts[offset + 1].pageIndex : document.pageCount
            let run = start.pageIndex..<end
            let title = start.title.trimmingCharacters(in: .whitespacesAndNewlines)
            parts.append(SplitFilePart(pageIndices: run, label: title.isEmpty ? pagesLabel(run) : title))
        }
        return parts
    }

    /// The top-level bookmarks that lead to a page, one per page, in page order. A document whose
    /// only bookmarks are those added to its pages has them under the Bookmarks heading, so
    /// they are taken there.
    static func bookmarkStarts(of document: PDFDocument) -> [(pageIndex: Int, title: String)] {
        let topLevel = bookmarkStarts(under: document.outlineRoot, in: document)
        return topLevel.isEmpty ? bookmarkStarts(under: document.bookmarksHeading, in: document) : topLevel
    }

    /// The bookmarks directly under a parent that lead to a page, one per page, in page order.
    private static func bookmarkStarts(under parent: PDFOutline?, in document: PDFDocument) -> [(pageIndex: Int, title: String)] {
        guard let parent else { return [] }
        var starts: [(pageIndex: Int, title: String)] = []
        for childIndex in 0..<parent.numberOfChildren {
            // A bookmark that opens a link or runs an action leads to no page and is skipped.
            guard let bookmark = parent.child(at: childIndex), let page = bookmark.destination?.page else { continue }
            let pageIndex = document.index(for: page)
            guard (0..<document.pageCount).contains(pageIndex) else { continue }
            starts.append((pageIndex, bookmark.label ?? ""))
        }
        // Sorted by page, keeping bookmark order on a page; the first bookmark on a page wins.
        let sorted = starts.enumerated().sorted { ($0.element.pageIndex, $0.offset) < ($1.element.pageIndex, $1.offset) }
            .map(\.element)
        var seenPages = Set<Int>()
        return sorted.filter { seenPages.insert($0.pageIndex).inserted }
    }

    /// The pages of a run as a person counts them: "5" for one page, "1-3" for several.
    static func pagesLabel(_ run: Range<Int>) -> String {
        run.count == 1 ? "\(run.lowerBound + 1)" : "\(run.lowerBound + 1)-\(run.upperBound)"
    }
}

/// What Split File is asked to do, set in its options sheet.
struct SplitFileOptions: Identifiable {
    let id = UUID()
    var mode: SplitMode = .pageRanges
    /// The ranges typed for Page Ranges, such as "1-3, 4-8".
    var pageRanges = ""
    /// N for Every N Pages.
    var pagesPerFile = 1
}

extension ViewerModel {
    /// True when the document can be split: unlocked and with pages.
    var canSplitFile: Bool {
        !isLocked && pageCount > 0
    }

    /// True when Each Bookmark can be offered: some top-level bookmark leads to a page.
    var hasTopLevelBookmarks: Bool {
        !SplitFile.bookmarkStarts(of: document).isEmpty
    }

    /// Opens the options sheet of Split File.
    func requestSplitFile() {
        guard canSplitFile else { return }
        splitFileOptions = SplitFileOptions()
    }

    /// The parts the options ask for, or why they cannot be made.
    func splitFileParts(for options: SplitFileOptions) -> Result<[SplitFilePart], PageRangeError> {
        switch options.mode {
        case .pageRanges:
            do {
                let runs = try SplitFile.parsePageRanges(options.pageRanges, pageCount: pageCount)
                return .success(runs.map { SplitFilePart(pageIndices: $0, label: SplitFile.pagesLabel($0)) })
            } catch {
                return .failure(error)
            }
        case .everyNPages:
            let runs = SplitFile.everyNPages(options.pagesPerFile, pageCount: pageCount)
            return .success(runs.map { SplitFilePart(pageIndices: $0, label: SplitFile.pagesLabel($0)) })
        case .eachBookmark:
            return .success(SplitFile.bookmarkParts(of: document))
        }
    }

    /// Prepares one PDF per part; the folder panel opens once the options sheet has closed.
    /// The document itself is not changed, so there is nothing to undo.
    func splitFile(with options: SplitFileOptions) {
        guard canSplitFile, case let .success(parts) = splitFileParts(for: options), !parts.isEmpty else { return }
        var files: [ExportedFile] = []
        let names = splitFileNames(for: parts), source = ExtractedPages(of: document)
        // Each part becomes one PDF under the name worked out for it above.
        for (part, name) in zip(parts, names) {
            guard let data = pdfData(ofPagesAt: Array(part.pageIndices), from: source) else {
                editFailure = String(localized: "The file could not be split.")
                splitFileOptions = nil
                return
            }
            files.append(ExportedFile(data: data, name: name, contentType: .pdf))
        }
        pendingSplitFiles = files
        splitFileOptions = nil
    }

    /// A part's file name: the document's name and the part, such as "Contract 1-3" or
    /// "Contract Chapter 2". Characters a file name cannot hold become dashes.
    func splitFileName(for part: SplitFilePart) -> String {
        let label = part.label.map { "/:\\".contains($0) ? "-" : $0 }
        return "\(documentName) \(String(label))"
    }

    /// Hands the prepared parts to the folder panel, after the options sheet has gone.
    func showPendingSplitFiles() {
        splitFiles = pendingSplitFiles
        pendingSplitFiles = []
    }

    /// The file names of all the parts, in part order. Parts whose names would be the same (two
    /// bookmarks with one title) all get their pages, such as "Contract Intro (1-5)" and
    /// "Contract Intro (11-15)". A trailing number is avoided on purpose: the folder panel numbers
    /// a name that is already in the folder the same way ("Intro 2"), and when a document is split
    /// into the same folder again, the two kinds of numbers mixed and no longer followed the
    /// document's order. Other names are left as they are.
    func splitFileNames(for parts: [SplitFilePart]) -> [String] {
        let plainNames = parts.map { splitFileName(for: $0) }
        let counts = Dictionary(plainNames.map { ($0, 1) }, uniquingKeysWith: +)
        var usedNames = Set<String>()
        return zip(parts, plainNames).map { part, name in
            // Only names shared by two or more parts get the pages; a single one keeps its name.
            let told = counts[name, default: 0] > 1 ? "\(name) (\(SplitFile.pagesLabel(part.pageIndices)))" : name
            return uniqueName(told, in: &usedNames)
        }
    }

    /// A safety net for the rare name that still repeats (a bookmark titled like another's name
    /// with its pages): a later one gets a number, as Finder numbers copies.
    private func uniqueName(_ name: String, in usedNames: inout Set<String>) -> String {
        var candidate = name
        var number = 2
        // Count up until the name is free.
        while usedNames.contains(candidate) {
            candidate = "\(name) \(number)"
            number += 1
        }
        usedNames.insert(candidate)
        return candidate
    }
}

/// The options of Split File: how to cut the document, with how many files that makes.
struct SplitFileSheet: View {
    let model: ViewerModel
    @State private var options: SplitFileOptions

    init(model: ViewerModel, options: SplitFileOptions) {
        self.model = model
        _options = State(initialValue: options)
    }

    var body: some View {
        let parts = model.splitFileParts(for: options)
        SheetFrame("Split File", confirm: "Split…", minimumSize: CGSize(width: 380, height: 280),
                   isConfirmDisabled: !isUsable(parts)) {
            model.splitFile(with: options)
        } content: {
            Form {
                Picker("Split By", selection: $options.mode) {
                    // Each Bookmark has nothing to cut at in a document without bookmarks.
                    ForEach(SplitMode.allCases.filter { $0 != .eachBookmark || model.hasTopLevelBookmarks }) { mode in
                        Text(mode.title).tag(mode)
                    }
                }
                // Each way of splitting asks for its own detail.
                switch options.mode {
                case .pageRanges:
                    LabeledContent("Page Ranges") {
                        TextField("Page Ranges", text: $options.pageRanges, prompt: Text(verbatim: "1-3, 4-8"))
                            .labelsHidden()
                            .multilineTextAlignment(.trailing)
                            .pageRangesInput()
                    }
                case .everyNPages:
                    Stepper("Pages per File: \(options.pagesPerFile)", value: $options.pagesPerFile,
                            in: 1...max(model.pageCount, 1))
                case .eachBookmark:
                    Text("A new file starts at each top-level bookmark.")
                        .foregroundStyle(.secondary)
                }
                Section {
                    // The count follows every change, and a range that cannot be used says why.
                    switch parts {
                    case let .success(parts):
                        LabeledContent("Files to Write", value: "\(parts.count)")
                    case let .failure(error):
                        PageRangeMessage(error: error, typed: options.pageRanges)
                    }
                }
            }
            .formStyle(.grouped)
        }
    }

    /// Split is offered only when there is at least one part to write.
    private func isUsable(_ parts: Result<[SplitFilePart], PageRangeError>) -> Bool {
        if case let .success(parts) = parts { return !parts.isEmpty }
        return false
    }
}

extension View {
    /// A field for page ranges such as "1-3, 5", as Split File and Page Numbers & Watermark ask
    /// for them: typed as they are, with no correction.
    func pageRangesInput() -> some View {
        #if os(iOS)
        // Digits, commas and dashes without the Japanese input method in between.
        autocorrectionDisabled().keyboardType(.numbersAndPunctuation)
        #else
        autocorrectionDisabled()
        #endif
    }
}

/// Why the typed page ranges cannot be used, shown with them in Split File and Page Numbers &
/// Watermark. Nothing typed yet is not a mistake, so the example it gives is shown without red.
struct PageRangeMessage: View {
    let error: PageRangeError
    /// The ranges as typed.
    let typed: String

    var body: some View {
        let isNothingTyped = typed.trimmingCharacters(in: .whitespaces).isEmpty
        Text(error.message)
            .foregroundStyle(error == .unreadable && isNothingTyped ? Color.secondary : Color.red)
    }
}

/// The Split File command, shared by the File menu and the iOS page menu.
struct SplitFileButton: View {
    let model: ViewerModel

    var body: some View {
        Button("Split File…", systemImage: "scissors") { model.requestSplitFile() }
            .disabled(!model.canSplitFile)
    }
}

/// The options sheet of Split File and its folder panel, opened only on the view that is on top,
/// as PageFilePanels' panels are. The panel opens after the sheet has gone, as iOS shows one at
/// a time.
struct SplitFilePanels: WindowPanels {
    let model: ViewerModel
    let isOnTop: Bool

    func body(content: Content) -> some View {
        content
            .windowSheet(shown(\.splitFileOptions), onDismiss: model.showPendingSplitFiles) { options in
                SplitFileSheet(model: model, options: options)
            }
            .background {
                Color.clear.fileExporter(isPresented: shown(!model.splitFiles.isEmpty) { model.splitFiles = [] },
                                         documents: model.splitFiles,
                                         contentType: .pdf) { result in
                    model.splitFiles = []
                    if case .failure = result {
                        model.editFailure = String(localized: "The file could not be split.")
                    }
                }
            }
    }
}
