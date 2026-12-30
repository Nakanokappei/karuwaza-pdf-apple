import PDFKit
import XCTest
@testable import KaruwazaPDF

/// Bookmark edits change the outline that Save writes, and each one is a single undo step.
@MainActor
final class BookmarkEditingTests: XCTestCase {
    /// The top-level bookmark names of a document as Save would write it.
    private func savedTitles(of document: PDFDocument) throws -> [String] {
        let saved = try XCTUnwrap(PDFDocument(data: try XCTUnwrap(document.dataRepresentation())))
        guard let root = saved.outlineRoot else { return [] }
        return (0..<root.numberOfChildren).map { root.child(at: $0)?.label ?? "" }
    }

    /// Puts a table of contents entry at the end of the top level, as a file brings it along.
    private func addTableOfContentsEntry(_ title: String, forPageAt pageIndex: Int, to model: ViewerModel) throws {
        if model.document.outlineRoot == nil { model.document.outlineRoot = PDFOutline() }
        let root = try XCTUnwrap(model.document.outlineRoot)
        let entry = PDFOutline()
        entry.label = title
        entry.destination = PDFDestination(page: try XCTUnwrap(model.document.page(at: pageIndex)), at: .zero)
        root.insertChild(entry, at: root.numberOfChildren)
        model.loadBookmarks()
    }

    /// The pages marked as having a bookmark, on the pages and on the thumbnails alike.
    private func bookmarkedPages(in model: ViewerModel) -> [Int] {
        (0..<model.pageCount).filter { model.isBookmarked(pageAt: $0) }
    }

    /// The heading's name in the language the tests run in.
    private var heading: String { String(localized: "Bookmarks") }

    func testClickAddsAndDeletesThePagesBookmarkEachInOneStep() throws {
        let document = Fixtures.document(pages: [{ _ in }, { _ in }, { _ in }])
        let (model, undoManager) = Fixtures.model(for: document)
        XCTAssertTrue(model.bookmarks.isEmpty)

        Fixtures.asOneStep(undoManager) { model.toggleBookmark(forPageAt: 2) }
        XCTAssertEqual(bookmarkedPages(in: model), [2])

        // The saved file has the bookmark, it leads to its page, and the mark is there on reopening.
        let saved = try XCTUnwrap(PDFDocument(data: try XCTUnwrap(document.dataRepresentation())))
        let bookmark = try XCTUnwrap(saved.outlineRoot?.child(at: 0)?.child(at: 0))
        let page = try XCTUnwrap(bookmark.destination?.page)
        XCTAssertEqual(saved.index(for: page), 2)
        XCTAssertEqual(bookmark.label, model.defaultBookmarkTitle(forPageAt: 2))
        XCTAssertEqual(bookmarkedPages(in: ViewerModel(document: saved)), [2])
        // The mark is no part of the page.
        XCTAssertEqual(saved.page(at: 2)?.annotations.count, 0)

        // The second click deletes it, and the heading with it.
        Fixtures.asOneStep(undoManager) { model.toggleBookmark(forPageAt: 2) }
        XCTAssertEqual(bookmarkedPages(in: model), [])
        XCTAssertEqual(try savedTree(of: document), [])

        undoManager.undo()
        XCTAssertEqual(bookmarkedPages(in: model), [2])
        undoManager.undo()
        XCTAssertEqual(bookmarkedPages(in: model), [])
        XCTAssertFalse(undoManager.canUndo)
        undoManager.redo()
        XCTAssertEqual(bookmarkedPages(in: model), [2])
        undoManager.redo()
        XCTAssertEqual(try savedTree(of: document), [])
    }

    func testBookmarksAreListedInPageOrder() throws {
        let document = Fixtures.document(pages: [{ _ in }, { _ in }, { _ in }, { _ in }])
        let (model, undoManager) = Fixtures.model(for: document)
        for index in [2, 0, 3, 1] {
            Fixtures.asOneStep(undoManager) { model.toggleBookmark(forPageAt: index) }
        }
        let titles = (0..<4).map { "  " + model.defaultBookmarkTitle(forPageAt: $0) }
        XCTAssertEqual(try savedTree(of: document), [heading] + titles)
    }

    func testTableOfContentsIsNeitherMarkedNorDeleted() throws {
        let (model, undoManager, document) = try modelWithNestedBookmarks()
        let tableOfContents = try savedTree(of: document)
        // Page 2 has an entry with nested ones, all leading to it, and still counts as unmarked.
        XCTAssertEqual(bookmarkedPages(in: model), [])

        Fixtures.asOneStep(undoManager) { model.toggleBookmark(forPageAt: 1) }
        XCTAssertEqual(bookmarkedPages(in: model), [1])
        XCTAssertEqual(try savedTree(of: document),
                       tableOfContents + [heading, "  " + model.defaultBookmarkTitle(forPageAt: 1)])

        Fixtures.asOneStep(undoManager) { model.toggleBookmark(forPageAt: 1) }
        XCTAssertEqual(bookmarkedPages(in: model), [])
        XCTAssertEqual(try savedTree(of: document), tableOfContents)
        undoManager.undo()
        undoManager.undo()
        XCTAssertEqual(try savedTree(of: document), tableOfContents)
    }

