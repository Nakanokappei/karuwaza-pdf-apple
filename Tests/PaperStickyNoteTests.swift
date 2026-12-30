import PDFKit
import XCTest
@testable import KaruwazaPDF

/// The paper sticky note: placing it in a real size, its text on the paper, and changing it after
/// the file was saved and opened again (PaperStickyNote.swift).
@MainActor
final class PaperStickyNoteTests: XCTestCase {
    /// A4, which every size fits on.
    private let a4 = CGRect(x: 0, y: 0, width: 595, height: 842)
    private let samples = ["髙橋さんに確認\n3/14 まで", "Call back 😀 (a)\\b", "一行"]

    // MARK: - Helpers

    private func open(_ data: Data? = nil) throws -> (ViewerModel, UndoManager, PDFFileDocument) {
        let opened = try Fixtures.open(try data ?? XCTUnwrap(Fixtures.document(pages: [{ _ in }], mediaBox: a4).dataRepresentation()))
        opened.0.documentMode = .reviewing
        return opened
    }

    private func place(_ text: String, at point: CGPoint, on page: PDFPage, _ model: ViewerModel, _ undoManager: UndoManager) throws {
        Fixtures.asOneStep(undoManager) { model.placeStickyNote(.paperStickyNote, on: page, from: point, to: point) }
        let editing = try XCTUnwrap(model.editingComment, "the text is asked for at once")
        model.editingComment = nil
        guard !text.isEmpty else { return }
        Fixtures.asOneStep(undoManager) { model.setContents(text, of: editing.annotation) }
    }

    private func paper(on page: PDFPage) throws -> (note: PaperStickyNote, annotation: PDFAnnotation) {
        XCTAssertEqual(page.annotations.count, 1)
        let annotation = try XCTUnwrap(page.annotations.first)
        return (try XCTUnwrap(PaperStickyNote(of: annotation)), annotation)
    }

    private func saved(_ document: PDFDocument) throws -> PDFDocument {
        try XCTUnwrap(document.dataRepresentation().flatMap(PDFDocument.init(data:)))
    }

    /// Whether the page shows the paper's color at a point of the page as shown.
    private func assertPaper(_ color: StickyNoteColor, at point: CGPoint, in picture: Picture, _ message: String) throws {
        let start = ((picture.height - 1 - Int(point.y * Picture.scale)) * picture.width + Int(point.x * Picture.scale)) * 4
        let expected = try XCTUnwrap(color.cgColor(brightness: 1).components)
        for channel in 0..<3 {
            XCTAssertEqual(CGFloat(picture.pixels[start + channel]) / 255, expected[channel], accuracy: 0.1, "\(message) \(channel)")
        }
    }

    // MARK: - Placing

    /// Every size is the real one as the page is shown, whichever way the page is turned, and the
    /// paper is there in its color with upright text, also in the saved file.
    func testEverySizeIsRealAndUprightOnTurnedPages() throws {
        for (size, color) in zip(PaperStickyNote.Size.allCases, StickyNoteColor.allCases) {
            for rotation in [0, 90, 180, 270] {
                let (model, undoManager, file) = try open()
                let page = try XCTUnwrap(file.pdf.page(at: 0))
                page.rotation = rotation
                model.paperStickyNoteSize = size
                model.stickyNoteColor = color
                try place("L", at: CGPoint(x: 300, y: 400), on: page, model, undoManager)
                XCTAssertNil(model.editFailure)
                for (state, document) in [("placed", file.pdf), ("saved", try saved(file.pdf))] {
                    let message = "\(state) \(size) turned \(rotation)"
                    let page = try XCTUnwrap(document.page(at: 0))
                    let shown = try paper(on: page).annotation.bounds.applying(PageRedraw.shownSpace(of: page).inverted())
                    XCTAssertEqual(shown.width, size.points.width, accuracy: 0.1, message)
                    XCTAssertEqual(shown.height, size.points.height, accuracy: 0.1, message)
                    let picture = try Picture(of: page)
                    try assertPaper(color, at: CGPoint(x: shown.maxX - 3, y: shown.minY + 3), in: picture, message)
                    // The color itself has a channel under Picture's limit for ink, so the text is
                    // looked for as what is dark in every channel.
                    let ink = darkBox(in: picture)
                    XCTAssertFalse(ink.isNull, message)
                    XCTAssertTrue(shown.contains(ink), "\(message): \(ink) leaves \(shown)")
                    // From the top left, and an L has its foot at the bottom.
                    XCTAssertLessThan(ink.maxX, shown.minX + 25, message)
                    XCTAssertGreaterThan(ink.minY, shown.maxY - 30, message)
                    XCTAssertTrue(isDark(picture, ink, 0.1, 0.9), message)
                    XCTAssertTrue(isDark(picture, ink, 0.85, 0.05), message)
                    XCTAssertFalse(isDark(picture, ink, 0.85, 0.9), message)
                }
            }
        }
        XCTAssertEqual(PaperStickyNote.Size.mm76x76.points.width, 215.43, accuracy: 0.01)
    }

