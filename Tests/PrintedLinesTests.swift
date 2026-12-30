import PDFKit
import XCTest
@testable import KaruwazaPDF

/// Fit to Printed Lines: a rough drag with the text tools goes to the frame printed there, on forms
/// drawn with lines and on scans, and the number of boxes is told only when it is certain
/// (PrintedLines.swift, FillInText.swift).
@MainActor
final class PrintedLinesTests: XCTestCase {
    private let row = CGRect(x: 60, y: 90, width: 154, height: 22)

    // MARK: - Helpers

    /// Draws a row of boxes. `dash` and `tick` (the share of the height) are for the lines between.
    private static func boxes(_ count: Int, in row: CGRect, lineWidth: CGFloat = 0.5, gray: CGFloat = 0,
                              dash: [CGFloat] = [], tick: CGFloat = 1) -> (CGContext) -> Void {
        { context in
            context.saveGState()
            context.setStrokeColor(CGColor(gray: gray, alpha: 1))
            context.setLineWidth(lineWidth)
            context.stroke(row)
            context.setLineDash(phase: 0, lengths: dash)
            for index in 1..<max(count, 1) {
                let x = row.minX + row.width * CGFloat(index) / CGFloat(count)
                context.move(to: CGPoint(x: x, y: row.minY))
                context.addLine(to: CGPoint(x: x, y: row.minY + row.height * tick))
            }
            context.strokePath()
            context.restoreGState()
        }
    }

    /// The same page as a scanner gives it: a picture at 200 dpi, on greyish paper with noise, the
    /// sheet turned by some degrees around the page's middle.
    private static func scan(degrees: CGFloat, of draw: @escaping (CGContext) -> Void) -> (CGContext) -> Void {
        { context in
            let page = Fixtures.pageBox, scale: CGFloat = 200 / 72
            let paper = CGContext.paper(width: Int(page.width * scale), height: Int(page.height * scale))!
            paper.setFillColor(CGColor(gray: 0.93, alpha: 1))
            paper.fill(CGRect(x: 0, y: 0, width: paper.width, height: paper.height))
            paper.scaleBy(x: scale, y: scale)
            paper.translateBy(x: page.midX, y: page.midY)
            paper.rotate(by: degrees * .pi / 180)
            paper.translateBy(x: -page.midX, y: -page.midY)
            draw(paper)
            let pixels = paper.data!.assumingMemoryBound(to: UInt8.self)
            // The same noise every time, so that a failure can be repeated.
            var random: UInt32 = 1
            for index in 0..<paper.bytesPerRow * paper.height {
                random = random &* 1_664_525 &+ 1_013_904_223
                pixels[index] = UInt8(min(max(Int(pixels[index]) + Int(random >> 28) - 8, 0), 255))
            }
            context.draw(paper.makeImage()!, in: page)
        }
    }

    private func page(_ draw: @escaping (CGContext) -> Void) throws -> PDFPage {
        // The page's document must outlive it.
        let document = Fixtures.document(pages: [draw])
        addTeardownBlock { _ = document }
        return try XCTUnwrap(document.page(at: 0))
    }

    /// Drags that are off the frame by up to `off` points: all outside, all inside, and shifted.
    private func roughDrags(over frame: CGRect, off: CGFloat = 5) -> [CGRect] {
        [frame, frame.insetBy(dx: -off, dy: -off), frame.insetBy(dx: off, dy: off), frame.offsetBy(dx: off, dy: off),
         frame.offsetBy(dx: -off, dy: -off)]
    }

    private func fit(_ drag: CGRect, _ purpose: PrintedLines.Purpose = .boxes, on page: PDFPage) throws -> FittedArea? {
        let space = PageRedraw.shownSpace(of: page)
        var fitted = PrintedLines.fit(drag.applying(space.inverted()), for: purpose, on: try XCTUnwrap(page.pageRef),
                                      cropBox: page.bounds(for: .cropBox), shownSpace: space)
        if let area = fitted?.area { fitted?.area = area.applying(space) }
        return fitted
    }

    private func assertEqual(_ area: CGRect?, _ frame: CGRect, accuracy: CGFloat = 0.8, _ message: String) {
        guard let area else { return XCTFail("\(message): nothing found") }
        for (found, printed) in [(area.minX, frame.minX), (area.maxX, frame.maxX), (area.minY, frame.minY), (area.maxY, frame.maxY)] {
            XCTAssertEqual(found, printed, accuracy: accuracy, message)
        }
    }

