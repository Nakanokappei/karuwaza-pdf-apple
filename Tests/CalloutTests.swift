import PDFKit
import XCTest
@testable import KaruwazaPDF

/// The callout: a sheet with a text whose tail stays at the point it is about, also when the sheet is
/// moved and after the file was saved and opened again (Callout.swift).
@MainActor
final class CalloutTests: XCTestCase {
    private let a4 = CGRect(x: 0, y: 0, width: 595, height: 842)
    private typealias Placed = (note: Callout, annotation: PDFAnnotation, tip: CGPoint, sheet: CGRect)

    // MARK: - Helpers

    private func open(_ data: Data? = nil) throws -> (ViewerModel, UndoManager, PDFFileDocument) {
        let opened = try Fixtures.open(try data ?? XCTUnwrap(Fixtures.document(pages: [{ _ in }], mediaBox: a4).dataRepresentation()))
        opened.0.documentMode = .reviewing
        return opened
    }

    private func place(_ text: String = "", from start: CGPoint, to end: CGPoint, on page: PDFPage, _ model: ViewerModel,
                       _ undoManager: UndoManager) throws {
        Fixtures.asOneStep(undoManager) { model.placeStickyNote(.callout, on: page, from: start, to: end) }
        let editing = try XCTUnwrap(model.editingComment, "the text is asked for at once")
        model.editingComment = nil
        guard !text.isEmpty else { return }
        Fixtures.asOneStep(undoManager) { model.setContents(text, of: editing.annotation) }
    }

    /// The only annotation on the page, which is a callout, and where its tip and sheet are.
    private func callout(on page: PDFPage) throws -> Placed {
        XCTAssertEqual(page.annotations.count, 1)
        let annotation = try XCTUnwrap(page.annotations.first)
        let note = try XCTUnwrap(Callout(of: annotation))
        let places = note.places(in: annotation.bounds)
        return (note, annotation, places.tip, places.sheet)
    }

    private func saved(_ document: PDFDocument) throws -> PDFDocument {
        try XCTUnwrap(document.dataRepresentation().flatMap(PDFDocument.init(data:)))
    }

    private func assertEqual(_ point: CGPoint, _ expected: CGPoint, _ message: String = "", line: UInt = #line) {
        XCTAssertEqual(point.x, expected.x, accuracy: 0.05, message, line: line)
        XCTAssertEqual(point.y, expected.y, accuracy: 0.05, message, line: line)
    }

    private func assertEqual(_ rect: CGRect, _ expected: CGRect, _ message: String = "", line: UInt = #line) {
        assertEqual(rect.origin, expected.origin, message, line: line)
        assertEqual(CGPoint(x: rect.maxX, y: rect.maxY), CGPoint(x: expected.maxX, y: expected.maxY), message, line: line)
    }

    /// Whether anything is drawn within a few points of a point of the page (page space).
    private func isDrawn(near point: CGPoint, on page: PDFPage, in picture: Picture) -> Bool {
        let shown = point.applying(PageRedraw.shownSpace(of: page).inverted())
        return (-6...6).contains { x in
            (-6...6).contains { y in
                let column = Int((shown.x + CGFloat(x) / 2) * Picture.scale)
                let row = picture.height - 1 - Int((shown.y + CGFloat(y) / 2) * Picture.scale)
                guard (0..<picture.width).contains(column), (0..<picture.height).contains(row) else { return false }
                let start = (row * picture.width + column) * 4
                return picture.pixels[start..<start + 3].min()! < 235
            }
        }
    }

    /// The numbers another reader finds under a key of the file's first annotation.
    private func numbers(_ key: String, in document: PDFDocument) throws -> [CGFloat] {
        let data = try XCTUnwrap(document.dataRepresentation())
        let file = try XCTUnwrap(CGDataProvider(data: data as CFData).flatMap(CGPDFDocument.init))
        var list: CGPDFArrayRef?, annotation: CGPDFDictionaryRef?, values: CGPDFArrayRef?
        XCTAssertTrue(CGPDFDictionaryGetArray(try XCTUnwrap(file.page(at: 1)?.dictionary), "Annots", &list))
        XCTAssertTrue(CGPDFArrayGetDictionary(try XCTUnwrap(list), 0, &annotation))
        XCTAssertTrue(CGPDFDictionaryGetArray(try XCTUnwrap(annotation), key, &values), key)
        let found = try XCTUnwrap(values)
        return (0..<CGPDFArrayGetCount(found)).map { index in
            var number: CGPDFReal = 0
            CGPDFArrayGetNumber(found, index, &number)
            return number
        }
    }

