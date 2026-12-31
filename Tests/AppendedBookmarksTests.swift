import PDFKit
import XCTest
@testable import KaruwazaPDF

/// Save adds changed bookmarks after the bytes of the file as read, and the others stay as they are in it.
@MainActor
final class AppendedBookmarksTests: XCTestCase {
    private func saved(_ file: PDFFileDocument) throws -> Data { try file.snapshot(contentType: .pdf) }

    /// Three pages, the first with its corner not at zero, and a table of contents: One (closed, red) > One A
    /// (a named destination), Two (a web link), Three.
    private static let contents = Fixtures.handWrittenPDF(objects: [
        "<< /Type /Catalog /Pages 2 0 R /Outlines 6 0 R /Names << /Dests << /Names [(named) [4 0 R /Fit]] >> >> /KZCatalog (kept) >>",
        "<< /Type /Pages /Kids [3 0 R 4 0 R 5 0 R] /Count 3 >>",
        "<< /Type /Page /Parent 2 0 R /MediaBox [100 200 400 500] >>",
        "<< /Type /Page /Parent 2 0 R /MediaBox [0 0 300 300] >>", "<< /Type /Page /Parent 2 0 R /MediaBox [0 0 300 300] >>",
        "<< /Type /Outlines /First 7 0 R /Last 10 0 R /Count 3 >>",
        "<< /Title (One) /Parent 6 0 R /Next 9 0 R /First 8 0 R /Last 8 0 R /Count -1 /Dest [3 0 R /Fit] /C [1 0 0] /F 2 >>",
        "<< /Title (One A) /Parent 7 0 R /Dest (named) /KZ (kept) >>",
        "<< /Title (Two) /Parent 6 0 R /Prev 7 0 R /Next 10 0 R /A << /S /URI /URI (https://example.com/) /KZ (kept) >> >>",
        "<< /Title (Three) /Parent 6 0 R /Prev 9 0 R /Dest [5 0 R /XYZ 0 300 2] >>",
    ])

    /// The bookmarks as lines, each with its number, read from the file's own objects; every link between them is checked.
    private func outline(in data: Data) throws -> [String] {
        let file = try XCTUnwrap(PDFStructure(data)), catalog = try XCTUnwrap(file.trailer.reference("Root").flatMap(file.dictionary))
        let root = try XCTUnwrap(catalog.reference("Outlines"))
        var lines: [String] = []
        /// Returns how many are seen below when it is open.
        func read(_ parent: PDFStructure.Reference, _ indent: String) throws -> Int {
            let dictionary = try XCTUnwrap(file.dictionary(of: parent))
            var next = dictionary.reference("First"), previous: PDFStructure.Reference?, seen = 0
            while let reference = next {
                let bookmark = try XCTUnwrap(file.dictionary(of: reference))
                XCTAssertEqual(bookmark.reference("Parent"), parent)
                XCTAssertEqual(bookmark.reference("Prev"), previous)
                let title = try XCTUnwrap(bookmark.string("Title"))
                let text = title.starts(with: [0xFE, 0xFF]) ? String(data: title, encoding: .utf16) : String(decoding: title, as: UTF8.self)
                lines.append("\(indent)\(try XCTUnwrap(text)) \(reference.number)")
                let below = try read(reference, indent + "  ")
                let count = bookmark.signedInteger("Count")
                XCTAssertEqual(abs(count ?? 0), below, lines.last ?? "")
                seen += 1 + ((count ?? 0) > 0 ? below : 0)
                (previous, next) = (reference, bookmark.reference("Next"))
            }
            XCTAssertEqual(dictionary.reference("Last"), previous)
            return seen
        }
        let seen = try read(root, "")
        let count = try XCTUnwrap(file.dictionary(of: root)).signedInteger("Count")
        XCTAssertEqual(count ?? 0, seen)
        return lines
    }