    // MARK: - Boxes

    /// Boxes drawn in the ways forms do are found from rough drags, on the page and on its scan.
    func testBoxesAreFoundFromRoughDrags() throws {
        let row = row
        let apart: (CGContext) -> Void = { context in
            for index in 0..<7 { Self.boxes(1, in: CGRect(x: 61 + 22 * CGFloat(index), y: 90, width: 20, height: 22))(context) }
        }
        let forms: [(String, (CGContext) -> Void)] = [
            ("solid", Self.boxes(7, in: row)), ("hairline", Self.boxes(7, in: row, lineWidth: 0.2)),
            ("light", Self.boxes(7, in: row, gray: 0.6)), ("thick", Self.boxes(7, in: row, lineWidth: 1.5)),
            ("dotted", Self.boxes(7, in: row, dash: [1, 1.5])), ("ticks", Self.boxes(7, in: row, tick: 0.35)),
            ("apart", apart),
            ("one of several rows", { context in
                for index in -2...2 { Self.boxes(7, in: row.offsetBy(dx: 0, dy: 22 * CGFloat(index)))(context) }
            }),
        ]
        for (name, form) in forms {
            for (kind, draw) in [("drawn", form), ("scanned", Self.scan(degrees: 0, of: form))] {
                let page = try page(draw)
                for drag in roughDrags(over: row) {
                    let fitted = try fit(drag, on: page)
                    XCTAssertEqual(fitted?.boxCount, 7, "\(name) \(kind) \(drag)")
                    assertEqual(fitted?.area, row, "\(name) \(kind) \(drag)")
                }
            }
        }
    }

    /// A sheet that lay askew in the scanner: the area is level, and in the middle of the sloping row.
    func testBoxesAreFoundOnASlopingScan() throws {
        for degrees: CGFloat in [-1.5, 0.7, 1.5] {
            let page = try page(Self.scan(degrees: degrees, of: Self.boxes(7, in: row)))
            let turn = CGAffineTransform(translationX: 150, y: 100).rotated(by: degrees * .pi / 180).translatedBy(x: -150, y: -100)
            let middle = CGPoint(x: row.midX, y: row.midY).applying(turn)
            for drag in roughDrags(over: row, off: 4) {
                let fitted = try fit(drag, on: page)
                XCTAssertEqual(fitted?.boxCount, 7, "\(degrees) \(drag)")
                assertEqual(fitted?.area, row.offsetBy(dx: middle.x - row.midX, dy: middle.y - row.midY), "\(degrees) \(drag)")
            }
        }
    }

    /// Only part of a row: each end goes to the nearest divider.
    func testDragOverSomeBoxesTakesThose() throws {
        let page = try page(Self.boxes(7, in: row))
        let fitted = try fit(CGRect(x: 85, y: 93, width: 62, height: 17), on: page)
        XCTAssertEqual(fitted?.boxCount, 3)
        assertEqual(fitted?.area, CGRect(x: 82, y: 90, width: 66, height: 22), "three boxes")
    }

    /// Whatever is not certainly a row of even boxes gets no number.
    func testNoNumberIsGuessed() throws {
        let row = row
        func postalCode(gap: CGFloat) -> (CGContext) -> Void {
            { context in
                Self.boxes(3, in: CGRect(x: 134 - gap - 60, y: 90, width: 60, height: 22))(context)
                Self.boxes(4, in: CGRect(x: 134, y: 90, width: 80, height: 22))(context)
            }
        }
        // The gap is no box, also when it is as wide as one.
        for gap: CGFloat in [8, 14, 20] {
            let whole = CGRect(x: 74 - gap, y: 90, width: 140 + gap, height: 22)
            let uneven = try fit(whole, on: page(postalCode(gap: gap)))
            assertEqual(uneven?.area, whole, "gap \(gap)")
            XCTAssertNil(uneven?.boxCount, "gap \(gap)")
            XCTAssertEqual(uneven?.hasUnevenBoxes, true, "gap \(gap)")
        }
        // One part of it is a row of its own.
        let part = try fit(CGRect(x: 137, y: 88, width: 74, height: 26), on: page(postalCode(gap: 14)))
        XCTAssertEqual(part?.boxCount, 4)

        let forms: [(String, (CGContext) -> Void)] = [
            ("an empty frame", Self.boxes(1, in: row)),
            ("ticks every four digits, as for My Number", Self.boxes(3, in: row, tick: 0.5)),
            ("a table's columns", Self.boxes(2, in: row)),
            ("two rows", { context in
                Self.boxes(7, in: row)(context)
                context.stroke(CGRect(x: row.minX, y: row.midY, width: row.width, height: 0.01))
            }),
        ]
        for (name, draw) in forms {
            let fitted = try fit(row.insetBy(dx: 3, dy: 3), on: page(draw))
            assertEqual(fitted?.area, row, name)
            XCTAssertNil(fitted?.boxCount, name)
            XCTAssertEqual(fitted?.hasUnevenBoxes, false, name)
        }
    }

