import PDFKit
import XCTest
@testable import KaruwazaPDF

/// The film sticky note: a clear strip over a line with a colored tab at the page's edge, through
/// which the page can be read also after the file was saved and opened again (FilmStickyNote.swift).
@MainActor
final class FilmStickyNoteTests: XCTestCase {
    private let a4 = CGRect(x: 0, y: 0, width: 595, height: 842)

    // MARK: - Helpers

    /// A page that is black in thin stripes from edge to edge, as lines of text are.
    private func striped() throws -> Data {
        let page = a4
        return try XCTUnwrap(Fixtures.document(pages: [{ context in
            context.setFillColor(CGColor(gray: 0, alpha: 1))
            for x in stride(from: page.minX, to: page.maxX, by: 8) {
                context.fill(CGRect(x: x, y: 0, width: 4, height: page.height))
            }
        }], mediaBox: a4).dataRepresentation())
    }

    private func open(_ data: Data? = nil) throws -> (ViewerModel, UndoManager, PDFFileDocument) {
        let opened = try Fixtures.open(try data ?? XCTUnwrap(Fixtures.document(pages: [{ _ in }], mediaBox: a4).dataRepresentation()))
        opened.0.documentMode = .reviewing
        return opened
    }

    private func place(_ text: String = "", at point: CGPoint, on page: PDFPage, _ model: ViewerModel, _ undoManager: UndoManager) throws {
        Fixtures.asOneStep(undoManager) { model.placeStickyNote(.filmStickyNote, on: page, from: point, to: point) }
        let editing = try XCTUnwrap(model.editingComment, "the words are asked for at once")
        model.editingComment = nil
        guard !text.isEmpty else { return }
        Fixtures.asOneStep(undoManager) { model.setContents(text, of: editing.annotation) }
    }

    private func film(on page: PDFPage) throws -> (note: FilmStickyNote, annotation: PDFAnnotation) {
        XCTAssertEqual(page.annotations.count, 1)
        let annotation = try XCTUnwrap(page.annotations.first)
        return (try XCTUnwrap(FilmStickyNote(of: annotation)), annotation)
    }

    private func saved(_ document: PDFDocument) throws -> PDFDocument {
        try XCTUnwrap(document.dataRepresentation().flatMap(PDFDocument.init(data:)))
    }

    /// The color at a point of the page as shown, from 0 to 1.
    private func color(at point: CGPoint, in picture: Picture) -> [CGFloat] {
        let start = ((picture.height - 1 - Int(point.y * Picture.scale)) * picture.width + Int(point.x * Picture.scale)) * 4
        return (0..<3).map { CGFloat(picture.pixels[start + $0]) / 255 }
    }

    private func isTab(_ stickyNoteColor: StickyNoteColor, at point: CGPoint, in picture: Picture) throws -> Bool {
        let expected = try XCTUnwrap(stickyNoteColor.cgColor(brightness: 1).components)
        return zip(color(at: point, in: picture), expected).allSatisfy { abs($0 - $1) < 0.06 }
    }

    // MARK: - Seeing through

    /// What is under the film stays as black, and the paper nearly as light, as without the note, in
    /// every color and also after saving twice; the tab hides what is under it.
    func testPageCanBeReadThroughTheFilm() throws {
        let data = try striped()
        let before = try Picture(of: try XCTUnwrap(try open(data).2.pdf.page(at: 0)))
        for stickyNoteColor in StickyNoteColor.allCases {
            let (model, undoManager, file) = try open(data)
            model.stickyNoteColor = stickyNoteColor
            try place(at: CGPoint(x: 200, y: 400), on: try XCTUnwrap(file.pdf.page(at: 0)), model, undoManager)
            let once = try saved(file.pdf), twice = try saved(once)
            for (state, document) in [("placed", file.pdf), ("saved", once), ("saved twice", twice)] {
                let message = "\(stickyNoteColor) \(state)"
                let page = try XCTUnwrap(document.page(at: 0))
                let area = try film(on: page).annotation.bounds, picture = try Picture(of: page)
                let tabStart = area.maxX - area.width * FilmStickyNote.tabShare
                var blacks = 0, grayed = 0, whites = 0, darkened = 0, tints = 0
                for x in stride(from: area.minX + 2, to: tabStart - 2, by: 0.5) {
                    for y in stride(from: area.minY + 2, to: area.maxY - 2, by: 2) {
                        let point = CGPoint(x: x, y: y)
                        let old = color(at: point, in: before)[0], new = color(at: point, in: picture)
                        if old < 0.02 {
                            blacks += 1
                            if new.max()! >= 0.05 { grayed += 1 }
                        } else if old > 0.98 {
                            whites += 1
                            if new.min()! <= 0.78 { darkened += 1 }
                            if new.min()! < 0.97 { tints += 1 }
                        }
                    }
                }
                XCTAssertGreaterThan(blacks, 100, message)
                XCTAssertGreaterThan(whites, 100, message)
                XCTAssertEqual(grayed, 0, "\(message): text under the film is grayed")
                XCTAssertEqual(darkened, 0, "\(message): the film is too dark")
                XCTAssertEqual(tints, whites, "\(message): the film has a trace of its color")
                XCTAssertTrue(try isTab(stickyNoteColor, at: CGPoint(x: tabStart + 4, y: area.midY), in: picture), message)
                XCTAssertTrue(try isTab(stickyNoteColor, at: CGPoint(x: area.maxX - 4, y: area.midY), in: picture), message)
            }
        }
    }

