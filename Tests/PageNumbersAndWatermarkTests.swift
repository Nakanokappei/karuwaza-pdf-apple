import PDFKit
import XCTest
@testable import KaruwazaPDF

/// Page Numbers & Watermark redraws pages with text on them, as one undo step, and the text
/// survives a save as part of the page.
@MainActor
final class PageNumbersAndWatermarkTests: XCTestCase {
    /// Every page gets its own number out of the page count, the page's own text stays, the
    /// saved file holds the numbers as page text (no annotations), and one Undo takes all back.
    func testPageNumbersAreWrittenIntoEveryPageAndUndoneInOneStep() async throws {
        let document = Fixtures.document(pages: [
            { Fixtures.drawText("Alpha", in: $0) },
            { Fixtures.drawText("Beta", in: $0) },
            { Fixtures.drawText("Gamma", in: $0) },
        ])
        let (model, undoManager) = Fixtures.model(for: document)
        let originals = (0..<3).map { document.page(at: $0)! }

        await Fixtures.asOneStep(undoManager) {
            await model.addPageNumbersAndWatermark(PageNumbersAndWatermarkOptions(kind: .pageNumbers, format: .numberOfTotal))
        }

        let savedData = try XCTUnwrap(document.dataRepresentation())
        let saved = try XCTUnwrap(PDFDocument(data: savedData))
        for (index, body) in ["Alpha", "Beta", "Gamma"].enumerated() {
            let page = try XCTUnwrap(saved.page(at: index))
            let text = page.string ?? ""
            XCTAssertTrue(text.contains("\(index + 1) / 3"), "page \(index + 1) has its number: \(text)")
            XCTAssertTrue(text.contains(body), "page \(index + 1) keeps its own text")
            XCTAssertTrue(page.annotations.isEmpty, "the number is part of the page, not an annotation")
        }
        XCTAssertEqual(undoManager.undoActionName, PageNumbersAndWatermarkKind.pageNumbers.actionName)

        undoManager.undo()
        XCTAssertTrue((0..<3).allSatisfy { document.page(at: $0) === originals[$0] }, "one Undo puts every page back")
    }

    /// On a page turned a quarter, a footer lands at the bottom of the page as it is shown,
    /// which is the right-hand edge of the page's own, unturned space.
    func testFooterFollowsTheBottomOfATurnedPage() async throws {
        let document = Fixtures.document(pages: [{ _ in }])
        try XCTUnwrap(document.page(at: 0)).rotation = 90
        let (model, undoManager) = Fixtures.model(for: document)

        await Fixtures.asOneStep(undoManager) {
            await model.addPageNumbersAndWatermark(PageNumbersAndWatermarkOptions(kind: .headerFooter, position: .bottomCenter,
                                                                            text: "FOOTER"))
        }

        let page = try XCTUnwrap(document.page(at: 0))
        XCTAssertEqual(page.rotation, 90, "the redrawn page stays turned")
        let found = try XCTUnwrap(document.findString("FOOTER", withOptions: []).first).bounds(for: page)
        let crop = page.bounds(for: .cropBox)
        XCTAssertGreaterThan(found.midX, crop.maxX - PageNumbersAndWatermark.margin * 2,
                             "near the shown bottom, found at \(found) in \(crop)")
        XCTAssertGreaterThan(found.height, found.width, "the line runs along the page's height")
    }

    /// Typed ranges limit the pages; the others are the same page objects as before, and a
    /// comment on a redrawn page stays a comment.
    func testOnlyThePagesInTheRangesAreRedrawn() async throws {
        let document = Fixtures.document(pages: [{ _ in }, { _ in }, { _ in }])
        let note = PDFAnnotation(bounds: CGRect(x: 10, y: 10, width: 20, height: 20), forType: .text, withProperties: nil)
        note.contents = "Keep me"
        try XCTUnwrap(document.page(at: 1)).addAnnotation(note)
        let (model, undoManager) = Fixtures.model(for: document)
        let originals = (0..<3).map { document.page(at: $0)! }

        var options = PageNumbersAndWatermarkOptions(kind: .headerFooter, text: "HEADER")
        options.pages = .pageRanges
        options.pageRanges = "2-3"
        let indices = try model.pageIndices(for: options).get()
        XCTAssertEqual(indices, [1, 2])
        await Fixtures.asOneStep(undoManager) { await model.addPageNumbersAndWatermark(options) }

        XCTAssertTrue(document.page(at: 0) === originals[0], "page 1 is outside the range and untouched")
        XCTAssertFalse(document.page(at: 1) === originals[1], "page 2 is redrawn")
        let thirdPageText = try XCTUnwrap(document.page(at: 2)?.string)
        XCTAssertTrue(thirdPageText.contains("HEADER"), "page 3 has the header")
        let comments = try XCTUnwrap(document.page(at: 1)).annotations.filter { $0.type == "Text" }
        XCTAssertEqual(comments.map(\.contents), ["Keep me"], "the comment is carried over")
    }

