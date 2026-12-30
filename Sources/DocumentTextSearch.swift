import PDFKit

/// The words of one document as the Lounge searches them, page by page. Kept beside the history, so
/// that a document has to be read only once.
struct SearchableText: Codable, Equatable, Sendable {
    /// Tells whether the file is still the one that was read.
    struct Stamp: Codable, Equatable, Sendable {
        let modified: Date
        let sizeBytes: Int

        init?(of url: URL) {
            // Asked anew each time: a URL remembers what it was told before.
            guard let attributes = try? FileManager.default.attributesOfItem(atPath: url.path),
                  let modified = attributes[.modificationDate] as? Date, let size = attributes[.size] as? Int
            else { return nil }
            (self.modified, sizeBytes) = (modified, size)
        }
    }

    let stamp: Stamp
    /// The text of each page with its spaces evened out, as Find compares it. No pages for a file that
    /// asks for a password or is no PDF: its text is not kept, and it is not tried again and again.
    private(set) var pages: [String]
    /// The pages without text of their own, as scans are, whose picture was not read yet.
    private(set) var scannedPages: [Int] = []

    /// How many scanned pages of one document are read, from the first on. Reading one takes up to a
    /// second, and a scanned book must not keep the others waiting, nor empty a phone's battery.
    static let scannedPagesLimit = 100

    /// Reads a document. Nil when it cannot be read now, or when reading it was cancelled.
    static func reading(_ url: URL, stamp: Stamp) -> SearchableText? {
        guard let document = PDFDocument(url: url), !document.isLocked else {
            return SearchableText(stamp: stamp, pages: [])
        }
        var text = SearchableText(stamp: stamp, pages: [])
        for index in 0..<document.pageCount {
            guard !Task.isCancelled else { return nil }
            // Each page leaves a lot behind until the pool is emptied.
            autoreleasepool {
                let page = document.page(at: index)
                text.pages.append(page?.string.map { FindableText($0).evenedOut } ?? "")
                if let page, text.pages[index].isEmpty, text.scannedPages.count < scannedPagesLimit,
                   TextRecognition.needsRecognition(page) {
                    text.scannedPages.append(index)
                }
            }
        }
        return text
    }

    /// Reads the pictures of the next few scanned pages, as Recognize Text does. The document itself
    /// stays as it is.
    mutating func readScannedPages(_ count: Int, of url: URL) {
        let document = PDFDocument(url: url)
        for index in scannedPages.prefix(count) {
            // Stopped in the middle, the page is read again next time.
            guard !Task.isCancelled else { return }
            autoreleasepool {
                // A page on which nothing can be read stays without text and is not tried again.
                guard let page = document?.page(at: index),
                      let picture = TextRecognition.picture(of: page, longestSidePx: 4000),
                      let lines = try? TextRecognition.recognizeLines(in: picture) else { return }
                pages[index] = FindableText(lines.map(\.text).joined(separator: "\n")).evenedOut
            }
            scannedPages.removeFirst()
        }
    }

    /// The same text, kept in memory as UTF-16 as it was when it was made (see `FindableText`). Read back
    /// from a file it is UTF-8, in which looking for something takes ten times as long.
    func madeQuickToSearch() -> SearchableText {
        var text = self
        text.pages = pages.map { page in
            let units = Array(page.utf16)
            return NSString(characters: units, length: units.count) as String
        }
        return text
    }

    /// The most places of one document that are told. More than this nobody goes through, and a word that
    /// is on every line of a thick book must not keep the others waiting.
    static let placesLimit = 100

    /// Which of the words searched for the document has, and where, compared as Find does. Nil when it
    /// has none of them, nor any of those to leave out.
    func find(_ words: SearchedWords) -> Found? {
        func has(_ word: String, on page: String) -> Bool { page.range(of: word, options: FindableText.comparing) != nil }
        // Where the other words are does not matter then.
        if words.toLeaveOutByText.contains(where: { word in pages.contains { has(word, on: $0) } }) {
            return Found(words: [], places: [], hasWordToLeaveOut: true)
        }
        // Words that stand together as they were typed are what was meant, wherever else they are.
        if words.all.count > 1 {
            let places = places(of: [words.phrase], onPages: pages.indices)
            if !places.isEmpty { return Found(words: Set(words.all), places: places) }
        }
        var found: Set<String> = []
        // The pages with the most of the words tell best what the document has to do with them.
        var bestPages: [Int] = [], mostWords = 1
        for (index, page) in pages.enumerated() {
            let onPage = words.all.filter { has($0, on: page) }
            found.formUnion(onPage)
            let count = onPage.count { words.toPlace.contains($0) }
            if count > mostWords { (bestPages, mostWords) = ([], count) }
            if count == mostWords { bestPages.append(index) }
        }
        return found.isEmpty ? nil : Found(words: found, places: places(of: words.toPlace, onPages: bestPages))
    }

