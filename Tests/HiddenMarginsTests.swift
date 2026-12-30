import PDFKit
import XCTest
@testable import KaruwazaPDF

/// Hide Margins (余白非表示モード): what is measured, what is shown, and that the file never learns of it.
@MainActor
final class HiddenMarginsTests: XCTestCase {
    private let letter = CGRect(x: 0, y: 0, width: 600, height: 800)
    private let block = CGRect(x: 100, y: 150, width: 400, height: 500)

    /// Pages that each have one black block, or nothing.
    private func document(_ blocks: [CGRect?]) -> PDFDocument {
        Fixtures.document(pages: blocks.map { block in { if let block { $0.fill(block) } } }, mediaBox: letter)
    }

    /// The app's page view showing the document with its margins hidden.
    private func shown(_ document: PDFDocument, atPage pageIndex: Int = 0, configure: (ViewerModel) -> Void = { _ in }) async
        -> (ViewerModel, PlaceKeepingPDFView, UndoManager) {
        let (model, undoManager) = Fixtures.model(for: document)
        let view = PlaceKeepingPDFView(frame: CGRect(x: 0, y: 0, width: 700, height: 500))
        view.model = model
        view.displayMode = .singlePageContinuous
        view.autoScales = true
        view.document = document
        model.attach(view)
        view.layoutDocumentView()
        configure(model)
        await settle(model)
        if pageIndex > 0 { model.goToPage(index: pageIndex) }
        model.hidesMargins = true
        await settle(model)
        return (model, view, undoManager)
    }

    /// Waits for the measuring, and for the layout that follows it on the main queue.
    private func settle(_ model: ViewerModel) async {
        await model.measuringMargins?.value
        for _ in 0..<3 { await withCheckedContinuation { done in DispatchQueue.main.async { done.resume() } } }
    }

    private func assertEqual(_ area: CGRect?, _ expected: CGRect, accuracy: CGFloat, _ message: String = "", line: UInt = #line) {
        guard let area else { return XCTFail("no area \(message)", line: line) }
        for (value, wanted) in [(area.minX, expected.minX), (area.minY, expected.minY), (area.maxX, expected.maxX), (area.maxY, expected.maxY)] {
            XCTAssertEqual(value, wanted, accuracy: accuracy, "\(area) \(message)", line: line)
        }
    }

    // MARK: Measuring

    func testContentIsFoundOnWhiteAndColoredPaper() throws {
        for paper in [CGColor(gray: 1, alpha: 1), CGColor(red: 1, green: 0.95, blue: 0.7, alpha: 1)] {
            let page = try XCTUnwrap(Fixtures.document(pages: [{ [letter, block] context in
                context.setFillColor(paper)
                context.fill(letter)
                // As pale as a page number in light gray.
                context.setFillColor(CGColor(gray: 0.8, alpha: 1))
                context.fill(block)
            }], mediaBox: letter).page(at: 0))
            let area = PageContent.area(of: page.pageRef, in: letter)
            assertEqual(area, block, accuracy: 4)
            XCTAssertTrue(try XCTUnwrap(area).contains(block))
        }
    }

    func testBlankPageHasNoContentAndCropBoxIsRespected() throws {
        let pages = document([nil, block])
        XCTAssertNil(PageContent.area(of: try XCTUnwrap(pages.page(at: 0)).pageRef, in: letter))
        // Only what the crop box shows counts, and it is told in the page's own space.
        let crop = CGRect(x: 50, y: 100, width: 300, height: 600)
        let area = PageContent.area(of: try XCTUnwrap(pages.page(at: 1)).pageRef, in: crop)
        assertEqual(area, block.intersection(crop), accuracy: 4)
    }

    // MARK: Choosing what to show

    private func page(_ content: CGRect?, size: CGSize = CGSize(width: 600, height: 800)) -> HiddenMargins.Page {
        .init(size: size, content: content)
    }

    func testPagesShareTheirMarginsAndOnlyACoverIsWider() {
        let whole = CGRect(origin: .zero, size: letter.size)
        let hidden = HiddenMargins(pages: [page(whole)] + Array(repeating: page(block), count: 5) + [page(nil)])
        XCTAssertEqual(hidden.areas[0], whole)
        let common = block.insetBy(dx: -6, dy: -6)
        // The blank page too, so that it does not stand out.
        XCTAssertEqual(Array(hidden.areas.dropFirst()), Array(repeating: common, count: 6))
        XCTAssertEqual(hidden.commonWidth, common.width)
        XCTAssertTrue(hidden.hasWiderPage)
    }

