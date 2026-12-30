import PDFKit
import XCTest
@testable import KaruwazaPDF

/// The find result as VoiceOver hears it: announced after each search and each step, and read
/// in place of the bar's bare "N of M", so it has to follow the match the view shows.
@MainActor
final class FindStatusTests: XCTestCase {
    /// The words name the current match and the total, follow Next and Previous around both
    /// ends, say when nothing matched, and say nothing before a search or after clearing it.
    func testDescriptionFollowsTheCurrentMatch() throws {
        let document = Fixtures.document(pages: [
            { Fixtures.drawText("apple", in: $0) },
            { Fixtures.drawText("apple", in: $0) },
            { Fixtures.drawText("pear", in: $0) },
        ])
        let (model, _) = Fixtures.model(for: document)
        XCTAssertNil(model.findStatusDescription, "nothing to say before a search")

        model.findText = "apple"
        model.find()
        XCTAssertEqual(model.findMatches.count, 2, "one match on each of the two pages")
        // Checked by its numbers, as the words are in the language the app runs in.
        let first = try XCTUnwrap(model.findStatusDescription)
        XCTAssertTrue(first.contains("1") && first.contains("2"), "the first of two matches: \(first)")

        model.findPrevious()
        let last = try XCTUnwrap(model.findStatusDescription)
        XCTAssertFalse(last.contains("1"), "Previous from the first match wraps to the second of two: \(last)")

        model.findText = "plum"
        model.find()
        let none = try XCTUnwrap(model.findStatusDescription, "a search that found nothing says so")
        XCTAssertNil(none.rangeOfCharacter(from: .decimalDigits), "no match number to give: \(none)")

        model.clearFind()
        XCTAssertNil(model.findStatusDescription, "a cleared search has nothing to say")
    }

    /// Return goes on to the next match while the text is the one searched for, and searches again
    /// from the first match once it is another.
    func testReturnGoesOnToTheNextMatch() {
        let document = Fixtures.document(pages: ["apple", "apple", "pear"].map { word in
            { Fixtures.drawText(word, in: $0) }
        })
        let (model, _) = Fixtures.model(for: document)
        model.findText = "apple"
        model.findOrGoToNextMatch()
        XCTAssertEqual(model.currentMatchIndex, 0, "the first Return searches")
        model.findText = " apple "
        model.findOrGoToNextMatch()
        XCTAssertEqual(model.currentMatchIndex, 1, "spaces around it do not make it another text")
        model.findOrGoToNextMatch()
        XCTAssertEqual(model.currentMatchIndex, 0, "after the last match comes the first")

        model.findText = "pear"
        model.findOrGoToNextMatch()
        XCTAssertEqual(model.searchedText, "pear")
        XCTAssertEqual(model.findMatches.count, 1)
        model.findText = ""
        model.findOrGoToNextMatch()
        XCTAssertNil(model.searchedText, "an empty field clears the results")
    }

    /// Find (⌘F) only opens a closed search, since asking for the cursor too can close it again;
    /// while a search is open it asks for the cursor, and leaves the text and matches alone.
    func testFindAsksForTheCursorAgainDuringASearch() {
        let document = Fixtures.document(pages: [{ Fixtures.drawText("apple", in: $0) }])
        let (model, _) = Fixtures.model(for: document)

        let firstRequest = model.findFieldFocusRequests
        model.openFindField()
        XCTAssertTrue(model.isFindFieldOpen)
        XCTAssertEqual(model.findFieldFocusRequests, firstRequest, "opening brings the cursor by itself")
        model.findText = "apple"
        model.find()

        model.openFindField()
        XCTAssertNotEqual(model.findFieldFocusRequests, firstRequest, "the second Find has to be seen as a new request")
        XCTAssertEqual(model.findText, "apple")
        XCTAssertEqual(model.findMatches.count, 1, "the matches stay for Find Next")
    }

