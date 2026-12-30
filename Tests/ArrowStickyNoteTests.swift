import PDFKit
import XCTest
@testable import KaruwazaPDF

/// The arrow sticky note: an arrow at a point, and in files of earlier versions a tab at the page's
/// edge that stays one pair with it, also after saving and opening again (ArrowStickyNote.swift).
@MainActor
final class ArrowStickyNoteTests: XCTestCase {
    private let a4 = CGRect(x: 0, y: 0, width: 595, height: 842)
    private typealias Part = (note: ArrowStickyNote, annotation: PDFAnnotation)

    // MARK: - Helpers

    private func open(_ data: Data? = nil) throws -> (ViewerModel, UndoManager, PDFFileDocument) {
        let opened = try Fixtures.open(try data ?? XCTUnwrap(Fixtures.document(pages: [{ _ in }], mediaBox: a4).dataRepresentation()))
        opened.0.documentMode = .reviewing
        return opened
    }

    private func place(_ text: String = "", at point: CGPoint, on page: PDFPage, _ model: ViewerModel, _ undoManager: UndoManager) throws {
        Fixtures.asOneStep(undoManager) { model.placeStickyNote(.arrowStickyNote, on: page, from: point, to: point) }
        let editing = try XCTUnwrap(model.editingComment, "the words are asked for at once")
        model.editingComment = nil
        guard !text.isEmpty else { return }
        Fixtures.asOneStep(undoManager) { model.setContents(text, of: editing.annotation) }
    }

    /// Puts a pair on the page as earlier versions did: the arrow at the point and the tab at the
    /// right edge at its height, both upright as the page is shown.
    private func placePair(_ text: String = "", at point: CGPoint, on page: PDFPage, _ model: ViewerModel, _ undoManager: UndoManager) throws {
        let arrow = model.newArrowStickyNote(on: page)
        let tab = ArrowStickyNote(part: .tab, pair: arrow.pair, rotation: arrow.rotation, look: arrow.look, text: text)
        let tabArea = ViewerModel.placeAtRightEdge(ofShownSize: ArrowStickyNote.Part.tab.size, in: page.bounds(for: .cropBox),
                                                   rotation: page.rotation, beside: point)
        let made = try [(tab, tabArea), (arrow, model.arrowStickyNoteArea(on: page, pointingAt: point))].map {
            try XCTUnwrap($0.0.stamp(bounds: $0.1, color: $0.0.annotationColor))
        }
        for part in made { model.document.keepAlive(part.holder) }
        Fixtures.asOneStep(undoManager) {
            model.apply(.add(made.map { PlacedAnnotation(annotation: $0.annotation, page: page) }), actionName: "Pair")
        }
    }

    private func parts(_ part: ArrowStickyNote.Part, on page: PDFPage) -> [Part] {
        page.annotations.compactMap { annotation in ArrowStickyNote(of: annotation).map { ($0, annotation) } }
            .filter { $0.0.part == part }
    }

    /// The only annotation on the page, an arrow.
    private func arrow(on page: PDFPage) throws -> Part {
        XCTAssertEqual(page.annotations.count, 1)
        return try XCTUnwrap(parts(.arrow, on: page).first)
    }

    /// The only pair on the page.
    private func pair(on page: PDFPage) throws -> (arrow: Part, tab: Part) {
        XCTAssertEqual(page.annotations.count, 2)
        return (try XCTUnwrap(parts(.arrow, on: page).first), try XCTUnwrap(parts(.tab, on: page).first))
    }

    private func saved(_ document: PDFDocument) throws -> PDFDocument {
        try XCTUnwrap(document.dataRepresentation().flatMap(PDFDocument.init(data:)))
    }

    private func shown(_ annotation: PDFAnnotation, on page: PDFPage) -> CGRect {
        annotation.bounds.applying(PageRedraw.shownSpace(of: page).inverted())
    }