    func testSmallDifferencesWidenAllPagesAlike() {
        let slightlyWider = block.insetBy(dx: -5, dy: 0)
        let hidden = HiddenMargins(pages: [page(slightlyWider)] + Array(repeating: page(block), count: 5))
        XCTAssertEqual(Set(hidden.areas.map(\.width)), [slightlyWider.width + 12])
        XCTAssertFalse(hidden.hasWiderPage)
    }

    func testPagesOfAnotherSizeHaveTheirOwnMarginsAndBlankOnesStayWhole() {
        let wide = CGSize(width: 1200, height: 800)
        let hidden = HiddenMargins(pages: [page(block), page(CGRect(x: 50, y: 50, width: 1000, height: 700), size: wide)])
        XCTAssertEqual(hidden.areas[0].width, 412)
        XCTAssertEqual(hidden.areas[1].width, 1012)
        let blank = HiddenMargins(pages: [page(nil)])
        XCTAssertEqual(blank.areas, [CGRect(origin: .zero, size: letter.size)])
        XCTAssertTrue(HiddenMargins(pages: []).areas.isEmpty)
    }

    // MARK: Showing

    /// The place read stays, the pages get larger, and showing the margins again undoes it all,
    /// in every page display.
    func testSwitchingKeepsThePageAndThePlace() async throws {
        for (layout, isContinuous) in [(PageLayout.singlePage, true), (.singlePage, false), (.twoPages, true), (.twoPages, false)] {
            let name = "\(layout) \(isContinuous)"
            let document = document(Array(repeating: block, count: 8))
            let (model, view, undoManager) = await shown(document, atPage: 4) {
                $0.pageLayout = layout
                $0.isContinuousScrolling = isContinuous
            }
            XCTAssertEqual(model.currentPageIndex, 4, name)
            XCTAssertEqual(view.displayBox, .artBox, name)
            let hiddenZoom = view.scaleFactor
            XCTAssertTrue(view.autoScales, name)
            assertEqual(document.page(at: 4)?.bounds(for: .artBox), block.insetBy(dx: -6, dy: -6), accuracy: 4, name)
            model.hidesMargins = false
            await settle(model)
            XCTAssertEqual(model.currentPageIndex, 4, name)
            XCTAssertEqual(view.displayBox, .cropBox, name)
            XCTAssertGreaterThan(hiddenZoom, view.scaleFactor * 1.2, name)
            XCTAssertEqual(document.page(at: 4)?.bounds(for: .artBox), letter, name)
            XCTAssertFalse(undoManager.canUndo, name)
        }
    }

    /// Read on halfway down a page, the same line stays at the top of the view, also at a zoom of
    /// the person's own, which stays too, and on turned pages.
    func testSwitchingKeepsTheLineAtTheTop() async throws {
        for (zoom, rotation) in [(CGFloat?.none, 0), (2, 0), (nil, 90), (nil, 180), (nil, 270)] {
            let document = document(Array(repeating: block, count: 6))
            for index in 0..<6 { document.page(at: index)?.rotation = rotation }
            let (model, view, _) = await shown(document)
            model.hidesMargins = false
            await settle(model)
            if let zoom { model.setZoom(percent: zoom * 100) }
            view.layoutDocumentView()
            let page = try XCTUnwrap(document.page(at: 2))
            model.scroll(view, toPutAtTop: CGPoint(x: 300, y: 400), on: page)
            for hides in [true, false] {
                model.hidesMargins = hides
                await settle(model)
                let place = try XCTUnwrap(model.spotAtTop(of: view))
                XCTAssertEqual(place.pageIndex, 2, "turned \(rotation)")
                XCTAssertEqual(place.point.x, 300, accuracy: 3, "turned \(rotation)")
                XCTAssertEqual(place.point.y, 400, accuracy: 3, "turned \(rotation)")
                if let zoom { XCTAssertEqual(view.scaleFactor, zoom, accuracy: 0.001) }
            }
        }
    }