    private func viewModel(_ mode: DocumentMode = .reviewing) throws -> (ViewerModel, UndoManager, PDFPage, PDFView, PDFFileDocument) {
        let (model, undoManager, file) = try open()
        model.documentMode = mode
        let view = PDFView(frame: CGRect(x: 0, y: 0, width: 600, height: 850))
        view.document = file.pdf
        view.layoutDocumentView()
        model.attach(view)
        return (model, undoManager, try XCTUnwrap(file.pdf.page(at: 0)), view, file)
    }

    private func viewPoint(_ point: CGPoint, on page: PDFPage, _ model: ViewerModel) throws -> CGPoint {
        try XCTUnwrap(model.viewRect(of: CGRect(origin: point, size: .zero), on: page)).origin
    }

    // MARK: - Placing

    /// The tip is where the drag began and the sheet around where it ended, in its real size and with
    /// upright words, whichever way the page is turned and also in the saved file.
    func testTipIsWhereTheDragBeganOnTurnedPages() throws {
        for rotation in [0, 90, 180, 270] {
            let (model, undoManager, file) = try open()
            let page = try XCTUnwrap(file.pdf.page(at: 0))
            page.rotation = rotation
            model.stickyNoteColor = .pink
            let start = CGPoint(x: 200, y: 300), end = CGPoint(x: 330, y: 470)
            try place("要確認です", from: start, to: end, on: page, model, undoManager)
            XCTAssertNil(model.editFailure)
            for (state, document) in [("placed", file.pdf), ("saved", try saved(file.pdf))] {
                let message = "\(state), turned \(rotation)"
                let page = try XCTUnwrap(document.page(at: 0))
                let placed = try callout(on: page)
                XCTAssertEqual(placed.note.text, "要確認です", message)
                XCTAssertEqual(placed.note.stickyNoteColor, .pink, message)
                assertEqual(placed.tip, start, message)
                assertEqual(CGPoint(x: placed.sheet.midX, y: placed.sheet.midY), end, message)
                let shown = placed.sheet.applying(PageRedraw.shownSpace(of: page).inverted())
                XCTAssertEqual(shown.width, 141.73, accuracy: 0.1, message)
                XCTAssertEqual(shown.height, 56.69, accuracy: 0.1, message)
                let picture = try Picture(of: page)
                XCTAssertTrue(isDrawn(near: start, on: page, in: picture), "\(message): the tail reaches the tip")
                let words = picture.darkBox(in: shown)
                XCTAssertFalse(words.isNull, message)
                XCTAssertGreaterThan(words.width, words.height * 2, "\(message): the words are upright")
                XCTAssertGreaterThan(words.minY, shown.midY - 2, "\(message): they begin at the top")
            }
        }
    }

    /// A drag with the tool goes from the tip outward; a press alone puts the sheet beside the point.
    func testDragAndPressWithTheTool() throws {
        let (model, undoManager, page, _, _) = try viewModel()
        let start = CGPoint(x: 150, y: 300)
        for end in [CGPoint(x: 350, y: 500), start] {
            model.annotationTool = .callout
            let points = [try viewPoint(start, on: page, model), try viewPoint(end, on: page, model)]
            Fixtures.asOneStep(undoManager) { model.addDrawing(from: points) }
            let placed = try callout(on: page)
            XCTAssertEqual(placed.tip.x, start.x, accuracy: 1)
            XCTAssertEqual(placed.tip.y, start.y, accuracy: 1)
            if end == start {
                XCTAssertGreaterThan(placed.sheet.minY, start.y + 10, "above the point")
                XCTAssertGreaterThan(placed.sheet.midX, start.x, "to its right")
            } else {
                XCTAssertEqual(placed.sheet.midX, end.x, accuracy: 1)
                XCTAssertEqual(placed.sheet.midY, end.y, accuracy: 1)
            }
            undoManager.undo()
        }
    }

