import PDFKit
import XCTest
@testable import KaruwazaPDF

/// Where selected text stands, also when PDFKit no longer tells, as once a page with a
/// table or columns has been shown.
@MainActor
final class SelectionPlaceTests: XCTestCase {
    /// A selection whose bounds are empty, as PDFKit gives them on such a page.
    private final class SelectionWithoutBounds: PDFSelection {
        override func bounds(for page: PDFPage) -> CGRect { .null }
    }

    /// A page with words in two columns, so that the same word stands in several places.
    private func page(turned rotation: Int = 0) throws -> PDFPage {
        let document = Fixtures.document(pages: [{ context in
            for (x, y) in [(0, 0), (140, 0), (0, -60), (140, -60)] {
                context.saveGState()
                context.translateBy(x: CGFloat(x), y: CGFloat(y))
                Fixtures.drawText("a word", in: context)
                context.restoreGState()
            }
        }])
        document.page(at: 0)?.rotation = rotation
        // Read back, as the rotation counts for the text only in a file that was opened with it.
        let opened = try XCTUnwrap(PDFDocument(data: try XCTUnwrap(document.dataRepresentation())))
        keptDocuments.append(opened)
        return try XCTUnwrap(opened.page(at: 0))
    }

    /// Pages do not keep their document alive.
    private var keptDocuments: [PDFDocument] = []

    /// The copy gives each match the same place as PDFKit does, upright and turned.
    func testPlaceInCopyIsWherePDFKitPutsTheText() throws {
        for rotation in [0, 90, 180, 270] {
            let page = try page(turned: rotation)
            let matches = try XCTUnwrap(page.document).findMatches(for: "word")
            XCTAssertEqual(matches.count, 4)
            for match in matches {
                let expected = match.bounds(for: page)
                let place = try XCTUnwrap(SelectionPlaces().placeInUnshownCopy(of: match, on: page))
                XCTAssertEqual(place.minX, expected.minX, accuracy: 1, "turned \(rotation)")
                XCTAssertEqual(place.maxX, expected.maxX, accuracy: 1, "turned \(rotation)")
                XCTAssertEqual(place.minY, expected.minY, accuracy: 1, "turned \(rotation)")
                XCTAssertEqual(place.maxY, expected.maxY, accuracy: 1, "turned \(rotation)")
            }
        }
    }

    /// Without bounds from PDFKit the place comes from the copy; with nothing selected there is none.
    func testPlaceWithoutBounds() throws {
        let page = try page()
        let document = try XCTUnwrap(page.document)
        let match = try XCTUnwrap(document.findMatches(for: "word").last)
        let selection = SelectionWithoutBounds(document: document)
        XCTAssertNil(SelectionPlaces().place(of: selection, on: page), "nothing selected")
        selection.add(match)
        let place = try XCTUnwrap(SelectionPlaces().place(of: selection, on: page))
        XCTAssertEqual(place.midX, match.bounds(for: page).midX, accuracy: 1)
        XCTAssertEqual(place.midY, match.bounds(for: page).midY, accuracy: 1)
    }

    /// A selection that kept its bounds while its characters became others, as a match of Find does
    /// when PDFKit puts the page's text in another order.
    private final class OutdatedSelection: PDFSelection {
        var keptBounds = CGRect.null
        override func bounds(for page: PDFPage) -> CGRect { keptBounds }
    }

    /// Highlight then marks the text inside the bounds, not what the characters now are.
    func testLinesOfAnOutdatedSelectionAreThoseInItsBounds() throws {
        let page = try page()
        let document = try XCTUnwrap(page.document)
        let matches = document.findMatches(for: "word")
        let selection = OutdatedSelection(document: document)
        selection.add(try XCTUnwrap(matches.first))
        selection.keptBounds = try XCTUnwrap(matches.last).bounds(for: page)
        let places = SelectionPlaces().linePlaces(of: selection, on: page)
        XCTAssertEqual(places.count, 1)
        let place = try XCTUnwrap(places.first)
        XCTAssertEqual(place.midX, selection.keptBounds.midX, accuracy: 1)
        XCTAssertEqual(place.midY, selection.keptBounds.midY, accuracy: 1)
    }

