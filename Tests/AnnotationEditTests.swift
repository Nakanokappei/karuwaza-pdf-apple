import PDFKit
import XCTest
@testable import KaruwazaPDF

/// Moving and resizing annotations with Select Annotation.
@MainActor
final class AnnotationEditTests: XCTestCase {
    /// A freehand stroke from corner to corner of its bounds, drawn relative to them.
    private func addStroke(to page: PDFPage) -> PDFAnnotation {
        let ink = PDFAnnotation(bounds: CGRect(x: 50, y: 50, width: 40, height: 20), forType: .ink, withProperties: nil)
        let path = NSBezierPath()
        path.move(to: .zero)
        path.line(to: CGPoint(x: 40, y: 20))
        ink.add(path)
        page.addAnnotation(ink)
        return ink
    }

    /// Resizing stretches what is drawn inside the bounds, the stretched stroke is what is saved,
    /// and Undo shrinks it back.
    func testResizingStretchesTheDrawing() throws {
        let document = Fixtures.document(pages: [{ _ in }])
        let page = try XCTUnwrap(document.page(at: 0))
        let ink = addStroke(to: page)
        let line = PDFAnnotation(bounds: CGRect(x: 100, y: 100, width: 40, height: 40), forType: .line, withProperties: nil)
        line.startPoint = CGPoint(x: 0, y: 0)
        line.endPoint = CGPoint(x: 40, y: 40)
        page.addAnnotation(line)
        let (model, undoManager) = Fixtures.model(for: document)
        let strokeWidth = { (ink.paths?.first?.bounds.width ?? 0) }

        Fixtures.asOneStep(undoManager) { model.setBounds(CGRect(x: 60, y: 60, width: 80, height: 40), of: ink) }
        Fixtures.asOneStep(undoManager) { model.setBounds(CGRect(x: 100, y: 100, width: 80, height: 80), of: line) }
        XCTAssertGreaterThan(strokeWidth(), 60, "the stroke grows with its bounds")
        XCTAssertGreaterThan(line.endPoint.x, 60, "the line's end follows the corner")

        // Read the saved file back: the stroke there is the stretched one.
        let saved = try XCTUnwrap(document.dataRepresentation().flatMap(PDFDocument.init(data:)))
        let savedInk = try XCTUnwrap(saved.page(at: 0)?.annotations.first { $0.type == "Ink" })
        XCTAssertGreaterThan(savedInk.paths?.first?.bounds.width ?? 0, 60, "the saved stroke is the stretched one")

        undoManager.undo()
        undoManager.undo()
        XCTAssertEqual(ink.bounds, CGRect(x: 50, y: 50, width: 40, height: 20))
        XCTAssertEqual(strokeWidth(), 40, accuracy: 0.5, "the stroke shrinks back")
        XCTAssertEqual(line.endPoint.x, 40, accuracy: 0.5, "the line's end comes back")
    }

    /// A rectangle, an oval and a text box read from a file, resized to other proportions, are
    /// drawn filling their new outline, on the page and in the saved file, and Undo brings back
    /// the old shape (B25). The look saved in the file used to be scaled evenly into the new
    /// outline, so a square widened to twice its width stayed a square in the middle.
    func testResizedShapeFromAFileFillsItsNewOutline() throws {
        let drawn = Fixtures.document(pages: [{ _ in }])
        let drawnPage = try XCTUnwrap(drawn.page(at: 0))
        let border = PDFBorder()
        border.lineWidth = 4
        for (bounds, type) in [(CGRect(x: 20, y: 20, width: 60, height: 60), PDFAnnotationSubtype.square),
                               (CGRect(x: 160, y: 20, width: 60, height: 60), .circle)] {
            let shape = PDFAnnotation(bounds: bounds, forType: type, withProperties: nil)
            shape.color = .red
            shape.border = border
            drawnPage.addAnnotation(shape)
        }
        let textBox = PDFAnnotation(bounds: CGRect(x: 20, y: 120, width: 60, height: 60), forType: .freeText, withProperties: nil)
        textBox.contents = "Text box"
        textBox.color = .yellow
        drawnPage.addAnnotation(textBox)

        // Saved and opened again, each annotation comes with the look PDFKit wrote for it.
        let document = try XCTUnwrap(drawn.dataRepresentation().flatMap(PDFDocument.init(data:)))
        let page = try XCTUnwrap(document.page(at: 0))
        let (model, undoManager) = Fixtures.model(for: document)
        let square = try XCTUnwrap(page.annotations.first { $0.type == "Square" })
        let circle = try XCTUnwrap(page.annotations.first { $0.type == "Circle" })
        let text = try XCTUnwrap(page.annotations.first { $0.type == "FreeText" })
        Fixtures.asOneStep(undoManager) { model.setBounds(CGRect(x: 20, y: 20, width: 120, height: 60), of: square) }
        Fixtures.asOneStep(undoManager) { model.setBounds(CGRect(x: 160, y: 20, width: 120, height: 60), of: circle) }
        Fixtures.asOneStep(undoManager) { model.setBounds(CGRect(x: 20, y: 120, width: 200, height: 60), of: text) }

        // Whether a point is painted in the color (the page bitmap is clear where nothing is drawn).
        func isPainted(_ page: PDFPage, at point: CGPoint, _ color: NSColor) throws -> Bool {
            let pixel = try Fixtures.color(of: page, at: point)
            return pixel.alphaComponent > 0.9 && abs(pixel.redComponent - color.redComponent) < 0.2
                && abs(pixel.greenComponent - color.greenComponent) < 0.2 && abs(pixel.blueComponent - color.blueComponent) < 0.2
        }
        // The right edge of each widened outline, where the old look scaled evenly never reached.
        func assertFillsTheNewOutline(on page: PDFPage, _ message: String) throws {
            XCTAssertTrue(try isPainted(page, at: CGPoint(x: 138, y: 50), .red), "square, \(message)")
            XCTAssertTrue(try isPainted(page, at: CGPoint(x: 278, y: 50), .red), "oval, \(message)")
            XCTAssertTrue(try isPainted(page, at: CGPoint(x: 210, y: 150), .yellow), "text box, \(message)")
        }
        try assertFillsTheNewOutline(on: page, "on the page")
        let saved = try XCTUnwrap(document.dataRepresentation().flatMap(PDFDocument.init(data:)))
        try assertFillsTheNewOutline(on: try XCTUnwrap(saved.page(at: 0)), "in the saved file")

        // Undo, one step each: the square is back at its old size and drawn there.
        undoManager.undo()
        undoManager.undo()
        undoManager.undo()
        XCTAssertEqual(square.bounds, CGRect(x: 20, y: 20, width: 60, height: 60))
        XCTAssertTrue(try isPainted(page, at: CGPoint(x: 78, y: 50), .red), "the old right edge")
        XCTAssertLessThan(try Fixtures.color(of: page, at: CGPoint(x: 138, y: 50)).alphaComponent, 0.1, "nothing past it")
    }