    func testAPagesBookmarkIsAddedAndTakenBack() throws {
        for (name, contents) in [("table", InformationFixture.withTable), ("streams", InformationFixture.withStreams)] {
            let (model, undoManager, file) = try Fixtures.open(contents)
            Fixtures.asOneStep(undoManager) { model.toggleBookmark(forPageAt: 0) }
            XCTAssertNil(model.savingNotice, name)
            let data = try saved(file)
            XCTAssertTrue(data.starts(with: contents), name)
            let missing = try InformationFixture.missing(in: data)
            XCTAssertEqual(missing, [], name)
            let reread = try XCTUnwrap(PDFDocument(data: data)), heading = try XCTUnwrap(reread.bookmarksHeading)
            let page = try XCTUnwrap(reread.page(at: 0))
            XCTAssertEqual(heading.child(at: 0)?.label, model.defaultBookmarkTitle(forPageAt: 0), name)
            XCTAssertTrue(heading.child(at: 0)?.destination?.page === page, name)
            XCTAssertEqual(heading.child(at: 0)?.destination?.point, CGPoint(x: 0, y: 200), name)
            // The same click again leaves the file as it was, and so does Undo.
            Fixtures.asOneStep(undoManager) { model.toggleBookmark(forPageAt: 0) }
            let without = try saved(file)
            XCTAssertEqual(without, contents, name)
            undoManager.undo()
            undoManager.undo()
            let undone = try saved(file)
            XCTAssertEqual(undone, contents, name)
        }
    }

    func testEditedBookmarksKeepTheirObjects() throws {
        let (model, undoManager, file) = try Fixtures.open(Self.contents)
        model.documentMode = .editing
        model.loadBookmarks()
        let before = try outline(in: Self.contents)
        XCTAssertEqual(before, ["One 7", "  One A 8", "Two 9", "Three 10"])
        // Two goes into One, One A comes out in front, and Three gets another name.
        Fixtures.asOneStep(undoManager) { model.renameBookmark(at: [2], to: "三 (3)") }
        Fixtures.asOneStep(undoManager) { model.indentBookmark(at: [1]) }
        Fixtures.asOneStep(undoManager) { model.moveBookmark(at: [0, 0], toParentAt: [], index: 0) }
        let data = try saved(file)
        XCTAssertTrue(data.starts(with: Self.contents))
        let after = try outline(in: data)
        XCTAssertEqual(after, ["One A 8", "One 7", "  Two 9", "三 (3) 10"])
        // What PDFKit does not keep is still there: colors, names of places, other entries.
        let structure = try XCTUnwrap(PDFStructure(data))
        func entry(_ key: String, of number: Int) -> String? {
            structure.dictionary(of: .init(number: number, generation: 0))?[key].map { String(decoding: $0, as: UTF8.self) }
        }
        XCTAssertEqual(entry("C", of: 7), "[1 0 0]")
        XCTAssertEqual(entry("Dest", of: 8), "(named)")
        XCTAssertEqual(entry("KZ", of: 8), "(kept)")
        XCTAssertEqual(entry("A", of: 9), "<< /S /URI /URI (https://example.com/) /KZ (kept) >>")
        XCTAssertEqual(entry("Dest", of: 10), "[5 0 R /XYZ 0 300 2]")

        Fixtures.asOneStep(undoManager) { model.deleteBookmark(at: [1]) }
        let deleted = try outline(in: try saved(file))
        XCTAssertEqual(deleted, ["One A 8", "三 (3) 10"])
        for _ in 0..<4 { undoManager.undo() }
        let undone = try saved(file)
        XCTAssertEqual(undone, Self.contents)
        for _ in 0..<4 { undoManager.redo() }
        let redone = try outline(in: try saved(file))
        XCTAssertEqual(redone, deleted)
    }