    /// PDFKit draws the highlight of a match from a copy of a copy. Also when the characters became
    /// others, as here the first word became the last, copies stand where the match was found.
    func testCopiesOfAMatchStandWhereItWasFound() throws {
        let page = try page()
        let document = try XCTUnwrap(page.document)
        let matches = document.findMatches(for: "word")
        let found = try XCTUnwrap(matches.last).bounds(for: page)
        let outdated = OutdatedSelection(document: document)
        outdated.add(try XCTUnwrap(matches.first))
        outdated.keptBounds = found
        for selection in [try XCTUnwrap(matches.last), outdated] {
            let match = FindMatch(selection, on: page, places: SelectionPlaces())
            match.color = .red
            let copy = try XCTUnwrap(match.copy() as? PDFSelection)
            let copyOfCopy = try XCTUnwrap(copy.copy() as? PDFSelection)
            // Not the match itself: the outdated one stands for other text, which is what is tried here.
            for copied in [copy, copyOfCopy] {
                XCTAssertEqual(copied.string, "word")
                XCTAssertEqual(copied.color, .red)
                XCTAssertEqual(copied.bounds(for: page).midX, found.midX, accuracy: 1)
                XCTAssertEqual(copied.bounds(for: page).midY, found.midY, accuracy: 1)
            }
        }
    }

    /// A match whose place cannot be told is copied as an empty selection, which iOS can draw.
    func testCopyOfAMatchWithoutAPlaceIsEmpty() throws {
        let page = try page()
        let match = FindMatch(SelectionNotFound(document: try XCTUnwrap(page.document)), on: page, places: SelectionPlaces())
        XCTAssertNil(try XCTUnwrap(match.copy() as? PDFSelection).string)
    }

    /// PDFKit gives an outdated line a range that is not found.
    private final class SelectionNotFound: PDFSelection {
        override func bounds(for page: PDFPage) -> CGRect { .null }
        override func numberOfTextRanges(on page: PDFPage) -> Int { 1 }
        override func range(at index: Int, on page: PDFPage) -> NSRange { NSRange(location: NSNotFound, length: 4) }
    }

    func testARangeThatIsNotFoundHasNoPlace() throws {
        let page = try page()
        let selection = SelectionNotFound(document: try XCTUnwrap(page.document))
        XCTAssertNil(SelectionPlaces().place(of: selection, on: page))
    }

    /// A selection across pages gives each page only its own lines.
    func testLinesOfASelectionAcrossPages() throws {
        let document = Fixtures.document(pages: [{ Fixtures.drawText("first page", in: $0) },
                                                 { Fixtures.drawText("second", in: $0) }])
        let selection = PDFSelection(document: document)
        selection.add(document.findMatches(for: "first page") + document.findMatches(for: "second"))
        let places = SelectionPlaces()
        for (index, text) in ["first page", "second"].enumerated() {
            let page = try XCTUnwrap(document.page(at: index))
            let expected = try XCTUnwrap(document.findMatches(for: text).first).bounds(for: page)
            let lines = places.linePlaces(of: selection, on: page)
            XCTAssertEqual(lines.count, 1, text)
            XCTAssertEqual(try XCTUnwrap(lines.first).width, expected.width, accuracy: 1, text)
        }
    }

    /// Rects one cannot scroll to.
    func testWhatIsNoPlace() {
        XCTAssertFalse(CGRect.null.isPlace)
        XCTAssertFalse(CGRect.infinite.isPlace)
        XCTAssertFalse(CGRect.zero.isPlace)
        XCTAssertFalse(CGRect(x: CGFloat.nan, y: 0, width: 1, height: 1).isPlace)
        XCTAssertTrue(CGRect(x: -5, y: 0, width: 1, height: 1).isPlace)
    }
}