    /// A move keeps the size, so what is drawn is not stretched.
    func testMovingKeepsTheDrawingsSize() throws {
        let document = Fixtures.document(pages: [{ _ in }])
        let page = try XCTUnwrap(document.page(at: 0))
        let ink = addStroke(to: page)
        let (model, undoManager) = Fixtures.model(for: document)

        // The view's rounding may give a size a fraction off; a move must not stretch by it.
        Fixtures.asOneStep(undoManager) { model.setBounds(CGRect(x: 120, y: 90, width: 40.3, height: 19.8), of: ink) }
        XCTAssertEqual(ink.bounds.size, CGSize(width: 40, height: 20))
        XCTAssertEqual(ink.bounds.minX, 120, accuracy: 0.01)
        XCTAssertEqual(ink.paths?.first?.bounds.width ?? 0, 40, accuracy: 0.01)
    }

    /// With a rectangle selected, tapping a note selects the note and starts from the note's own
    /// place, so a tap without a drag leaves it where it was (it used to take the rectangle's
    /// place and size).
    /// Moving an annotation with Select Annotation stops at each edge of its page, upright or
    /// turned, so it never leaves the page (B24): dragged past the bottom edge, it used to stay on
    /// its page outside the crop box, unseen, and was saved there.
    func testMovingAnAnnotationStopsAtThePageEdges() throws {
        let document = Fixtures.document(pages: [{ _ in }, { _ in }])
        // A turned page too, as resizing (C12) was checked on.
        let upright = try XCTUnwrap(document.page(at: 0))
        let turned = try XCTUnwrap(document.page(at: 1))
        turned.rotation = 90
        let (model, undoManager) = Fixtures.model(for: document)
        let view = PDFView(frame: CGRect(x: 0, y: 0, width: 800, height: 900))
        view.document = document
        view.layoutDocumentView()
        model.attach(view)

        for page in [upright, turned] {
            let box = page.bounds(for: .cropBox)
            let square = PDFAnnotation(bounds: CGRect(x: 100, y: 60, width: 60, height: 40), forType: .square,
                                       withProperties: nil)
            page.addAnnotation(square)
            let placed = PlacedAnnotation(annotation: square, page: page)
            model.selectedAnnotation = placed
            let pageRect = try XCTUnwrap(model.viewRect(of: box, on: page))
            let rect = try XCTUnwrap(model.viewRect(of: placed))
            let middle = CGPoint(x: rect.midX, y: rect.midY)
            let dragStart = try XCTUnwrap(model.startAnnotationDrag(at: middle))
            XCTAssertEqual(dragStart.kind, .move)

            // Far past each edge in turn, and past a corner: the outline stops at the edge and
            // keeps its size.
            for offset in [CGVector(dx: 0, dy: 2000), CGVector(dx: 0, dy: -2000),
                           CGVector(dx: -2000, dy: 0), CGVector(dx: 2000, dy: 0), CGVector(dx: -2000, dy: 2000)] {
                let moved = model.draggedRect(for: dragStart, from: middle,
                                              to: CGPoint(x: middle.x + offset.dx, y: middle.y + offset.dy))
                XCTAssertTrue(pageRect.insetBy(dx: -0.5, dy: -0.5).contains(moved),
                              "page \(page.rotation)°, moved by \(offset): \(moved) is outside \(pageRect)")
                XCTAssertEqual(moved.width, rect.width, accuracy: 0.01)
                XCTAssertEqual(moved.height, rect.height, accuracy: 0.01)
            }

            // Lifting there sets bounds inside the page, in one step that undo takes back.
            let moved = model.draggedRect(for: dragStart, from: middle, to: CGPoint(x: middle.x, y: middle.y + 2000))
            let bounds = try XCTUnwrap(model.pageRect(fromView: moved, on: page))
            Fixtures.asOneStep(undoManager) { model.setBounds(bounds, of: square) }
            XCTAssertTrue(box.insetBy(dx: -0.5, dy: -0.5).contains(square.bounds), "\(square.bounds) inside \(box)")
            undoManager.undo()
            XCTAssertEqual(square.bounds, CGRect(x: 100, y: 60, width: 60, height: 40))
        }

        // A line whose bounds already reach past the page (the room for its width or its
        // arrowhead) keeps that overhang while moved, but goes no further out.
        let line = PDFAnnotation(bounds: CGRect(x: -6, y: 50, width: 80, height: 40), forType: .line, withProperties: nil)
        upright.addAnnotation(line)
        let placedLine = PlacedAnnotation(annotation: line, page: upright)
        model.selectedAnnotation = placedLine
        let lineRect = try XCTUnwrap(model.viewRect(of: placedLine))
        let lineMiddle = CGPoint(x: lineRect.midX, y: lineRect.midY)
        let lineStart = try XCTUnwrap(model.startAnnotationDrag(at: lineMiddle))
        let movedLine = model.draggedRect(for: lineStart, from: lineMiddle, to: CGPoint(x: lineMiddle.x - 2000, y: lineMiddle.y))
        XCTAssertEqual(movedLine.minX, lineRect.minX, accuracy: 0.5, "the line stays where it already reached")
    }