    /// A new callout stays inside the crop box with its sheet clear of the tip, however short the
    /// drag and however near the edge.
    func testCalloutStaysOnThePageAndOffItsTip() throws {
        let crop = CGRect(x: 50, y: 60, width: 400, height: 500)
        for rotation in [0, 90, 180, 270] {
            let (model, undoManager, file) = try open()
            let page = try XCTUnwrap(file.pdf.page(at: 0))
            page.setBounds(crop, for: .cropBox)
            page.rotation = rotation
            let corners = [CGPoint(x: crop.minX, y: crop.minY), CGPoint(x: crop.minX, y: crop.maxY), CGPoint(x: crop.maxX, y: crop.minY),
                           CGPoint(x: crop.maxX, y: crop.maxY), CGPoint(x: crop.midX, y: crop.midY), CGPoint(x: 900, y: -900)]
            for start in corners {
                for way in [CGSize.zero, CGSize(width: 9, height: 3), CGSize(width: -5, height: 0), CGSize(width: 0, height: -900), CGSize(width: 900, height: 900)] {
                    let message = "\(start) \(way) \(rotation)"
                    try place(from: start, to: CGPoint(x: start.x + way.width, y: start.y + way.height), on: page, model, undoManager)
                    let placed = try callout(on: page)
                    XCTAssertTrue(crop.insetBy(dx: -0.01, dy: -0.01).contains(placed.annotation.bounds), message)
                    assertEqual(placed.tip, ViewerModel.point(start, keptInside: crop), message)
                    XCTAssertFalse(placed.sheet.insetBy(dx: -16, dy: -16).contains(placed.tip), message)
                    undoManager.undo()
                }
            }
        }
        // On a page smaller than the sheet it still stays inside.
        let (model, undoManager, file) = try open()
        let page = try XCTUnwrap(file.pdf.page(at: 0)), tiny = CGRect(x: 50, y: 60, width: 60, height: 30)
        page.setBounds(tiny, for: .cropBox)
        try place("小", from: CGPoint(x: 70, y: 70), to: CGPoint(x: 90, y: 80), on: page, model, undoManager)
        XCTAssertTrue(tiny.insetBy(dx: -0.01, dy: -0.01).contains(try callout(on: page).annotation.bounds))
    }

    /// Placing is one undo step, and the callout stays selected, to be moved.
    func testPlacingIsOneUndoStep() throws {
        let (model, undoManager, file) = try open()
        let page = try XCTUnwrap(file.pdf.page(at: 0))
        try place(from: CGPoint(x: 200, y: 300), to: CGPoint(x: 300, y: 400), on: page, model, undoManager)
        XCTAssertEqual(model.annotationTool, .selectAnnotation)
        XCTAssertTrue(model.selectedAnnotation?.annotation === (try callout(on: page).annotation))
        XCTAssertEqual(undoManager.undoActionName, String(localized: "Callout"))
        undoManager.undo()
        XCTAssertTrue(page.annotations.isEmpty)
        XCTAssertNil(model.selectedAnnotation)
        XCTAssertFalse(undoManager.canUndo)
        undoManager.redo()
        _ = try callout(on: page)
    }

    /// Viewing neither places nor changes one, Reviewing and Editing do, and a file that forbids
    /// comments says why, as for the sticky notes.
    func testCalloutIsForReviewingAndEditing() throws {
        XCTAssertEqual(AnnotationTool.callout.category, .stickyNotes)
        let start = CGPoint(x: 200, y: 300), end = CGPoint(x: 300, y: 400)
        for mode in [DocumentMode.reviewing, .editing] {
            let (model, undoManager, file) = try open()
            let page = try XCTUnwrap(file.pdf.page(at: 0))
            model.documentMode = mode
            try place(from: start, to: end, on: page, model, undoManager)
            XCTAssertTrue(model.canChange(try callout(on: page).annotation))
            model.documentMode = .viewing
            XCTAssertFalse(model.canChange(try callout(on: page).annotation))
            model.placeStickyNote(.callout, on: page, from: start, to: end)
            XCTAssertEqual(page.annotations.count, 1)
            XCTAssertNil(model.editingComment)
        }
        let restricted = Fixtures.restrictedLikeTheTaxForm(Fixtures.document(pages: [{ _ in }], mediaBox: a4))
        let (refused, _) = Fixtures.model(for: restricted, mode: .reviewing)
        refused.placeStickyNote(.callout, on: try XCTUnwrap(restricted.page(at: 0)), from: start, to: end)
        XCTAssertNotNil(refused.editFailure)
        XCTAssertNil(refused.editingComment)
    }