    /// One cover printed to its edges does not keep the other pages small: the width they share
    /// fits the window, also after the window changed its size, until the person zooms.
    func testCommonWidthIsFittedBesideACover() async throws {
        for layout in PageLayout.allCases {
            let (model, view, _) = await shown(document([letter] + Array(repeating: block, count: 7))) { $0.pageLayout = layout }
            func widthOfRow() throws -> CGFloat {
                let page = try XCTUnwrap(model.document.page(at: 5))
                return view.convert(page.bounds(for: view.displayBox), from: page).width * (layout == .twoPages ? 2 : 1)
            }
            XCTAssertTrue(view.isFittedToWidth)
            XCTAssertNil(model.readingPlace.zoom)
            let fittedWidth = try widthOfRow()
            XCTAssertEqual(fittedWidth, 700, accuracy: 30, "\(layout)")
            view.setFrameSize(CGSize(width: 900, height: 500))
            let widthInWiderWindow = try widthOfRow()
            XCTAssertEqual(widthInWiderWindow, 900, accuracy: 35, "\(layout)")
            // The page gone to stands in the middle, not at the edge the cover reaches.
            model.goToPage(index: 5)
            let page = try XCTUnwrap(model.document.page(at: 5))
            if layout == .singlePage {
                XCTAssertEqual(view.convert(page.bounds(for: .artBox), from: page).midX, view.bounds.midX, accuracy: 10)
            }
            model.setZoom(percent: 50)
            view.setFrameSize(CGSize(width: 700, height: 500))
            XCTAssertEqual(view.scaleFactor, 0.5, accuracy: 0.001)
            XCTAssertFalse(view.isFittedToWidth)
            model.zoomToFit()
            let widthFittedAgain = try widthOfRow()
            XCTAssertEqual(widthFittedAgain, 700, accuracy: 30, "\(layout)")
            // One page at a time, PDFKit fits each page by itself.
            model.isContinuousScrolling = false
            await settle(model)
            XCTAssertTrue(view.autoScales)
        }
    }

    // MARK: Placing things on the pages

    func testDrawingMovingAndMatchesAreWhereTheyShow() async throws {
        let text = Fixtures.document(pages: Array(repeating: { Fixtures.drawText("Hidden margins", in: $0) }, count: 3), mediaBox: letter)
        let (model, view, undoManager) = await shown(text)
        let page = try XCTUnwrap(text.page(at: 0))
        let area = page.shownArea
        // Drawn from inside the page to far outside what is shown, it stops at the shown edge.
        model.annotationTool = .rectangle
        let inside = CGRect(x: area.minX + 10, y: area.midY, width: 0, height: 0)
        let start = try XCTUnwrap(model.viewRect(of: inside, on: page)).origin
        undoManager.beginUndoGrouping()
        model.addDrawing(from: [start, CGPoint(x: start.x + 5000, y: start.y + 10)])
        undoManager.endUndoGrouping()
        let annotation = try XCTUnwrap(page.annotations.first)
        XCTAssertEqual(annotation.bounds.minX, area.minX + 10, accuracy: 3)
        XCTAssertEqual(annotation.bounds.maxX, area.maxX, accuracy: 3)
        // The match is found where the letters are, and is in view.
        model.findText = "margins"
        model.find()
        XCTAssertEqual(model.findMatches.count, 3)
        let match = try XCTUnwrap(model.matchShown)
        XCTAssertTrue(area.contains(match.bounds))
        XCTAssertTrue(view.bounds.intersects(view.convert(match.bounds, from: match.page)))
    }