    /// Where the words stand on the pages, in document order.
    private func places(of words: [String], onPages pageIndices: some Sequence<Int>) -> [Match] {
        var places: [Match] = []
        for index in pageIndices {
            let page = pages[index]
            var onPage: [(range: Range<String.Index>, word: String, indexOnPage: Int)] = []
            for word in words {
                var start = page.startIndex, count = 0
                while count < Self.placesLimit, start < page.endIndex,
                      let range = page.range(of: word, options: FindableText.comparing, range: start..<page.endIndex),
                      !range.isEmpty {
                    onPage.append((range, word, count))
                    (start, count) = (range.upperBound, count + 1)
                }
            }
            onPage.sort { $0.range.lowerBound < $1.range.lowerBound }
            // How far the words shown with the last place reach.
            var shownEnd = page.startIndex
            for (range, word, indexOnPage) in onPage {
                // What shows beside the one before is no place of its own: it would be the same words again.
                if range.upperBound <= shownEnd { continue }
                // Some words on both sides, to tell what the place is about.
                let start = page.index(range.lowerBound, offsetBy: -12, limitedBy: page.startIndex) ?? page.startIndex
                let end = page.index(range.upperBound, offsetBy: 40, limitedBy: page.endIndex) ?? page.endIndex
                places.append(Match(pageIndex: index, word: word, indexOnPage: indexOnPage,
                                    before: (start > page.startIndex ? "…" : "") + page[start..<range.lowerBound],
                                    found: String(page[range]),
                                    after: page[range.upperBound..<end] + (end < page.endIndex ? "…" : "")))
                if places.count == Self.placesLimit { return places }
                shownEnd = end
            }
        }
        return places
    }

    /// What a search found in a document.
    struct Found: Equatable, Sendable {
        /// Those of the words searched for that are in the document, wherever they are.
        let words: Set<String>
        /// The places to show, in document order: no more than `placesLimit`.
        let places: [Match]
        /// Whether the document has a word that no file listed may have.
        var hasWordToLeaveOut = false
    }

    /// Where a word was found, with the words around it.
    struct Match: Equatable, Sendable {
        let pageIndex: Int
        /// The word searched for, or all of them where they stand together.
        let word: String
        /// Which one on the page it is, counting from 0 the places of the same word.
        let indexOnPage: Int
        let before: String
        let found: String
        let after: String
    }
}

/// What the Lounge searches for: the words typed, apart from each other. A file is found when it has
/// every one of them, be it in its name, in the name of its folder or in its text, and none of those
/// typed with a minus sign before them, as on the web.
struct SearchedWords: Equatable, Sendable {
    /// The words with their spaces evened out as the documents are, each once.
    let all: [String]
    /// The words as they were typed, in one piece.
    let phrase: String
    /// The words worth showing the places of. One letter is on every page; one character of Japanese
    /// is a word.
    let toPlace: [String]
    /// The words that leave a file out, without their minus sign.
    let toLeaveOut: [String]
    /// Those of them looked for in the documents, as with `toPlace`.
    let toLeaveOutByText: [String]

    init(_ text: String) {
        // The full-width sign is what a Japanese keyboard types. The long vowel mark, which looks much
        // the same, is a letter of the word.
        let minusSigns: Set<Character> = ["-", "－", "−"]
        func evenedOut(_ typed: [Substring]) -> [String] {
            var known: Set<String> = []
            return typed.map { FindableText(String($0)).evenedOut }.filter { !$0.isEmpty && known.insert($0).inserted }
        }
        func worthPlacing(_ words: [String]) -> [String] { words.filter { $0.count > 1 || !$0.allSatisfy(\.isASCII) } }
        // A sign by itself is one whose word is still to be typed, or a dash between two words.
        let typed: [Substring] = text.split(whereSeparator: \.isWhitespace).filter { !($0.count == 1 && minusSigns.contains($0.first!)) }
        let wanted = typed.filter { !minusSigns.contains($0.first!) }
        all = evenedOut(wanted)
        phrase = FindableText(wanted.joined(separator: " ")).evenedOut
        toPlace = worthPlacing(all)
        toLeaveOut = evenedOut(typed.filter { minusSigns.contains($0.first!) }.map { $0.dropFirst() })
        toLeaveOutByText = worthPlacing(toLeaveOut)
    }

