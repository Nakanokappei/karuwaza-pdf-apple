import PDFKit
import XCTest
@testable import KaruwazaPDF

/// Recognize Text decides which pages to read and where to put the text it found.
@MainActor
final class TextRecognitionTests: XCTestCase {
    /// Only pages without text of their own are read; text inside a form XObject counts as text.
    func testOnlyPagesWithoutTextNeedRecognition() {
        let document = Fixtures.document(pages: [
            { Fixtures.drawText("Hello", in: $0) },
            { Fixtures.drawPicture(in: $0) },
            { Fixtures.drawTextInsideForm(in: $0) },
        ])
        XCTAssertFalse(TextRecognition.needsRecognition(document.page(at: 0)!), "a page with text")
        XCTAssertTrue(TextRecognition.needsRecognition(document.page(at: 1)!), "a scanned page")
        XCTAssertFalse(TextRecognition.needsRecognition(document.page(at: 2)!), "text inside a form XObject")
    }

    /// On a page turned a quarter, the text layer lands where the line is seen, not where the
    /// same box would be on the unturned page.
    func testTextLayerFollowsTheLineOnATurnedPage() throws {
        let document = Fixtures.document(pages: [{ Fixtures.drawPicture(in: $0) }])
        let page = try XCTUnwrap(document.page(at: 0))
        page.rotation = 90
        // A line across the top of the page as shown (origin at the bottom left, 0...1).
        let shownBox = CGRect(x: 0.1, y: 0.7, width: 0.8, height: 0.1)
        let read = TextRecognition.ReadPage(source: PageRedraw.Source(page: page, drawing: try XCTUnwrap(page.pageRef)),
                                            lines: [RecognizedLine(text: "KARUWAZA", normalizedBox: shownBox)])
        let rebuilt = try XCTUnwrap(TextRecognition.pagesWithTextLayer([read])).pages[0]
        XCTAssertEqual(rebuilt.rotation, 90, "the copy keeps the page turned")

        let holder = PDFDocument()
        holder.insert(rebuilt, at: 0)
        let match = try XCTUnwrap(holder.findString("KARUWAZA", withOptions: []).first)
        let found = match.bounds(for: rebuilt)
        // Shown at the top means, in the page's own space of a page turned 90°, a band near the
        // left edge that runs from bottom to top.
        let crop = rebuilt.bounds(for: .cropBox)
        let expected = CGRect(x: crop.minX + (1 - shownBox.maxY) * crop.width,
                              y: crop.minY + shownBox.minX * crop.height,
                              width: shownBox.height * crop.width,
                              height: shownBox.width * crop.height)
        XCTAssertTrue(expected.insetBy(dx: -4, dy: -4).contains(CGPoint(x: found.midX, y: found.midY)),
                      "found at \(found), expected inside \(expected)")
        XCTAssertGreaterThan(found.height, found.width, "the line runs along the page's height")
    }

    /// Japanese lines are found and copied where they are seen after a save, and are written in a
    /// weight that iOS embeds small: W3 made every recognized file some 500 KB larger there. The
    /// size itself shows on iOS only, so the font's name is what is checked here.
    func testJapaneseLinesAreFoundInTheirBoxesAndUseASmallFont() throws {
        let document = Fixtures.document(pages: [{ Fixtures.drawPicture(in: $0) }])
        let (model, undoManager) = Fixtures.model(for: document)
        let lines = [
            RecognizedLine(text: "確定申告書の控え", normalizedBox: CGRect(x: 0.1, y: 0.7, width: 0.8, height: 0.1)),
            RecognizedLine(text: "令和8年 Form 12", normalizedBox: CGRect(x: 0.2, y: 0.3, width: 0.5, height: 0.08)),
        ]
        Fixtures.asOneStep(undoManager) {
            model.finishTextRecognition(with: [(document.page(at: 0)!, lines)], wasCancelled: false)
        }

        let savedData = try XCTUnwrap(document.dataRepresentation())
        let saved = try XCTUnwrap(PDFDocument(data: savedData))
        let page = try XCTUnwrap(saved.page(at: 0))
        for line in lines {
            let match = try XCTUnwrap(saved.findString(line.text, withOptions: []).first, line.text)
            XCTAssertEqual(match.string, line.text, "copying gives the line")
            let box = CGRect(x: line.normalizedBox.minX * 300, y: line.normalizedBox.minY * 200,
                             width: line.normalizedBox.width * 300, height: line.normalizedBox.height * 200)
            let found = match.bounds(for: page)
            // The text is stretched to the width of its box.
            XCTAssertEqual(found.minX, box.minX, accuracy: 2, line.text)
            XCTAssertEqual(found.maxX, box.maxX, accuracy: 2, line.text)
            XCTAssertEqual(found.midY, box.midY, accuracy: 4, line.text)
        }
        let fonts = Fixtures.fontNames(of: page)
        XCTAssertFalse(fonts.isEmpty)
        XCTAssertTrue(fonts.allSatisfy { $0.hasSuffix("HiraginoSans-W4") }, "\(fonts)")
    }