    /// What a drawing tool has just placed is selected and can be deleted at once, with the tool
    /// still picked; later a click with Select Text selects it, and deleting it or a click beside it
    /// goes back to Select Text.
    func testWhatWasPlacedCanBeDeleted() throws {
        for tool in [AnnotationTool.circleAround, .rectangle, .freehand] {
            let document = Fixtures.document(pages: [{ _ in }])
            let page = try XCTUnwrap(document.page(at: 0))
            let (model, undoManager) = Fixtures.model(for: document)
            let view = PDFView(frame: CGRect(x: 0, y: 0, width: 400, height: 300))
            view.document = document
            view.layoutDocumentView()
            model.attach(view)
            let area = CGRect(x: 60, y: 60, width: 80, height: 50)
            let rect = try XCTUnwrap(model.viewRect(of: area, on: page))
            let place = { model.addDrawing(from: [CGPoint(x: rect.minX, y: rect.minY), CGPoint(x: rect.maxX, y: rect.maxY)]) }

            model.annotationTool = tool
            Fixtures.asOneStep(undoManager) { place() }
            let first = try XCTUnwrap(model.selectedAnnotation, tool.rawValue)
            XCTAssertTrue(page.annotations.contains { $0 === first.annotation })
            XCTAssertEqual(model.annotationTool, tool, "the next one can be placed")
            Fixtures.asOneStep(undoManager) { model.deleteComment(first.annotation) }
            XCTAssertTrue(page.annotations.isEmpty)
            XCTAssertNil(model.selectedAnnotation)
            XCTAssertEqual(model.annotationTool, tool)
            undoManager.undo()
            XCTAssertEqual(page.annotations.count, 1)

            // Later, with no tool picked.
            model.annotationTool = .selectText
            XCTAssertNil(model.selectedAnnotation)
            let middle = CGPoint(x: rect.midX, y: rect.midY), beside = CGPoint(x: rect.maxX + 30, y: rect.midY)
            XCTAssertNil(model.annotationToSelectWithClick(atView: beside))
            model.selectWithClick(try XCTUnwrap(model.annotationToSelectWithClick(atView: middle)))
            XCTAssertEqual(model.annotationTool, .selectAnnotation)
            XCTAssertNil(model.startAnnotationDrag(at: beside))
            model.returnToSelectText()
            XCTAssertEqual(model.annotationTool, .selectText)
            model.selectWithClick(try XCTUnwrap(model.annotationToSelectWithClick(atView: middle)))
            Fixtures.asOneStep(undoManager) { model.deleteComment(first.annotation) }
            XCTAssertTrue(page.annotations.isEmpty)
            XCTAssertEqual(model.annotationTool, .selectText)

            // Select Annotation picked by hand stays.
            undoManager.undo()
            model.annotationTool = .selectAnnotation
            Fixtures.asOneStep(undoManager) { model.deleteComment(first.annotation) }
            XCTAssertEqual(model.annotationTool, .selectAnnotation)
        }
    }