    /// Without a frame on all four sides the boxes stay where they were dragged: on empty paper,
    /// over text, over a filled area, an underline, or a frame too far off.
    func testNothingIsFoundWhereThereIsNoFrame() throws {
        let row = row
        let forms: [(String, (CGContext) -> Void)] = [
            ("empty", { _ in }), ("noise", Self.scan(degrees: 0) { _ in }),
            ("text", { Fixtures.drawText("Illinois Mill 1111", in: $0) }),
            ("filled", { $0.fill(row) }),
            ("underline", { $0.stroke(CGRect(x: row.minX, y: row.minY, width: row.width, height: 0.01)) }),
            ("far off", Self.boxes(7, in: row.insetBy(dx: -30, dy: -30))),
        ]
        for (name, draw) in forms {
            XCTAssertNil(try fit(row, on: page(draw)), name)
        }
    }

    // MARK: - One line

    /// The text fills the frame but keeps off its lines, drawn or scanned.
    func testOneLineStaysInsideTheFrame() throws {
        for (kind, draw) in [("drawn", Self.boxes(1, in: row)), ("scanned", Self.scan(degrees: 0, of: Self.boxes(1, in: row)))] {
            let page = try page(draw)
            for drag in roughDrags(over: row) {
                let area = try XCTUnwrap(fit(drag, .oneLine, on: page), kind).area
                XCTAssertTrue(row.insetBy(dx: 0.8, dy: 0.8).contains(area), "\(kind) \(area)")
                XCTAssertGreaterThan(area.height, row.height * 0.75, kind)
                XCTAssertGreaterThan(area.width, row.width * 0.95, kind)
            }
        }
    }

    /// A side without a line beside it, or with print before the line, stays as dragged.
    func testOneLineMovesOnlyTheEdgesThatHaveALine() throws {
        let row = row
        let underline = try page { $0.stroke(CGRect(x: row.minX, y: row.minY, width: row.width, height: 0.01)) }
        let drag = CGRect(x: 80, y: 93, width: 100, height: 18)
        let onLine = try XCTUnwrap(fit(drag, .oneLine, on: underline)).area
        XCTAssertEqual(onLine.minY, row.minY, accuracy: 3)
        XCTAssertGreaterThan(onLine.minY, row.minY + 0.5)
        XCTAssertEqual([onLine.minX, onLine.maxX, onLine.maxY], [drag.minX, drag.maxX, drag.maxY])

        let labelled = try page { context in
            Self.boxes(1, in: row)(context)
            context.setLineWidth(1)
            for x: CGFloat in [64, 67, 70] { context.stroke(CGRect(x: x, y: 95, width: 0.01, height: 12)) }
        }
        let besideLabel = CGRect(x: 73, y: 93, width: 137, height: 16)
        XCTAssertEqual(try XCTUnwrap(fit(besideLabel, .oneLine, on: labelled)).area.minX, 73, "the label is not written over")
        XCTAssertNil(try fit(besideLabel, on: labelled), "nor taken for a box")
    }

    // MARK: - In the app