    func testAChapterNamedLikeTheHeadingIsNotTheHeading() throws {
        let document = Fixtures.document(pages: [{ _ in }, { _ in }])
        let (model, undoManager) = Fixtures.model(for: document)
        try addTableOfContentsEntry(heading, forPageAt: 0, to: model)
        XCTAssertNil(model.bookmarksHeadingPath)
        Fixtures.asOneStep(undoManager) { model.toggleBookmark(forPageAt: 1) }
        XCTAssertEqual(model.bookmarksHeadingPath, [1])
        XCTAssertEqual(bookmarkedPages(in: model), [1])
    }

    func testHeadingOfAnotherLanguageIsFound() throws {
        for name in ["Bookmarks", "しおり"] {
            let document = Fixtures.document(pages: [{ _ in }])
            let (model, undoManager) = Fixtures.model(for: document)
            Fixtures.asOneStep(undoManager) { model.toggleBookmark(forPageAt: 0) }
            model.outline(at: [0])?.label = name
            let saved = try XCTUnwrap(PDFDocument(data: try XCTUnwrap(document.dataRepresentation())))
            XCTAssertEqual(bookmarkedPages(in: ViewerModel(document: saved)), [0], name)
        }
    }

    func testDeletingAPagesBookmarkKeepsThoseNestedInIt() throws {
        let document = Fixtures.document(pages: [{ _ in }, { _ in }, { _ in }, { _ in }])
        let (model, undoManager) = Fixtures.model(for: document)
        Fixtures.asOneStep(undoManager) { model.addBookmarks(forPagesAt: [0, 1, 2, 3]) }
        // Pages 2 and 3 go under page 1's bookmark.
        Fixtures.asOneStep(undoManager) { model.indentBookmark(at: [0, 1]) }
        Fixtures.asOneStep(undoManager) { model.indentBookmark(at: [0, 1]) }
        let nested = try savedTree(of: document)
        XCTAssertEqual(bookmarkedPages(in: model), [0, 1, 2, 3])

        Fixtures.asOneStep(undoManager) { model.toggleBookmark(forPageAt: 0) }
        XCTAssertEqual(bookmarkedPages(in: model), [1, 2, 3])
        XCTAssertEqual(try savedTree(of: document),
                       [heading] + (1..<4).map { "  " + model.defaultBookmarkTitle(forPageAt: $0) })
        undoManager.undo()
        XCTAssertEqual(try savedTree(of: document), nested)
    }

    func testSeveralPagesAreBookmarkedAndCleanedUpTogether() throws {
        let document = Fixtures.document(pages: [{ _ in }, { _ in }, { _ in }])
        let (model, undoManager) = Fixtures.model(for: document)
        Fixtures.asOneStep(undoManager) { model.toggleBookmark(forPageAt: 1) }
        // A page that has a bookmark does not get a second one.
        Fixtures.asOneStep(undoManager) { model.addBookmarks(forPagesAt: [0, 1, 2]) }
        XCTAssertEqual(try savedTree(of: document).count, 4)
        Fixtures.asOneStep(undoManager) { model.deleteBookmarks(forPagesAt: [0, 1, 2]) }
        XCTAssertEqual(try savedTree(of: document), [])
        undoManager.undo()
        XCTAssertEqual(bookmarkedPages(in: model), [0, 1, 2])
        undoManager.undo()
        XCTAssertEqual(bookmarkedPages(in: model), [1])
    }

    func testMarksFollowMovedAndDeletedPages() throws {
        let document = Fixtures.document(pages: [{ _ in }, { _ in }, { _ in }])
        let (model, undoManager) = Fixtures.model(for: document, mode: .organizing)
        Fixtures.asOneStep(undoManager) { model.toggleBookmark(forPageAt: 2) }
        Fixtures.asOneStep(undoManager) { model.movePage(from: 2, to: 0) }
        XCTAssertEqual(bookmarkedPages(in: model), [0])
        Fixtures.asOneStep(undoManager) { model.deletePages(at: [0]) }
        XCTAssertEqual(bookmarkedPages(in: model), [])
        undoManager.undo()
        XCTAssertEqual(bookmarkedPages(in: model), [0])
    }