    /// Recognizing the picked pages reads only those; a page without text outside the range is
    /// left as it is, and one Undo takes every read page back. Vision's reading is stood in for
    /// by a made-up line, so the test runs without the reading task.
    func testRecognizingSelectedPagesLeavesTheOtherPagesAlone() throws {
        let document = Fixtures.document(pages: [
            { Fixtures.drawPicture(in: $0) },
            { Fixtures.drawPicture(in: $0) },
            { Fixtures.drawPicture(in: $0) },
        ])
        let (model, undoManager) = Fixtures.model(for: document)
        let originals = (0..<3).map { document.page(at: $0)! }
        model.selectedPageIndices = [0, 2]

        let pages = model.pagesToRecognize(in: .selectedPages)
        XCTAssertTrue(pages.elementsEqual([originals[0], originals[2]], by: ===), "only the picked pages are read")

        let line = RecognizedLine(text: "Scanned", normalizedBox: CGRect(x: 0.1, y: 0.4, width: 0.6, height: 0.2))
        Fixtures.asOneStep(undoManager) {
            model.finishTextRecognition(with: pages.map { ($0, [line]) }, wasCancelled: false)
        }
        XCTAssertFalse(TextRecognition.needsRecognition(try XCTUnwrap(document.page(at: 0))), "first picked page has text")
        XCTAssertFalse(TextRecognition.needsRecognition(try XCTUnwrap(document.page(at: 2))), "second picked page has text")
        XCTAssertTrue(document.page(at: 1) === originals[1], "the page between them is not replaced")

        undoManager.undo()
        XCTAssertTrue((0..<3).allSatisfy { document.page(at: $0) === originals[$0] }, "one Undo puts every page back")
    }

    /// A document whose permissions forbid page changes is turned down before any page is
    /// read, with the same reason as the page edits, instead of after reading every page.
    func testRecognizeTextIsRefusedBeforeReadingWhenThePermissionsForbidPageChanges() {
        let restricted = Fixtures.restrictedLikeTheTaxForm(Fixtures.document(pages: [{ Fixtures.drawPicture(in: $0) }]))
        XCTAssertFalse(restricted.allowsDocumentAssembly)
        let (model, undoManager) = Fixtures.model(for: restricted)

        model.recognizeText(in: .allPages)
        XCTAssertFalse(model.isRecognizingText, "no page is read")
        XCTAssertNil(model.textRecognitionTask)
        XCTAssertNotNil(model.editFailure, "the reason is shown")
        XCTAssertEqual(undoManager.undoActionName, "")
    }

    /// When the range holds no page without text, nothing is read and the person is told, even
    /// if pages outside the range have no text.
    func testCurrentPageWithTextIsNotReadEvenWhenOtherPagesLackText() {
        let document = Fixtures.document(pages: [
            { Fixtures.drawText("Hello", in: $0) },
            { Fixtures.drawPicture(in: $0) },
        ])
        let (model, _) = Fixtures.model(for: document)

        model.recognizeText(in: .currentPage)

        XCTAssertNil(model.textRecognitionTask, "nothing is read")
        XCTAssertNotNil(model.textRecognitionNotice, "the person is told why")
    }
}