    /// A click selects an annotation, but on a form field over it the click is the page view's, to type there.
    func testClickOnAFormFieldIsLeftToIt() throws {
        let document = Fixtures.document(pages: [{ _ in }])
        let page = try XCTUnwrap(document.page(at: 0))
        let square = PDFAnnotation(bounds: CGRect(x: 60, y: 60, width: 80, height: 50), forType: .square, withProperties: nil)
        page.addAnnotation(square)
        let (model, _) = Fixtures.model(for: document)
        let view = PDFView(frame: CGRect(x: 0, y: 0, width: 400, height: 300))
        view.document = document
        view.layoutDocumentView()
        model.attach(view)
        model.annotationTool = .selectText
        let rect = try XCTUnwrap(model.viewRect(of: square.bounds, on: page))
        let middle = CGPoint(x: rect.midX, y: rect.midY)
        XCTAssertNotNil(model.annotationToSelectWithClick(atView: middle))
        let field = PDFAnnotation(bounds: CGRect(x: 90, y: 75, width: 20, height: 20), forType: .widget, withProperties: nil)
        field.widgetFieldType = .text
        page.addAnnotation(field)
        XCTAssertNil(model.annotationToSelectWithClick(atView: middle))
    }

    func testTappingAnotherAnnotationStartsFromItsOwnPlace() throws {
        let document = Fixtures.document(pages: [{ _ in }])
        let page = try XCTUnwrap(document.page(at: 0))
        let square = PDFAnnotation(bounds: CGRect(x: 20, y: 100, width: 120, height: 60), forType: .square, withProperties: nil)
        let note = PDFAnnotation(bounds: CGRect(x: 200, y: 40, width: 24, height: 24), forType: .text, withProperties: nil)
        page.addAnnotation(square)
        page.addAnnotation(note)
        let (model, undoManager) = Fixtures.model(for: document)
        // A page view of its own, so view and page coordinates convert as in a window.
        let view = PDFView(frame: CGRect(x: 0, y: 0, width: 400, height: 300))
        view.document = document
        view.layoutDocumentView()
        model.attach(view)
        model.selectedAnnotation = PlacedAnnotation(annotation: square, page: page)
        let noteRect = try XCTUnwrap(model.viewRect(of: PlacedAnnotation(annotation: note, page: page)))

        let start = try XCTUnwrap(model.startAnnotationDrag(at: CGPoint(x: noteRect.midX, y: noteRect.midY)))
        XCTAssertTrue(model.selectedAnnotation?.annotation === note, "the tap selects the note")
        XCTAssertEqual(start.kind, .move)
        XCTAssertEqual(start.rect, noteRect, "the drag starts from the note's own place")

        // Lifting without moving puts the note back where it is: nothing changes, no Move or Resize.
        let bounds = try XCTUnwrap(model.pageRect(fromView: start.rect, on: page))
        Fixtures.asOneStep(undoManager) { model.setBounds(bounds, of: note) }
        XCTAssertEqual(note.bounds.size, CGSize(width: 24, height: 24))
        XCTAssertEqual(note.bounds.minX, 200, accuracy: 0.5)
        XCTAssertEqual(undoManager.undoActionName, "", "a plain tap records no Move or Resize")
    }