    /// The color at a point of the page as shown, from 0 to 1.
    private func color(at point: CGPoint, in picture: Picture) -> [CGFloat] {
        let start = ((picture.height - 1 - Int(point.y * Picture.scale)) * picture.width + Int(point.x * Picture.scale)) * 4
        return (0..<3).map { CGFloat(picture.pixels[start + $0]) / 255 }
    }

    private func assertColor(_ expected: StickyNoteColor?, at point: CGPoint, in picture: Picture, _ message: String) throws {
        let components = try expected.map { try XCTUnwrap($0.cgColor(brightness: 1).components) } ?? [1, 1, 1]
        for (channel, value) in color(at: point, in: picture).enumerated() {
            XCTAssertEqual(value, components[channel], accuracy: 0.1, "\(message) \(channel)")
        }
    }

    // MARK: - Placing

    /// The arrow is all there is on the page, with its tip at the point, whichever way the page is
    /// turned, and it is drawn there, also in the saved file.
    func testOnlyAnArrowIsPlacedAlsoOnTurnedPages() throws {
        for rotation in [0, 90, 180, 270] {
            let (model, undoManager, file) = try open()
            let page = try XCTUnwrap(file.pdf.page(at: 0))
            page.rotation = rotation
            model.stickyNoteColor = .blue
            let point = CGPoint(x: 200, y: 300)
            try place("要点", at: point, on: page, model, undoManager)
            XCTAssertNil(model.editFailure)
            let tip = point.applying(PageRedraw.shownSpace(of: page).inverted())
            for (state, document) in [("placed", file.pdf), ("saved", try saved(file.pdf))] {
                let message = "\(state), turned \(rotation)"
                let page = try XCTUnwrap(document.page(at: 0)), placed = try arrow(on: page)
                XCTAssertEqual(placed.note.text, "要点", message)
                let arrow = shown(placed.annotation, on: page)
                XCTAssertEqual(arrow.minX, tip.x, accuracy: 0.1, message)
                XCTAssertEqual(arrow.midY, tip.y, accuracy: 0.1, message)
                XCTAssertEqual(arrow.width, ArrowStickyNote.Part.arrow.size.width, accuracy: 0.1, message)
                XCTAssertEqual(arrow.height, ArrowStickyNote.Part.arrow.size.height, accuracy: 0.1, message)
                let picture = try Picture(of: page)
                try assertColor(.blue, at: CGPoint(x: arrow.midX, y: arrow.midY), in: picture, message)
                // The point is on the left: beside the tip the paper shows, at the other end it does not.
                try assertColor(nil, at: CGPoint(x: arrow.minX + 1, y: arrow.maxY - 1.5), in: picture, message)
                try assertColor(.blue, at: CGPoint(x: arrow.maxX - 2, y: arrow.maxY - 2), in: picture, message)
            }
        }
    }

    /// The arrow stays inside the crop box, however near its edge the point is and however small it is.
    func testArrowStaysOnThePage() throws {
        for (crop, rotation) in [(CGRect(x: 50, y: 60, width: 400, height: 500), 0),
                                 (CGRect(x: 50, y: 60, width: 400, height: 500), 90), (CGRect(x: 50, y: 60, width: 15, height: 8), 270)] {
            let (model, _, file) = try open()
            let page = try XCTUnwrap(file.pdf.page(at: 0))
            page.setBounds(crop, for: .cropBox)
            page.rotation = rotation
            for point in [CGPoint(x: 0, y: 0), CGPoint(x: 900, y: 900), CGPoint(x: crop.minX, y: crop.maxY), CGPoint(x: crop.midX, y: crop.midY)] {
                let area = model.arrowStickyNoteArea(on: page, pointingAt: point)
                XCTAssertTrue(crop.insetBy(dx: -0.01, dy: -0.01).contains(area), "\(point) \(crop)")
            }
        }
    }