    /// Text filled in by a rough drag goes onto the printed frame, on a page turned any way whose
    /// crop box is away from the origin (Fit to Printed Lines).
    func testDragFitsThePrintedLines() async throws {
        for rotation in [0, 90, 180, 270] {
            // The row of 7 boxes runs across the page as shown.
            let isUpright = rotation % 180 == 0
            let row = isUpright ? CGRect(x: 250, y: 400, width: 154, height: 22) : CGRect(x: 300, y: 330, width: 22, height: 154)
            let form = Fixtures.document(pages: [{ context in
                for index in 0..<7 {
                    let offset = CGFloat(index) * 22
                    context.stroke(CGRect(x: row.minX + (isUpright ? offset : 0), y: row.minY + (isUpright ? 0 : offset),
                                          width: 22, height: 22), width: 0.5)
                }
            }], mediaBox: letter)
            let page = try XCTUnwrap(form.page(at: 0))
            page.setBounds(CGRect(x: 36, y: 24, width: 540, height: 760), for: .cropBox)
            page.rotation = rotation
            let (model, view, undoManager) = await shown(form) { $0.documentMode = .viewing }
            XCTAssertLessThan(page.shownArea.width, 300, "the margins are hidden")
            model.longestPrintedLinesSearch = .seconds(120)
            for (tool, text) in [(AnnotationTool.textInBoxes,
                                  TextInBoxes("1234567", boxCount: 7, alignment: .left, leavesOutHyphens: true, rotation: rotation) as (any FillInText)?),
                                 (.oneLineText, OneLineText("1234567", rotation: rotation))] {
                let message = "\(tool) turned \(rotation)"
                model.annotationTool = tool
                let drag = try XCTUnwrap(model.viewRect(of: row.insetBy(dx: 4, dy: 4), on: page))
                model.addDrawing(from: [drag.origin, CGPoint(x: drag.maxX, y: drag.maxY)])
                await model.printedLinesSearch?.value
                let entry = try XCTUnwrap(model.fillInTextEntry, message)
                if tool == .textInBoxes {
                    XCTAssertEqual(entry.fitted?.boxCount, 7, message)
                    assertEqual(entry.area, row, accuracy: 0.8, message)
                } else {
                    XCTAssertNotNil(entry.fitted, message)
                    XCTAssertTrue(row.contains(entry.area), "\(message) \(entry.area)")
                }
                undoManager.beginUndoGrouping()
                model.finishFillInText(text)
                undoManager.endUndoGrouping()
                XCTAssertEqual(page.annotations.last?.bounds, entry.area, message)
            }
            // Read back from the file, it is where it was placed, whatever the view shows.
            let data = try XCTUnwrap(form.dataRepresentation())
            let saved = try XCTUnwrap(PDFDocument(data: data)?.page(at: 0))
            XCTAssertEqual(saved.annotations.count, 2)
            assertEqual(saved.annotations.first?.bounds, row, accuracy: 0.8, "saved, turned \(rotation)")
            XCTAssertEqual(view.displayBox, .artBox, "the margins stayed hidden")
        }
    }

    /// An annotation that Undo brings back into a hidden margin is shown, not left out of sight.
    func testAnnotationInAHiddenMarginIsShown() async throws {
        let document = document(Array(repeating: block, count: 3))
        let (model, _, undoManager) = await shown(document)
        let page = try XCTUnwrap(document.page(at: 0))
        let inMargin = CGRect(x: 20, y: 20, width: 40, height: 40)
        XCTAssertFalse(page.shownArea.intersects(inMargin))
        undoManager.beginUndoGrouping()
        model.apply(.add([PlacedAnnotation(annotation: PDFAnnotation(bounds: inMargin, forType: .square, withProperties: nil), page: page)]),
                    actionName: "Add")
        undoManager.endUndoGrouping()
        XCTAssertTrue(page.shownArea.contains(inMargin))
    }

    /// New, turned and redrawn pages lose their margins too, and Undo brings the old ones back.
    func testPageEditsKeepTheMarginsHidden() async throws {
        let document = document(Array(repeating: block, count: 4))
        let (model, view, undoManager) = await shown(document) { $0.documentMode = .organizing }
        func areEdited(_ edit: () -> Void) { undoManager.beginUndoGrouping(); edit(); undoManager.endUndoGrouping() }
        areEdited { model.rotateRight(pagesAt: [1]) }
        let turned = try XCTUnwrap(document.page(at: 1))
        assertEqual(turned.shownArea, block.insetBy(dx: -6, dy: -6), accuracy: 4)
        let more = self.document(Array(repeating: block, count: 5))
        let newPages = (0..<5).compactMap { more.page(at: $0)?.copy() as? PDFPage }
        areEdited { model.apply(.insert(pages: newPages, at: [4, 5, 6, 7, 8]), actionName: "Insert") }
        await settle(model)
        for index in 0..<9 {
            assertEqual(document.page(at: index)?.bounds(for: view.displayBox), block.insetBy(dx: -6, dy: -6), accuracy: 4, "page \(index)")
        }
        undoManager.undo()
        undoManager.undo()
        await settle(model)
        XCTAssertEqual(document.pageCount, 4)
        XCTAssertEqual(turned.rotation, 0)
        withExtendedLifetime(more) {}
    }