    // MARK: - Placing

    /// It is at the right edge at the height pressed, in its real size, with the tab at the edge and
    /// upright words on it, whichever way the page is turned and also in the saved file.
    func testFilmIsAtTheRightEdgeOnTurnedPages() throws {
        for rotation in [0, 90, 180, 270] {
            let (model, undoManager, file) = try open()
            let page = try XCTUnwrap(file.pdf.page(at: 0))
            page.rotation = rotation
            model.stickyNoteColor = .purple
            let point = CGPoint(x: 200, y: 300)
            try place("要点", at: point, on: page, model, undoManager)
            XCTAssertNil(model.editFailure)
            let pressed = point.applying(PageRedraw.shownSpace(of: page).inverted())
            for (state, document) in [("placed", file.pdf), ("saved", try saved(file.pdf))] {
                let message = "\(state), turned \(rotation)"
                let page = try XCTUnwrap(document.page(at: 0))
                XCTAssertEqual(try film(on: page).note, FilmStickyNote(text: "要点", stickyNoteColor: .purple, rotation: rotation), message)
                let area = try film(on: page).annotation.bounds.applying(PageRedraw.shownSpace(of: page).inverted())
                XCTAssertEqual(area.maxX, PageRedraw.shownSize(of: page).width, accuracy: 0.1, message)
                XCTAssertEqual(area.midY, pressed.y, accuracy: 0.1, message)
                XCTAssertEqual(area.width, 124.72, accuracy: 0.1, message)
                XCTAssertEqual(area.height, 28.35, accuracy: 0.1, message)
                let picture = try Picture(of: page)
                XCTAssertTrue(try isTab(.purple, at: CGPoint(x: area.maxX - 2, y: area.midY), in: picture), message)
                XCTAssertFalse(try isTab(.purple, at: CGPoint(x: area.minX + 2, y: area.midY), in: picture), message)
                let tab = area.divided(atDistance: area.width * FilmStickyNote.tabShare, from: .maxXEdge).slice
                let words = picture.darkBox(in: tab)
                XCTAssertFalse(words.isNull, message)
                XCTAssertTrue(tab.contains(words), message)
                XCTAssertEqual(words.midY, tab.midY, accuracy: 2, "\(message): the words are in the middle")
                XCTAssertGreaterThan(words.width, words.height * 1.5, "\(message): the words are upright")
            }
        }
    }

    /// A press with the tool puts it over the line pressed, or where a drag ends.
    func testPressWithTheToolPlacesIt() throws {
        let (model, undoManager, file) = try open()
        let page = try XCTUnwrap(file.pdf.page(at: 0))
        let view = PDFView(frame: CGRect(x: 0, y: 0, width: 600, height: 850))
        view.document = file.pdf
        view.layoutDocumentView()
        model.attach(view)
        for end in [CGPoint(x: 200, y: 400), CGPoint(x: 220, y: 480)] {
            model.annotationTool = .filmStickyNote
            let points = [CGPoint(x: 200, y: 400), end].map { point -> CGPoint in
                let rect = view.convert(CGRect(origin: point, size: .zero), from: page)
                return CGPoint(x: rect.minX, y: view.isFlipped ? rect.minY : view.bounds.height - rect.minY)
            }
            Fixtures.asOneStep(undoManager) { model.addDrawing(from: points) }
            let area = try XCTUnwrap(page.annotations.last).bounds
            XCTAssertEqual(area.midY, end.y, accuracy: 1)
            XCTAssertEqual(area.maxX, a4.maxX, accuracy: 0.1)
        }
        XCTAssertEqual(page.annotations.count, 2)
    }