    /// Placing is one undo step, and so is writing the words, which may be left out.
    func testPlacingIsOneUndoStep() throws {
        let (model, undoManager, file) = try open()
        let page = try XCTUnwrap(file.pdf.page(at: 0))
        try place(at: CGPoint(x: 200, y: 300), on: page, model, undoManager)
        XCTAssertEqual(try arrow(on: page).note.text, "")
        XCTAssertTrue(model.selectedAnnotation?.annotation === (try arrow(on: page).annotation))
        XCTAssertEqual(undoManager.undoActionName, String(localized: "Arrow Sticky Note"))
        undoManager.undo()
        XCTAssertTrue(page.annotations.isEmpty)
        XCTAssertNil(model.selectedAnnotation)
        XCTAssertFalse(undoManager.canUndo)
        undoManager.redo()
        _ = try arrow(on: page)
    }

    /// Viewing neither places nor changes one, and a file that forbids comments says why.
    func testArrowIsForReviewingAndEditing() throws {
        let (model, undoManager, file) = try open()
        let page = try XCTUnwrap(file.pdf.page(at: 0))
        try place(at: CGPoint(x: 200, y: 300), on: page, model, undoManager)
        model.documentMode = .viewing
        XCTAssertFalse(model.canChange(try arrow(on: page).annotation))
        model.placeStickyNote(.arrowStickyNote, on: page, from: CGPoint(x: 200, y: 500), to: CGPoint(x: 200, y: 500))
        XCTAssertEqual(page.annotations.count, 1)

        let restricted = Fixtures.restrictedLikeTheTaxForm(Fixtures.document(pages: [{ _ in }], mediaBox: a4))
        let (refused, _) = Fixtures.model(for: restricted, mode: .reviewing)
        refused.placeStickyNote(.arrowStickyNote, on: try XCTUnwrap(restricted.page(at: 0)), from: CGPoint(x: 200, y: 300), to: CGPoint(x: 200, y: 300))
        XCTAssertNotNil(refused.editFailure)
        XCTAssertNil(refused.editingComment)
    }

    // MARK: - Several on a page

    /// A tab moved onto another is put beside it.
    func testTabsDoNotOverlap() throws {
        for rotation in [0, 90] {
            let (model, undoManager, file) = try open()
            let page = try XCTUnwrap(file.pdf.page(at: 0))
            page.rotation = rotation
            for x in 1...4 { try placePair(at: CGPoint(x: 100 * CGFloat(x), y: 100 * CGFloat(x) + 200), on: page, model, undoManager) }
            let moved = parts(.tab, on: page)[0].annotation, other = parts(.tab, on: page)[2].annotation
            Fixtures.asOneStep(undoManager) { model.setBounds(other.bounds, of: moved) }
            let tabs = parts(.tab, on: page).map(\.annotation.bounds)
            XCTAssertEqual(tabs.count, 4)
            for (index, tab) in tabs.enumerated() {
                XCTAssertTrue(a4.insetBy(dx: -0.01, dy: -0.01).contains(tab), "\(rotation)")
                XCTAssertFalse(tabs[..<index].contains { $0.intersects(tab) }, "\(rotation) \(tab)")
            }
        }
    }

    /// On an edge with no room left a tab still goes on the page.
    func testFullEdge() throws {
        let box = CGRect(x: 0, y: 0, width: 200, height: 50)
        let tab = CGRect(x: 120, y: 10, width: 80, height: 22)
        let place = ArrowStickyNote.clearPlace(for: tab, in: box, rotation: 0,
                                               clearOf: [CGRect(x: 120, y: 0, width: 80, height: 22), CGRect(x: 120, y: 26, width: 80, height: 22)])
        XCTAssertEqual(place, tab)
    }

