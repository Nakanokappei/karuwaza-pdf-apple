import PDFKit
import XCTest
@testable import KaruwazaPDF

/// Save adds turned, moved, inserted and redrawn pages after the bytes of the file as read. Pages and
/// pictures that were removed are never left in it.
@MainActor
final class AppendedPagesTests: XCTestCase {
    private func saved(_ file: PDFFileDocument) throws -> Data { try file.savedData(keepingFile: false) }

    /// Six pages in a tree of three nodes, which hold the box, the font and the rotation of their pages. Their labels
    /// are i, ii, A-5, A-6, A-7, A-8. Page 1 links to page 6, a bookmark leads to page 4 by name.
    private static let contents: Data = {
        func page(_ parent: Int, _ entries: String = "") -> String { "<< /Type /Page /Parent \(parent) 0 R \(entries) /KZPage (kept) >>" }
        func content(_ text: String) -> String {
            let content = "BT /F1 24 Tf 130 260 Td (\(text)) Tj ET"
            return "<< /Length \(content.utf8.count) >>\nstream\n\(content)\nendstream"
        }
        return Fixtures.handWrittenPDF(objects: [
            """
            << /Type /Catalog /Pages 2 0 R /Outlines 18 0 R /Names << /Dests << /Names [(named) [9 0 R /Fit]] >> >> /KZCatalog (kept)
            /PageLabels << /Kids [20 0 R 24 0 R] >> >>
            """,
            "<< /Type /Pages /Kids [3 0 R 4 0 R 5 0 R] /Count 6 /Resources << /Font << /F1 17 0 R >> >> /MediaBox [0 0 300 300] >>",
            "<< /Type /Pages /Parent 2 0 R /Kids [6 0 R 7 0 R] /Count 2 /MediaBox [100 200 400 400] >>",
            "<< /Type /Pages /Parent 2 0 R /Kids [8 0 R 9 0 R] /Count 2 /Rotate 90 >>",
            "<< /Type /Pages /Parent 2 0 R /Kids [10 0 R 21 0 R] /Count 2 >>",
            page(3, "/Contents 11 0 R /Annots [16 0 R 22 0 R]"), page(3, "/Contents 12 0 R /Thumb 11 0 R"),
            page(4, "/Contents 13 0 R"), page(4, "/Contents 14 0 R"), page(5, "/Contents 15 0 R"),
            content("One"), content("Two"), content("Three"), content("Four"), content("Five"),
            "<< /Type /Annot /Subtype /Link /Rect [110 210 200 230] /Dest [21 0 R /Fit] /KZ (kept) >>",
            "<< /Type /Font /Subtype /Type1 /BaseFont /Helvetica >>",
            "<< /Type /Outlines /First 19 0 R /Last 19 0 R /Count 1 >>", "<< /Title (Fourth) /Parent 18 0 R /Dest (named) >>",
            "<< /Limits [0 0] /Nums [0 << /S /r >>] >>", page(5, "/Contents 23 0 R"),
            "<< /Type /Annot /Subtype /Highlight /Rect [130 250 180 280] /QuadPoints [130 280 180 280 130 250 180 250] /C [1 1 0] /NM (mark) /KZ (kept) >>",
            content("Six"), "<< /Limits [2 2] /Nums [2 << /S /D /P (A-) /St 5 >>] >>",
        ])
    }()

    private struct ReadPage: Equatable {
        let text: String, rotation: Int, box: CGRect
        var label: String
    }

    /// The pages as they are read, with the labels they have. PDFKit does not find all labels in a tree of them, as
    /// this file has, but in one list, as it is written.
    private func pagesAsMeant() throws -> [ReadPage] {
        zip(try pages(in: Self.contents), ["i", "ii", "A-5", "A-6", "A-7", "A-8"]).map { page, label in
            var page = page
            page.label = label
            return page
        }
    }

    /// The pages as Core Graphics and PDFKit read them, which share nothing with the code that saves.
    private func pages(in data: Data) throws -> [ReadPage] {
        let document = try XCTUnwrap(PDFDocument(data: data)), drawn = try XCTUnwrap(CGPDFDocument(try XCTUnwrap(CGDataProvider(data: data as CFData))))
        XCTAssertEqual(document.pageCount, drawn.numberOfPages)
        return try (0..<document.pageCount).map { index in
            let page = try XCTUnwrap(document.page(at: index)), other = try XCTUnwrap(drawn.page(at: index + 1))
            XCTAssertEqual(Int(other.rotationAngle), page.rotation)
            return .init(text: (page.string ?? "").trimmingCharacters(in: .whitespacesAndNewlines), rotation: page.rotation,
                         box: other.getBoxRect(.mediaBox), label: page.label ?? "")
        }
    }

