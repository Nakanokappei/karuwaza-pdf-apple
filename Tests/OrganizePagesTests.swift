import PDFKit
import XCTest
@testable import KaruwazaPDF

/// Organize & Combine Pages: pages of several files laid out in one order, saved as a new PDF or
/// applied to the open document.
@MainActor
final class OrganizePagesTests: XCTestCase {
    private func document(_ texts: String...) -> PDFDocument {
        Fixtures.document(pages: texts.map { text in { Fixtures.drawText(text, in: $0) } })
    }

    private func file(_ name: String, _ document: PDFDocument) throws -> (name: String, data: Data) {
        (name, try XCTUnwrap(document.dataRepresentation()))
    }

    private func texts(_ document: PDFDocument) -> [String] {
        (0..<document.pageCount).map { document.page(at: $0)?.string?.trimmingCharacters(in: .whitespacesAndNewlines) ?? "" }
    }

    private func saved(_ session: OrganizePagesSession) throws -> PDFDocument {
        try XCTUnwrap(PDFDocument(data: XCTUnwrap(session.newPDF()).data))
    }

    /// Bookmarks as "depth label page".
    private func bookmarks(of document: PDFDocument) -> [String] {
        func lines(under outline: PDFOutline?, depth: Int = 0) -> [String] {
            guard let outline else { return [] }
            return (0..<outline.numberOfChildren).compactMap(outline.child).flatMap { bookmark in
                let page = bookmark.place?.page.map { document.index(for: $0) + 1 }
                return ["\(depth) \(bookmark.label ?? "") \(page ?? 0)"] + lines(under: bookmark, depth: depth + 1)
            }
        }
        return lines(under: document.outlineRoot)
    }

    /// Two pages, a chapter on the first with a part on the second, and a link from the first to the second.
    private func markedDocument() throws -> PDFDocument {
        let marked = document("B1", "B2"), root = PDFOutline(), chapter = PDFOutline(), part = PDFOutline()
        let (first, second) = (try XCTUnwrap(marked.page(at: 0)), try XCTUnwrap(marked.page(at: 1)))
        (chapter.label, part.label) = ("Chapter", "Part")
        chapter.destination = PDFDestination(topOf: first)
        part.destination = PDFDestination(page: second, at: CGPoint(x: 0, y: 100))
        chapter.insertChild(part, at: 0)
        root.insertChild(chapter, at: 0)
        marked.outlineRoot = root
        let link = PDFAnnotation(bounds: CGRect(x: 10, y: 10, width: 50, height: 20), forType: .link, withProperties: nil)
        link.action = PDFActionGoTo(destination: PDFDestination(page: second, at: CGPoint(x: 0, y: 200)))
        first.addAnnotation(link)
        return marked
    }

    // MARK: Files

    func testPagesComeInTheOrderOfTheFilesAndFilesCanBeMoved() throws {
        let session = OrganizePagesSession()
        session.add(files: [try file("a.pdf", document("A1", "A2")), try file("b.pdf", document("B1"))])
        XCTAssertEqual(session.listedFiles.map(\.name), ["a", "b"])
        XCTAssertFalse(session.hasUnkeptChanges, "nothing is lost yet")
        XCTAssertNil(session.targetName, "files are not applied to")
        session.moveFiles(from: [1], to: 0)
        XCTAssertEqual(texts(session.model.document), ["B1", "A1", "A2"])
        XCTAssertTrue(session.hasUnkeptChanges)
        session.undoManager.undo()
        XCTAssertEqual(texts(session.model.document), ["A1", "A2", "B1"])
        XCTAssertEqual(session.listedFiles.map(\.name), ["a", "b"], "the list follows the pages")
    }

    /// Pages of two files can be mixed; moving a file then brings its pages together again.
    func testMixedPagesAndMovingTheirFile() throws {
        let session = OrganizePagesSession()
        session.add(files: [try file("a.pdf", document("A1", "A2")), try file("b.pdf", document("B1", "B2"))])
        session.model.movePages(at: [3], toGap: 1)
        XCTAssertEqual(texts(session.model.document), ["A1", "B2", "A2", "B1"])
        XCTAssertEqual(session.listedFiles.map(\.pageCount), [2, 2])
        session.moveFiles(from: [0], to: 2)
        XCTAssertEqual(texts(session.model.document), ["B2", "B1", "A1", "A2"])
    }

    /// Files dropped between two pages go there.
    func testFilesDroppedAmongThePages() throws {
        let session = OrganizePagesSession()
        session.add(files: [try file("a.pdf", document("A1", "A2"))])
        session.add(files: [try file("b.pdf", document("B1", "B2"))], inGap: 1)
        XCTAssertEqual(texts(session.model.document), ["A1", "B1", "B2", "A2"])
    }