    /// Whether the documents are looked into at all.
    var areInDocuments: Bool { !toPlace.isEmpty || !toLeaveOutByText.isEmpty }
}

/// Where the texts are kept: one file for each document of the history, in the app's Caches folder.
/// They can be made again, so they are in no backup, and the system may clear them. What is taken out
/// of the history goes from here too, and so does the text of a document that was changed: it may
/// have been blacked out or given a password meanwhile.
struct DocumentTextStore: Sendable {
    let folder: URL

    private func file(of id: OpenedFile.ID) -> URL { folder.appending(path: "\(id.uuidString).plist") }

    func text(of id: OpenedFile.ID) -> SearchableText? {
        guard let written = try? Data(contentsOf: file(of: id)) else { return nil }
        return try? PropertyListDecoder().decode(SearchableText.self, from: written).madeQuickToSearch()
    }

    private func hasText(of id: OpenedFile.ID) -> Bool { FileManager.default.fileExists(atPath: file(of: id).path) }

    func keep(_ text: SearchableText, of id: OpenedFile.ID) {
        let encoder = PropertyListEncoder()
        encoder.outputFormat = .binary
        // One that cannot be written is only read again next time.
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        #if os(iOS)
        try? encoder.encode(text).write(to: file(of: id), options: [.atomic, .completeFileProtection])
        #else
        try? encoder.encode(text).write(to: file(of: id), options: .atomic)
        #endif
    }

    func forget(_ ids: some Sequence<OpenedFile.ID>) {
        for id in ids { try? FileManager.default.removeItem(at: file(of: id)) }
    }

    /// Forgets every text but those of the files given.
    func forgetAll(except ids: Set<OpenedFile.ID>) {
        let kept = Set(ids.map { file(of: $0).lastPathComponent })
        for name in (try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? [] where !kept.contains(name) {
            try? FileManager.default.removeItem(at: folder.appending(path: name))
        }
    }

    /// Forgets the text of a file that is no longer as it was read.
    func forgetIfChanged(_ id: OpenedFile.ID, at url: URL) {
        guard hasText(of: id) else { return }
        if text(of: id)?.stamp != SearchableText.Stamp(of: url) { forget([id]) }
    }

    /// The text of a file as it is now, from here or else from the file itself. Nil for a file that
    /// is not there, or that would first have to come from the network.
    func currentText(of file: OpenedFile) -> SearchableText? {
        guard let url = OpenHistory.location(of: file) else { return nil }
        return url.withSecurityScopedAccess {
            // Searching must not download them all.
            guard !url.isOnlyInCloud, let stamp = SearchableText.Stamp(of: url) else { return nil }
            if let kept = text(of: file.id), kept.stamp == stamp { return kept }
            guard let read = SearchableText.reading(url, stamp: stamp) else { return nil }
            keep(read, of: file.id)
            return read
        }
    }

    /// The text of a file with the next few of its scanned pages read. Nil when the file or its place in
    /// the history changed since its text was read.
    func readingScannedPages(_ count: Int, of file: OpenedFile, in text: SearchableText) -> SearchableText? {
        guard let url = OpenHistory.location(of: file) else { return nil }
        return url.withSecurityScopedAccess {
            guard SearchableText.Stamp(of: url) == text.stamp else { return nil }
            var text = text
            text.readScannedPages(count, of: url)
            // What was forgotten meanwhile must not come back.
            guard SearchableText.Stamp(of: url) == text.stamp, hasText(of: file.id) else { return nil }
            keep(text, of: file.id)
            return text
        }
    }
}

/// The Lounge's search in the documents themselves. The documents are read when the first search asks
/// for it, one after the other, and what is found shows as they are.
@MainActor
@Observable
final class DocumentTextSearch {
    /// What was found in the files that have any of the words searched for, or one to leave out.
    private(set) var found: [OpenedFile.ID: SearchableText.Found] = [:]
    /// The words that was found for. While typing goes on it is a moment behind what is typed.
    private(set) var foundWords = SearchedWords("")
    /// How many files are still to be read.
    private(set) var unreadCount = 0
    /// How many scanned pages are still to be read, once all files are.
    private(set) var scannedPageCount = 0
    @ObservationIgnored private let store: DocumentTextStore
    /// The texts read, while there is a search.
    @ObservationIgnored private var texts: [OpenedFile.ID: SearchableText] = [:]
    @ObservationIgnored private var words = SearchedWords("")