    private func entry(_ key: String, of number: Int, in data: Data) throws -> String? {
        try XCTUnwrap(PDFStructure(data)).dictionary(of: .init(number: number, generation: 0))?[key].map { String(decoding: $0, as: UTF8.self) }
    }

    /// Whether two pages look the same; a few pixels may differ at the edges.
    private func assertLooksAlike(_ page: PDFPage?, _ other: PDFPage?, _ name: String) throws {
        func pixels(_ page: PDFPage) throws -> Data {
            let size = CGSize(width: page.bounds(for: .cropBox).width * 2, height: page.bounds(for: .cropBox).height * 2)
            return try XCTUnwrap(NSBitmapImageRep(data: try XCTUnwrap(page.thumbnail(of: size, for: .cropBox).tiffRepresentation))?.bitmapData.map {
                Data(bytes: $0, count: Int(size.width) * Int(size.height) * 4)
            })
        }
        let (a, b) = (try pixels(try XCTUnwrap(page)), try pixels(try XCTUnwrap(other)))
        XCTAssertEqual(a.count, b.count, name)
        XCTAssertLessThan(zip(a, b).count { abs(Int($0) - Int($1)) > 40 }, a.count / 500, name)
        XCTAssertGreaterThan(a.count { $0 < 100 }, 50, "\(name): nothing is drawn")
    }

    func testTheFixtureReadsAsItIsMeant() throws {
        let read = try pages(in: Self.contents)
        XCTAssertEqual(read.map(\.text), ["One", "Two", "Three", "Four", "Five", "Six"])
        XCTAssertEqual(read.map(\.rotation), [0, 0, 90, 90, 0, 0])
        XCTAssertEqual(read[0].box, CGRect(x: 100, y: 200, width: 300, height: 200))
    }

    func testTurnedAndMovedPagesKeepTheirObjects() throws {
        let (model, undoManager, file) = try Fixtures.open(Self.contents)
        model.documentMode = .editing
        let before = try pagesAsMeant()
        Fixtures.asOneStep(undoManager) { model.apply(.rotate(pageIndices: [1, 3], degrees: 90), actionName: "Rotate") }
        let turned = try saved(file)
        XCTAssertTrue(turned.starts(with: Self.contents))
        let turnedPages = try pages(in: turned)
        XCTAssertEqual(turnedPages.map(\.rotation), [0, 90, 90, 180, 0, 0])
        XCTAssertEqual(turnedPages.map(\.text), before.map(\.text))
        let labels = try entry("PageLabels", of: 1, in: turned)
        XCTAssertEqual(labels, "<< /Kids [20 0 R 24 0 R] >>")
        undoManager.undo()

        // Page 4 goes to the front, which leaves its rotation and its box behind in the old node, and page 1 to the end.
        Fixtures.asOneStep(undoManager) { model.apply(.move(from: [3], to: [0]), actionName: "Move") }
        Fixtures.asOneStep(undoManager) { model.apply(.move(from: [1], to: [5]), actionName: "Move") }
        XCTAssertFalse(file.isOnlyWrittenAnew)
        let moved = try saved(file)
        XCTAssertTrue(moved.starts(with: Self.contents))
        let movedPages = try pages(in: moved)
        XCTAssertEqual(movedPages, [3, 1, 2, 4, 5, 0].map { before[$0] })
        // Everything goes on leading to the same pages.
        let reread = try XCTUnwrap(PDFDocument(data: moved))
        XCTAssertEqual(reread.outlineRoot?.child(at: 0)?.destination?.page.map(reread.index), 0)
        XCTAssertEqual(reread.page(at: 5)?.annotations.first { $0.type == "Link" }?.destination?.page.map(reread.index), 4)
        for (key, number, value) in [("KZCatalog", 1, "(kept)"), ("KZPage", 9, "(kept)"), ("Dest", 19, "(named)"), ("KZ", 16, "(kept)")] {
            let kept = try entry(key, of: number, in: moved)
            XCTAssertEqual(kept, value, "\(key) of \(number)")
        }

        for _ in 0..<2 { undoManager.undo() }
        let undone = try saved(file)
        XCTAssertEqual(undone, Self.contents)
    }