    /// It stays inside the crop box, however near its edge the point is and however small it is.
    func testFilmStaysOnThePage() throws {
        let large = CGRect(x: 50, y: 60, width: 400, height: 500), small = CGRect(x: 50, y: 60, width: 40, height: 15)
        for crop in [large, small] {
            for rotation in [0, 90, 180, 270] {
                let (model, undoManager, file) = try open()
                let page = try XCTUnwrap(file.pdf.page(at: 0))
                page.setBounds(crop, for: .cropBox)
                page.rotation = rotation
                for point in [CGPoint(x: 0, y: 0), CGPoint(x: 900, y: 900), CGPoint(x: crop.minX, y: crop.maxY), CGPoint(x: crop.midX, y: crop.midY)] {
                    try place("端", at: point, on: page, model, undoManager)
                    XCTAssertTrue(crop.insetBy(dx: -0.01, dy: -0.01).contains(try film(on: page).annotation.bounds), "\(point) \(crop) \(rotation)")
                    undoManager.undo()
                    undoManager.undo()
                }
            }
        }
    }

    /// Placing is one undo step; the words may be left out. The note stays selected, to be moved.
    func testPlacingIsOneUndoStep() throws {
        let (model, undoManager, file) = try open()
        let page = try XCTUnwrap(file.pdf.page(at: 0))
        try place(at: CGPoint(x: 200, y: 300), on: page, model, undoManager)
        XCTAssertEqual(try film(on: page).note, FilmStickyNote(text: "", stickyNoteColor: .yellow, rotation: 0))
        XCTAssertEqual(model.annotationTool, .selectAnnotation)
        XCTAssertTrue(model.selectedAnnotation?.annotation === (try film(on: page).annotation))
        XCTAssertEqual(undoManager.undoActionName, String(localized: "Film Sticky Note"))
        undoManager.undo()
        XCTAssertTrue(page.annotations.isEmpty)
        XCTAssertNil(model.selectedAnnotation)
        XCTAssertFalse(undoManager.canUndo)
        undoManager.redo()
        _ = try film(on: page)
    }

    /// Viewing neither places nor changes one, Reviewing and Editing do, and a file that forbids
    /// comments says why, as for the other sticky notes.
    func testFilmIsForReviewingAndEditing() throws {
        XCTAssertEqual(AnnotationTool.filmStickyNote.category, .stickyNotes)
        for mode in [DocumentMode.reviewing, .editing] {
            let (model, undoManager, file) = try open()
            let page = try XCTUnwrap(file.pdf.page(at: 0))
            model.documentMode = mode
            try place(at: CGPoint(x: 200, y: 300), on: page, model, undoManager)
            XCTAssertTrue(model.canChange(try film(on: page).annotation))
            model.documentMode = .viewing
            XCTAssertFalse(model.canChange(try film(on: page).annotation))
            model.placeStickyNote(.filmStickyNote, on: page, from: CGPoint(x: 200, y: 500), to: CGPoint(x: 200, y: 500))
            XCTAssertEqual(page.annotations.count, 1)
            XCTAssertNil(model.editingComment)
        }
        let restricted = Fixtures.restrictedLikeTheTaxForm(Fixtures.document(pages: [{ _ in }], mediaBox: a4))
        let (refused, _) = Fixtures.model(for: restricted, mode: .reviewing)
        refused.placeStickyNote(.filmStickyNote, on: try XCTUnwrap(restricted.page(at: 0)), from: CGPoint(x: 200, y: 300), to: CGPoint(x: 200, y: 300))
        XCTAssertNotNil(refused.editFailure)
        XCTAssertNil(refused.editingComment)
    }

    // MARK: - Changing

