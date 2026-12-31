import PDFKit
import XCTest
@testable import KaruwazaPDF

/// Organize & Combine Pages: pages of several files laid out in one order, saved as a new PDF or
/// in the place of one of the files.
@MainActor
final class OrganizePagesTests: XCTestCase {
    private func document(_ texts: String...) -> PDFDocument {
        Fixtures.document(pages: texts.map { text in { Fixtures.drawText(text, in: $0) } })
    }

    private func file(_ name: String, _ document: PDFDocument) throws -> AddedFile {
        AddedFile(name: name, data: try XCTUnwrap(document.dataRepresentation()))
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
        session.add(files: [try file("a.pdf", document("A1")), AddedFile(name: "locked.pdf", data: locked), AddedFile(name: "text.pdf", data: Data("text".utf8))])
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

    /// A form keeps the names of its fields, also after its pages were moved.
    func testNewPDFKeepsTheNamesOfFormFields() throws {
        let form = Fixtures.formDocument(text: "typed", isChecked: true)
        let names = form.page(at: 0)?.annotations.map(\.fieldName)
        let session = OrganizePagesSession()
        session.add(OpenDocument(model: ViewerModel(document: form), name: "form"))
        session.add(files: [try file("a.pdf", document("A1"))])
        session.model.movePages(at: [0], toGap: 2)
        let made = try saved(session)
        XCTAssertEqual(made.page(at: 1)?.annotations.map(\.fieldName), names)
        XCTAssertEqual(made.page(at: 1)?.annotations.first?.widgetStringValue, "typed")
    }

    // MARK: Replacing a file

    /// Writes a PDF to a file of its own, deleted after the test.
    private func written(_ document: PDFDocument, options: [PDFDocumentWriteOption: Any] = [:]) throws -> URL {
        let url = FileManager.default.temporaryDirectory.appending(path: "\(UUID().uuidString).pdf")
        try XCTUnwrap(document.dataRepresentation(options: options)).write(to: url)
        addTeardownBlock { try? FileManager.default.removeItem(at: url) }
        return url
    }

    /// Only the file chosen is written, and it keeps its document info.
    func testReplacingAFile() async throws {
        let titled = document("A1", "A2")
        titled.documentAttributes = [PDFDocumentAttribute.titleAttribute: "Title"]
        let a = try written(titled), b = try written(markedDocument())
        let before = try Data(contentsOf: b)
        let session = OrganizePagesSession()
        session.add(files: [a])
        XCTAssertEqual(session.replaceableFiles, [], "there is nothing to write yet")
        session.add(files: [b])
        session.model.deletePages(at: [0])
        XCTAssertEqual(session.replaceableFiles.map(\.url), [a, b])
        let file = try XCTUnwrap(session.replaceableFiles.first)
        let isDone = await session.replace(file)
        XCTAssertTrue(isDone)
        XCTAssertFalse(session.hasUnkeptChanges)
        let read = try XCTUnwrap(PDFDocument(url: a))
        XCTAssertEqual(texts(read), ["A2", "B1", "B2"])
        XCTAssertEqual(read.documentAttributes?[PDFDocumentAttribute.titleAttribute] as? String, "Title")
        let after = try Data(contentsOf: b)
        XCTAssertEqual(after, before)
    }

    /// A file whose place is not known cannot be replaced; the loss of a protection is told.
    func testWhichFilesCanBeReplaced() throws {
        let protected = try written(document("P1", "P2"), options: [.ownerPasswordOption: "owner"])
        let session = OrganizePagesSession()
        session.add(files: [try file("dropped.pdf", document("A1"))])
        session.add(files: [protected])
        let files = session.replaceableFiles
        XCTAssertTrue(files.allSatisfy { $0.url == protected && $0.isProtected })
    }

    /// An open file is offered to add unless its pages are in the list, whichever way they came.
    func testOpenFilesInTheListAreNotOffered() throws {
        let url = try written(document("A1"))
        func choice(_ document: PDFDocument, _ url: URL?) -> OpenDocumentChoice {
            OpenDocumentChoice(id: ObjectIdentifier(document), name: "", fileURL: url) { _ in }
        }
        let open = document("A1"), session = OrganizePagesSession()
        XCTAssertFalse(session.lists(choice(open, url)))
        session.add(files: [url])
        XCTAssertTrue(session.lists(choice(open, url)), "taken from its file")
        XCTAssertFalse(session.lists(choice(open, nil)))
        session.remove(try XCTUnwrap(session.listedFiles.first))
        XCTAssertFalse(session.lists(choice(open, url)), "it can be added again")
        session.add(OpenDocument(model: ViewerModel(document: open), name: "open"))
        XCTAssertTrue(session.lists(choice(open, nil)), "taken from its window")
    }

    #if os(macOS)
    /// A file open in a tab: the tab keeps its version and counts as edited, nothing but Save writes that
    /// over the new pages, and closing asks.
    func testReplacingAnOpenFile() async throws {
        let url = try written(document("A1", "A2"))
        let open = try TabbedDocument(contentsOf: url, ofType: "com.adobe.pdf")
        NSDocumentController.shared.addDocument(open)
        defer { open.close() }
        let session = OrganizePagesSession()
        session.add(files: [url])
        session.model.deletePages(at: [0])
        let isDone = await session.replace(try XCTUnwrap(session.replaceableFiles.first))
        XCTAssertTrue(isDone)
        XCTAssertTrue(open.isFileReplaced && open.isDocumentEdited && open.tab.isEdited)
        XCTAssertFalse(open.hasUnautosavedChanges)

        // The change to the file, and AppKit's saving by itself.
        open.presentedItemDidChange()
        let refusal: (any Error)? = await withCheckedContinuation { done in
            open.save(to: url, ofType: "com.adobe.pdf", for: .autosaveInPlaceOperation) { done.resume(returning: $0) }
        }
        XCTAssertNotNil(refusal)
        let cancelled: (any Error)? = await withCheckedContinuation { done in
            open.autosave(withImplicitCancellability: true) { done.resume(returning: $0) }
        }
        XCTAssertNotNil(cancelled)
        try await Task.sleep(for: .milliseconds(300))
        XCTAssertEqual(texts(open.tab.file.pdf), ["A1", "A2"], "the window is not brought up to date")
        XCTAssertEqual(texts(try XCTUnwrap(PDFDocument(url: url))), ["A2"])
        open.updateChangeCount(.changeUndone)
        XCTAssertTrue(open.isDocumentEdited, "undoing does not make it the file")

        // Save, asked for by the person.
        let failure: (any Error)? = await withCheckedContinuation { done in
            open.save(to: url, ofType: "com.adobe.pdf", for: .saveOperation) { done.resume(returning: $0) }
        }
        XCTAssertNil(failure)
        XCTAssertFalse(open.isFileReplaced)
        XCTAssertFalse(open.isDocumentEdited)
        XCTAssertEqual(texts(try XCTUnwrap(PDFDocument(url: url))), ["A1", "A2"])

        // Replaced once more, and Don't Save.
        let isSaved = await session.save(try XCTUnwrap(session.newPDF()).data, to: url)
        XCTAssertTrue(isSaved && open.isFileReplaced)
        open.loseVersionFromBefore()
        XCTAssertFalse(open.isDocumentEdited)
        XCTAssertEqual(texts(open.tab.file.pdf), ["A2"], "what stays open is the file")
    }
    #endif

    /// The pages laid out get no bookmarks of their own.
    func testPagesHaveNoBookmarkCorner() {
        XCTAssertFalse(OrganizePagesSession().model.canChangePageBookmarks)
    }
}
