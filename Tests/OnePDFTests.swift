import PDFKit
import XCTest
@testable import KaruwazaPDF

/// Combining files of the Lounge into one PDF.
@MainActor
final class OnePDFTests: XCTestCase {
    private var folder: URL!

    override func setUp() async throws {
        folder = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    }

    override func tearDown() async throws {
        try FileManager.default.removeItem(at: folder)
    }

    private func file(_ name: String, _ data: Data?) throws -> OpenedFile {
        let url = folder.appending(path: name)
        try XCTUnwrap(data).write(to: url)
        return OpenedFile(notInHistoryAt: url)
    }

    private func document(_ texts: String...) -> PDFDocument {
        Fixtures.document(pages: texts.map { text in { Fixtures.drawText(text, in: $0) } })
    }

    func testPagesComeInTheOrderOfTheFiles() throws {
        let a = try file("a.pdf", document("A1", "A2").dataRepresentation())
        let b = try file("b.pdf", document("B1").dataRepresentation())
        let combined = try XCTUnwrap(PDFDocument(data: OnePDF.data(of: [b, a])))
        let texts = (0..<combined.pageCount).map { combined.page(at: $0)?.string?.trimmingCharacters(in: .whitespacesAndNewlines) }
        XCTAssertEqual(texts, ["B1", "A1", "A2"])
        XCTAssertEqual(PDFDocument(url: folder.appending(path: "a.pdf"))?.pageCount, 2, "the file itself stays as it is")
    }

    /// Every file that cannot be read is named, and nothing is made of the others.
    func testFilesThatCannotBeReadAreNamed() throws {
        let a = try file("a.pdf", document("A1").dataRepresentation())
        let locked = try file("locked.pdf", document("L").dataRepresentation(options: [PDFDocumentWriteOption.userPasswordOption: "open", .ownerPasswordOption: "owner"]))
        let text = try file("text.pdf", Data("text".utf8))
        XCTAssertThrowsError(try OnePDF.data(of: [a, locked, text])) { error in
            XCTAssertEqual((error as? UnreadablePDFsError)?.fileNames, ["locked", "text"])
        }
    }

    /// A link to a page of its own file leads to that page among all the pages.
    func testLinksWithinAFileStillLeadToTheirPages() throws {
        let linked = document("B1", "B2")
        let (first, second) = (try XCTUnwrap(linked.page(at: 0)), try XCTUnwrap(linked.page(at: 1)))
        let link = PDFAnnotation(bounds: CGRect(x: 10, y: 10, width: 50, height: 20), forType: .link, withProperties: nil)
        link.action = PDFActionGoTo(destination: PDFDestination(page: second, at: CGPoint(x: 0, y: 200)))
        first.addAnnotation(link)
        let a = try file("a.pdf", document("A1").dataRepresentation())
        let b = try file("b.pdf", linked.dataRepresentation())
        let combined = try XCTUnwrap(PDFDocument(data: OnePDF.data(of: [a, b])))
        let found = try XCTUnwrap(combined.page(at: 1)?.annotations.first)
        let destination = found.destination ?? (found.action as? PDFActionGoTo)?.destination
        let page = try XCTUnwrap(destination?.page)
        XCTAssertEqual(combined.index(for: page), 2)
    }

    /// Each file has a bookmark with its name, with its own bookmarks below it, each still at its page.
    func testBookmarks() throws {
        let marked = document("B1", "B2"), root = PDFOutline(), chapter = PDFOutline(), part = PDFOutline()
        (chapter.label, part.label) = ("Chapter", "Part")
        chapter.destination = PDFDestination(topOf: try XCTUnwrap(marked.page(at: 0)))
        part.destination = PDFDestination(page: try XCTUnwrap(marked.page(at: 1)), at: CGPoint(x: 0, y: 100))
        chapter.insertChild(part, at: 0)
        root.insertChild(chapter, at: 0)
        marked.outlineRoot = root
        let a = try file("a.pdf", document("A1", "A2").dataRepresentation())
        let b = try file("b.pdf", marked.dataRepresentation())
        let combined = try XCTUnwrap(PDFDocument(data: OnePDF.data(of: [a, b])))
        func lines(under outline: PDFOutline?, depth: Int = 0) -> [String] {
            guard let outline else { return [] }
            return (0..<outline.numberOfChildren).compactMap(outline.child).flatMap { bookmark in
                let page = bookmark.destination?.page.map { combined.index(for: $0) + 1 }
                return ["\(depth) \(bookmark.label ?? "") \(page ?? 0)"] + lines(under: bookmark, depth: depth + 1)
            }
        }
        XCTAssertEqual(lines(under: combined.outlineRoot), ["0 a 1", "0 b 3", "1 Chapter 3", "2 Part 4"])
        let savedPart = combined.outlineRoot?.child(at: 1)?.child(at: 0)?.child(at: 0)
        XCTAssertEqual(savedPart?.destination?.point.y, 100)
    }
}