    // MARK: - Moving the sheet

    /// Dragged to any side of the tip, over it and away again, the sheet goes there and the tip stays,
    /// on the page and in the file; one undo step brings each back.
    func testTipStaysWhereItIsWhenTheSheetMoves() throws {
        for rotation in [0, 90] {
            let (model, undoManager, file) = try open()
            let page = try XCTUnwrap(file.pdf.page(at: 0))
            page.rotation = rotation
            let tip = CGPoint(x: 300, y: 400)
            try place("動かす", from: tip, to: CGPoint(x: 420, y: 520), on: page, model, undoManager)
            let size = try callout(on: page).sheet.size
            for middle in [CGPoint(x: 120, y: 600), CGPoint(x: 150, y: 200), CGPoint(x: 300, y: 400), CGPoint(x: 450, y: 250), CGPoint(x: 300, y: 700)] {
                let message = "\(middle) turned \(rotation)"
                let before = try callout(on: page)
                let sheet = CGRect(x: middle.x - size.width / 2, y: middle.y - size.height / 2, width: size.width, height: size.height)
                Fixtures.asOneStep(undoManager) { model.setBounds(sheet, of: before.annotation) }
                XCTAssertEqual(undoManager.undoActionName, String(localized: "Move Annotation"), message)
                undoManager.undo()
                XCTAssertTrue(try callout(on: page).annotation === before.annotation, message)
                assertEqual(try callout(on: page).sheet, before.sheet, message)
                assertEqual(try callout(on: page).tip, tip, message)
                undoManager.redo()
                for document in [file.pdf, try saved(file.pdf)] {
                    let page = try XCTUnwrap(document.page(at: 0)), placed = try callout(on: page)
                    assertEqual(placed.tip, tip, message)
                    assertEqual(placed.sheet, sheet, message)
                    XCTAssertEqual(placed.note.text, "動かす", message)
                    XCTAssertTrue(isDrawn(near: tip, on: page, in: try Picture(of: page)), message)
                }
                // Other apps are told the same places.
                if !sheet.contains(tip) {
                    let line = try numbers("CL", in: file.pdf)
                    XCTAssertEqual(line.count, 4, message)
                    assertEqual(CGPoint(x: line[0], y: line[1]), tip, message)
                    XCTAssertTrue(sheet.insetBy(dx: -0.1, dy: -0.1).contains(CGPoint(x: line[2], y: line[3])), message)
                }
                let rect = try numbers("Rect", in: file.pdf), inset = try numbers("RD", in: file.pdf)
                assertEqual(CGRect(x: rect[0] + inset[0], y: rect[1] + inset[1], width: rect[2] - inset[2] - rect[0] - inset[0],
                                   height: rect[3] - inset[3] - rect[1] - inset[1]), sheet, message)
            }
        }
    }

