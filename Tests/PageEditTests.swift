import PDFKit
import XCTest
@testable import KaruwazaPDF

/// Page edits and their undo, including the page swap Recognize Text makes.
@MainActor
final class PageEditTests: XCTestCase {
    private func threePages() -> PDFDocument {
        Fixtures.document(pages: [
            { Fixtures.drawText("one", in: $0) },
            { Fixtures.drawText("two", in: $0) },
            { Fixtures.drawText("three", in: $0) },
        ])
    }

    /// Rotate, move and delete each come back exactly with Undo.
    func testPageEditsUndo() {
        let document = threePages()
        let (model, undoManager) = Fixtures.model(for: document, mode: .organizing)
        let original = (0..<3).map { document.page(at: $0)! }

        Fixtures.asOneStep(undoManager) { model.rotateRight(pagesAt: [1]) }
        XCTAssertNotEqual(document.page(at: 1)?.rotation, 0)
        undoManager.undo()
        XCTAssertEqual(document.page(at: 1)?.rotation, 0)

        Fixtures.asOneStep(undoManager) { model.deletePages(at: [0]) }
        XCTAssertEqual(document.pageCount, 2)
        undoManager.undo()
        XCTAssertTrue(document.page(at: 0) === original[0], "the same page is put back where it was")

        Fixtures.asOneStep(undoManager) { model.movePage(from: 0, to: 2) }
        XCTAssertTrue(document.page(at: 2) === original[0])
        undoManager.undo()
        XCTAssertTrue((0..<3).allSatisfy { document.page(at: $0) === original[$0] }, "the order comes back")
    }

    /// Deleting pages that are not next to each other removes exactly those pages, and Undo and
    /// Redo put back and take away the same pages.
    func testDeletingScatteredPagesUndoes() {
        let document = Fixtures.document(pages: ["a", "b", "c", "d", "e"].map { text in
            { Fixtures.drawText(text, in: $0) }
        })
        let (model, undoManager) = Fixtures.model(for: document, mode: .organizing)
        let original = (0..<5).map { document.page(at: $0)! }
        let remaining = { (0..<document.pageCount).map { document.page(at: $0)! } }

        Fixtures.asOneStep(undoManager) { model.deletePages(at: [3, 1]) }
        XCTAssertTrue(zip(remaining(), [original[0], original[2], original[4]]).allSatisfy(===),
                      "the pages beside the deleted ones stay, in order")
        XCTAssertEqual(document.pageCount, 3)

        undoManager.undo()
        XCTAssertTrue(zip(remaining(), original).allSatisfy(===), "every page comes back to its place")
        XCTAssertEqual(document.pageCount, 5)

        undoManager.redo()
        XCTAssertEqual(remaining().map(ObjectIdentifier.init),
                       [original[0], original[2], original[4]].map(ObjectIdentifier.init))
    }

    /// Rotating several pages turns only those pages, and one Undo turns them all back.
    func testRotatingSeveralPagesIsOneStep() {
        let document = threePages()
        let (model, undoManager) = Fixtures.model(for: document, mode: .organizing)

        Fixtures.asOneStep(undoManager) { model.rotateLeft(pagesAt: [0, 2]) }
        XCTAssertNotEqual(document.page(at: 0)?.rotation, 0)
        XCTAssertNotEqual(document.page(at: 2)?.rotation, 0)
        XCTAssertEqual(document.page(at: 1)?.rotation, 0, "a page that was not picked stays")

        undoManager.undo()
        XCTAssertTrue((0..<3).allSatisfy { document.page(at: $0)?.rotation == 0 })
    }

    /// Extracted pages keep the document's order, whatever order they were picked in, and the
    /// document itself keeps all its pages.
    func testExtractedPagesKeepDocumentOrder() throws {
        let document = threePages()
        let (model, _) = Fixtures.model(for: document)

        model.extractPages(at: [2, 0])
        let file = try XCTUnwrap(model.exportedFile)
        let extracted = try XCTUnwrap(PDFDocument(data: file.data))
        let texts = (0..<extracted.pageCount).map { extracted.page(at: $0)?.string?.trimmingCharacters(in: .whitespacesAndNewlines) }
        XCTAssertEqual(texts, ["one", "three"])
        XCTAssertEqual(document.pageCount, 3)
    }