    func testEveryOrderOfThePagesIsRead() throws {
        let before = try pagesAsMeant()
        var generator = SystemRandomNumberGenerator()
        // In the order they have, nothing is saved anew, and PDFKit misreads the labels of this file as it is.
        var orders = (0..<20).map { _ in Array(0..<6).shuffled(using: &generator) }.filter { $0 != Array(0..<6) }
        orders += [[5, 4, 3, 2, 1, 0], [2, 3, 0, 1, 4, 5], [1, 2, 3, 4, 5, 0]]
        for order in orders {
            let (model, undoManager, file) = try Fixtures.open(Self.contents)
            model.documentMode = .editing
            // Each page in turn goes to its place, from the front.
            for (place, page) in order.compactMap({ file.pdf.page(at: $0) }).enumerated() where file.pdf.index(for: page) != place {
                Fixtures.asOneStep(undoManager) { model.apply(.move(from: [file.pdf.index(for: page)], to: [place]), actionName: "Move") }
            }
            let data = try saved(file)
            XCTAssertTrue(data.starts(with: Self.contents), "\(order)")
            let read = try pages(in: data)
            XCTAssertEqual(read, order.map { before[$0] }, "\(order)")
            // And once more, from the file that was added to.
            let (again, _, _) = try Fixtures.open(data)
            XCTAssertEqual(again.pageCount, 6)
        }
    }

    func testInsertedPagesAreAddedWithWhatIsOnThem() throws {
        let (model, undoManager, file) = try Fixtures.open(Self.contents)
        model.documentMode = .editing
        let before = try pagesAsMeant()
        let other = try XCTUnwrap(PDFDocument(data: InformationFixture.withoutForm))
        let blank = try XCTUnwrap(NewPages.blankPages(count: 1, size: CGSize(width: 200, height: 100)))
        model.document.keepAlive(blank.holder)
        // At the front, and in the middle of the turned pages.
        Fixtures.asOneStep(undoManager) { model.apply(.insert(pages: blank.pages + other.pageCopies, at: [0, 4]), actionName: "Insert") }
        XCTAssertFalse(file.isOnlyWrittenAnew)
        Fixtures.asOneStep(undoManager) { model.addBookmarks(forPagesAt: [4]) }
        let data = try saved(file)
        XCTAssertTrue(data.starts(with: Self.contents))
        let read = try pages(in: data)
        XCTAssertEqual(read.map(\.text), ["", "One", "Two", "Three", "Hello", "Four", "Five", "Six"])
        // The inserted ones have no label, and the others theirs.
        XCTAssertEqual([1, 2, 3, 5, 6, 7].map { read[$0] }, before)
        XCTAssertFalse(before.map(\.label).contains(read[4].label))
        XCTAssertEqual([read[0], read[4]].map(\.rotation), [0, 0])
        XCTAssertEqual(read[0].box, CGRect(x: 0, y: 0, width: 200, height: 100))
        let reread = try XCTUnwrap(PDFDocument(data: data))
        XCTAssertEqual(reread.page(at: 4)?.annotations.first?.contents, "Comment")
        XCTAssertEqual(reread.bookmarksHeading?.child(at: 0)?.destination?.page.map(reread.index), 4)
        try assertLooksAlike(reread.page(at: 4), file.pdf.page(at: 4), "inserted")
        // Taken out again before the save, they leave nothing in the file.
        for _ in 0..<2 { undoManager.undo() }
        let undone = try saved(file)
        XCTAssertEqual(undone, Self.contents)
    }

