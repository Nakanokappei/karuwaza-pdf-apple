import PDFKit
import XCTest
@testable import KaruwazaPDF

/// The Lounge's search in the documents themselves.
@MainActor
final class DocumentTextSearchTests: XCTestCase {
    private var folder = URL.temporaryDirectory
    private var history = OpenHistory(fileURL: URL.temporaryDirectory.appending(path: "Unused.plist"))
    private var textFolder: URL { folder.appending(path: "Text") }

    override func setUp() async throws {
        folder = URL.temporaryDirectory.resolvingSymlinksInPath().appending(path: UUID().uuidString, directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        history = OpenHistory(fileURL: folder.appending(path: "OpenHistory.plist"), textFolder: textFolder)
    }

    override func tearDown() async throws {
        try FileManager.default.removeItem(at: folder)
    }

    /// Writes a document with one line of text on each page, and opens it once.
    @discardableResult
    private func open(_ name: String, pages: [String], options: [PDFDocumentWriteOption: Any] = [:]) throws -> URL {
        let url = folder.appending(path: name)
        let document = Fixtures.document(pages: pages.map { text in { Fixtures.drawText(text, in: $0) } })
        XCTAssertTrue(document.write(to: url, withOptions: options))
        history.fileOpened(url)
        return url
    }

    /// The names of the files that have every word in their text, each with the first page to show.
    private func found(_ text: String, by search: DocumentTextSearch) async -> [String: Int] {
        let words = SearchedWords(text)
        await search.find(words)
        let names = Dictionary(uniqueKeysWithValues: history.files.map { ($0.id, $0.name) })
        return Dictionary(uniqueKeysWithValues: search.found.filter { $0.value.words == Set(words.all) }
            .compactMap { id, found in found.places.first.map { (names[id] ?? "", $0.pageIndex) } })
    }

    private var keptTexts: Int { (try? FileManager.default.contentsOfDirectory(atPath: textFolder.path).count) ?? 0 }

    func testFindsTextAndItsPage() async throws {
        try open("Lease.pdf", pages: ["Cover", "Monthly Rent in Tokyo"])
        try open("Recipe.pdf", pages: ["Flour and rent"])
        let search = DocumentTextSearch(store: history.textStore)
        await search.read(history.files)
        XCTAssertEqual(search.unreadCount, 0)
        let both = await found("RENT", by: search)
        XCTAssertEqual(both, ["Lease": 1, "Recipe": 0])
        let one = await found("rent  in tokyo", by: search)
        XCTAssertEqual(one, ["Lease": 1])
        // The recipe has one of the words, so it is among what was found too, in no fixed order.
        let lease = try XCTUnwrap(history.files.first { $0.name == "Lease" })
        let match = try XCTUnwrap(search.found[lease.id]?.places.first)
        XCTAssertEqual(match.found, "Rent in Tokyo")
        XCTAssertEqual(match.before, "Monthly ")
        let fullWidth = await found("ｆｌｏｕｒ", by: search)
        XCTAssertEqual(fullWidth, ["Recipe": 0])
        // A single letter is not looked for, a single kanji is.
        XCTAssertFalse(SearchedWords("r").areInDocuments)
        XCTAssertTrue(SearchedWords("税").areInDocuments)
        let none = await found("", by: search)
        XCTAssertEqual(none, [:])
    }

    /// Several words need not stand together; where they do, only that place counts.
    func testFindsSeveralWords() async throws {
        try open("Lease.pdf", pages: ["Rent", "Garden", "Rent and garden", "Garden, rent, rent"])
        let search = DocumentTextSearch(store: history.textStore)
        await search.read(history.files)
        func places(_ text: String) async -> [String] {
            await search.find(SearchedWords(text))
            return search.found.values.first?.places.map { "\($0.pageIndex) \($0.word) \($0.indexOnPage)" } ?? []
        }
        // Only the pages with both, and what shows beside the first word is not told again.
        let apart = await places("garden rent")
        XCTAssertEqual(apart, ["2 rent 0", "3 garden 0"])
        let together = await places("and  garden")
        XCTAssertEqual(together, ["2 and garden 0"])
        let everyPlace = await places("rent")
        XCTAssertEqual(everyPlace, ["0 rent 0", "2 rent 0", "3 rent 0"])
        // A word that is missing is told, as it may be in the file's name.
        await search.find(SearchedWords("rent tokyo"))
        XCTAssertEqual(search.found.values.first?.words, ["rent"])
        await search.find(SearchedWords("tokyo"))
        XCTAssertTrue(search.found.isEmpty)
    }

    /// A document with a word to leave out is told as such, wherever the other words are.
    func testTellsAWordToLeaveOut() async throws {
        try open("Lease.pdf", pages: ["Monthly rent", "Draft"])
        let search = DocumentTextSearch(store: history.textStore)
        await search.read(history.files)
        for (text, leavesOut) in [("rent -draft", true), ("-draft", true), ("rent -garden", false)] {
            await search.find(SearchedWords(text))
            XCTAssertEqual(search.found.values.first?.hasWordToLeaveOut ?? false, leavesOut, text)
        }
        XCTAssertEqual(search.found.values.first?.places.count, 1)
        await search.find(SearchedWords("-garden"))
        XCTAssertTrue(search.found.isEmpty)
        // The long vowel mark belongs to the word.
        XCTAssertEqual(SearchedWords("データ ーム -下書き").toLeaveOut, ["下書き"])
        XCTAssertFalse(SearchedWords("- -a").areInDocuments)
    }

    /// A word on every line is not followed through the whole book.
    func testPlacesAreLimited() async throws {
        try open("Long.pdf", pages: Array(repeating: "Rent", count: 101))
        let file = try XCTUnwrap(history.files.first), text = try XCTUnwrap(history.textStore.currentText(of: file))
        XCTAssertEqual(text.find(SearchedWords("rent"))?.places.count, SearchableText.placesLimit)
    }

    /// The place chosen is the one that the document's own Find marks, also further down the page.
    func testAPlaceIsTheOneFindMarks() throws {
        let document = Fixtures.document(pages: ["Rent", "Rent, rent, rent"].map { text in { Fixtures.drawText(text, in: $0) } })
        let model = ViewerModel(document: document), view = PDFView()
        view.document = document
        model.attach(view)
        model.goOnReading(at: .init(pageIndex: 1, foundText: "rent", foundTextIndex: 2))
        XCTAssertEqual(model.currentMatchIndex, 3)
        // Fewer on the page than were there when it was read: the first one has to do.
        model.goOnReading(at: .init(pageIndex: 0, foundText: "rent", foundTextIndex: 1))
        XCTAssertEqual(model.currentMatchIndex, 0)
    }

    /// What is found shows while other files are still to be read.
    func testFilesReadAfterTheSearchBeganAreSearched() async throws {
        try open("Lease.pdf", pages: ["Monthly rent"])
        let search = DocumentTextSearch(store: history.textStore)
        await search.find(SearchedWords("rent"))
        XCTAssertTrue(search.found.isEmpty)
        await search.read(history.files)
        XCTAssertEqual(search.found.count, 1)
        search.end()
        XCTAssertTrue(search.found.isEmpty)
    }

    /// The kept text serves until the file changes, and goes with the file's place in the history.
    func testKeptTextFollowsTheFile() async throws {
        let url = try open("Lease.pdf", pages: ["Monthly rent"])
        let file = try XCTUnwrap(history.files.first), store = history.textStore
        await DocumentTextSearch(store: store).read(history.files)
        let kept = try XCTUnwrap(store.text(of: file.id))
        XCTAssertEqual(kept.pages.count, 1)
        store.forgetIfChanged(file.id, at: url)
        XCTAssertNotNil(store.text(of: file.id))

        // Blacked out, for instance: the old words are gone when the document closes.
        try open("Lease.pdf", pages: ["Nothing to see here", "Nor here"])
        store.forgetIfChanged(file.id, at: url)
        XCTAssertEqual(keptTexts, 0)
        let search = DocumentTextSearch(store: store)
        await search.read(history.files)
        let old = await found("rent", by: search), new = await found("nor here", by: search)
        XCTAssertEqual(old, [:])
        XCTAssertEqual(new, ["Lease": 1])

        XCTAssertEqual(keptTexts, 1)
        history.remove(history.files)
        XCTAssertEqual(keptTexts, 0)
    }

    /// The text behind a password is not kept.
    func testTextBehindAPasswordIsNotKept() async throws {
        try open("Secret.pdf", pages: ["Monthly rent"], options: [.userPasswordOption: "u", .ownerPasswordOption: "o"])
        let search = DocumentTextSearch(store: history.textStore)
        await search.read(history.files)
        let matches = await found("rent", by: search)
        XCTAssertEqual(matches, [:])
        let file = try XCTUnwrap(history.files.first)
        XCTAssertEqual(history.textStore.text(of: file.id)?.pages, [])
    }

    /// Writes a scan: each page is only a picture of a line of text.
    private func openScan(_ name: String, pages: [String]) throws {
        let scan = PDFDocument()
        for text in pages {
            let typed = Fixtures.document(pages: [{ Fixtures.drawText(text, in: $0) }])
            let picture = try XCTUnwrap(typed.page(at: 0)?.picture(resolution: 200, showingAnnotations: false))
            let page = try XCTUnwrap(PDFPage(image: NSImage(cgImage: picture, size: Fixtures.pageBox.size)))
            scan.insert(page, at: scan.pageCount)
        }
        let url = folder.appending(path: name)
        XCTAssertTrue(scan.write(to: url))
        history.fileOpened(url)
    }

    /// The words on a scanned page are found as well, and what was read of it is kept.
    func testFindsTextOnScannedPages() async throws {
        try openScan("Scan.pdf", pages: ["Nothing", "Rent", "Garden", "Kitchen", "Window", "Harbor"])
        let file = try XCTUnwrap(history.files.first), store = history.textStore
        let unread = try XCTUnwrap(store.currentText(of: file))
        XCTAssertEqual(unread.scannedPages, Array(0..<6))
        // Stopped after a few pages, the next search goes on from there.
        let begun = try XCTUnwrap(store.readingScannedPages(4, of: file, in: unread))
        XCTAssertEqual(begun.scannedPages, [4, 5])
        XCTAssertEqual(store.currentText(of: file), begun)

        let search = DocumentTextSearch(store: store)
        await search.read(history.files)
        XCTAssertEqual(search.scannedPageCount, 0)
        let early = await found("rent", by: search), late = await found("harbor", by: search)
        XCTAssertEqual(early, ["Scan": 1])
        XCTAssertEqual(late, ["Scan": 5])
        XCTAssertEqual(store.text(of: file.id)?.scannedPages, [])

        // Taken out of the history while it is read, it must not come back.
        history.remove([file])
        XCTAssertNil(store.readingScannedPages(4, of: file, in: unread))
        XCTAssertEqual(keptTexts, 0)
    }
}