    func testRemovingAFileTakesItsPagesAndUndoBringsThemBack() throws {
        let session = OrganizePagesSession()
        session.add(files: [try file("a.pdf", document("A1", "A2"))])
        session.remove(try XCTUnwrap(session.listedFiles.first))
        XCTAssertFalse(session.hasPages, "unlike in a document, no page has to stay")
        session.undoManager.undo()
        XCTAssertEqual(texts(session.model.document), ["A1", "A2"])
        XCTAssertEqual(session.listedFiles.map(\.name), ["a"])
    }

    /// Every file that cannot be read is named, and the others are taken.
    func testFilesThatCannotBeReadAreNamed() throws {
        let session = OrganizePagesSession()
        let locked = try XCTUnwrap(document("L").dataRepresentation(options: [PDFDocumentWriteOption.userPasswordOption: "open",
                                                                              .ownerPasswordOption: "owner"]))
        session.add(files: [try file("a.pdf", document("A1")), ("locked.pdf", locked), ("text.pdf", Data("text".utf8))])
        let notice = try XCTUnwrap(session.notice)
        XCTAssertTrue(notice.contains("locked.pdf") && notice.contains("text.pdf") && !notice.contains("a.pdf"))
        XCTAssertEqual(texts(session.model.document), ["A1"])
    }

    /// Files of the Lounge are read from where they are, and stay as they are.
    func testFilesOfTheLounge() async throws {
        let url = FileManager.default.temporaryDirectory.appending(path: "\(UUID().uuidString).pdf")
        let data = try XCTUnwrap(document("A1", "A2").dataRepresentation())
        try data.write(to: url)
        defer { try? FileManager.default.removeItem(at: url) }
        let session = OrganizePagesSession()
        await session.add([OpenedFile(notInHistoryAt: url)])
        session.model.deletePages(at: [0])
        XCTAssertEqual(texts(session.model.document), ["A2"])
        let now = try Data(contentsOf: url)
        XCTAssertEqual(now, data)
    }

    // MARK: A new PDF

    /// Each file has a bookmark with its name and its own bookmarks below it, and bookmarks and links
    /// still lead to their pages after these were moved.
    func testNewPDFKeepsBookmarksAndLinks() throws {
        let session = OrganizePagesSession()
        session.add(files: [try file("a.pdf", document("A1", "A2")), try file("b.pdf", markedDocument())])
        XCTAssertEqual(bookmarks(of: try saved(session)), ["0 a 1", "0 b 3", "1 Chapter 3", "2 Part 4"])
        // B2 to the front, then B1 before it.
        session.model.movePages(at: [3], toGap: 0)
        session.model.movePages(at: [3], toGap: 0)
        session.model.rotateRight(pagesAt: [1])
        let made = try saved(session)
        XCTAssertEqual(texts(made), ["B1", "B2", "A1", "A2"])
        XCTAssertEqual(made.page(at: 1)?.rotation, 90)
        XCTAssertEqual(bookmarks(of: made), ["0 b 1", "1 Chapter 1", "2 Part 2", "0 a 3"])
        let part = made.outlineRoot?.child(at: 0)?.child(at: 0)?.child(at: 0)
        XCTAssertEqual(part?.place?.point.y, 100)
        let target = try XCTUnwrap(made.page(at: 0)?.annotations.first?.place?.page)
        XCTAssertEqual(made.index(for: target), 1)
    }

    /// One file keeps its bookmarks as they were, without those of deleted pages, and gets another name.
    func testNewPDFOfOneFile() throws {
        let session = OrganizePagesSession()
        session.add(files: [try file("b.pdf", markedDocument())])
        session.model.deletePages(at: [1])
        XCTAssertEqual(bookmarks(of: try saved(session)), ["0 Chapter 1"])
        XCTAssertNotEqual(session.newPDF()?.name, "b")
    }

    // MARK: Applying to the open document

    private func openDocument(_ document: PDFDocument, isStillOpen: @escaping () -> Bool = { true }) -> (ViewerModel, UndoManager, OrganizePagesSession) {
        let model = ViewerModel(document: document), undoManager = UndoManager(), session = OrganizePagesSession()
        model.undoManager = undoManager
        session.add(OpenDocument(model: model, name: "open", isStillOpen: isStillOpen))
        return (model, undoManager, session)
    }

