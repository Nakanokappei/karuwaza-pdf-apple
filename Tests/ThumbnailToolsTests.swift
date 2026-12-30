import AppKit
import PDFKit
import XCTest
@testable import KaruwazaPDF

/// What the thumbnails' circles, columns, dragging and the insert button between two pages do to the document.
@MainActor
final class ThumbnailToolsTests: XCTestCase {
    private func document(_ names: [String]) -> PDFDocument {
        Fixtures.document(pages: names.map { name in { Fixtures.drawText(name, in: $0) } })
    }

    /// The text of each page, in order.
    private func names(in document: PDFDocument) -> [String] {
        (0..<document.pageCount).map {
            document.page(at: $0)?.string?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        }
    }

    private func png(width: Int, height: Int) throws -> Data {
        let bitmap = try XCTUnwrap(CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                                             space: CGColorSpaceCreateDeviceGray(),
                                             bitmapInfo: CGImageAlphaInfo.none.rawValue))
        let image = try XCTUnwrap(bitmap.makeImage())
        return try XCTUnwrap(NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:]))
    }

    func testOnePickedPageIsWhatThePageActionsActOn() {
        let (model, _) = Fixtures.model(for: document(["a", "b", "c"]))
        XCTAssertEqual(model.pageIndicesForActions, [0], "without a picked page, the current one")
        model.selectedPageIndices = [2]
        XCTAssertEqual(model.pageIndicesForActions, [2])
    }

    /// Scattered pages dragged together land side by side, in order, wherever they are dropped.
    func testMovingSeveralPages() {
        for (gap, expected) in [(0, "bdace"), (2, "abdce"), (3, "acbde"), (5, "acebd")] {
            let document = document(["a", "b", "c", "d", "e"])
            let (model, undoManager) = Fixtures.model(for: document)
            Fixtures.asOneStep(undoManager) { model.movePages(at: [3, 1], toGap: gap) }
            XCTAssertEqual(names(in: document).joined(), expected, "dropped at \(gap)")
            undoManager.undo()
            XCTAssertEqual(names(in: document).joined(), "abcde")
            undoManager.redo()
            XCTAssertEqual(names(in: document).joined(), expected)
        }
    }

    /// Command-click picks one page more or less, Shift-click those between, as in the Finder.
    func testPickingPagesByClicks() {
        let (model, _) = Fixtures.model(for: document(["a", "b", "c", "d", "e"]))
        XCTAssertTrue(model.togglePick(ofPageAt: 2))
        XCTAssertEqual(model.selectedPageIndices, [0, 2], "the page shown comes along")
        XCTAssertFalse(model.togglePick(ofPageAt: 0))
        XCTAssertEqual(model.selectedPageIndices, [2])
        model.selectedPageIndices = [4]
        model.pickPages(through: 2)
        XCTAssertEqual(model.selectedPageIndices, [0, 1, 2, 4])
    }

    func testAsManyColumnsAsFit() {
        func layout(_ page: CGFloat, in width: CGFloat, pages: Int = 20) -> ThumbnailLayout {
            ThumbnailLayout(chosenWidth: page, availableWidth: width, pageCount: pages)
        }
        let column = InsertionGap.thickness + PageCircle.width + 120
        let forTwo = 2 * column + InsertionGap.thickness
        XCTAssertEqual(layout(120, in: 200).columnCount, 1)
        XCTAssertEqual(layout(120, in: forTwo - 1).columnCount, 1)
        XCTAssertEqual(layout(120, in: forTwo).columnCount, 2)
        XCTAssertEqual(layout(60, in: forTwo).columnCount, 3)
        XCTAssertEqual(layout(120, in: forTwo, pages: 1).columnCount, 1, "no empty columns")
        XCTAssertLessThan(layout(300, in: 200).pageWidth, 200, "a page is never wider than the sidebar")
    }

    func testTheGapUnderADrag() {
        let one = ThumbnailLayout(chosenWidth: 120, availableWidth: 200, pageCount: 3)
        XCTAssertEqual([0, 40, 60, 160, 299].map { one.gap(at: CGPoint(x: 90, y: $0), in: CGSize(width: 200, height: 300), pageCount: 3) }, [0, 0, 1, 2, 3])
        // Five pages in two columns and three rows.
        let two = ThumbnailLayout(chosenWidth: 120, availableWidth: 400, pageCount: 5)
        XCTAssertEqual(two.columnCount, 2)
        let right = two.columnWidth * 2
        XCTAssertEqual([(0, 10), (two.columnWidth, 10), (right, 10), (0, 110), (right, 290)].map {
            two.gap(at: CGPoint(x: $0.0, y: $0.1), in: CGSize(width: right, height: 300), pageCount: 5)
        }, [0, 1, 2, 2, 5])
        // In a wider grid the columns stand in the middle.
        XCTAssertEqual([40, two.columnWidth + 40, right + 40].map {
            two.gap(at: CGPoint(x: $0, y: 10), in: CGSize(width: right + 80, height: 300), pageCount: 5)
        }, [0, 1, 2])
    }

    func testDroppingPagesWhereTheyAreIsNoEdit() {
        let (model, undoManager) = Fixtures.model(for: document(["a", "b", "c"]))
        for gap in [1, 2, 3] { model.movePages(at: [1, 2], toGap: gap) }
        XCTAssertFalse(undoManager.canUndo)
    }

    func testPickedPagesStayPickedUnderTheirNewNumbers() {
        let (model, undoManager) = Fixtures.model(for: document(["a", "b", "c", "d"]))
        model.selectedPageIndices = [1, 3]
        Fixtures.asOneStep(undoManager) { model.deletePages(at: [0]) }
        XCTAssertEqual(model.selectedPageIndices, [0, 2])
        Fixtures.asOneStep(undoManager) { model.insertBlankPage(inGap: 1) }
        XCTAssertEqual(model.selectedPageIndices, [0, 3])
        Fixtures.asOneStep(undoManager) { model.movePages(at: [0, 3], toGap: 4) }
        XCTAssertEqual(model.selectedPageIndices, [2, 3])
        Fixtures.asOneStep(undoManager) { model.deletePages(at: [2, 3]) }
        XCTAssertEqual(model.selectedPageIndices, [])
    }

    /// PDFs and images chosen together go into the gap in order, as one step; the rest is named.
    func testInsertingFilesIntoAGap() throws {
        let document = document(["a", "b"])
        let (model, undoManager) = Fixtures.model(for: document)
        let pdf = try XCTUnwrap(self.document(["x", "y"]).dataRepresentation())
        let image = try png(width: 200, height: 100)
        Fixtures.asOneStep(undoManager) {
            model.insertPages(fromFileContents: [("xy.pdf", pdf), ("notes.txt", Data("text".utf8)), ("wide.png", image)], inGap: 1)
        }
        XCTAssertEqual(names(in: document), ["a", "x", "y", "", "b"])
        XCTAssertEqual(document.page(at: 3)?.bounds(for: .mediaBox).size, CGSize(width: 200, height: 100))
        XCTAssertEqual(model.editFailure?.contains("notes.txt"), true)
        XCTAssertEqual(model.editFailure?.contains("xy.pdf"), false)
        undoManager.undo()
        XCTAssertEqual(names(in: document), ["a", "b"])
    }

    func testBlankPageGoesBeforeTheFirstPage() {
        let document = document(["a", "b"])
        let (model, undoManager) = Fixtures.model(for: document)
        Fixtures.asOneStep(undoManager) { model.insertBlankPage(inGap: 0) }
        XCTAssertEqual(names(in: document), ["", "a", "b"])
        XCTAssertEqual(document.page(at: 0)?.bounds(for: .mediaBox), Fixtures.pageBox)
    }

    /// On a pasteboard of its own, so the person's clipboard is left alone.
    func testInsertingFromTheClipboard() throws {
        let pasteboard = NSPasteboard.withUniqueName()
        defer { pasteboard.releaseGlobally() }
        let clipboard = ClipboardPages(pasteboard: pasteboard)
        let document = document(["a", "b"])
        let (model, undoManager) = Fixtures.model(for: document)

        // Text makes no page: the menu item is off, and nothing happens but a notice.
        pasteboard.clearContents()
        pasteboard.setString("text", forType: .string)
        XCTAssertFalse(clipboard.hasPages)
        model.insertPagesFromClipboard(clipboard, inGap: 1)
        XCTAssertNotNil(model.editFailure)
        XCTAssertEqual(document.pageCount, 2)

        // An image.
        pasteboard.clearContents()
        pasteboard.setData(try png(width: 50, height: 80), forType: .png)
        XCTAssertTrue(clipboard.hasPages)
        Fixtures.asOneStep(undoManager) { model.insertPagesFromClipboard(clipboard, inGap: 1) }
        XCTAssertEqual(document.page(at: 1)?.bounds(for: .mediaBox).size, CGSize(width: 50, height: 80))

        // A PDF file copied in the Finder.
        let file = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString + ".pdf")
        try XCTUnwrap(self.document(["x"]).dataRepresentation()).write(to: file)
        defer { try? FileManager.default.removeItem(at: file) }
        pasteboard.clearContents()
        pasteboard.writeObjects([file as NSURL])
        XCTAssertTrue(clipboard.hasPages)
        Fixtures.asOneStep(undoManager) { model.insertPagesFromClipboard(clipboard, inGap: 0) }
        XCTAssertEqual(names(in: document), ["x", "a", "", "b"])
    }
}