    /// Every arrow gets the color and pattern picked, however many there are, and the patterns are
    /// drawn differently.
    func testArrowsGetThePickedLook() throws {
        let (model, undoManager, file) = try open()
        let page = try XCTUnwrap(file.pdf.page(at: 0))
        model.stickyNoteColor = .green
        for (index, pattern) in ArrowStickyNote.Pattern.allCases.enumerated() {
            model.arrowStickyNotePattern = pattern
            for x in [100, 300] { try place(at: CGPoint(x: CGFloat(x), y: 100 + 40 * CGFloat(index)), on: page, model, undoManager) }
        }
        XCTAssertEqual(parts(.arrow, on: page).map(\.note.look), ArrowStickyNote.Pattern.allCases.flatMap {
            Array(repeating: .init(stickyNoteColor: .green, pattern: $0), count: 2)
        })
        let picture = try Picture(of: try XCTUnwrap(try saved(file.pdf).page(at: 0)))
        let arrows = parts(.arrow, on: page).filter { $0.annotation.bounds.minX < 200 }
        let drawn = arrows.map { arrow -> [[CGFloat]] in
            let area = arrow.annotation.bounds
            return stride(from: 8, to: 21, by: 0.5).flatMap { x in
                stride(from: 2, to: 9, by: 0.5).map { color(at: CGPoint(x: area.minX + x, y: area.minY + $0), in: picture) }
            }
        }
        XCTAssertEqual(drawn.count, 4)
        for first in 0..<drawn.count {
            for second in 0..<first {
                let different = zip(drawn[first], drawn[second]).filter { abs($0[0] - $1[0]) > 0.15 }.count
                XCTAssertGreaterThan(different, drawn[first].count / 10, "\(arrows[first].note.look.pattern) \(arrows[second].note.look.pattern)")
            }
        }
    }

    // MARK: - Changing

    /// An arrow moves anywhere, and is recolored, rewritten and deleted, each in one undo step.
    func testArrowIsChangedAfterSaving() throws {
        let (first, firstUndo, file) = try open()
        try place("重要", at: CGPoint(x: 200, y: 300), on: try XCTUnwrap(file.pdf.page(at: 0)), first, firstUndo)
        let (model, undoManager, reopened) = try open(try XCTUnwrap(file.pdf.dataRepresentation()))
        let page = try XCTUnwrap(reopened.pdf.page(at: 0)), old = try arrow(on: page)
        XCTAssertEqual(model.comments.map(\.contents), ["重要"])
        let place = old.annotation.bounds.offsetBy(dx: -60, dy: 90)
        XCTAssertEqual(model.allowedMove(CGSize(width: 30, height: 20), of: PlacedAnnotation(annotation: old.annotation, page: page)),
                       CGSize(width: 30, height: 20))
        Fixtures.asOneStep(undoManager) { model.setBounds(place, of: old.annotation) }
        Fixtures.asOneStep(undoManager) { model.setStickyNoteColor(.purple, of: try! arrow(on: page).annotation) }
        Fixtures.asOneStep(undoManager) { model.setContents("確認", of: try! arrow(on: page).annotation) }
        let final = try arrow(on: try XCTUnwrap(try saved(reopened.pdf).page(at: 0)))
        XCTAssertEqual(final.annotation.bounds.origin.x, place.origin.x, accuracy: 0.1)
        XCTAssertEqual(final.annotation.bounds.origin.y, place.origin.y, accuracy: 0.1)
        XCTAssertEqual(final.note.stickyNoteColor, .purple)
        XCTAssertEqual(final.note.text, "確認")
        Fixtures.asOneStep(undoManager) { model.deleteComment(try! arrow(on: page).annotation) }
        XCTAssertTrue(page.annotations.isEmpty)
        for _ in 0..<4 { undoManager.undo() }
        XCTAssertFalse(undoManager.canUndo)
        XCTAssertEqual(try arrow(on: page).note, old.note)
    }

    // MARK: - Pairs of earlier versions