    /// Page edits keep the find results: matches on pages that are gone leave, those on pages that
    /// come back or are new join, and the current match stays the same one while it exists.
    func testMatchesFollowPageEdits() throws {
        let document = Fixtures.document(pages: ["apple", "apple", "pear", "apple"].map { word in
            { Fixtures.drawText(word, in: $0) }
        })
        let (model, undoManager) = Fixtures.model(for: document, mode: .organizing)
        let view = PDFView(frame: CGRect(x: 0, y: 0, width: 400, height: 500))
        view.document = document
        model.attach(view)
        let pages = try (0..<4).map { try XCTUnwrap(document.page(at: $0)) }
        /// The pages the matches are on and the current one's, as the view was told them too.
        func expect(_ matchPages: [PDFPage], current: Int?, _ when: String, line: UInt = #line) {
            XCTAssertEqual(model.findMatches.compactMap(\.pages.first), matchPages, when, line: line)
            XCTAssertEqual(model.findMatches.map { $0.string ?? "" }, matchPages.map { _ in "apple" }, when, line: line)
            XCTAssertEqual(model.currentMatchIndex, current, when, line: line)
            XCTAssertEqual(view.highlightedSelections?.count ?? 0, matchPages.count, when, line: line)
            XCTAssertEqual(view.currentSelection?.pages.first, current.map { matchPages[$0] }, when, line: line)
        }
        model.findText = "apple"
        model.find()
        model.findNext()
        expect([pages[0], pages[1], pages[3]], current: 1, "found")

        // The page of the current match goes: the next match is current.
        Fixtures.asOneStep(undoManager) { model.deletePages(at: [1]) }
        expect([pages[0], pages[3]], current: 1, "its page deleted")
        undoManager.undo()
        expect([pages[0], pages[1], pages[3]], current: 2, "undone, still on the same match")

        // The last match goes with its page: the one before it is current.
        Fixtures.asOneStep(undoManager) { model.deletePages(at: [3]) }
        expect([pages[0], pages[1]], current: 1, "the last page deleted")
        undoManager.undo()

        Fixtures.asOneStep(undoManager) { model.movePage(from: 3, to: 0) }
        expect([pages[3], pages[0], pages[1]], current: 2, "another page moved before it")
        undoManager.undo()

        model.choose(.editing)
        // Swapped for pages with and without the word, as Recognize Text and Black Out do.
        let words = Fixtures.document(pages: [{ Fixtures.drawText("apple", in: $0) }, { Fixtures.drawText("plum", in: $0) }])
        let (withWord, without) = (try XCTUnwrap(words.page(at: 0)), try XCTUnwrap(words.page(at: 1)))
        Fixtures.asOneStep(undoManager) {
            model.apply(.replace([PageReplacement(old: pages[1], new: without),
                                  PageReplacement(old: pages[2], new: withWord)]), actionName: "Replace")
        }
        expect([pages[0], withWord, pages[3]], current: 1, "pages swapped")
    }

    /// With every match gone the search says so, and Undo brings the matches back.
    func testNoMatchesLeftAfterAPageEdit() {
        let document = Fixtures.document(pages: [{ Fixtures.drawText("apple", in: $0) }, { Fixtures.drawText("pear", in: $0) }])
        let (model, undoManager) = Fixtures.model(for: document, mode: .organizing)
        model.findText = "apple"
        model.find()
        Fixtures.asOneStep(undoManager) { model.deletePages(at: [0]) }
        XCTAssertNil(model.currentMatchIndex)
        XCTAssertNotNil(model.findStatusDescription, "says that nothing matches")
        undoManager.undo()
        XCTAssertEqual(model.findMatches.count, 1)
        XCTAssertEqual(model.currentMatchIndex, 0)
        // Without a search open, a page edit does not start one.
        model.clearFind()
        Fixtures.asOneStep(undoManager) { model.rotateRight(pagesAt: [0]) }
        XCTAssertNil(model.searchedText)
    }
}