    /// The paper stays inside the crop box, and is no larger than a small page.
    func testPaperStaysOnThePage() throws {
        let (model, undoManager, file) = try open()
        let page = try XCTUnwrap(file.pdf.page(at: 0))
        let crop = CGRect(x: 50, y: 60, width: 400, height: 500)
        page.setBounds(crop, for: .cropBox)
        for corner in [CGPoint(x: 0, y: 0), CGPoint(x: 900, y: 900), CGPoint(x: 50, y: 560)] {
            XCTAssertTrue(crop.contains(model.paperStickyNoteArea(on: page, around: corner)), "\(corner)")
        }
        let small = CGRect(x: 50, y: 60, width: 100, height: 80)
        page.setBounds(small, for: .cropBox)
        try place("小さい", at: CGPoint(x: 100, y: 100), on: page, model, undoManager)
        XCTAssertEqual(try paper(on: page).annotation.bounds, small)
    }

    /// Viewing neither places nor changes one, and a file that forbids comments says why.
    func testPaperIsForReviewingAndEditing() throws {
        let (model, undoManager, file) = try open()
        let page = try XCTUnwrap(file.pdf.page(at: 0))
        model.documentMode = .viewing
        Fixtures.asOneStep(undoManager) { model.placeStickyNote(.paperStickyNote, on: page, from: CGPoint(x: 300, y: 400), to: CGPoint(x: 300, y: 400)) }
        XCTAssertTrue(page.annotations.isEmpty)
        XCTAssertNil(model.editingComment)
        model.documentMode = .reviewing
        try place("見るだけ", at: CGPoint(x: 300, y: 400), on: page, model, undoManager)
        model.documentMode = .viewing
        XCTAssertFalse(model.canChange(try paper(on: page).annotation))

        let restricted = Fixtures.restrictedLikeTheTaxForm(Fixtures.document(pages: [{ _ in }], mediaBox: a4))
        let (refused, _) = Fixtures.model(for: restricted, mode: .reviewing)
        refused.placeStickyNote(.paperStickyNote, on: try XCTUnwrap(restricted.page(at: 0)), from: CGPoint(x: 300, y: 400), to: CGPoint(x: 300, y: 400))
        XCTAssertNotNil(refused.editFailure)
        XCTAssertNil(refused.editingComment)
    }

    // MARK: - Changing