    init(store: DocumentTextStore = OpenHistory.shared.textStore) { self.store = store }

    /// Reads the texts of all files of the history, those that changed since the last time anew.
    func read(_ files: [OpenedFile]) async {
        (unreadCount, scannedPageCount) = (files.count, 0)
        await Self.forgetAll(in: store, except: Set(files.map(\.id)))
        defer { if !Task.isCancelled { unreadCount = 0 } }
        for file in files {
            let text = await Self.text(of: file, in: store)
            guard !Task.isCancelled else { return }
            keep(text, of: file)
            unreadCount -= 1
        }
        await readScannedPages(of: files)
    }

    /// Reads the pictures of the pages without text, a few at a time, so that what is found shows and
    /// what was read is kept as it goes on. It comes last, as it takes far longer than all the rest.
    private func readScannedPages(of files: [OpenedFile]) async {
        scannedPageCount = files.reduce(0) { $0 + (texts[$1.id]?.scannedPages.count ?? 0) }
        defer { if !Task.isCancelled { scannedPageCount = 0 } }
        for file in files {
            while let text = texts[file.id], !text.scannedPages.isEmpty {
                let read = await Self.readingScannedPages(of: file, in: text, store: store)
                guard !Task.isCancelled else { return }
                guard let read else {
                    // Changed while it was being read. The next search reads it anew.
                    scannedPageCount -= text.scannedPages.count
                    break
                }
                scannedPageCount -= text.scannedPages.count - read.scannedPages.count
                keep(read, of: file)
            }
        }
    }

    private func keep(_ text: SearchableText?, of file: OpenedFile) {
        texts[file.id] = text
        found[file.id] = words.areInDocuments ? text?.find(words) : nil
    }

    /// Looks for words in what was read so far; `read` goes on with the rest.
    func find(_ words: SearchedWords) async {
        self.words = words
        let searched = texts
        let foundNow = await Self.find(words, in: searched)
        guard !Task.isCancelled else { return }
        // What was read meanwhile has been searched already.
        foundWords = words
        found = foundNow.filter { texts[$0.key] == searched[$0.key] }
            .merging(found.filter { texts[$0.key] != searched[$0.key] }) { $1 }
    }

    /// The search is over: the texts need not stay in memory.
    func end() {
        (found, texts, unreadCount, scannedPageCount) = ([:], [:], 0, 0)
        (words, foundWords) = (SearchedWords(""), SearchedWords(""))
    }

    // All away from the main thread, as a large document takes seconds.

    /// A file leaves the history also by becoming one with another entry, or by being too long ago.
    @concurrent
    private nonisolated static func forgetAll(in store: DocumentTextStore, except ids: Set<OpenedFile.ID>) async {
        store.forgetAll(except: ids)
    }

    @concurrent
    private nonisolated static func text(of file: OpenedFile, in store: DocumentTextStore) async -> SearchableText? {
        store.currentText(of: file)
    }

    @concurrent
    private nonisolated static func readingScannedPages(of file: OpenedFile, in text: SearchableText,
                                                        store: DocumentTextStore) async -> SearchableText? {
        store.readingScannedPages(4, of: file, in: text)
    }

    @concurrent
    private nonisolated static func find(_ words: SearchedWords, in texts: [OpenedFile.ID: SearchableText]) async
        -> [OpenedFile.ID: SearchableText.Found] {
        guard words.areInDocuments else { return [:] }
        var found: [OpenedFile.ID: SearchableText.Found] = [:]
        for (id, text) in texts {
            if Task.isCancelled { break }
            found[id] = text.find(words)
        }
        return found
    }
}