    /// A watermark is drawn at its opacity: black text at 30% leaves no pixel darker than a
    /// light grey, while the text is still there to be found.
    func testWatermarkIsDrawnAtItsOpacity() async throws {
        let document = Fixtures.document(pages: [{ _ in }])
        let (model, undoManager) = Fixtures.model(for: document)
        var options = PageNumbersAndWatermarkOptions().reset(to: .watermark)
        options.text = "DRAFT"
        options.color = CGColor(gray: 0, alpha: 1)
        options.opacity = 0.3
        await Fixtures.asOneStep(undoManager) { await model.addPageNumbersAndWatermark(options) }

        let watermarkedData = try XCTUnwrap(document.dataRepresentation())
        let page = try XCTUnwrap(PDFDocument(data: watermarkedData)?.page(at: 0))
        XCTAssertTrue(page.string?.contains("DRAFT") == true, "the watermark is text")
        let darkest = darkestGrey(of: page)
        XCTAssertLessThan(darkest, 250, "something was drawn")
        XCTAssertGreaterThan(darkest, 150, "nothing is darker than 30% black over white")
    }

    /// Page numbers, a Japanese header and a Japanese watermark are found where they belong after a
    /// save, and none is written in W3 or W6: iOS puts 400 to 500 KB of those into the file (see
    /// PageFont). The size itself shows on iOS only, so the font's name is what is checked here.
    func testEachKindIsInItsPlaceAndUsesAFontThatIsEmbeddedSmall() async throws {
        var header = PageNumbersAndWatermarkOptions().reset(to: .headerFooter)
        header.text = "申告書の控え"
        var watermark = PageNumbersAndWatermarkOptions().reset(to: .watermark)
        watermark.text = "社外秘"
        // The middle of the text, on a page of 300 x 200 points.
        let expected: [(options: PageNumbersAndWatermarkOptions, text: String, middle: CGPoint)] = [
            (PageNumbersAndWatermarkOptions(), "1 / 1", CGPoint(x: 150, y: PageNumbersAndWatermark.margin + 6)),
            (header, header.text, CGPoint(x: 150, y: 200 - PageNumbersAndWatermark.margin - 6)),
            (watermark, watermark.text, CGPoint(x: 150, y: 100)),
        ]
        for (options, text, middle) in expected {
            let document = Fixtures.document(pages: [{ _ in }])
            let (model, undoManager) = Fixtures.model(for: document)
            await Fixtures.asOneStep(undoManager) { await model.addPageNumbersAndWatermark(options) }

            let savedData = try XCTUnwrap(document.dataRepresentation())
            let saved = try XCTUnwrap(PDFDocument(data: savedData))
            let page = try XCTUnwrap(saved.page(at: 0))
            let match = try XCTUnwrap(saved.findString(text, withOptions: []).first, text)
            XCTAssertEqual(match.string, text, "copying gives the text")
            let found = match.bounds(for: page)
            XCTAssertEqual(found.midX, middle.x, accuracy: 3, text)
            XCTAssertEqual(found.midY, middle.y, accuracy: 3, text)
            let fonts = Fixtures.fontNames(of: page)
            XCTAssertFalse(fonts.isEmpty, text)
            XCTAssertFalse(fonts.contains { $0.hasSuffix("-W3") || $0.hasSuffix("-W6") }, "\(text): \(fonts)")
        }
    }

    /// A header with no text has nothing to add, so the Add button stays off and no page changes.
    func testEmptyHeaderAddsNothing() async {
        let document = Fixtures.document(pages: [{ _ in }])
        let (model, undoManager) = Fixtures.model(for: document)
        let original = document.page(at: 0)
        let options = PageNumbersAndWatermarkOptions(kind: .headerFooter, text: "  ")
        XCTAssertNil(options.text(pageNumber: 1, pageCount: 1))

        await model.addPageNumbersAndWatermark(options)

        XCTAssertTrue(document.page(at: 0) === original)
        XCTAssertFalse(undoManager.canUndo)
    }

    /// Adding counts the pages as they are drawn, up to all of them, and closes the sheet.
    func testProgressCountsEveryPageAndTheSheetCloses() async {
        let document = Fixtures.document(pages: [{ _ in }, { _ in }, { _ in }, { _ in }])
        let (model, undoManager) = Fixtures.model(for: document)
        model.requestPageNumbersAndWatermark()
        XCTAssertNotNil(model.pageNumbersAndWatermarkOptions, "the sheet opens")

        var seen: [PageProgress] = []
        // In a group, as the test undo manager does not group by event.
        await Fixtures.asOneStep(undoManager) {
            await model.addPageNumbersAndWatermark(PageNumbersAndWatermarkOptions(kind: .pageNumbers)) { seen.append($0) }
        }

        let finished = seen.map { $0.finishedPages }
        let totals = seen.map { $0.totalPages }
        XCTAssertEqual(finished, [0, 1, 2, 3, 4])
        XCTAssertEqual(totals, [4, 4, 4, 4, 4])
        XCTAssertNil(model.pageNumbersAndWatermarkOptions, "the sheet closes when done")
    }