    /// Placed, saved twice and opened again: the same text, color and size, which can be typed
    /// again, moved, resized, recolored and deleted, each one undo step.
    func testPaperCanBeChangedAfterSaving() throws {
        for (sample, color) in zip(samples, [StickyNoteColor.pink, .green, .orange]) {
            let (model, undoManager, file) = try open()
            let page = try XCTUnwrap(file.pdf.page(at: 0))
            model.stickyNoteColor = color
            try place(sample, at: CGPoint(x: 300, y: 400), on: page, model, undoManager)
            let bounds = try paper(on: page).annotation.bounds
            undoManager.undo()
            XCTAssertEqual(try paper(on: page).note.text, "")
            undoManager.undo()
            XCTAssertTrue(page.annotations.isEmpty)
            XCTAssertFalse(undoManager.canUndo)
            undoManager.redo()
            undoManager.redo()

            let once = try XCTUnwrap(file.passwordProtection.savedData(of: file.pdf))
            let twice = try XCTUnwrap(try open(once).2.pdf.dataRepresentation())
            let (again, undoAgain, reopened) = try open(twice)
            let savedPage = try XCTUnwrap(reopened.pdf.page(at: 0))
            let (note, annotation) = try paper(on: savedPage)
            XCTAssertEqual(note, PaperStickyNote(text: sample, stickyNoteColor: color, rotation: 0))
            XCTAssertEqual(annotation.bounds.width, bounds.width, accuracy: 0.01)
            XCTAssertEqual(annotation.bounds.height, bounds.height, accuracy: 0.01)
            let comment = try XCTUnwrap(again.comments.first)
            XCTAssertEqual(again.comments.count, 1)
            XCTAssertEqual(comment.contents, sample)
            XCTAssertEqual(comment.kindName, String(localized: "Paper Sticky Note"))

            again.annotationTool = .selectAnnotation
            again.selectedAnnotation = PlacedAnnotation(annotation: annotation, page: savedPage)
            Fixtures.asOneStep(undoAgain) { again.setContents("打ち直した", of: annotation) }
            let retyped = try paper(on: savedPage)
            XCTAssertEqual(retyped.note, PaperStickyNote(text: "打ち直した", stickyNoteColor: color, rotation: 0))
            XCTAssertEqual(retyped.annotation.bounds, annotation.bounds)
            XCTAssertTrue(again.selectedAnnotation?.annotation === retyped.annotation)
            XCTAssertEqual(undoAgain.undoActionName, String(localized: "Edit Text"))
            Fixtures.asOneStep(undoAgain) { again.setBounds(bounds.offsetBy(dx: 30, dy: -20), of: retyped.annotation) }
            XCTAssertTrue(savedPage.annotations.first === retyped.annotation, "a move keeps the annotation")
            let larger = CGRect(x: 100, y: 100, width: 300, height: 120)
            Fixtures.asOneStep(undoAgain) { again.setBounds(larger, of: retyped.annotation) }
            Fixtures.asOneStep(undoAgain) { again.setStickyNoteColor(.blue, of: try! paper(on: savedPage).annotation) }

            // What was changed is what the next file has, drawn in the new place.
            let final = try XCTUnwrap(try saved(reopened.pdf).page(at: 0))
            XCTAssertEqual(try paper(on: final).note, PaperStickyNote(text: "打ち直した", stickyNoteColor: .blue, rotation: 0))
            XCTAssertEqual(try paper(on: final).annotation.bounds, larger)
            let picture = try Picture(of: final)
            try assertPaper(.blue, at: CGPoint(x: larger.maxX - 3, y: larger.minY + 3), in: picture, "final")
            XCTAssertTrue(larger.contains(darkBox(in: picture)))

            Fixtures.asOneStep(undoAgain) { again.deleteComment(try! paper(on: savedPage).annotation) }
            XCTAssertTrue(savedPage.annotations.isEmpty)
            for _ in 0..<5 { undoAgain.undo() }
            XCTAssertFalse(undoAgain.canUndo)
            XCTAssertTrue(savedPage.annotations.first === annotation)
            XCTAssertEqual(try paper(on: savedPage).note.text, sample)
            XCTAssertFalse(darkBox(in: try Picture(of: savedPage)).isNull, "the text is back on the paper")
        }
    }

    /// The same text or color is no undo step, and the general colors, which would take the paper's
    /// look away, do nothing.
    func testNothingChangesWithoutAChange() throws {
        let (model, undoManager, file) = try open()
        let page = try XCTUnwrap(file.pdf.page(at: 0))
        try place("同じ", at: CGPoint(x: 300, y: 400), on: page, model, undoManager)
        let annotation = try paper(on: page).annotation, revision = model.revision
        model.setContents("同じ", of: annotation)
        model.setStickyNoteColor(.yellow, of: annotation)
        model.setColor(.red, of: annotation)
        XCTAssertEqual(model.revision, revision)
        XCTAssertTrue(try paper(on: page).annotation === annotation)
    }

    /// Long text is written smaller, and what does not fit even then never leaves the paper; all of
    /// it stays in the file.
    func testLongTextStaysOnThePaper() throws {
        let long = String(repeating: "長い文章を小さな紙に書く。", count: 60)
        for size in PaperStickyNote.Size.allCases {
            let (model, undoManager, file) = try open()
            let page = try XCTUnwrap(file.pdf.page(at: 0))
            model.paperStickyNoteSize = size
            try place(long, at: CGPoint(x: 300, y: 400), on: page, model, undoManager)
            let final = try XCTUnwrap(try saved(file.pdf).page(at: 0))
            let (note, annotation) = try paper(on: final)
            XCTAssertEqual(note.text, long)
            let ink = darkBox(in: try Picture(of: final))
            XCTAssertTrue(annotation.bounds.contains(ink), "\(size)")
            XCTAssertGreaterThan(ink.height, annotation.bounds.height * 0.3, "\(size)")
        }
        // As small as a drag makes it, and smaller.
        for side in [8.0, 1.0] {
            XCTAssertNotNil(PaperStickyNote(text: long, stickyNoteColor: .pink, rotation: 90)
                .stamp(bounds: CGRect(x: 0, y: 0, width: side, height: side), color: .red))
        }
    }