    /// Page Numbers & Watermark, Recognize Text and what is filled in draw a page again.
    func testPagesDrawnAgainKeepTheirObjectsAndAnnotations() throws {
        let (model, undoManager, file) = try Fixtures.open(Self.contents)
        model.documentMode = .editing
        let originals = [0, 3].compactMap { file.pdf.page(at: $0) }
        let redrawn = try XCTUnwrap(PageRedraw.redraw(PageRedraw.sources(for: originals, in: file.pdf)) { source, context in
            source.draw(in: context)
            context.setFillColor(CGColor(red: 0, green: 0, blue: 1, alpha: 1))
            context.fill(CGRect(x: 210, y: 205, width: 40, height: 40))
        })
        Fixtures.asOneStep(undoManager) { model.replacePages(redrawn, for: originals, actionName: "Redraw") }
        XCTAssertFalse(file.isOnlyWrittenAnew)
        let data = try saved(file)
        XCTAssertTrue(data.starts(with: Self.contents))
        let before = try pagesAsMeant(), asRead = try pages(in: Self.contents), read = try pages(in: data)
        XCTAssertEqual(read, asRead)
        let reread = try XCTUnwrap(PDFDocument(data: data))
        for index in [0, 3] { try assertLooksAlike(reread.page(at: index), file.pdf.page(at: index), "page \(index + 1)") }
        let blue = try Fixtures.color(of: try XCTUnwrap(reread.page(at: 0)), at: CGPoint(x: 130, y: 25))
        XCTAssertGreaterThan(blue.blueComponent, 0.8)
        XCTAssertLessThan(blue.redComponent, 0.3)
        // The annotations in the file were not touched, and the named place leads to the new drawing.
        XCTAssertNil(data[Self.contents.count...].range(of: Data("/Highlight".utf8)))
        XCTAssertEqual(reread.page(at: 0)?.annotations.map(\.type), ["Link", "Highlight"])
        XCTAssertEqual(reread.outlineRoot?.child(at: 0)?.destination?.page.map(reread.index), 3)

        // An annotation that is changed on the new page is still the one in the file, and one is deleted.
        let page = try XCTUnwrap(file.pdf.page(at: 0)), mark = try XCTUnwrap(page.annotations.first { $0.type == "Highlight" })
        Fixtures.asOneStep(undoManager) { model.apply(.setColor(mark, .systemGreen), actionName: "Color") }
        Fixtures.asOneStep(undoManager) { model.apply(.move(from: [0], to: [2]), actionName: "Move") }
        let changed = try saved(file)
        XCTAssertTrue(changed.starts(with: Self.contents))
        for (key, value) in [("NM", "(mark)"), ("KZ", "(kept)")] {
            let kept = try entry(key, of: 22, in: changed)
            XCTAssertEqual(kept, value)
        }
        let color = try entry("C", of: 22, in: changed)
        XCTAssertNotEqual(color, "[1 1 0]")
        let changedMark = try XCTUnwrap(PDFDocument(data: changed)?.page(at: 2)?.annotations.first { $0.type == "Highlight" })
        XCTAssertEqual(changedMark.bounds.minX, 130, accuracy: 0.01)

        for _ in 0..<3 { undoManager.undo() }
        let undone = try saved(file)
        XCTAssertEqual(undone, Self.contents)
        for _ in 0..<3 { undoManager.redo() }
        let redone = try pages(in: try saved(file))
        XCTAssertEqual(redone, [1, 2, 0, 3, 4, 5].map { before[$0] })
    }

    /// Notes on a page drawn again keep their pop-ups, and a page with everything in it keeps that.
    func testPagesDrawnAgainKeepWhatPDFKitDoesNotKnow() throws {
        for (name, contents) in [("table", InformationFixture.withTable), ("streams", InformationFixture.withStreams)] {
            let (model, undoManager, file) = try Fixtures.open(contents)
            model.documentMode = .editing
            let page = try XCTUnwrap(file.pdf.page(at: 0))
            let redrawn = try XCTUnwrap(PageRedraw.redraw(PageRedraw.sources(for: [page], in: file.pdf)) { $1.drawPDFPage($0.drawing) })
            Fixtures.asOneStep(undoManager) { model.replacePages(redrawn, for: [page], actionName: "Redraw") }
            Fixtures.asOneStep(undoManager) { model.apply(.rotate(pageIndices: [0], degrees: 180), actionName: "Rotate") }
            let data = try saved(file)
            XCTAssertTrue(data.starts(with: contents), name)
            // The drawing was made anew, and does not say any more what of it belongs to a layer. The reply is no
            // longer the second annotation, as each note has a pop-up now, but still one to the first note.
            let missing = try InformationFixture.missing(in: data)
            XCTAssertEqual(missing, ["Resources/Properties/Layer", "Annots/1/IRT"], name)
            let answered = try entry("IRT", of: 8, in: data)
            XCTAssertEqual(answered, "7 0 R", name)
            XCTAssertEqual(PDFDocument(data: data)?.page(at: 0)?.rotation, 180, name)
        }
    }