    /// The place is written as the file counts, also where the corner of the page is not at zero.
    func testBookmarksGoIntoAFileWithNoneAndAgain() throws {
        let contents = Fixtures.handWrittenPDF(objects: [
            "<< /Type /Catalog /Pages 2 0 R /KZCatalog (kept) >>", "<< /Type /Pages /Kids [3 0 R 4 0 R] /Count 2 >>",
            "<< /Type /Page /Parent 2 0 R /MediaBox [100 200 400 500] >>", "<< /Type /Page /Parent 2 0 R /MediaBox [0 0 300 300] >>",
        ])
        let (model, undoManager, file) = try Fixtures.open(contents)
        Fixtures.asOneStep(undoManager) { model.addBookmarks(forPagesAt: [1]) }
        let first = try saved(file)
        XCTAssertTrue(first.starts(with: contents))
        let (again, againUndo, againFile) = try Fixtures.open(first)
        again.loadBookmarks()
        XCTAssertTrue(again.isBookmarked(pageAt: 1))
        Fixtures.asOneStep(againUndo) { again.addBookmarks(forPagesAt: [0]) }
        let second = try saved(againFile)
        XCTAssertTrue(second.starts(with: first))
        let count = try outline(in: second).count
        XCTAssertEqual(count, 3)
        let reread = try XCTUnwrap(PDFDocument(data: second)), heading = try XCTUnwrap(reread.bookmarksHeading)
        XCTAssertEqual((0..<2).map { heading.child(at: $0)?.destination?.page.map(reread.index) }, [0, 1])
        XCTAssertEqual(heading.child(at: 0)?.destination?.point, CGPoint(x: 100, y: 500))
        let structure = try XCTUnwrap(PDFStructure(second))
        XCTAssertNotNil(structure.dictionary(of: .init(number: 1, generation: 0))?["KZCatalog"])
        // Deleting all of them leaves an outline with nothing in it.
        againUndo.undo()
        Fixtures.asOneStep(againUndo) { again.deleteBookmarks(forPagesAt: [1]) }
        let emptied = try outline(in: try saved(againFile))
        XCTAssertEqual(emptied, [])
    }

    func testBookmarksAnnotationsAndDocumentInfoAreAddedTogether() throws {
        for fixture in EncryptedFixture.files {
            let (model, undoManager, file) = try Fixtures.open(fixture.contents)
            if model.isLocked { XCTAssertTrue(model.unlock(password: fixture.openPassword), fixture.kind) }
            model.documentMode = .editing
            let page = try XCTUnwrap(file.pdf.page(at: 0))
            let square = PDFAnnotation(bounds: CGRect(x: 20, y: 20, width: 40, height: 40), forType: .square, withProperties: nil)
            var info = model.documentInfo
            info.title = "After"
            Fixtures.asOneStep(undoManager) { model.addBookmarks(forPagesAt: [0]) }
            Fixtures.asOneStep(undoManager) { model.renameBookmark(at: [0, 0], to: "秘密") }
            Fixtures.asOneStep(undoManager) { model.apply(.add([PlacedAnnotation(annotation: square, page: page)]), actionName: "Add") }
            Fixtures.asOneStep(undoManager) { model.setDocumentInfo(info) }
            let data = try saved(file)
            XCTAssertTrue(data.starts(with: fixture.contents), fixture.kind)
            let reread = try XCTUnwrap(PDFDocument(data: data))
            XCTAssertTrue(!reread.isLocked || reread.unlock(withPassword: fixture.openPassword), fixture.kind)
            XCTAssertEqual(reread.bookmarksHeading?.child(at: 0)?.label, "秘密", fixture.kind)
            XCTAssertEqual(reread.page(at: 0)?.annotations.map(\.type), ["Square"], fixture.kind)
            XCTAssertEqual(DocumentInfo(attributes: reread.documentAttributes ?? [:]).title, "After", fixture.kind)
        }
    }

    /// Bookmarks that lead in a circle are not added to; PDFKit writes the file, and the person is told.
    func testABrokenOutlineIsNotAddedTo() throws {
        var text = String(decoding: Self.contents, as: UTF8.self)
        text = text.replacingOccurrences(of: "/Prev 9 0 R /Dest", with: "/Next 7 0 R /Dest")
        let (model, undoManager, file) = try Fixtures.open(Data(text.utf8))
        Fixtures.asOneStep(undoManager) { model.addBookmarks(forPagesAt: [1]) }
        XCTAssertNotNil(model.savingNotice)
        let data = try saved(file)
        XCTAssertFalse(data.starts(with: Data(text.utf8)))
        XCTAssertNotNil(PDFDocument(data: data)?.bookmarksHeading)
    }
}