    // MARK: The file

    /// The boxes and the look of a page as the file has them.
    private func boxes(_ data: Data?) throws -> [[CGRect]] {
        let saved = try XCTUnwrap(data.flatMap(PDFDocument.init(data:)))
        return (0..<saved.pageCount).compactMap { saved.page(at: $0) }.map { page in
            [.mediaBox, .cropBox, .bleedBox, .trimBox, .artBox].map(page.bounds(for:))
        }
    }

    /// Saved, printed or extracted with the margins hidden, the pages have the boxes of the file
    /// they came from, and an art box of the file's own stays as it was.
    func testTheFileNeverLearnsOfIt() async throws {
        let plain = document(Array(repeating: block, count: 3))
        plain.page(at: 1)?.setBounds(CGRect(x: 30, y: 40, width: 500, height: 700), for: .cropBox)
        plain.page(at: 2)?.setBounds(CGRect(x: 60, y: 70, width: 450, height: 600), for: .artBox)
        let original = try XCTUnwrap(plain.dataRepresentation())
        let before = try boxes(original)
        let file = try PDFFileDocument(contents: original, filename: "a.pdf")
        let (model, view, undoManager) = await shown(file.pdf)
        XCTAssertEqual(view.displayBox, .artBox)
        XCTAssertNotEqual(file.pdf.page(at: 0)?.bounds(for: .artBox), before[0][4])

        let savedBoxes = try boxes(try file.snapshot(contentType: .pdf))
        XCTAssertEqual(savedBoxes, before)
        let writtenBoxes = try boxes(file.pdf.dataRepresentation())
        XCTAssertEqual(writtenBoxes, before)
        let protectedBoxes = try boxes(file.pdf.dataRepresentation(options: [PDFDocumentWriteOption.ownerPasswordOption: "owner"]))
        XCTAssertEqual(protectedBoxes, before)
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("\(UUID().uuidString).pdf")
        defer { try? FileManager.default.removeItem(at: url) }
        XCTAssertTrue(file.pdf.write(to: url))
        let exportedBoxes = try boxes(try Data(contentsOf: url))
        XCTAssertEqual(exportedBoxes, before)
        // Extract Page and Split File, which write copies of the pages.
        let extractedBoxes = try boxes(model.pdfData(ofPagesAt: [0, 1, 2]))
        XCTAssertEqual(extractedBoxes, before)
        // Written apart from the main thread, as Recognize Text does.
        let sources = await PageRedraw.sources(for: [try XCTUnwrap(file.pdf.page(at: 0))], in: file.pdf)
        XCTAssertEqual(sources.first?.drawing.getBoxRect(.artBox), before[0][4])
        // The view is not disturbed by the writing, the pages' picture is the whole page.
        XCTAssertNotEqual(file.pdf.page(at: 0)?.bounds(for: .artBox), before[0][4])
        let picture = try XCTUnwrap(file.pdf.page(at: 0)?.picture(resolution: 72, showingAnnotations: true))
        XCTAssertEqual(CGSize(width: picture.width, height: picture.height), letter.size)
        XCTAssertFalse(undoManager.canUndo)
        // A file without an art box does not get one.
        let first = try XCTUnwrap(PDFDocument(data: try file.snapshot(contentType: .pdf))?.page(at: 0)?.pageRef?.dictionary)
        var box: CGPDFArrayRef?
        XCTAssertFalse(CGPDFDictionaryGetArray(first, "ArtBox", &box))
    }

    /// The margins stay hidden when the document is read again after another app changed it.
    func testReadingPlaceCarriesHiddenMargins() async throws {
        let (model, _, _) = await shown(document(Array(repeating: block, count: 4)))
        XCTAssertTrue(model.readingPlace.hidesMargins)
        let place = model.readingPlace
        let (new, view, _) = await shown(document(Array(repeating: block, count: 4))) { _ in }
        new.hidesMargins = false
        await settle(new)
        new.go(to: place)
        await settle(new)
        XCTAssertTrue(new.hidesMargins)
        XCTAssertEqual(view.displayBox, .artBox)
    }
}