    /// A note tapped in the grey space around the pages (beside a page, above the first, between
    /// two) lands just inside the nearest page's edge, beside where the tap was. It used to be
    /// placed outside the page, where it could not be seen, and was saved that way. Undo takes it
    /// away in one step, and the saved file has it on the page.
    func testNoteTappedOutsideThePagesLandsInsideTheNearestPage() throws {
        let document = Fixtures.document(pages: [{ _ in }, { _ in }, { _ in }])
        // A turned page between upright ones, as when the bug was seen.
        try XCTUnwrap(document.page(at: 1)).rotation = 90
        let (model, undoManager) = Fixtures.model(for: document)
        let view = PDFView(frame: CGRect(x: 0, y: 0, width: 800, height: 900))
        view.document = document
        view.layoutDocumentView()
        model.attach(view)
        let first = try XCTUnwrap(document.page(at: 0))
        let second = try XCTUnwrap(document.page(at: 1))
        let firstRect = try XCTUnwrap(model.viewRect(of: first.bounds(for: .cropBox), on: first))
        let secondRect = try XCTUnwrap(model.viewRect(of: second.bounds(for: .cropBox), on: second))
        XCTAssertGreaterThan(firstRect.minX, 40, "the page view leaves grey space beside the page")

        let taps: [(name: String, point: CGPoint)] = [
            ("left of page 1", CGPoint(x: firstRect.minX - 30, y: firstRect.midY)),
            ("right of page 1", CGPoint(x: firstRect.maxX + 30, y: firstRect.midY)),
            ("above page 1", CGPoint(x: firstRect.midX, y: max(1, firstRect.minY - 3))),
            ("between pages 1 and 2", CGPoint(x: firstRect.midX, y: (firstRect.maxY + secondRect.minY) / 2)),
            ("left of the turned page 2", CGPoint(x: secondRect.minX - 30, y: secondRect.midY)),
            ("on page 1", CGPoint(x: firstRect.midX, y: firstRect.midY)),
        ]
        for tap in taps {
            model.annotationTool = .note
            Fixtures.asOneStep(undoManager) { model.addDrawing(from: [tap.point]) }
            let note = try XCTUnwrap(model.editingComment?.annotation, tap.name)
            let page = try XCTUnwrap(note.page, tap.name)
            let box = page.bounds(for: .cropBox)
            XCTAssertTrue(box.contains(note.bounds), "\(tap.name): \(note.bounds) lies inside \(box)")
            // Beside the tap: on the screen the note is as near to the tapped point as the page allows.
            let noteRect = try XCTUnwrap(model.viewRect(of: note.bounds, on: page), tap.name)
            let pageRect = try XCTUnwrap(model.viewRect(of: box, on: page), tap.name)
            let nearest = CGPoint(x: min(max(tap.point.x, pageRect.minX), pageRect.maxX),
                                  y: min(max(tap.point.y, pageRect.minY), pageRect.maxY))
            XCTAssertLessThanOrEqual(hypot(noteRect.midX - nearest.x, noteRect.midY - nearest.y), 15,
                                     "\(tap.name): the note is beside the tap")
            model.editingComment = nil
        }
        let noteCount = { (0..<document.pageCount).reduce(0) { count, index in
            count + (document.page(at: index)?.annotations.filter { $0.type == "Text" }.count ?? 0) } }
        XCTAssertEqual(noteCount(), taps.count, "every tap adds a note")

        // The saved file has every note on its page.
        let saved = try XCTUnwrap(document.dataRepresentation().flatMap(PDFDocument.init(data:)))
        for index in 0..<saved.pageCount {
            let page = try XCTUnwrap(saved.page(at: index))
            for note in page.annotations where note.type == "Text" {
                XCTAssertTrue(page.bounds(for: .cropBox).contains(note.bounds), "saved note on page \(index + 1): \(note.bounds)")
            }
        }

        // Each note is one undo step.
        undoManager.undo()
        XCTAssertEqual(noteCount(), taps.count - 1, "Undo takes away the last note only")
    }

    /// Rectangles, ovals, lines, arrows and freehand strokes dragged from the page into the grey
    /// space around it stop at the page's edge; a line keeps its direction. A drag wholly in the
    /// grey space adds nothing. Each is one undo step, and the saved file has them on the page.
    func testDrawingDraggedOutsideThePageStopsAtItsEdge() throws {
        let document = Fixtures.document(pages: [{ _ in }, { _ in }])
        let (model, undoManager) = Fixtures.model(for: document)
        let view = PDFView(frame: CGRect(x: 0, y: 0, width: 800, height: 900))
        view.document = document
        view.layoutDocumentView()
        model.attach(view)
        let page = try XCTUnwrap(document.page(at: 0))
        let box = page.bounds(for: .cropBox)
        let pageRect = try XCTUnwrap(model.viewRect(of: box, on: page))
        XCTAssertGreaterThan(pageRect.minX, 40, "the page view leaves grey space beside the page")
        let inside = CGPoint(x: pageRect.midX, y: pageRect.midY)
        let leftMargin = CGPoint(x: pageRect.minX - 30, y: pageRect.midY + 20)
        let rightMargin = CGPoint(x: pageRect.maxX + 30, y: pageRect.midY - 20)
        let tolerance: CGFloat = 0.5
        let onPage = { (point: CGPoint) in box.insetBy(dx: -tolerance, dy: -tolerance).contains(point) }

        // Drags from the middle of the page out into the margin on the right.
        for tool in [AnnotationTool.rectangle, .oval, .line, .arrow, .freehand] {
            model.annotationTool = tool
            let path = (0...10).map { step in
                CGPoint(x: inside.x + (rightMargin.x - inside.x) * CGFloat(step) / 10,
                        y: inside.y + (rightMargin.y - inside.y) * CGFloat(step) / 10)
            }
            Fixtures.asOneStep(undoManager) { model.addDrawing(from: path) }
            let drawn = try XCTUnwrap(page.annotations.last, "\(tool)")
            let bounds = drawn.bounds
            switch tool {
            case .rectangle, .oval:
                XCTAssertTrue(box.insetBy(dx: -tolerance, dy: -tolerance).contains(bounds), "\(tool): \(bounds)")
                XCTAssertEqual(bounds.maxX, box.maxX, accuracy: tolerance, "\(tool) reaches the edge")
            case .line, .arrow:
                let start = CGPoint(x: bounds.minX + drawn.startPoint.x, y: bounds.minY + drawn.startPoint.y)
                let end = CGPoint(x: bounds.minX + drawn.endPoint.x, y: bounds.minY + drawn.endPoint.y)
                XCTAssertTrue(onPage(start) && onPage(end), "\(tool): \(start) to \(end)")
                XCTAssertEqual(end.x, box.maxX, accuracy: tolerance, "\(tool) reaches the edge")
                // Same direction as the drag: the end lies on the dragged line.
                let dragStart = try XCTUnwrap(model.pagePoint(fromView: inside)).1
                let dragEnd = try XCTUnwrap(model.pagePoint(fromView: rightMargin)).1
                let cross = (end.x - dragStart.x) * (dragEnd.y - dragStart.y) - (end.y - dragStart.y) * (dragEnd.x - dragStart.x)
                XCTAssertEqual(cross / hypot(dragEnd.x - dragStart.x, dragEnd.y - dragStart.y), 0, accuracy: tolerance,
                               "\(tool) keeps its direction")
            default:
                // A stroke is drawn 2 points wide inside bounds padded by that width.
                XCTAssertTrue(box.insetBy(dx: -2 - tolerance, dy: -2 - tolerance).contains(bounds), "\(tool): \(bounds)")
                XCTAssertEqual(bounds.maxX, box.maxX + 2, accuracy: tolerance, "\(tool) reaches the edge")
            }
        }
        XCTAssertEqual(page.annotations.count, 5, "every drag adds one drawing")

        // Drags wholly in the margin left of the page add nothing.
        for tool in [AnnotationTool.rectangle, .oval, .line, .arrow] {
            model.annotationTool = tool
            model.addDrawing(from: [leftMargin, CGPoint(x: leftMargin.x - 20, y: leftMargin.y - 40)])
        }
        XCTAssertEqual(page.annotations.count, 5, "a drag wholly off the page adds nothing")

        // The saved file has every drawing on the page, give or take the stroke's padding.
        let saved = try XCTUnwrap(document.dataRepresentation().flatMap(PDFDocument.init(data:)))
        let savedPage = try XCTUnwrap(saved.page(at: 0))
        XCTAssertEqual(savedPage.annotations.count, 5)
        for drawn in savedPage.annotations {
            XCTAssertTrue(box.insetBy(dx: -11, dy: -11).contains(drawn.bounds), "saved \(drawn.type ?? ""): \(drawn.bounds)")
        }

        // Each drawing is one undo step.
        undoManager.undo()
        XCTAssertEqual(page.annotations.count, 4, "Undo takes away the last drawing only")
    }