    /// Saved twice and opened again they are still a pair: one comment, whose words can be typed
    /// again and which moves, changes its look and is deleted as one, each in one undo step.
    func testPairStaysAPairAfterSaving() throws {
        let (first, firstUndo, file) = try open()
        first.stickyNoteColor = .pink
        first.arrowStickyNotePattern = .stripes
        try placePair("重要", at: CGPoint(x: 200, y: 300), on: try XCTUnwrap(file.pdf.page(at: 0)), first, firstUndo)
        let once = try XCTUnwrap(file.passwordProtection.savedData(of: file.pdf))
        let (model, undoManager, reopened) = try open(try XCTUnwrap(try open(once).2.pdf.dataRepresentation()))
        let page = try XCTUnwrap(reopened.pdf.page(at: 0))
        let old = try pair(on: page)
        XCTAssertEqual(old.arrow.note.pair, old.tab.note.pair)
        XCTAssertEqual(old.tab.note.look, .init(stickyNoteColor: .pink, pattern: .stripes))
        XCTAssertTrue(ArrowStickyNote.arrow(ofTab: old.tab.annotation) === old.arrow.annotation)
        XCTAssertTrue(ArrowStickyNote.tab(ofArrow: old.arrow.annotation) === old.tab.annotation)

        XCTAssertEqual(model.comments.count, 1)
        let comment = try XCTUnwrap(model.comments.first)
        XCTAssertEqual(comment.contents, "重要")
        XCTAssertEqual(comment.kindName, String(localized: "Arrow Sticky Note"))

        // The words are the tab's, also when edited from the arrow.
        Fixtures.asOneStep(undoManager) { model.setContents("確認", of: CommentEditing(annotation: old.arrow.annotation).annotation) }
        XCTAssertEqual(try pair(on: page).tab.note.text, "確認")
        XCTAssertEqual(try pair(on: page).arrow.note.text, "")

        // The arrow moves alone and anywhere, the tab alone and along the edge only.
        let arrowPlace = old.arrow.annotation.bounds.offsetBy(dx: 40, dy: 60), tabPlace = old.tab.annotation.bounds
        Fixtures.asOneStep(undoManager) { model.setBounds(arrowPlace, of: old.arrow.annotation) }
        Fixtures.asOneStep(undoManager) { model.setBounds(tabPlace.offsetBy(dx: -100, dy: 80), of: try! pair(on: page).tab.annotation) }
        XCTAssertEqual(try pair(on: page).arrow.annotation.bounds, arrowPlace)
        XCTAssertEqual(try pair(on: page).tab.annotation.bounds.minX, tabPlace.minX, accuracy: 0.01)
        XCTAssertEqual(try pair(on: page).tab.annotation.bounds.minY, tabPlace.minY + 80, accuracy: 0.01)

        let look = ArrowStickyNote.Look(stickyNoteColor: .orange, pattern: .grid)
        model.selectedAnnotation = PlacedAnnotation(annotation: try pair(on: page).tab.annotation, page: page)
        Fixtures.asOneStep(undoManager) {
            model.setStickyNoteColor(look.stickyNoteColor, of: try! pair(on: page).tab.annotation)
            model.setLook(look, ofPairOf: try! pair(on: page).tab.annotation)
        }
        XCTAssertTrue(model.selectedAnnotation?.annotation === (try pair(on: page).tab.annotation), "it stays selected")
        let final = try pair(on: try XCTUnwrap(try saved(reopened.pdf).page(at: 0)))
        XCTAssertEqual(final.arrow.note.look, look)
        XCTAssertEqual(final.tab.note.look, look)
        XCTAssertEqual(final.tab.note.text, "確認")

        // Deleting either part deletes both.
        for part in [ArrowStickyNote.Part.arrow, .tab] {
            Fixtures.asOneStep(undoManager) { model.deleteComment(parts(part, on: page)[0].annotation) }
            XCTAssertTrue(page.annotations.isEmpty, "\(part)")
            XCTAssertTrue(model.comments.isEmpty)
            undoManager.undo()
            _ = try pair(on: page)
        }
        for _ in 0..<4 { undoManager.undo() }
        XCTAssertFalse(undoManager.canUndo)
        XCTAssertEqual(try pair(on: page).tab.note, old.tab.note)
        XCTAssertEqual(try pair(on: page).arrow.annotation.bounds, old.arrow.annotation.bounds)
    }