    /// Swapping a page keeps the bookmarks and links that led to it, and Undo leads them back.
    func testSwappedPageKeepsBookmarksAndLinks() throws {
        let document = threePages()
        let (model, undoManager) = Fixtures.model(for: document)
        let oldPage = try XCTUnwrap(document.page(at: 1))

        let root = PDFOutline()
        let bookmark = PDFOutline()
        bookmark.label = "Two"
        bookmark.destination = PDFDestination(page: oldPage, at: CGPoint(x: 0, y: 200))
        root.insertChild(bookmark, at: 0)
        document.outlineRoot = root
        let link = PDFAnnotation(bounds: CGRect(x: 10, y: 10, width: 50, height: 20), forType: .link, withProperties: nil)
        link.destination = PDFDestination(page: oldPage, at: CGPoint(x: 0, y: 200))
        document.page(at: 0)?.addAnnotation(link)

        let newPage = try XCTUnwrap(Fixtures.document(pages: [{ Fixtures.drawText("new", in: $0) }]).page(at: 0))
        Fixtures.asOneStep(undoManager) {
            model.apply(.replace([PageReplacement(old: oldPage, new: newPage)]), actionName: "Recognize Text")
        }
        XCTAssertTrue(document.page(at: 1) === newPage)
        XCTAssertTrue(document.outlineRoot?.child(at: 0)?.destination?.page === newPage, "the bookmark follows")
        XCTAssertTrue(link.destination?.page === newPage, "the link follows")

        undoManager.undo()
        XCTAssertTrue(document.page(at: 1) === oldPage)
        XCTAssertTrue(document.outlineRoot?.child(at: 0)?.destination?.page === oldPage, "the bookmark comes back")
        XCTAssertTrue(link.destination?.page === oldPage, "the link comes back")
    }

    /// Swapping a page in place, as Black Out, Page Numbers & Watermark and Recognize Text do,
    /// leaves the page view scrolled exactly where it was, and so do Undo and Redo. Before the
    /// fix the view went to the top of the page PDFKit called current, which moved it: on an
    /// iPhone that page was the next one while a short page above it filled most of the screen.
    func testSwappingPagesKeepsTheViewWhereItWas() throws {
        let document = Fixtures.document(pages: Array(repeating: { Fixtures.drawText("old", in: $0) }, count: 4))
        let (model, undoManager) = Fixtures.model(for: document)
        let pdfView = PDFView(frame: CGRect(x: 0, y: 0, width: 300, height: 150))
        let window = NSWindow(contentRect: pdfView.frame, styleMask: [.titled], backing: .buffered, defer: false)
        // Swift owns the window; AppKit would otherwise release it a second time on close.
        window.isReleasedWhenClosed = false
        window.contentView = pdfView
        pdfView.displayMode = .singlePageContinuous
        pdfView.document = document
        model.attach(pdfView)
        let scrollView = try XCTUnwrap(pdfView.documentView?.enclosingScrollView)
        pdfView.layoutDocumentView()

        // Scrolled to the middle of the second page, not to the top of any page.
        let page = try XCTUnwrap(document.page(at: 1))
        let middle = pdfView.convert(CGPoint(x: 0, y: page.bounds(for: .cropBox).midY), from: page)
        let middleInClip = scrollView.contentView.convert(middle, from: pdfView)
        scrollView.contentView.scroll(to: CGPoint(x: 0, y: middleInClip.y - 75))
        scrollView.reflectScrolledClipView(scrollView.contentView)
        let scrolledTo = scrollView.contentView.bounds.origin

        let newPage = try XCTUnwrap(Fixtures.document(pages: [{ Fixtures.drawText("new", in: $0) }]).page(at: 0))
        Fixtures.asOneStep(undoManager) {
            model.apply(.replace([PageReplacement(old: page, new: newPage)]), actionName: "Black Out")
        }
        XCTAssertTrue(document.page(at: 1) === newPage)
        XCTAssertEqual(scrollView.contentView.bounds.origin, scrolledTo, "the swap moved the view")
        undoManager.undo()
        XCTAssertEqual(scrollView.contentView.bounds.origin, scrolledTo, "Undo moved the view")
        undoManager.redo()
        XCTAssertEqual(scrollView.contentView.bounds.origin, scrolledTo, "Redo moved the view")
        window.close()
    }

