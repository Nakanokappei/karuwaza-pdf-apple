import PDFKit
import XCTest
@testable import KaruwazaPDF

/// Split File: how typed ranges, every N pages and bookmarks become parts, and what the parts hold.
@MainActor
final class SplitFileTests: XCTestCase {
    /// A document whose pages say "p1", "p2", …, so a part's pages can be told apart.
    private func numberedDocument(pageCount: Int) -> PDFDocument {
        Fixtures.document(pages: (1...pageCount).map { number in { Fixtures.drawText("p\(number)", in: $0) } })
    }

    /// The text of each page of written PDF bytes.
    private func pageTexts(of data: Data) throws -> [String] {
        let document = try XCTUnwrap(PDFDocument(data: data))
        return (0..<document.pageCount).map {
            (document.page(at: $0)?.string ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        }
    }

    /// Ranges are read in the order typed; overlapping ranges and pages outside the document are
    /// refused rather than writing a page twice or failing at save time.
    func testPageRangesRejectOverlapAndPagesOutsideTheDocument() throws {
        let runs = try SplitFile.parsePageRanges("1-3, 4-8 , 10", pageCount: 10)
        XCTAssertEqual(runs.map(\.count), [3, 5, 1])
        XCTAssertTrue(zip(runs, runs.dropFirst()).allSatisfy { $0.upperBound <= $1.lowerBound }, "\(runs)")

        // What a Japanese keyboard types reads the same as the ASCII form.
        XCTAssertEqual(try SplitFile.parsePageRanges("１ー３、４〜８, 9−10", pageCount: 10),
                       try SplitFile.parsePageRanges("1-3, 4-8, 9-10", pageCount: 10))

        XCTAssertThrowsError(try SplitFile.parsePageRanges("1-4, 3-6", pageCount: 10)) { error in
            XCTAssertEqual(error as? PageRangeError, .overlapping(page: 3))
        }
        XCTAssertThrowsError(try SplitFile.parsePageRanges("8-11", pageCount: 10)) { error in
            guard case .outOfRange = error as? PageRangeError else { return XCTFail("\(error)") }
        }
        XCTAssertThrowsError(try SplitFile.parsePageRanges("0-2", pageCount: 10))
        XCTAssertThrowsError(try SplitFile.parsePageRanges("5-3", pageCount: 10))
        XCTAssertThrowsError(try SplitFile.parsePageRanges("one", pageCount: 10))
    }

    /// Every N pages cuts from the start, so only the last part can be shorter.
    func testEveryNPagesLeavesAShorterLastPart() {
        let runs = SplitFile.everyNPages(3, pageCount: 7)
        let sizes = runs.map(\.count)
        XCTAssertEqual(runs.count, 3)
        XCTAssertTrue(sizes.dropLast().allSatisfy { $0 == 3 }, "\(sizes)")
        XCTAssertLessThan(sizes.last ?? 0, 3)
    }

    /// Each Bookmark starts a part at each top-level bookmark's page, in page order, and named
    /// after the bookmark; pages ahead of the first bookmark make a part of their own.
    func testEachBookmarkPartsStartAtTheBookmarkPages() throws {
        let document = numberedDocument(pageCount: 6)
        let root = PDFOutline()
        // Added out of page order, as a hand-edited outline can be.
        for (title, pageIndex) in [("Appendix", 4), ("Chapter", 1)] {
            let bookmark = PDFOutline()
            bookmark.label = title
            bookmark.destination = PDFDestination(page: try XCTUnwrap(document.page(at: pageIndex)), at: .zero)
            root.insertChild(bookmark, at: root.numberOfChildren)
        }
        document.outlineRoot = root

        let parts = SplitFile.bookmarkParts(of: document)

        let chapter = try XCTUnwrap(parts.first { $0.label == "Chapter" })
        let appendix = try XCTUnwrap(parts.first { $0.label == "Appendix" })
        XCTAssertEqual(chapter.pageIndices.lowerBound, 1)
        XCTAssertEqual(appendix.pageIndices.lowerBound, 4)
        XCTAssertEqual(chapter.pageIndices.upperBound, appendix.pageIndices.lowerBound, "a part ends where the next starts")
        XCTAssertEqual(parts.first?.pageIndices.lowerBound, 0, "the pages before the first bookmark are kept")
    }

    /// The written parts together hold every page once, in order, and keep a page's rotation
    /// and comments, as Extract Page does.
    func testWrittenPartsHoldEveryPageOnceInOrder() throws {
        let document = numberedDocument(pageCount: 5)
        let turnedPage = try XCTUnwrap(document.page(at: 3))
        turnedPage.rotation = 90
        turnedPage.addAnnotation(PDFAnnotation(bounds: CGRect(x: 10, y: 10, width: 40, height: 40),
                                               forType: .square, withProperties: nil))
        let (model, _) = Fixtures.model(for: document)
        model.fileURL = URL(fileURLWithPath: "/tmp/Report.pdf")

        model.splitFile(with: SplitFileOptions(mode: .everyNPages, pagesPerFile: 2))

        let files = model.pendingSplitFiles
        XCTAssertGreaterThan(files.count, 1)
        let texts = try files.flatMap { try pageTexts(of: $0.data) }
        XCTAssertEqual(texts, (1...5).map { "p\($0)" })
        XCTAssertTrue(files.allSatisfy { $0.name.hasPrefix("Report ") }, "\(files.map(\.name))")
        XCTAssertEqual(Set(files.map(\.name)).count, files.count, "each part gets its own name")

        // Page 4 is the second page of the second part.
        let secondPart = try XCTUnwrap(PDFDocument(data: files[1].data))
        let writtenTurnedPage = try XCTUnwrap(secondPart.page(at: 1))
        XCTAssertEqual(writtenTurnedPage.rotation, 90)
        XCTAssertFalse(writtenTurnedPage.annotations.isEmpty)
        XCTAssertEqual(document.pageCount, 5, "the document itself is not changed")
    }

    /// Bookmarks added to pages sit under the Bookmarks heading. They start the parts when the
    /// document has no other bookmarks; a table of contents goes first.
    func testEachBookmarkUsesThePagesBookmarksWhenThereIsNoTableOfContents() throws {
        let document = Fixtures.document(pages: [{ _ in }, { _ in }, { _ in }])
        let (model, undoManager) = Fixtures.model(for: document)
        Fixtures.asOneStep(undoManager) { model.addBookmarks(forPagesAt: [0, 2]) }
        XCTAssertTrue(model.hasTopLevelBookmarks)
        XCTAssertEqual(SplitFile.bookmarkParts(of: document).map(\.pageIndices), [0..<2, 2..<3])

        let chapter = PDFOutline()
        chapter.label = "Chapter"
        chapter.destination = PDFDestination(page: try XCTUnwrap(document.page(at: 1)), at: .zero)
        document.outlineRoot?.insertChild(chapter, at: 0)
        XCTAssertEqual(SplitFile.bookmarkParts(of: document).map(\.pageIndices), [0..<1, 1..<3])
    }

    /// Bookmarks that share a title all get their pages instead of a number, so splitting into
    /// the same folder again cannot mix the app's numbers with the folder panel's; titles that
    /// are not shared, and pages ahead of the first bookmark, keep their plain names.
    func testBookmarksWithTheSameTitleAreToldApartByTheirPages() throws {
        let document = numberedDocument(pageCount: 12)
        let root = PDFOutline()
        // "Part 1/2: Intro" twice, as in the F-1 check; the slash and colon become dashes.
        for (title, pageIndex) in [("Part 1/2: Intro", 2), ("Q&A", 5), ("Part 1/2: Intro", 7), ("End", 11)] {
            let bookmark = PDFOutline()
            bookmark.label = title
            bookmark.destination = PDFDestination(page: try XCTUnwrap(document.page(at: pageIndex)), at: .zero)
            root.insertChild(bookmark, at: root.numberOfChildren)
        }
        document.outlineRoot = root
        let (model, _) = Fixtures.model(for: document)
        model.fileURL = URL(fileURLWithPath: "/tmp/Report.pdf")

        model.splitFile(with: SplitFileOptions(mode: .eachBookmark))

        XCTAssertEqual(model.pendingSplitFiles.map(\.name), [
            "Report 1-2",
            "Report Part 1-2- Intro (3-5)",
            "Report Q&A",
            "Report Part 1-2- Intro (8-11)",
            "Report End",
        ])
    }
}