    /// Cancelling part way leaves every page as it was, no undo step and the sheet open, so
    /// nothing drawn so far is kept.
    func testCancellingPartWayChangesNothing() async {
        let document = Fixtures.document(pages: [{ _ in }, { _ in }, { _ in }, { _ in }])
        let (model, undoManager) = Fixtures.model(for: document)
        let originals = (0..<4).map { document.page(at: $0)! }
        model.requestPageNumbersAndWatermark()

        var seen: [Int] = []
        // Cancel as the sheet's Cancel does, once two of four pages are drawn.
        await addPageNumbers(on: model, undoManager: undoManager) { progress, adding in
            seen.append(progress.finishedPages)
            if progress.finishedPages == 2 { adding.cancel() }
        }

        XCTAssertEqual(seen, [0, 1, 2], "no page is drawn after cancelling")
        XCTAssertTrue((0..<4).allSatisfy { document.page(at: $0) === originals[$0] }, "every page is the original")
        // The test's own group is left empty, so it has no name; an added step would have one.
        XCTAssertEqual(undoManager.undoActionName, "", "no undo step is left")
        XCTAssertNotNil(model.pageNumbersAndWatermarkOptions, "the sheet stays open")
        XCTAssertNil(model.editFailure)
    }

    /// Cancelling while the document's bytes are still being written, before any page is
    /// drawn, also changes nothing and draws no page.
    func testCancellingBeforeAnyPageIsDrawnChangesNothing() async {
        let document = Fixtures.document(pages: [{ _ in }, { _ in }])
        let (model, undoManager) = Fixtures.model(for: document)
        let originals = (0..<2).map { document.page(at: $0)! }
        model.requestPageNumbersAndWatermark()

        var seen: [Int] = []
        // The first report comes before the bytes are written.
        await addPageNumbers(on: model, undoManager: undoManager) { progress, adding in
            seen.append(progress.finishedPages)
            adding.cancel()
        }

        XCTAssertEqual(seen, [0], "no page is drawn")
        XCTAssertTrue((0..<2).allSatisfy { document.page(at: $0) === originals[$0] }, "every page is the original")
        XCTAssertEqual(undoManager.undoActionName, "", "no undo step is left")
        XCTAssertNotNil(model.pageNumbersAndWatermarkOptions, "the sheet stays open")
    }

    /// A document whose permissions forbid changing pages is turned down before the sheet
    /// opens, with the reason, as Black Out is.
    func testPermissionsThatForbidPageChangesAreRefusedBeforeTheSheet() throws {
        let plain = Fixtures.document(pages: [{ _ in }])
        let options: [PDFDocumentWriteOption: Any] = [
            .ownerPasswordOption: UUID().uuidString,
            .accessPermissionsOption: PDFAccessPermissions.allowsHighQualityPrinting.rawValue,
        ]
        let restricted = try XCTUnwrap(plain.dataRepresentation(options: options))
        let document = try XCTUnwrap(PDFDocument(data: restricted))
        XCTAssertFalse(document.allowsDocumentAssembly)
        let (model, _) = Fixtures.model(for: document)

        model.requestPageNumbersAndWatermark()

        XCTAssertNil(model.pageNumbersAndWatermarkOptions, "the sheet does not open")
        XCTAssertEqual(model.editFailure, String(localized: "This document's permissions do not allow its pages to be changed. To change them, enter the permissions password in Password Protection."))
    }

    /// Adds page numbers in a task of its own, as the sheet does, and waits for it. `onProgress`
    /// is handed that task to cancel, as the sheet's Cancel does. Cancelling the test's own task
    /// instead crashes XCTest's cleanup after an async test.
    private func addPageNumbers(on model: ViewerModel, undoManager: UndoManager,
                                onProgress: @escaping (PageProgress, Task<Void, Never>) -> Void) async {
        let box = AddingTask()
        box.task = Task { @MainActor in
            await Fixtures.asOneStep(undoManager) {
                await model.addPageNumbersAndWatermark(PageNumbersAndWatermarkOptions(kind: .pageNumbers)) { progress in
                    if let adding = box.task { onProgress(progress, adding) }
                }
            }
        }
        await box.task?.value
    }

    /// Holds the adding task so its own progress callback can cancel it.
    @MainActor
    private final class AddingTask {
        var task: Task<Void, Never>?
    }

    /// The darkest grey level (0 black ... 255 white) of the page drawn over white.
    private func darkestGrey(of page: PDFPage) -> UInt8 {
        let bounds = page.bounds(for: .mediaBox)
        let width = Int(bounds.width), height = Int(bounds.height)
        let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width,
                                space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.none.rawValue)!
        context.setFillColor(CGColor(gray: 1, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: width, height: height))
        page.draw(with: .mediaBox, to: context)
        let pixels = UnsafeBufferPointer(start: context.data!.assumingMemoryBound(to: UInt8.self), count: width * height)
        return pixels.min() ?? 255
    }
}