    /// PDFKit on iOS calls the page in the middle of the view current, so with two whole pages
    /// on screen Rotate Right went to page 2. The first whole page counts instead, unless the
    /// person went to the other one by name. PDFKit's answer is passed in, since on macOS, where
    /// the tests run, it is already right.
    func testTheFirstWholePageIsTheOneShown() throws {
        let document = Fixtures.document(pages: Array(repeating: { _ in }, count: 4))
        let (model, _) = Fixtures.model(for: document)
        // Wide enough for the pages at their size, and tall enough for two of them and a bit.
        let pdfView = PDFView(frame: CGRect(x: 0, y: 0, width: 340, height: 480))
        let window = NSWindow(contentRect: pdfView.frame, styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        defer { window.close() }
        window.contentView = pdfView
        pdfView.displayMode = .singlePageContinuous
        pdfView.document = document
        model.attach(pdfView)
        pdfView.layoutDocumentView()
        let pages = try (0..<4).map { try XCTUnwrap(document.page(at: $0)) }

        // At the top, pages 1 and 2 both show entirely.
        pdfView.go(to: pages[0])
        XCTAssertTrue(model.shownPage(in: pdfView, pdfKitPage: pages[1]) === pages[0])

        // At the end, pages 3 and 4 do; page 4 was asked for.
        model.goToPage(number: 4)
        XCTAssertEqual(model.currentPageIndex, 3)
        XCTAssertTrue(model.shownPage(in: pdfView, pdfKitPage: pages[3]) === pages[3])
        // Whatever PDFKit calls current meanwhile, the page asked for is in view and stays.
        XCTAssertTrue(model.shownPage(in: pdfView, pdfKitPage: pages[2]) === pages[3])
        // Moved away and back without the model, as by scrolling: no longer the one asked for.
        pdfView.go(to: pages[0])
        XCTAssertTrue(model.shownPage(in: pdfView, pdfKitPage: pages[1]) === pages[0])
        pdfView.go(to: pages[3])
        XCTAssertTrue(model.shownPage(in: pdfView, pdfKitPage: pages[3]) === pages[2])
        // A bookmark into the middle of page 2: that page stays, though page 3 shows entirely.
        model.navigate(to: pages[1]) { $0.go(to: PDFDestination(page: pages[1], at: CGPoint(x: 0, y: 100))) }
        XCTAssertTrue(model.shownPage(in: pdfView, pdfKitPage: pages[2]) === pages[1])
        // Gone to at the very bottom of page 1, where hardly any of it shows, then scrolled away.
        model.navigate(to: pages[0]) { $0.go(to: PDFDestination(page: pages[0], at: CGPoint(x: 0, y: 5))) }
        XCTAssertTrue(model.shownPage(in: pdfView, pdfKitPage: pages[1]) === pages[0])
        pdfView.go(to: pages[3])
        XCTAssertTrue(model.shownPage(in: pdfView, pdfKitPage: pages[3]) === pages[2])

        // Side by side both pages of a spread always show, so PDFKit's choice of the two stays.
        pdfView.displayMode = .twoUpContinuous
        pdfView.layoutDocumentView()
        pdfView.go(to: pages[0])
        XCTAssertTrue(model.shownPage(in: pdfView, pdfKitPage: pages[1]) === pages[1])
        // With the first spread entirely in view, the second is not the one being read.
        XCTAssertTrue(model.shownPage(in: pdfView, pdfKitPage: pages[2]) === pages[0])
        XCTAssertTrue(model.shownPage(in: pdfView, pdfKitPage: pages[3]) === pages[0])
        // A cover alone is a row of its own above pages 2 and 3.
        pdfView.displaysAsBook = true
        pdfView.layoutDocumentView()
        pdfView.go(to: pages[0])
        XCTAssertTrue(model.shownPage(in: pdfView, pdfKitPage: pages[2]) === pages[0])
    }

    /// The two pages of the last spread sit level, as those of every other spread do. Left to
    /// itself, PDFKit puts the left one lower by the room it leaves above a page.
    func testThePagesOfTheLastSpreadSitLevel() throws {
        let draw: (CGContext) -> Void = { Fixtures.drawText("Page", in: $0) }
        let document = Fixtures.document(pages: Array(repeating: draw, count: 5))
        let (model, _) = Fixtures.model(for: document)
        let pdfView = PDFView(frame: CGRect(x: 0, y: 0, width: 600, height: 500))
        pdfView.displayMode = .singlePageContinuous
        pdfView.document = document
        model.attach(pdfView)
        let usualMargins = pdfView.pageBreakMargins
        /// How high the top of a page lies in the laid-out pages, in page points.
        func top(_ index: Int) throws -> CGFloat {
            let page = try XCTUnwrap(document.page(at: index))
            return pdfView.convert(page.bounds(for: pdfView.displayBox), from: page).maxY / pdfView.scaleFactor
        }

        // A cover alone and two spreads, so that the last row holds two pages.
        model.pageLayout = .twoPages
        model.showsCoverPageAlone = true
        pdfView.layoutDocumentView()
        XCTAssertEqual(try top(1), try top(2), accuracy: 0.1)
        XCTAssertEqual(try top(3), try top(4), accuracy: 0.1)
        // The rows stay as far apart as PDFKit puts them.
        XCTAssertEqual(try top(1) - top(3), 200 + usualMargins.top + usualMargins.bottom, accuracy: 0.1)

        // Any other display, where a page is centered or stands alone, has the usual margins back.
        model.isContinuousScrolling = false
        XCTAssertEqual(pdfView.pageBreakMargins.top, usualMargins.top)
        XCTAssertEqual(pdfView.pageBreakMargins.bottom, usualMargins.bottom)
    }

    /// Where a bookmark lands on the page: at its point, at the top of the page when it gives no
    /// height, and at the nearest edge when the point lies outside the page.
    func testABookmarkWithoutAPointCountsAsTheWholePage() throws {
        let page = try XCTUnwrap(threePages().page(at: 0))
        let box = CGRect(x: 0, y: 0, width: 300, height: 200)
        let unspecified = kPDFDestinationUnspecifiedValue
        func place(_ x: CGFloat, _ y: CGFloat) -> CGRect {
            ViewerModel.place(of: PDFDestination(page: page, at: CGPoint(x: x, y: y)), in: box)
        }
        XCTAssertEqual(place(20, 150), CGRect(x: 20, y: 150, width: 0, height: 0))
        XCTAssertEqual(place(unspecified, unspecified), box)
        XCTAssertEqual(place(unspecified, 150), CGRect(x: 0, y: 150, width: 300, height: 0))
        XCTAssertEqual(place(0, 900), CGRect(x: 0, y: 200, width: 0, height: 0))
    }

    /// A document whose permissions forbid assembly keeps its pages as they were: no undo step,
    /// and the reason is shown. PDFKit refuses such edits silently, so before the fix Rotate
    /// Right left an undo step that did nothing. The permissions password lifts the restriction.
    func testPageEditsAreRefusedWhenThePermissionsForbidAssembly() throws {
        let permissionsPassword = "pages-\(UUID().uuidString)"
        let protected = PasswordProtection.protected(
            PasswordSettings(permissionsPassword: permissionsPassword, allowsEditing: false))
        let restricted = try XCTUnwrap(PDFDocument(data: try XCTUnwrap(protected.savedData(of: threePages()))))
        XCTAssertFalse(restricted.allowsDocumentAssembly)
        let (model, undoManager) = Fixtures.model(for: restricted, mode: .organizing)
        let original = (0..<3).map { restricted.page(at: $0)! }
        let revision = model.revision

        // Each kind of page edit is refused, and none of them leaves an undo step.
        Fixtures.asOneStep(undoManager) { model.rotateRight(pagesAt: [0, 1]) }
        Fixtures.asOneStep(undoManager) { model.deletePages(at: [0]) }
        Fixtures.asOneStep(undoManager) { model.movePage(from: 0, to: 2) }
        XCTAssertEqual(original.map(\.rotation), [0, 0, 0])
        XCTAssertTrue((0..<3).allSatisfy { restricted.page(at: $0) === original[$0] })
        // An empty undo group still counts as undoable, so the action name tells instead.
        XCTAssertEqual(undoManager.undoActionName, "", "a refused edit is not an undo step")
        XCTAssertEqual(model.revision, revision, "the document is not marked as changed")
        XCTAssertNotNil(model.editFailure, "the reason is shown")

        // With the permissions password the same rotation goes through.
        model.editFailure = nil
        XCTAssertTrue(model.unlockPermissions(password: permissionsPassword))
        Fixtures.asOneStep(undoManager) { model.rotateRight(pagesAt: [0]) }
        XCTAssertEqual(restricted.page(at: 0)?.rotation, 90)
        XCTAssertNil(model.editFailure)
    }

    /// The same, on a copy of the National Tax Agency form that showed it (AES-128, assembly
    /// and commenting not allowed). The file lives beside the repository in Karuwaza-assets;
    /// the test is skipped where that folder cannot be reached.
    func testRotateRightOnTheTaxFormIsRefusedAndExplained() throws {
        let copy = try copyOfAssetsFile("fixtures/nta_fuyou_2024.pdf")
        let document = try XCTUnwrap(PDFDocument(url: copy))
        let (model, undoManager) = Fixtures.model(for: document, mode: .organizing)
        XCTAssertFalse(document.allowsDocumentAssembly)

        Fixtures.asOneStep(undoManager) { model.rotateRight(pagesAt: [0, 1]) }
        XCTAssertEqual((0..<document.pageCount).map { document.page(at: $0)!.rotation }, [0, 0])
        XCTAssertEqual(undoManager.undoActionName, "")
        XCTAssertNotNil(model.editFailure)
    }
}