    /// With Select Annotation the outline is the sheet's; a drag moves the sheet by as much, stops at
    /// the page's edge, and a corner resizes it. The empty part of the bounds is no callout.
    func testDragMovesAndResizesTheSheetOnly() throws {
        let (model, undoManager, page, _, _) = try viewModel(.editing)
        let tip = CGPoint(x: 150, y: 250)
        try place("引く", from: tip, to: CGPoint(x: 350, y: 550), on: page, model, undoManager)
        let placed = try callout(on: page)
        model.selectedAnnotation = nil
        // In the bounds, but on neither the sheet nor the tail.
        XCTAssertNil(model.startAnnotationDrag(at: try viewPoint(CGPoint(x: placed.annotation.bounds.maxX - 5, y: 260), on: page, model)))
        // On the tail, halfway to the tip.
        XCTAssertNotNil(model.startAnnotationDrag(at: try viewPoint(CGPoint(x: 220, y: 391), on: page, model)))
        let selected = try XCTUnwrap(model.selectedAnnotation)
        assertEqual(try XCTUnwrap(model.pageRect(fromView: try XCTUnwrap(model.viewRect(of: selected)), on: page)), placed.sheet)

        func drag(from: CGPoint, by distance: CGSize) throws {
            let start = try viewPoint(from, on: page, model)
            let dragStart = try XCTUnwrap(model.startAnnotationDrag(at: start))
            let end = try viewPoint(CGPoint(x: from.x + distance.width, y: from.y + distance.height), on: page, model)
            let rect = model.draggedRect(for: dragStart, from: start, to: end)
            let bounds = try XCTUnwrap(model.pageRect(fromView: rect, on: page))
            Fixtures.asOneStep(undoManager) { model.setBounds(bounds, of: try! callout(on: page).annotation) }
        }
        try drag(from: CGPoint(x: placed.sheet.midX, y: placed.sheet.midY), by: CGSize(width: -60, height: 90))
        assertEqual(try callout(on: page).sheet, placed.sheet.offsetBy(dx: -60, dy: 90))
        assertEqual(try callout(on: page).tip, tip)
        let moved = try callout(on: page).sheet
        try drag(from: CGPoint(x: moved.maxX, y: moved.maxY), by: CGSize(width: 40, height: 30))
        XCTAssertEqual(undoManager.undoActionName, String(localized: "Resize Annotation"))
        assertEqual(try callout(on: page).sheet, CGRect(x: moved.minX, y: moved.minY, width: moved.width + 40, height: moved.height + 30))
        assertEqual(try callout(on: page).tip, tip)
        try drag(from: CGPoint(x: moved.midX, y: moved.midY), by: CGSize(width: 900, height: 900))
        XCTAssertTrue(a4.insetBy(dx: -0.05, dy: -0.05).contains(try callout(on: page).annotation.bounds))
        assertEqual(try callout(on: page).tip, tip)
        for _ in 0..<3 { undoManager.undo() }
        assertEqual(try callout(on: page).sheet, placed.sheet)
        // A tap changes nothing.
        let revision = model.revision
        try drag(from: CGPoint(x: placed.sheet.midX, y: placed.sheet.midY), by: .zero)
        XCTAssertEqual(model.revision, revision)
    }

    // MARK: - Changing after saving