    func testDeletingTheLastPageBookmarkInTheListTakesTheHeadingAlong() throws {
        let document = Fixtures.document(pages: [{ _ in }, { _ in }])
        let (model, undoManager) = Fixtures.model(for: document)
        Fixtures.asOneStep(undoManager) { model.toggleBookmark(forPageAt: 0) }
        Fixtures.asOneStep(undoManager) { model.deleteBookmark(at: [0, 0]) }
        XCTAssertEqual(try savedTree(of: document), [])
        undoManager.undo()
        XCTAssertEqual(bookmarkedPages(in: model), [0])
        // The heading keeps its name and its level, by which it is found.
        XCTAssertFalse(model.canRenameBookmark(at: [0]))
        XCTAssertTrue(model.canRenameBookmark(at: [0, 0]))
    }

    func testRenameDeleteAndMoveAreSavedAndEachUndoesInOneStep() throws {
        let document = Fixtures.document(pages: [{ _ in }, { _ in }, { _ in }])
        let (model, undoManager) = Fixtures.model(for: document)
        for (index, title) in ["A", "B", "C"].enumerated() {
            try addTableOfContentsEntry(title, forPageAt: index, to: model)
        }

        Fixtures.asOneStep(undoManager) { model.renameBookmark(at: [1], to: "Chapter B") }
        XCTAssertEqual(try savedTitles(of: document), ["A", "Chapter B", "C"])

        // Moving the last one to the front keeps every bookmark, in the new order.
        Fixtures.asOneStep(undoManager) { model.moveBookmark(under: [], from: 2, to: 0) }
        XCTAssertEqual(try savedTitles(of: document), ["C", "A", "Chapter B"])

        Fixtures.asOneStep(undoManager) { model.deleteBookmark(at: [1]) }
        XCTAssertEqual(try savedTitles(of: document), ["C", "Chapter B"])
        XCTAssertEqual(model.bookmarks.map(\.title), ["C", "Chapter B"])

        // Each Undo walks back exactly one edit, and Redo brings it again.
        undoManager.undo()
        XCTAssertEqual(model.bookmarks.map(\.title), ["C", "A", "Chapter B"])
        undoManager.undo()
        XCTAssertEqual(model.bookmarks.map(\.title), ["A", "Chapter B", "C"])
        undoManager.undo()
        XCTAssertEqual(model.bookmarks.map(\.title), ["A", "B", "C"])
        undoManager.redo()
        XCTAssertEqual(model.bookmarks.map(\.title), ["A", "Chapter B", "C"])
    }

    func testNestedBookmarksMoveWithinTheirParentAndGoWithItWhenDeleted() throws {
        let document = Fixtures.document(pages: [{ _ in }, { _ in }])
        let (model, undoManager) = Fixtures.model(for: document)
        try addTableOfContentsEntry("Part", forPageAt: 0, to: model)
        // Nested bookmarks come from the file in practice; build two under the first one.
        let part = try XCTUnwrap(model.outline(at: [0]))
        for (index, title) in ["x", "y"].enumerated() {
            let child = PDFOutline()
            child.label = title
            part.insertChild(child, at: index)
        }
        model.loadBookmarks()

        Fixtures.asOneStep(undoManager) { model.moveBookmark(under: [0], from: 1, to: 0) }
        XCTAssertEqual(model.bookmarks.first?.children?.map(\.title), ["y", "x"])

        Fixtures.asOneStep(undoManager) { model.deleteBookmark(at: [0]) }
        XCTAssertTrue(model.bookmarks.isEmpty)
        // Undo puts the part back with its nested bookmarks, in the order they had.
        undoManager.undo()
        XCTAssertEqual(model.bookmarks.first?.children?.map(\.title), ["y", "x"])
    }

    /// The saved outline as "name" lines, two spaces of indent per level, read back from the
    /// bytes Save would write.
    private func savedTree(of document: PDFDocument) throws -> [String] {
        let saved = try XCTUnwrap(PDFDocument(data: try XCTUnwrap(document.dataRepresentation())))
        func lines(under outline: PDFOutline, depth: Int) -> [String] {
            (0..<outline.numberOfChildren).flatMap { index -> [String] in
                guard let child = outline.child(at: index) else { return [] }
                let indent = String(repeating: "  ", count: depth)
                return [indent + (child.label ?? "")] + lines(under: child, depth: depth + 1)
            }
        }
        return saved.outlineRoot.map { lines(under: $0, depth: 0) } ?? []
    }

    /// Top-level bookmarks A, B, C, with B holding b1 and b2.
    private func modelWithNestedBookmarks() throws -> (ViewerModel, UndoManager, PDFDocument) {
        let document = Fixtures.document(pages: [{ _ in }, { _ in }, { _ in }])
        let (model, undoManager) = Fixtures.model(for: document)
        for (index, title) in ["A", "B", "C"].enumerated() {
            try addTableOfContentsEntry(title, forPageAt: index, to: model)
        }
        let b = try XCTUnwrap(model.outline(at: [1]))
        for (index, title) in ["b1", "b2"].enumerated() {
            let child = PDFOutline()
            child.label = title
            child.destination = PDFDestination(page: try XCTUnwrap(document.page(at: 1)), at: .zero)
            b.insertChild(child, at: index)
        }
        model.loadBookmarks()
        undoManager.removeAllActions()
        return (model, undoManager, document)
    }