    /// A tab keeps to the edge it was put on when the page is turned afterwards.
    func testTabKeepsItsEdgeWhenThePageIsTurned() throws {
        let (model, undoManager, file) = try open()
        let page = try XCTUnwrap(file.pdf.page(at: 0))
        try placePair(at: CGPoint(x: 200, y: 300), on: page, model, undoManager)
        page.rotation = 90
        let tab = try pair(on: page).tab.annotation, old = tab.bounds
        let placed = PlacedAnnotation(annotation: tab, page: page)
        XCTAssertEqual(model.allowedMove(CGSize(width: 30, height: 20), of: placed), CGSize(width: 30, height: 0))
        Fixtures.asOneStep(undoManager) { model.setBounds(old.offsetBy(dx: -50, dy: 40), of: tab) }
        XCTAssertEqual(tab.bounds.minX, old.minX, accuracy: 0.01)
        XCTAssertEqual(tab.bounds.minY, old.minY + 40, accuracy: 0.01)
        page.rotation = 0
        XCTAssertEqual(model.allowedMove(CGSize(width: 30, height: 20), of: placed), CGSize(width: 0, height: 20))
        XCTAssertEqual(model.allowedMove(CGSize(width: 30, height: 20),
                                         of: PlacedAnnotation(annotation: try pair(on: page).arrow.annotation, page: page)),
                       CGSize(width: 30, height: 20))
    }

    /// The general colors and a resize, which would take the look away, do nothing, and the same
    /// look or words are no undo step.
    func testNothingChangesWithoutAChange() throws {
        let (model, undoManager, file) = try open()
        let page = try XCTUnwrap(file.pdf.page(at: 0))
        try placePair("同じ", at: CGPoint(x: 200, y: 300), on: page, model, undoManager)
        let (arrow, tab) = try pair(on: page), revision = model.revision
        model.setLook(tab.note.look, ofPairOf: tab.annotation)
        model.setContents("同じ", of: tab.annotation)
        for part in [arrow.annotation, tab.annotation] {
            model.setColor(.red, of: part)
            XCTAssertFalse(ViewerModel.canResize(part))
            XCTAssertTrue(ViewerModel.canMove(part))
        }
        XCTAssertEqual(model.revision, revision)
    }

    // MARK: - From the tab to the arrow

    /// Pressing the tab goes to the arrow, on the page view and from the comment list, also in
    /// Viewing; a tool that is picked keeps its presses.
    func testTabGoesToItsArrow() throws {
        let (model, undoManager, file) = try open(try XCTUnwrap(
            Fixtures.document(pages: Array(repeating: { _ in }, count: 3), mediaBox: a4).dataRepresentation()))
        let page = try XCTUnwrap(file.pdf.page(at: 1))
        let view = PDFView(frame: CGRect(x: 0, y: 0, width: 300, height: 300))
        view.displayMode = .singlePageContinuous
        view.document = file.pdf
        view.scaleFactor = 2
        view.layoutDocumentView()
        model.attach(view)
        try placePair(at: CGPoint(x: 40, y: 100), on: page, model, undoManager)
        let (arrow, tab) = try pair(on: page)
        // Far from its arrow, so that both are never in sight.
        Fixtures.asOneStep(undoManager) { model.setBounds(tab.annotation.bounds.offsetBy(dx: 0, dy: 600), of: tab.annotation) }
        for mode in [DocumentMode.reviewing, .viewing] {
            model.documentMode = mode
            model.annotationTool = .selectText
            for useList in [false, true] {
                model.go(view, toShow: tab.annotation.bounds, on: page)
                let point = view.convert(CGPoint(x: tab.annotation.bounds.midX, y: tab.annotation.bounds.midY), from: page)
                XCTAssertFalse(model.isInView(try XCTUnwrap(model.viewRect(of: arrow.annotation.bounds, on: page))))
                XCTAssertTrue(model.pressableTab(at: point, in: view) === tab.annotation, mode.rawValue)
                if useList {
                    model.go(to: try XCTUnwrap(model.comments.first))
                } else {
                    model.goToArrow(ofTab: tab.annotation)
                    XCTAssertTrue(model.arrowGoneTo?.annotation === arrow.annotation)
                }
                XCTAssertTrue(view.bounds.contains(try XCTUnwrap(model.viewRect(of: arrow.annotation.bounds, on: page))),
                              "\(mode) list \(useList)")
                let tip = view.convert(CGPoint(x: arrow.annotation.bounds.midX, y: arrow.annotation.bounds.midY), from: page)
                XCTAssertNil(model.pressableTab(at: tip, in: view), "the arrow itself is no button")
            }
        }
        model.documentMode = .reviewing
        model.annotationTool = .selectAnnotation
        model.go(view, toShow: tab.annotation.bounds, on: page)
        let point = view.convert(CGPoint(x: tab.annotation.bounds.midX, y: tab.annotation.bounds.midY), from: page)
        XCTAssertNil(model.pressableTab(at: point, in: view))
    }