    /// Saved twice and opened again it is one comment at the same place, whose text can be typed again
    /// and which can be moved, recolored and deleted, each in one undo step.
    func testCalloutCanBeChangedAfterSaving() throws {
        let (first, firstUndo, file) = try open()
        first.stickyNoteColor = .green
        let tip = CGPoint(x: 200, y: 300)
        try place("出典は？", from: tip, to: CGPoint(x: 380, y: 420), on: try XCTUnwrap(file.pdf.page(at: 0)), first, firstUndo)
        let original = try callout(on: try XCTUnwrap(file.pdf.page(at: 0)))
        let once = try XCTUnwrap(file.passwordProtection.savedData(of: file.pdf))
        let (model, undoManager, reopened) = try open(try XCTUnwrap(try open(once).2.pdf.dataRepresentation()))
        let page = try XCTUnwrap(reopened.pdf.page(at: 0))
        let old = try callout(on: page)
        XCTAssertEqual(old.note, original.note)
        assertEqual(old.tip, tip)
        assertEqual(old.sheet, original.sheet)
        XCTAssertEqual(model.comments.count, 1)
        let comment = try XCTUnwrap(model.comments.first)
        XCTAssertEqual(comment.contents, "出典は？")
        XCTAssertEqual(comment.kindName, String(localized: "Callout"))
        XCTAssertEqual(comment.systemImage, AnnotationTool.callout.systemImage)

        model.annotationTool = .selectAnnotation
        model.selectedAnnotation = PlacedAnnotation(annotation: old.annotation, page: page)
        Fixtures.asOneStep(undoManager) { model.setContents("出典を追記", of: old.annotation) }
        XCTAssertTrue(model.selectedAnnotation?.annotation === (try callout(on: page).annotation), "it stays selected")
        assertEqual(try callout(on: page).sheet, old.sheet)
        let moved = old.sheet.offsetBy(dx: -150, dy: 200)
        Fixtures.asOneStep(undoManager) { model.setBounds(moved, of: try! callout(on: page).annotation) }
        Fixtures.asOneStep(undoManager) { model.setStickyNoteColor(.blue, of: try! callout(on: page).annotation) }
        XCTAssertEqual(undoManager.undoActionName, String(localized: "Change Color"))

        let finalPage = try XCTUnwrap(try saved(reopened.pdf).page(at: 0)), final = try callout(on: finalPage)
        XCTAssertEqual(final.note.text, "出典を追記")
        XCTAssertEqual(final.note.stickyNoteColor, .blue)
        assertEqual(final.tip, tip)
        assertEqual(final.sheet, moved)
        let picture = try Picture(of: finalPage)
        XCTAssertTrue(isDrawn(near: tip, on: finalPage, in: picture))
        XCTAssertFalse(isDrawn(near: CGPoint(x: old.sheet.midX, y: old.sheet.midY), on: finalPage, in: picture), "nothing is left at the old place")

        Fixtures.asOneStep(undoManager) { model.deleteComment(try! callout(on: page).annotation) }
        XCTAssertTrue(page.annotations.isEmpty)
        undoManager.undo()
        XCTAssertEqual(try callout(on: page).note.stickyNoteColor, .blue)
        undoManager.undo()
        XCTAssertEqual(try callout(on: page).note.stickyNoteColor, .green)
        assertEqual(try callout(on: page).sheet, moved)
        undoManager.undo()
        assertEqual(try callout(on: page).sheet, old.sheet)
        XCTAssertEqual(try callout(on: page).note.text, "出典を追記")
        undoManager.undo()
        XCTAssertFalse(undoManager.canUndo)
        XCTAssertTrue(try callout(on: page).annotation === old.annotation)
        XCTAssertEqual(try callout(on: page).note, old.note)
    }

    /// The same text or color is no undo step, the general colors do nothing, a text too long stays on
    /// the sheet, and what another app gave another shape is a text box.
    func testNothingChangesWithoutAChange() throws {
        let long = String(repeating: "長い文を吹き出しに書く。", count: 30)
        let (model, undoManager, file) = try open()
        let page = try XCTUnwrap(file.pdf.page(at: 0))
        try place(long, from: CGPoint(x: 200, y: 300), to: CGPoint(x: 380, y: 420), on: page, model, undoManager)
        let placed = try callout(on: page), revision = model.revision
        model.setContents(long, of: placed.annotation)
        model.setStickyNoteColor(.yellow, of: placed.annotation)
        model.setColor(.red, of: placed.annotation)
        XCTAssertEqual(model.revision, revision)
        XCTAssertTrue(ViewerModel.canResize(placed.annotation))
        XCTAssertFalse(ViewerModel.canRecolor(placed.annotation))
        let words = try Picture(of: page).darkBox(in: a4)
        XCTAssertTrue(placed.sheet.contains(words), "\(words)")
        XCTAssertGreaterThan(words.height, placed.sheet.height / 2)

        for value in ["", "0 Yellow", "0 Yellow 0 0 10 10 50 nan", "0 Gold 0 0 10 10 50 50", "0 Yellow 0 0 10 10 90 90"] {
            let box = PDFAnnotation(bounds: CGRect(x: 0, y: 0, width: 60, height: 60), forType: .freeText, withProperties: nil)
            box.setValue(value, forAnnotationKey: Callout.markerKey)
            XCTAssertNil(Callout(of: box), value)
        }
        let box = PDFAnnotation(bounds: CGRect(x: 0, y: 0, width: 60, height: 60), forType: .freeText, withProperties: nil)
        box.setValue("0 Yellow 0 0 10 10 50 50", forAnnotationKey: Callout.markerKey)
        XCTAssertNotNil(Callout(of: box))
    }
}