    func testBookmarkMovesUnderAnotherParentAndUndoPutsItBack() throws {
        let (model, undoManager, document) = try modelWithNestedBookmarks()
        let original = try savedTree(of: document)
        XCTAssertEqual(original, ["A", "B", "  b1", "  b2", "C"])

        // C goes under A, and A ends up holding it in the saved file.
        Fixtures.asOneStep(undoManager) { model.moveBookmark(at: [2], toParentAt: [0], index: 0) }
        XCTAssertEqual(try savedTree(of: document), ["A", "  C", "B", "  b1", "  b2"])

        // b2 moves from B to A, after C: the parents differ and neither path shifts.
        Fixtures.asOneStep(undoManager) { model.moveBookmark(at: [1, 1], toParentAt: [0], index: 1) }
        XCTAssertEqual(try savedTree(of: document), ["A", "  C", "  b2", "B", "  b1"])
        XCTAssertEqual(model.bookmarks.first?.children?.map(\.title), ["C", "b2"])

        // Each Undo walks back one move, and Redo brings it again.
        undoManager.undo()
        XCTAssertEqual(try savedTree(of: document), ["A", "  C", "B", "  b1", "  b2"])
        undoManager.undo()
        XCTAssertEqual(try savedTree(of: document), original)
        undoManager.redo()
        XCTAssertEqual(try savedTree(of: document), ["A", "  C", "B", "  b1", "  b2"])
    }

    func testOutdentAndMoveToTopLevelAreSavedAndUndone() throws {
        let (model, undoManager, document) = try modelWithNestedBookmarks()

        // Outdent puts b1 just below B, one level up.
        XCTAssertTrue(model.canOutdentBookmark(at: [1, 0]))
        XCTAssertFalse(model.canOutdentBookmark(at: [1]))
        Fixtures.asOneStep(undoManager) { model.outdentBookmark(at: [1, 0]) }
        XCTAssertEqual(try savedTree(of: document), ["A", "B", "  b2", "b1", "C"])

        // A nested bookmark goes to the front of the top level; the moved bookmark was above
        // its new place's later siblings, so their paths shift and the move must follow them.
        Fixtures.asOneStep(undoManager) { model.moveBookmark(at: [1, 0], toParentAt: [], index: 0) }
        XCTAssertEqual(try savedTree(of: document), ["b2", "A", "B", "b1", "C"])

        undoManager.undo()
        XCTAssertEqual(try savedTree(of: document), ["A", "B", "  b2", "b1", "C"])
        undoManager.undo()
        XCTAssertEqual(try savedTree(of: document), ["A", "B", "  b1", "  b2", "C"])
    }

    func testIndentPutsTheBookmarkLastInTheOneAboveAndCarriesItsChildren() throws {
        let (model, undoManager, document) = try modelWithNestedBookmarks()

        // The first bookmark has nothing above it to go into.
        XCTAssertFalse(model.canIndentBookmark(at: [0]))
        XCTAssertTrue(model.canIndentBookmark(at: [1]))
        // B goes into A with b1 and b2 still inside it.
        Fixtures.asOneStep(undoManager) { model.indentBookmark(at: [1]) }
        XCTAssertEqual(try savedTree(of: document), ["A", "  B", "    b1", "    b2", "C"])
        // C goes in after B, as A's last bookmark.
        Fixtures.asOneStep(undoManager) { model.indentBookmark(at: [1]) }
        XCTAssertEqual(try savedTree(of: document), ["A", "  B", "    b1", "    b2", "  C"])

        undoManager.undo()
        undoManager.undo()
        XCTAssertEqual(try savedTree(of: document), ["A", "B", "  b1", "  b2", "C"])
    }

    func testBookmarkCannotMoveIntoItselfOrItsNestedBookmarks() throws {
        let (model, undoManager, document) = try modelWithNestedBookmarks()
        let original = try savedTree(of: document)

        // Into itself, and into its own nested bookmark: nothing changes and no undo step.
        model.moveBookmark(at: [1], toParentAt: [1], index: 0)
        model.moveBookmark(at: [1], toParentAt: [1, 0], index: 0)
        // A position past the end of the new parent is refused too.
        model.moveBookmark(at: [2], toParentAt: [0], index: 5)
        XCTAssertEqual(try savedTree(of: document), original)
        XCTAssertFalse(undoManager.canUndo)
    }
}