    func testPagesOfEncryptedFilesAreAdded() throws {
        for fixture in EncryptedFixture.files {
            let (model, undoManager, file) = try Fixtures.open(fixture.contents)
            if model.isLocked { XCTAssertTrue(model.unlock(password: fixture.openPassword), fixture.kind) }
            model.documentMode = .editing
            let other = try XCTUnwrap(PDFDocument(data: InformationFixture.withoutForm)), page = try XCTUnwrap(file.pdf.page(at: 0))
            let redrawn = try XCTUnwrap(PageRedraw.redraw(PageRedraw.sources(for: [page], in: file.pdf)) { source, context in
                context.setFillColor(CGColor(red: 1, green: 0, blue: 0, alpha: 1))
                context.fill(CGRect(x: 10, y: 10, width: 40, height: 40))
            })
            Fixtures.asOneStep(undoManager) { model.replacePages(redrawn, for: [page], actionName: "Redraw") }
            Fixtures.asOneStep(undoManager) { model.apply(.insert(pages: other.pageCopies, at: [0]), actionName: "Insert") }
            let data = try saved(file)
            XCTAssertTrue(data.starts(with: fixture.contents), fixture.kind)
            XCTAssertNil(data[fixture.contents.count...].range(of: Data("Comment".utf8)), fixture.kind)
            let reread = try XCTUnwrap(PDFDocument(data: data))
            XCTAssertTrue(!reread.isLocked || reread.unlock(withPassword: fixture.openPassword), fixture.kind)
            XCTAssertEqual(reread.pageCount, 2, fixture.kind)
            XCTAssertTrue(reread.page(at: 0)?.string?.contains("Hello") ?? false, fixture.kind)
            let red = try Fixtures.color(of: try XCTUnwrap(reread.page(at: 1)), at: CGPoint(x: 30, y: 30))
            XCTAssertGreaterThan(red.redComponent, 0.8, fixture.kind)
            XCTAssertLessThan(red.greenComponent, 0.3, fixture.kind)
        }
    }

    /// What was removed must be gone, so the file is written anew.
    func testRemovedPagesAreGoneFromTheFile() throws {
        let (model, undoManager, file) = try Fixtures.open(Self.contents)
        model.documentMode = .editing
        Fixtures.asOneStep(undoManager) { model.apply(.remove(pageIndices: [4]), actionName: "Delete") }
        XCTAssertTrue(file.isOnlyWrittenAnew)
        let data = try saved(file)
        XCTAssertNil(data.range(of: Data("(Five)".utf8)))
        XCTAssertFalse(data.starts(with: Self.contents))
        let texts = try pages(in: data).map(\.text)
        XCTAssertEqual(texts, ["One", "Two", "Three", "Four", "Six"])
        // Put back, the page is the one in the file again.
        undoManager.undo()
        let undone = try saved(file)
        XCTAssertEqual(undone, Self.contents)
    }

    func testBlackedOutPagesAreGoneFromTheFile() throws {
        let (model, undoManager, file) = try Fixtures.open(Self.contents)
        model.documentMode = .editing
        let page = try XCTUnwrap(file.pdf.page(at: 4))
        let redrawn = try XCTUnwrap(PageRedraw.redraw(PageRedraw.sources(for: [page], in: file.pdf), keepingAnnotations: false) { $1.fill(CGRect(x: 0, y: 0, width: 300, height: 300)) })
        Fixtures.asOneStep(undoManager) { model.replacePages(redrawn, for: [page], removesContent: true, actionName: "Black Out") }
        let data = try saved(file)
        XCTAssertNil(data.range(of: Data("(Five)".utf8)))
        XCTAssertFalse(data.starts(with: Self.contents))
    }

    /// Fields on an inserted page become fields of this document's form, and everything in the file stays.
    func testInsertedFormFieldsAreNotLeftOut() throws {
        let (model, undoManager, file) = try Fixtures.open(Self.contents)
        model.documentMode = .editing
        let other = try XCTUnwrap(PDFDocument(contents: InformationFixture.withTable))
        Fixtures.asOneStep(undoManager) { model.apply(.insert(pages: other.pageCopies, at: [0]), actionName: "Insert") }
        XCTAssertFalse(file.isOnlyWrittenAnew)
        let data = try saved(file)
        XCTAssertTrue(data.starts(with: Self.contents))
        XCTAssertTrue(PDFDocument(data: data)?.page(at: 0)?.annotations.contains { $0.type == "Widget" } ?? false)
    }
}