    /// Undo and Redo of an annotation change on a page scrolled out of sight go to that page and
    /// show the annotation (C9). One already in sight leaves the view where it is.
    func testUndoOfAnAnnotationOutOfSightGoesToIt() throws {
        let document = Fixtures.document(pages: Array(repeating: { _ in }, count: 12),
                                         mediaBox: CGRect(x: 0, y: 0, width: 595, height: 842))
        let page = try XCTUnwrap(document.page(at: 5))
        let first = try XCTUnwrap(document.page(at: 0))
        let square = PDFAnnotation(bounds: CGRect(x: 100, y: 300, width: 120, height: 80), forType: .square,
                                   withProperties: nil)
        page.addAnnotation(square)
        let (model, undoManager) = Fixtures.model(for: document)
        let view = PDFView(frame: CGRect(x: 0, y: 0, width: 800, height: 600))
        view.autoScales = true
        view.document = document
        view.layoutDocumentView()
        model.attach(view)
        let clear = try XCTUnwrap(model.clearViewArea())
        func isSquareInSight() throws -> Bool {
            try XCTUnwrap(model.viewRect(of: square.bounds, on: page)).intersects(clear)
        }

        model.navigate(to: page) { $0.go(to: page) }
        Fixtures.asOneStep(undoManager) { model.setColor(.blue, of: square) }
        model.navigate(to: first) { $0.go(to: first) }
        XCTAssertEqual(model.currentPageIndex, 0)
        XCTAssertFalse(try isSquareInSight())

        undoManager.undo()
        XCTAssertEqual(model.currentPageIndex, 5, "Undo goes to the page it changed")
        XCTAssertTrue(try isSquareInSight(), "and shows the annotation")

        model.navigate(to: first) { $0.go(to: first) }
        undoManager.redo()
        XCTAssertEqual(model.currentPageIndex, 5, "Redo goes there too")
        XCTAssertTrue(try isSquareInSight())

        // In sight already: the view stays put.
        let shown = try XCTUnwrap(model.viewRect(of: square.bounds, on: page))
        undoManager.undo()
        let after = try XCTUnwrap(model.viewRect(of: square.bounds, on: page))
        XCTAssertEqual(after.minY, shown.minY, accuracy: 0.5, "an annotation in sight is not scrolled to")
    }