    func testApplyingIsOneUndoStepAndKeepsBookmarksAndLinks() throws {
        let marked = try markedDocument()
        let own = (0..<2).compactMap(marked.page)
        let (model, undoManager, session) = openDocument(marked)
        model.choose(.editing)
        XCTAssertEqual(session.targetName, "open")
        session.add(files: [try file("a.pdf", document("A1"))])
        session.moveFiles(from: [1], to: 0)
        session.model.movePages(at: [2], toGap: 0)
        session.model.rotateRight(pagesAt: [2])
        XCTAssertEqual(texts(session.model.document), ["B2", "A1", "B1"])
        XCTAssertEqual(texts(marked), ["B1", "B2"], "the document is untouched until then")

        XCTAssertTrue(session.applyToDocument())
        XCTAssertEqual(texts(marked), ["B2", "A1", "B1"])
        XCTAssertTrue(marked.page(at: 0) === own[1] && marked.page(at: 2) === own[0], "its own pages, not copies")
        XCTAssertEqual(own.map(\.rotation), [90, 0])
        XCTAssertEqual(bookmarks(of: marked), ["0 Chapter 3", "1 Part 1"])
        XCTAssertTrue(own[0].annotations.first?.place?.page === own[1])
        XCTAssertFalse(session.hasUnkeptChanges)

        undoManager.undo()
        XCTAssertEqual(texts(marked), ["B1", "B2"])
        XCTAssertEqual(own.map(\.rotation), [0, 0])
        XCTAssertEqual(bookmarks(of: marked), ["0 Chapter 1", "1 Part 2"])
        undoManager.redo()
        XCTAssertEqual(texts(marked), ["B2", "A1", "B1"])
        XCTAssertEqual(bookmarks(of: marked), ["0 Chapter 3", "1 Part 1"])
        let read = try XCTUnwrap(PDFDocument(data: XCTUnwrap(marked.dataRepresentation())))
        XCTAssertEqual(texts(read), ["B2", "A1", "B1"])
        XCTAssertEqual(bookmarks(of: read), ["0 Chapter 3", "1 Part 1"])
    }

    /// The destinations a deleted page took along come back with it.
    func testUndoOfADeletedPageBringsBackWhatLedToIt() throws {
        let marked = try markedDocument()
        let (model, undoManager, session) = openDocument(marked)
        model.choose(.editing)
        session.model.deletePages(at: [1])
        XCTAssertTrue(session.applyToDocument())
        XCTAssertEqual(texts(marked), ["B1"])
        undoManager.undo()
        XCTAssertEqual(bookmarks(of: marked), ["0 Chapter 1", "1 Part 2"])
        XCTAssertTrue(marked.page(at: 0)?.annotations.first?.place?.page === marked.page(at: 1))
    }

    /// The names of form fields stay as they were, and so does what was typed since.
    func testApplyingKeepsTheForm() throws {
        let form = Fixtures.formDocument(text: "before", isChecked: true)
        form.insert(try XCTUnwrap(document("Two").page(at: 0)?.copy() as? PDFPage), at: 1)
        let names = form.page(at: 0)?.annotations.map(\.fieldName)
        let (model, _, session) = openDocument(form)
        model.choose(.editing)
        form.page(at: 0)?.annotations.first?.widgetStringValue = "since"
        session.model.movePages(at: [0], toGap: 2)
        XCTAssertTrue(session.applyToDocument())
        XCTAssertEqual(form.page(at: 1)?.annotations.map(\.fieldName), names)
        XCTAssertEqual(form.page(at: 1)?.annotations.first?.widgetStringValue, "since")
    }

    /// A document opens in Viewing: the person is asked to change to Editing first.
    func testApplyingAsksForEditing() throws {
        let (model, _, session) = openDocument(document("A", "B"))
        session.model.deletePages(at: [0])
        XCTAssertFalse(session.applyToDocument())
        XCTAssertTrue(session.isAskingToEdit)
        XCTAssertEqual(model.pageCount, 2)
        XCTAssertTrue(session.applyInEditing())
        XCTAssertEqual(texts(model.document), ["B"])
    }

    /// Pages changed in the window meanwhile, or a window closed, are not written over.
    func testApplyingToAChangedOrClosedDocumentIsRefused() throws {
        let (model, _, session) = openDocument(document("A", "B", "C"))
        model.choose(.editing)
        session.model.deletePages(at: [0])
        model.rotateLeft(pagesAt: [2])
        XCTAssertFalse(session.applyToDocument())
        XCTAssertNotNil(session.notice)
        XCTAssertEqual(model.pageCount, 3)

        let (closed, _, other) = openDocument(document("A", "B")) { false }
        other.model.deletePages(at: [0])
        XCTAssertFalse(other.applyToDocument())
        XCTAssertNotNil(other.notice)
        XCTAssertEqual(closed.pageCount, 2)
    }

    /// The pages laid out get no bookmarks of their own.
    func testPagesHaveNoBookmarkCorner() {
        XCTAssertFalse(OrganizePagesSession().model.canChangePageBookmarks)
    }
}