    // MARK: - Files changed elsewhere

    /// One part left by another app is a comment of its own that can be moved, recolored, written on
    /// and deleted, and a broken or foreign note is not taken for one.
    func testPartLeftAlone() throws {
        for part in [ArrowStickyNote.Part.arrow, .tab] {
            let (first, firstUndo, file) = try open()
            let firstPage = try XCTUnwrap(file.pdf.page(at: 0))
            try placePair("残り", at: CGPoint(x: 200, y: 300), on: firstPage, first, firstUndo)
            firstPage.removeAnnotation(parts(part == .arrow ? .tab : .arrow, on: firstPage)[0].annotation)
            let (model, undoManager, reopened) = try open(try XCTUnwrap(file.pdf.dataRepresentation()))
            let page = try XCTUnwrap(reopened.pdf.page(at: 0))
            let alone = try XCTUnwrap(page.annotations.first)
            XCTAssertNil(ArrowStickyNote.partner(of: alone))
            XCTAssertEqual(model.comments.count, 1, "\(part)")
            model.go(to: try XCTUnwrap(model.comments.first))
            model.goToArrow(ofTab: alone)
            XCTAssertNil(model.arrowGoneTo)
            Fixtures.asOneStep(undoManager) { model.setContents("ひとつ", of: CommentEditing(annotation: alone).annotation) }
            Fixtures.asOneStep(undoManager) { model.setLook(.init(stickyNoteColor: .green, pattern: .grid), ofPairOf: parts(part, on: page)[0].annotation) }
            let changed = parts(part, on: page)[0]
            XCTAssertEqual(changed.note.text, "ひとつ")
            XCTAssertEqual(changed.note.look.pattern, .grid)
            Fixtures.asOneStep(undoManager) { model.setBounds(changed.annotation.bounds.offsetBy(dx: 0, dy: 30), of: changed.annotation) }
            Fixtures.asOneStep(undoManager) { model.deleteComment(changed.annotation) }
            XCTAssertTrue(page.annotations.isEmpty)
        }
        let box = PDFAnnotation(bounds: CGRect(x: 0, y: 0, width: 50, height: 50), forType: .freeText, withProperties: nil)
        for value in ["", "tab", "tab A x Yellow Dots", "tab A 0 Gold Dots", "stem A 0 Yellow Dots"] {
            box.setValue(value, forAnnotationKey: ArrowStickyNote.markerKey)
            XCTAssertNil(ArrowStickyNote(of: box), value)
        }
    }

    /// Two pages with a pair of the same name, as a duplicated page has, do not mix them up.
    func testCopiedPageHasItsOwnPair() throws {
        let (model, undoManager, file) = try open()
        let page = try XCTUnwrap(file.pdf.page(at: 0))
        try placePair("写し", at: CGPoint(x: 200, y: 300), on: page, model, undoManager)
        file.pdf.insert(try XCTUnwrap(page.copy() as? PDFPage), at: 1)
        let copy = try XCTUnwrap(file.pdf.page(at: 1))
        XCTAssertEqual(model.comments.count, 2)
        Fixtures.asOneStep(undoManager) { model.deleteComment(parts(.tab, on: copy)[0].annotation) }
        XCTAssertTrue(copy.annotations.isEmpty)
        _ = try pair(on: page)
    }
}