    #if os(macOS)
    /// Select Annotation leaves the page view's scroll bar to the page view, so clicking it
    /// scrolls the pages instead of clearing the selection.
    func testScrollBarIsLeftOutOfTheAnnotationArea() throws {
        let document = Fixtures.document(pages: [{ _ in }, { _ in }, { _ in }])
        let (model, _) = Fixtures.model(for: document)
        let view = PDFView(frame: CGRect(x: 0, y: 0, width: 400, height: 300))
        view.document = document
        view.layoutDocumentView()
        // Always-shown scroll bars, as with a mouse attached or the matching System Settings choice.
        let scrollView = try XCTUnwrap(view.documentView?.enclosingScrollView)
        scrollView.scrollerStyle = .legacy
        scrollView.autohidesScrollers = false
        scrollView.tile()
        model.attach(view)
        let scroller = try XCTUnwrap(scrollView.verticalScroller)
        XCTAssertFalse(scroller.isHidden, "three pages in 300 points need a scroll bar")
        let bar = view.convert(scroller.bounds, from: scroller)

        let insets = model.scrollBarInsets()
        XCTAssertGreaterThan(bar.width, 0)
        XCTAssertEqual(insets.trailing, view.bounds.maxX - bar.minX, accuracy: 0.5, "the bar's strip is left out")
        XCTAssertEqual(insets.leading, 0)
        XCTAssertEqual(insets.top, 0)
        // What is left takes clicks on the pages but not on the bar.
        let area = CGRect(x: 0, y: 0, width: view.bounds.width - insets.trailing, height: view.bounds.height - insets.bottom)
        XCTAssertFalse(area.contains(CGPoint(x: bar.midX, y: 150)), "a click on the scroll bar goes to the page view")
        XCTAssertTrue(area.contains(CGPoint(x: 100, y: 150)), "a click on the pages still selects")
    }
    #endif

    /// A document whose permissions forbid comments keeps its annotations as they were: adding,
    /// moving, recoloring, rewriting and deleting are refused up front with the reason, leave no
    /// undo step and do not mark the document as changed. PDFKit refuses each of them silently,
    /// so before the fix every one left an undo step that did nothing.
    func testAnnotationEditsAreRefusedWhenThePermissionsForbidComments() throws {
        let open = Fixtures.document(pages: [{ _ in }])
        let square = PDFAnnotation(bounds: CGRect(x: 20, y: 20, width: 40, height: 40), forType: .square, withProperties: nil)
        square.contents = "before"
        open.page(at: 0)?.addAnnotation(square)
        let restricted = Fixtures.restrictedLikeTheTaxForm(open)
        XCTAssertFalse(restricted.allowsCommenting)
        XCTAssertTrue(restricted.allowsDocumentChanges, "PDFKit calls this allowed, as in the tax form")
        let page = try XCTUnwrap(restricted.page(at: 0))
        let annotation = try XCTUnwrap(page.annotations.first)
        let bounds = annotation.bounds
        let (model, undoManager) = Fixtures.model(for: restricted)
        let revision = model.revision

        // Every kind of annotation edit the app makes goes through the same refusal.
        let note = PDFAnnotation(bounds: CGRect(x: 100, y: 100, width: 20, height: 20), forType: .text, withProperties: nil)
        Fixtures.asOneStep(undoManager) {
            model.apply(.add([PlacedAnnotation(annotation: note, page: page)]), actionName: "Note")
        }
        Fixtures.asOneStep(undoManager) { model.setBounds(bounds.offsetBy(dx: 30, dy: 10), of: annotation) }
        Fixtures.asOneStep(undoManager) { model.setColor(.blue, of: annotation) }
        Fixtures.asOneStep(undoManager) { model.setContents("after", of: annotation) }
        Fixtures.asOneStep(undoManager) { model.deleteComment(annotation) }
        XCTAssertEqual(page.annotations.count, 1, "nothing is added or deleted")
        XCTAssertEqual(annotation.bounds, bounds, "the annotation does not move")
        XCTAssertEqual(annotation.contents, "before")
        XCTAssertEqual(undoManager.undoActionName, "", "a refused edit is not an undo step")
        XCTAssertEqual(model.revision, revision, "the document is not marked as changed")
        XCTAssertNotNil(model.editFailure, "the reason is shown")
    }