    /// The look saved in the file has no gradient: PDFKit saves one broken, and Adobe Acrobat then
    /// shows the paper without its text.
    func testSavedLookHasNoGradient() throws {
        let (model, undoManager, file) = try open()
        try place("文字", at: CGPoint(x: 300, y: 400), on: try XCTUnwrap(file.pdf.page(at: 0)), model, undoManager)
        // The dictionaries belong to the document, so it is held to the end of the test.
        let final = try saved(file.pdf)
        defer { withExtendedLifetime(final) {} }
        let page = try XCTUnwrap(final.page(at: 0)?.pageRef?.dictionary)
        var annotations: CGPDFArrayRef?, annotation: CGPDFDictionaryRef?, looks: CGPDFDictionaryRef?
        var look: CGPDFStreamRef?, resources: CGPDFDictionaryRef?, found: CGPDFDictionaryRef?
        XCTAssertTrue(CGPDFDictionaryGetArray(page, "Annots", &annotations))
        XCTAssertTrue(CGPDFArrayGetDictionary(try XCTUnwrap(annotations), 0, &annotation))
        XCTAssertTrue(CGPDFDictionaryGetDictionary(try XCTUnwrap(annotation), "AP", &looks))
        XCTAssertTrue(CGPDFDictionaryGetStream(try XCTUnwrap(looks), "N", &look))
        let form = try XCTUnwrap(CGPDFStreamGetDictionary(try XCTUnwrap(look)))
        XCTAssertTrue(CGPDFDictionaryGetDictionary(form, "Resources", &resources))
        let used = try XCTUnwrap(resources)
        XCTAssertTrue(CGPDFDictionaryGetDictionary(used, "Font", &found), "the text is there as text")
        XCTAssertFalse(CGPDFDictionaryGetDictionary(used, "Shading", &found))
        XCTAssertFalse(CGPDFDictionaryGetDictionary(used, "Pattern", &found))
    }

    /// Another app's text box is not taken for a paper.
    func testOtherTextBoxesAreNotPapers() {
        let box = PDFAnnotation(bounds: CGRect(x: 0, y: 0, width: 50, height: 50), forType: .freeText, withProperties: nil)
        XCTAssertNil(PaperStickyNote(of: box))
        XCTAssertTrue(ViewerModel.canRecolor(box))
        XCTAssertEqual(CommentItem(annotation: box, pageIndex: 0).kindName, String(localized: "Text Box"))
    }

    // MARK: - Dark pixels

    /// Whether a pixel is dark in every channel, as the text is and no paper.
    private func isDark(_ picture: Picture, _ x: Int, _ y: Int) -> Bool {
        guard (0..<picture.width).contains(x), (0..<picture.height).contains(y) else { return false }
        let start = (y * picture.width + x) * 4
        return picture.pixels[start] < 110 && picture.pixels[start + 1] < 110 && picture.pixels[start + 2] < 110
    }

    private func isDark(_ picture: Picture, _ box: CGRect, _ x: CGFloat, _ y: CGFloat) -> Bool {
        isDark(picture, Int((box.minX + box.width * x) * Picture.scale),
               picture.height - 1 - Int((box.minY + box.height * y) * Picture.scale))
    }

    /// The box around everything dark, in points from the page's bottom left as shown.
    private func darkBox(in picture: Picture) -> CGRect {
        var left = Int.max, right = -1, top = Int.max, bottom = -1
        for y in 0..<picture.height {
            for x in 0..<picture.width where isDark(picture, x, y) {
                left = min(left, x); right = max(right, x); top = min(top, y); bottom = max(bottom, y)
            }
        }
        guard right >= 0 else { return .null }
        return CGRect(x: left, y: picture.height - 1 - bottom, width: right - left + 1, height: bottom - top + 1)
            .applying(CGAffineTransform(scaleX: 1 / Picture.scale, y: 1 / Picture.scale))
    }
}