    /// Saved twice and opened again it is one comment, whose words can be typed again and which can
    /// be moved into the text, recolored and deleted, each in one undo step.
    func testFilmCanBeChangedAfterSaving() throws {
        let (first, firstUndo, file) = try open()
        first.stickyNoteColor = .red
        try place("重要", at: CGPoint(x: 200, y: 300), on: try XCTUnwrap(file.pdf.page(at: 0)), first, firstUndo)
        let once = try XCTUnwrap(file.passwordProtection.savedData(of: file.pdf))
        let (model, undoManager, reopened) = try open(try XCTUnwrap(try open(once).2.pdf.dataRepresentation()))
        let page = try XCTUnwrap(reopened.pdf.page(at: 0))
        let old = try film(on: page), oldBounds = old.annotation.bounds
        XCTAssertEqual(old.note, FilmStickyNote(text: "重要", stickyNoteColor: .red, rotation: 0))
        XCTAssertEqual(model.comments.count, 1)
        let comment = try XCTUnwrap(model.comments.first)
        XCTAssertEqual(comment.contents, "重要")
        XCTAssertEqual(comment.kindName, String(localized: "Film Sticky Note"))
        XCTAssertEqual(comment.systemImage, AnnotationTool.filmStickyNote.systemImage)

        model.annotationTool = .selectAnnotation
        model.selectedAnnotation = PlacedAnnotation(annotation: old.annotation, page: page)
        Fixtures.asOneStep(undoManager) { model.setContents("確認", of: old.annotation) }
        XCTAssertEqual(undoManager.undoActionName, String(localized: "Edit Text"))
        XCTAssertTrue(model.selectedAnnotation?.annotation === (try film(on: page).annotation), "it stays selected")
        let moved = oldBounds.offsetBy(dx: -250, dy: 90)
        Fixtures.asOneStep(undoManager) { model.setBounds(moved, of: try! film(on: page).annotation) }
        Fixtures.asOneStep(undoManager) { model.setStickyNoteColor(.blue, of: try! film(on: page).annotation) }
        XCTAssertEqual(undoManager.undoActionName, String(localized: "Change Color"))

        // What was changed is what the next file has, drawn in the new place.
        let final = try saved(reopened.pdf), finalPage = try XCTUnwrap(final.page(at: 0))
        XCTAssertEqual(try film(on: finalPage).note, FilmStickyNote(text: "確認", stickyNoteColor: .blue, rotation: 0))
        XCTAssertEqual(try film(on: finalPage).annotation.bounds, moved)
        let picture = try Picture(of: finalPage)
        XCTAssertTrue(try isTab(.blue, at: CGPoint(x: moved.maxX - 2, y: moved.midY), in: picture))
        XCTAssertEqual(color(at: CGPoint(x: oldBounds.maxX - 2, y: oldBounds.midY), in: picture), [1, 1, 1])

        Fixtures.asOneStep(undoManager) { model.deleteComment(try! film(on: page).annotation) }
        XCTAssertTrue(page.annotations.isEmpty)
        undoManager.undo()
        XCTAssertEqual(try film(on: page).note.stickyNoteColor, .blue)
        undoManager.undo()
        XCTAssertEqual(try film(on: page).note.stickyNoteColor, .red)
        undoManager.undo()
        XCTAssertEqual(try film(on: page).annotation.bounds, oldBounds)
        undoManager.undo()
        XCTAssertFalse(undoManager.canUndo)
        XCTAssertTrue(try film(on: page).annotation === old.annotation)
        XCTAssertEqual(try film(on: page).note, old.note)
    }

    /// The general colors and a resize, which would take the look away, do nothing, and the same
    /// color or words are no undo step.
    func testNothingChangesWithoutAChange() throws {
        let (model, undoManager, file) = try open()
        let page = try XCTUnwrap(file.pdf.page(at: 0))
        try place("同じ", at: CGPoint(x: 200, y: 300), on: page, model, undoManager)
        let annotation = try film(on: page).annotation, revision = model.revision
        model.setContents("同じ", of: annotation)
        model.setStickyNoteColor(.yellow, of: annotation)
        model.setColor(.red, of: annotation)
        XCTAssertEqual(model.revision, revision)
        XCTAssertTrue(try film(on: page).annotation === annotation)
        XCTAssertTrue(ViewerModel.canMove(annotation))
        XCTAssertFalse(ViewerModel.canResize(annotation))
        XCTAssertFalse(ViewerModel.canRecolor(annotation))
    }

    /// Words too long for the tab stay on it and never run over the film; all of them stay in the file.
    func testLongWordsStayOnTheTab() throws {
        let long = String(repeating: "長い言葉を見出しに書く。", count: 10)
        let (model, undoManager, file) = try open()
        try place(long, at: CGPoint(x: 200, y: 300), on: try XCTUnwrap(file.pdf.page(at: 0)), model, undoManager)
        let final = try saved(file.pdf), page = try XCTUnwrap(final.page(at: 0))
        let (note, annotation) = try film(on: page)
        XCTAssertEqual(note.text, long)
        let area = annotation.bounds
        let (_, clear) = area.divided(atDistance: area.width * FilmStickyNote.tabShare, from: .maxXEdge)
        XCTAssertTrue(try Picture(of: page).darkBox(in: clear.insetBy(dx: 1.5, dy: 1.5)).isNull)
    }
}