    /// Clicking an annotation with Select Annotation hands the keyboard to the page view, so the
    /// Delete key reaches the selected annotation. The keyboard used to stay with the thumbnails
    /// or the page number field clicked before, and Delete removed a page or the typed number
    /// (check round A6, B23). A field on the page itself, being typed in, keeps the keyboard.
    func testClickingAnAnnotationTakesTheKeyboardToThePages() throws {
        let document = Fixtures.document(pages: [{ _ in }])
        let page = try XCTUnwrap(document.page(at: 0))
        let square = PDFAnnotation(bounds: CGRect(x: 20, y: 100, width: 120, height: 60), forType: .square, withProperties: nil)
        page.addAnnotation(square)
        let (model, _) = Fixtures.model(for: document)
        // The page view beside a text field, as the page number field or the thumbnails sit
        // beside it in the window.
        let content = NSView(frame: CGRect(x: 0, y: 0, width: 400, height: 340))
        let view = PDFView(frame: CGRect(x: 0, y: 0, width: 400, height: 300))
        view.document = document
        let fieldBesidePages = NSTextField(frame: CGRect(x: 10, y: 310, width: 100, height: 20))
        let fieldOnPage = NSTextField(frame: CGRect(x: 10, y: 10, width: 100, height: 20))
        content.addSubview(view)
        content.addSubview(fieldBesidePages)
        view.addSubview(fieldOnPage)
        let window = NSWindow(contentRect: content.frame, styleMask: .titled, backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = content
        defer { window.close() }
        view.layoutDocumentView()
        model.attach(view)
        let squareRect = try XCTUnwrap(model.viewRect(of: PlacedAnnotation(annotation: square, page: page)))
        let middle = CGPoint(x: squareRect.midX, y: squareRect.midY)

        XCTAssertTrue(window.makeFirstResponder(fieldBesidePages))
        XCTAssertNotNil(model.startAnnotationDrag(at: middle))
        letKeyboardMove()
        XCTAssertTrue(model.selectedAnnotation?.annotation === square)
        XCTAssertTrue(window.firstResponder === view, "the page view has the keyboard, not \(String(describing: window.firstResponder))")

        XCTAssertTrue(window.makeFirstResponder(fieldOnPage))
        let typing = window.firstResponder
        XCTAssertNotNil(model.startAnnotationDrag(at: middle))
        letKeyboardMove()
        XCTAssertTrue(window.firstResponder === typing, "a field on the page keeps the keyboard")
    }

    /// Waits until the keyboard has moved, if it is going to: returnKeysToPages() moves it in a
    /// later turn of the main queue. The queue runs in order, so what is put in it now runs after
    /// that. A fixed wait instead was once too short on a busy Mac.
    private func letKeyboardMove() {
        let hasMoved = expectation(description: "the main queue has got past the keyboard's move")
        DispatchQueue.main.async { hasMoved.fulfill() }
        wait(for: [hasMoved], timeout: 10)
    }

    /// Drawing with a tool hands the keyboard to the page view as well, so the Delete key no
    /// longer reaches the thumbnails clicked before and deletes the page just drawn on.
    func testDrawingTakesTheKeyboardToThePages() throws {
        let document = Fixtures.document(pages: [{ _ in }])
        let (model, undoManager) = Fixtures.model(for: document)
        let content = NSView(frame: CGRect(x: 0, y: 0, width: 400, height: 340))
        let view = PDFView(frame: CGRect(x: 0, y: 0, width: 400, height: 300))
        view.document = document
        let fieldBesidePages = NSTextField(frame: CGRect(x: 10, y: 310, width: 100, height: 20))
        content.addSubview(view)
        content.addSubview(fieldBesidePages)
        let window = NSWindow(contentRect: content.frame, styleMask: .titled, backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = content
        defer { window.close() }
        view.layoutDocumentView()
        model.attach(view)
        let page = try XCTUnwrap(document.page(at: 0))
        let pageRect = try XCTUnwrap(model.viewRect(of: page.bounds(for: .cropBox), on: page))

        XCTAssertTrue(window.makeFirstResponder(fieldBesidePages))
        model.annotationTool = .rectangle
        Fixtures.asOneStep(undoManager) {
            model.addDrawing(from: [CGPoint(x: pageRect.midX - 20, y: pageRect.midY - 20),
                                    CGPoint(x: pageRect.midX + 20, y: pageRect.midY + 20)])
        }
        letKeyboardMove()
        XCTAssertEqual(page.annotations.count, 1, "the rectangle is drawn")
        XCTAssertTrue(window.firstResponder === view, "the page view has the keyboard, not \(String(describing: window.firstResponder))")
    }

    /// A mark in a check box is smaller than the reach of the resize handles: its middle still
    /// moves it, and a click beside a corner does not make the corner jump there.
    func testSmallSelectionCanBeMovedAndAClickDoesNotResizeIt() throws {
        let small = CGRect(x: 100, y: 100, width: 26, height: 24)
        XCTAssertNil(ViewerModel.resizeCorner(of: small, at: CGPoint(x: small.midX, y: small.midY)))
        XCTAssertEqual(ViewerModel.resizeCorner(of: small, at: CGPoint(x: 123, y: 121)), CGPoint(x: 126, y: 124))
        XCTAssertEqual(ViewerModel.resizeCorner(of: small, at: CGPoint(x: 140, y: 135)), CGPoint(x: 126, y: 124))

        let model = ViewerModel(document: Fixtures.document(pages: [{ _ in }]))
        let dragStart = AnnotationDragStart(kind: .resize(anchor: small.origin), rect: small)
        let click = CGPoint(x: 123, y: 121)
        XCTAssertEqual(model.draggedRect(for: dragStart, from: click, to: click), small)
        XCTAssertEqual(model.draggedRect(for: dragStart, from: click, to: CGPoint(x: 133, y: 126)),
                       CGRect(x: 100, y: 100, width: 36, height: 29))
    }
}