    /// Dragging on a page turned any way, with a crop box away from the origin, opens the sheet with
    /// the area on the frame; the boxes' number is found along the row as shown.
    func testDragOnTurnedAndCroppedPages() throws {
        for (kind, isScanned) in [("drawn", false), ("scanned", true)] {
            for rotation in [0, 90, 180, 270] {
                // The row runs across the page as shown.
                let row = rotation % 180 == 0 ? CGRect(x: 60, y: 90, width: 154, height: 22) : CGRect(x: 100, y: 35, width: 22, height: 132)
                let count = rotation % 180 == 0 ? 7 : 6
                let form: (CGContext) -> Void = { context in
                    context.stroke(row, width: 0.5)
                    for index in 1..<count {
                        let share = CGFloat(index) / CGFloat(count)
                        context.stroke(rotation % 180 == 0
                                       ? CGRect(x: row.minX + row.width * share, y: row.minY, width: 0.01, height: row.height)
                                       : CGRect(x: row.minX, y: row.minY + row.height * share, width: row.width, height: 0.01), width: 0.5)
                    }
                }
                let document = Fixtures.document(pages: [isScanned ? Self.scan(degrees: 0, of: form) : form])
                let page = try XCTUnwrap(document.page(at: 0))
                page.setBounds(CGRect(x: 30, y: 20, width: 230, height: 160), for: .cropBox)
                page.rotation = rotation
                let (model, undoManager) = Fixtures.model(for: document, mode: .viewing)
                for (tool, message) in [(AnnotationTool.textInBoxes, "boxes"), (.oneLineText, "one line")] {
                    let message = "\(message) \(kind) turned \(rotation)"
                    model.annotationTool = tool
                    Fixtures.drag(over: row.insetBy(dx: 4, dy: 4), on: page, model)
                    let entry = try XCTUnwrap(model.fillInTextEntry, message)
                    XCTAssertEqual(entry.fitted?.boxCount, tool == .textInBoxes ? count : nil, message)
                    if tool == .textInBoxes {
                        assertEqual(entry.area, row, message)
                    } else {
                        XCTAssertTrue(row.insetBy(dx: 0.8, dy: 0.8).contains(entry.area), "\(message) \(entry.area)")
                        XCTAssertGreaterThan(min(entry.area.width, entry.area.height), 17, message)
                    }
                    let text: (any FillInText)? = tool == .oneLineText ? OneLineText("山田", rotation: rotation)
                        : TextInBoxes("0000", boxCount: count, alignment: .left, leavesOutHyphens: true, rotation: rotation)
                    Fixtures.asOneStep(undoManager) { model.finishFillInText(text) }
                    let placed = try XCTUnwrap(page.annotations.last, message)
                    XCTAssertEqual(placed.bounds, entry.area, message)
                }
                // The text beside it is not in the way of the next.
                XCTAssertEqual(page.annotations.count, 2)
                model.annotationTool = .textInBoxes
                Fixtures.drag(over: row.insetBy(dx: 4, dy: 4), on: page, model)
                XCTAssertEqual(model.fillInTextEntry?.fitted?.boxCount, count, "over filled boxes, \(kind) turned \(rotation)")
            }
        }
    }

    /// Turned off in the sheet, the text goes where it was dragged.
    func testFittingCanBeTurnedOff() throws {
        let document = Fixtures.document(pages: [Self.boxes(7, in: row)])
        let page = try XCTUnwrap(document.page(at: 0))
        let (model, undoManager) = Fixtures.model(for: document, mode: .viewing)
        model.annotationTool = .textInBoxes
        let drag = row.insetBy(dx: 4, dy: 4)
        Fixtures.drag(over: drag, on: page, model)
        assertEqual(model.fillInTextEntry?.area, row, "fitted")
        model.fillInTextEntry?.fitsPrintedLines = false
        Fixtures.asOneStep(undoManager) {
            model.finishFillInText(TextInBoxes("12", boxCount: 7, alignment: .left, leavesOutHyphens: true, rotation: 0))
        }
        XCTAssertEqual(page.annotations.first?.bounds, drag)
    }

    /// The sheet does not wait for a slow page, and what is found after it opened changes nothing;
    /// a tool put away meanwhile opens none.
    func testSheetDoesNotWaitLong() throws {
        let document = Fixtures.document(pages: [Self.boxes(7, in: row)])
        let page = try XCTUnwrap(document.page(at: 0))
        let (model, _) = Fixtures.model(for: document, mode: .viewing)
        model.annotationTool = .textInBoxes
        let drag = row.insetBy(dx: 4, dy: 4)

        Fixtures.drag(over: drag, on: page, model, waitingAtMost: .zero)
        XCTAssertEqual(model.fillInTextEntry?.area, drag)
        XCTAssertNil(model.fillInTextEntry?.fitted)

        model.fillInTextEntry = nil
        model.fillIn(on: page, from: drag.origin, to: CGPoint(x: drag.maxX, y: drag.maxY))
        model.annotationTool = .selectText
        let search = try XCTUnwrap(model.printedLinesSearch)
        Fixtures.wait(for: search)
        XCTAssertNil(model.fillInTextEntry)
    }
}
