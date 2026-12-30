import PDFKit
import XCTest
@testable import KaruwazaPDF

/// Fit Text on One Line: the size the text gets, both ways of putting it on the page, and typing
/// it again (OneLineText.swift, FillInText.swift).
@MainActor
final class OneLineTextTests: XCTestCase {
    /// Japanese, Latin, both, and letters that reach far up or down or come from other fonts.
    private let samples = ["髙橋 花子", "Hanako Yamada", "東京都港区1-2-3 ABCビル", "gjpqy|()Å", "2026/12/27", "字", "i", "ファイル😀한글"]
    private let area = CGRect(x: 40, y: 60, width: 120, height: 30)

    // MARK: - Helpers

    /// Drags over the area with the tool and types the text.
    private func fill(_ typed: String, in area: CGRect, on page: PDFPage, _ model: ViewerModel, _ undoManager: UndoManager) {
        model.annotationTool = .oneLineText
        Fixtures.asOneStep(undoManager) {
            Fixtures.drag(over: area, on: page, model)
            model.finishOneLineText(typed)
        }
    }

    private func plainData() throws -> Data {
        try XCTUnwrap(Fixtures.document(pages: [{ _ in }]).dataRepresentation())
    }

    private func firstPage(_ document: PDFDocument) throws -> PDFPage {
        try XCTUnwrap(document.page(at: 0))
    }

    private func placedText(on page: PDFPage) throws -> (text: OneLineText, annotation: PDFAnnotation) {
        XCTAssertEqual(page.annotations.count, 1)
        let annotation = try XCTUnwrap(page.annotations.first)
        return (try XCTUnwrap(OneLineText(of: annotation)), annotation)
    }

    // MARK: - The size

    /// The size is the largest: the height sets it in a wide area, the width in a narrow one.
    func testSizeIsTheLargestThatFitsBothWays() throws {
        let kanji = try XCTUnwrap(OneLineText("漢字", rotation: 0))
        XCTAssertEqual(kanji.fontSize(fitting: CGSize(width: 1000, height: 20)), 20, accuracy: 0.8)
        XCTAssertEqual(kanji.fontSize(fitting: CGSize(width: 30, height: 1000)), 15, accuracy: 0.5)
        for sample in samples {
            let text = try XCTUnwrap(OneLineText(sample, rotation: 0))
            let high = text.fontSize(fitting: CGSize(width: 10_000, height: 30))
            XCTAssertEqual(text.fontSize(fitting: CGSize(width: 10_000, height: 60)), high * 2, accuracy: 0.01, sample)
            let narrow = text.fontSize(fitting: CGSize(width: 10, height: 10_000))
            XCTAssertEqual(text.fontSize(fitting: CGSize(width: 20, height: 10_000)), narrow * 2, accuracy: 0.01, sample)
            XCTAssertEqual(text.fontSize(fitting: CGSize(width: 10, height: 30)), min(high, narrow), accuracy: 0.01, sample)
        }
    }

    func testTypedTextBecomesOneLine() {
        XCTAssertNil(OneLineText(" \n　", rotation: 0))
        XCTAssertEqual(OneLineText(" 山田\r\n花子\n", rotation: 0)?.text, "山田  花子")
    }

    // MARK: - On the page

    /// However the page is turned, whatever is typed and whichever way it is put on the page, the
    /// text is upright and inside the area, also in the saved file.
    func testTextStaysInsideTheAreaAndUprightOnTurnedPages() throws {
        for (way, data) in [("annotation", try plainData()), ("page", RestrictedFixture.allowingContentChanges)] {
            for rotation in [0, 90, 180, 270] {
                // Wide and narrow as shown, so that either side sets the size.
                for area in [area, CGRect(x: 200, y: 20, width: 24, height: 150)] {
                    for sample in samples + ["L"] {
                        let (model, undoManager, file) = try Fixtures.open(data)
                        try firstPage(file.pdf).rotation = rotation
                        fill(sample, in: area, on: try firstPage(file.pdf), model, undoManager)
                        XCTAssertNil(model.editFailure)
                        let saved = try XCTUnwrap(file.pdf.dataRepresentation().flatMap(PDFDocument.init(data:)))
                        for (state, document) in [("placed", file.pdf), ("saved", saved)] {
                            let page = try firstPage(document)
                            let message = "\(way) \(state) turned \(rotation) \(area.size) \(sample)"
                            XCTAssertEqual(page.annotations.count, way == "page" ? 0 : 1, message)
                            try Picture.assertInkIsInside(area, on: page, message)
                            guard sample == "L" else { continue }
                            // An L has its stem on the left and its foot at the bottom.
                            let picture = try Picture(of: page)
                            let ink = picture.inkBox
                            // Reported above already.
                            guard !ink.isNull else { continue }
                            XCTAssertTrue(picture.isInk(in: ink, at: 0.05, 0.9), message)
                            XCTAssertTrue(picture.isInk(in: ink, at: 0.9, 0.04), message)
                            XCTAssertFalse(picture.isInk(in: ink, at: 0.9, 0.9), message)
                        }
                    }
                }
            }
        }
    }

    /// Nothing is asked for a tap, a drag off the page or outside Viewing, and an area running off
    /// the page ends at the crop box.
    func testAreaIsDraggedAndStaysOnThePage() throws {
        let document = Fixtures.document(pages: [{ _ in }])
        let page = try firstPage(document)
        page.setBounds(CGRect(x: 20, y: 20, width: 200, height: 100), for: .cropBox)
        let (model, undoManager) = Fixtures.model(for: document, mode: .viewing)
        model.annotationTool = .oneLineText
        model.fillIn(on: page, from: CGPoint(x: 50, y: 50), to: CGPoint(x: 51, y: 50))
        XCTAssertNil(model.fillInTextEntry)
        model.fillIn(on: page, from: CGPoint(x: 230, y: 130), to: CGPoint(x: 280, y: 180))
        XCTAssertNil(model.fillInTextEntry)
        fill("はみ出さない", in: CGRect(x: 150, y: 90, width: 140, height: 100), on: page, model, undoManager)
        XCTAssertEqual(try placedText(on: page).annotation.bounds, CGRect(x: 150, y: 90, width: 70, height: 30))
        XCTAssertEqual(model.annotationTool, .oneLineText, "the next blank can be filled in")

        // Leaving Viewing puts the tool and what was being typed away.
        Fixtures.drag(over: CGRect(x: 30, y: 30, width: 60, height: 30), on: page, model)
        XCTAssertNotNil(model.fillInTextEntry)
        model.choose(.editing)
        XCTAssertNil(model.fillInTextEntry)
        XCTAssertEqual(model.annotationTool, .selectText)
        fill("編集", in: area, on: page, model, undoManager)
        XCTAssertEqual(page.annotations.count, 1)
    }

    /// Cancelled or left empty, nothing is placed; pressed twice, the text is placed once.
    func testNothingIsPlacedWithoutTextAndOnlyOnceWithIt() throws {
        let (model, undoManager, file) = try Fixtures.open(try plainData())
        let page = try firstPage(file.pdf)
        fill("  ", in: area, on: page, model, undoManager)
        XCTAssertTrue(page.annotations.isEmpty)
        XCTAssertNotNil(model.fillInTextEntry, "the sheet stays open")
        model.fillInTextEntry = nil
        Fixtures.asOneStep(undoManager) { model.finishOneLineText("late") }
        XCTAssertTrue(page.annotations.isEmpty)
        fill("一度", in: area, on: page, model, undoManager)
        Fixtures.asOneStep(undoManager) { model.finishOneLineText("一度") }
        XCTAssertEqual(page.annotations.count, 1)
    }

    // MARK: - As an annotation

    /// Placed, saved twice, read back and typed again; moved, resized, recolored and deleted; each
    /// one undo step.
    func testPlacedTextCanBeTypedAgainAfterSaving() throws {
        for sample in samples + ["90 (a)\\b", "café €", "/Name", "D:20261227"] {
            let (model, undoManager, file) = try Fixtures.open(try plainData())
            let page = try firstPage(file.pdf)
            fill(sample, in: area, on: page, model, undoManager)
            let original = try placedText(on: page).annotation
            XCTAssertEqual(undoManager.undoActionName, String(localized: "Fit Text on One Line"))
            undoManager.undo()
            XCTAssertTrue(page.annotations.isEmpty)
            undoManager.redo()
            XCTAssertTrue(page.annotations.first === original)

            let once = try XCTUnwrap(file.passwordProtection.savedData(of: file.pdf))
            let twice = try XCTUnwrap(try Fixtures.open(once).2.pdf.dataRepresentation())
            let (again, undoAgain, reopened) = try Fixtures.open(twice)
            let savedPage = try firstPage(reopened.pdf)
            let placed = try placedText(on: savedPage)
            XCTAssertEqual(placed.text.text, sample)
            XCTAssertEqual(CommentItem(annotation: placed.annotation, pageIndex: 0).kindName,
                           String(localized: "Fit Text on One Line"))
            XCTAssertTrue(again.canChange(placed.annotation))
            XCTAssertFalse(undoAgain.canUndo)

            again.annotationTool = .selectAnnotation
            again.selectedAnnotation = PlacedAnnotation(annotation: placed.annotation, page: savedPage)
            Fixtures.asOneStep(undoAgain) {
                again.editFillInText(placed.text, of: placed.annotation)
                again.finishOneLineText("打ち直した長い文字")
            }
            let retyped = try placedText(on: savedPage)
            XCTAssertEqual(retyped.text.text, "打ち直した長い文字")
            XCTAssertEqual(retyped.annotation.bounds, area)
            XCTAssertTrue(again.selectedAnnotation?.annotation === retyped.annotation)
            try Picture.assertInkIsInside(area, on: savedPage, "typed again")

            Fixtures.asOneStep(undoAgain) { again.setBounds(area.offsetBy(dx: 20, dy: 10), of: retyped.annotation) }
            XCTAssertTrue(savedPage.annotations.first === retyped.annotation, "a move keeps the annotation")
            Fixtures.asOneStep(undoAgain) { again.setColor(.red, of: retyped.annotation) }
            Fixtures.asOneStep(undoAgain) { again.deleteComment(try! placedText(on: savedPage).annotation) }
            XCTAssertTrue(savedPage.annotations.isEmpty)
            for _ in 0..<4 { undoAgain.undo() }
            XCTAssertFalse(undoAgain.canUndo)
            XCTAssertTrue(savedPage.annotations.first === placed.annotation)
            XCTAssertEqual(try placedText(on: savedPage).text.text, sample)
        }
    }

    /// Unchanged text is no undo step.
    func testSavingTheSameTextChangesNothing() throws {
        let (model, undoManager, file) = try Fixtures.open(try plainData())
        let page = try firstPage(file.pdf)
        fill("山田", in: area, on: page, model, undoManager)
        let placed = try placedText(on: page)
        let revision = model.revision
        model.editFillInText(placed.text, of: placed.annotation)
        model.finishOneLineText("山田 ")
        XCTAssertNil(model.fillInTextEntry)
        XCTAssertEqual(model.revision, revision)
        XCTAssertTrue(page.annotations.first === placed.annotation)
    }

    /// Another size of the area gives the text the look it gets when it is placed there anew: not
    /// stretched, nor left at its old size.
    func testResizingSetsTheTextAnewInsteadOfStretchingIt() throws {
        for rotation in [0, 90] {
            let (model, undoManager, file) = try Fixtures.open(try plainData())
            let page = try firstPage(file.pdf)
            page.rotation = rotation
            fill("国国国国国国", in: area, on: page, model, undoManager)
            for bounds in [CGRect(x: 10, y: 60, width: 280, height: 30), CGRect(x: 40, y: 10, width: 120, height: 180),
                           CGRect(x: 40, y: 60, width: 20, height: 12)] {
                let message = "turned \(rotation), \(bounds.size)"
                Fixtures.asOneStep(undoManager) { model.setBounds(bounds, of: try! placedText(on: page).annotation) }
                XCTAssertEqual(try placedText(on: page).text.text, "国国国国国国")
                try Picture.assertInkIsInside(bounds, on: page, message)
                let (freshModel, freshUndo, freshFile) = try Fixtures.open(try plainData())
                let freshPage = try firstPage(freshFile.pdf)
                freshPage.rotation = rotation
                fill("国国国国国国", in: bounds, on: freshPage, freshModel, freshUndo)
                let resized = try Picture(of: page).inkBox, fresh = try Picture(of: freshPage).inkBox
                for (a, b) in [(resized.minX, fresh.minX), (resized.minY, fresh.minY),
                               (resized.width, fresh.width), (resized.height, fresh.height)] {
                    XCTAssertEqual(a, b, accuracy: 0.6, message)
                }
            }
        }
    }

    // MARK: - Into the page

    /// Where only the contents may be changed the text becomes part of the page, as text that can be
    /// found, with the file's protection kept; one step to undo.
    func testTextIsDrawnIntoThePageWhereOnlyContentsMayBeChanged() throws {
        let (model, undoManager, file) = try Fixtures.open(RestrictedFixture.allowingContentChanges)
        let original = try firstPage(file.pdf)
        fill("東京 Tokyo", in: area, on: original, model, undoManager)
        XCTAssertFalse(try firstPage(file.pdf) === original)
        let saved = try XCTUnwrap(file.passwordProtection.savedData(of: file.pdf).flatMap(PDFDocument.init(data:)))
        XCTAssertFalse(saved.allowsCommenting)
        let page = try firstPage(saved)
        XCTAssertTrue(page.annotations.isEmpty)
        XCTAssertEqual(page.string?.trimmingCharacters(in: .whitespacesAndNewlines), "東京 Tokyo")
        try Picture.assertInkIsInside(area, on: page, "saved")
        undoManager.undo()
        XCTAssertTrue(try firstPage(file.pdf) === original)
        XCTAssertFalse(undoManager.canUndo)
        undoManager.redo()
        try Picture.assertInkIsInside(area, on: try firstPage(file.pdf), "redone")
    }

    /// Where neither is allowed nothing is placed.
    func testNothingIsPlacedWhereBothAreForbidden() throws {
        let (model, undoManager, file) = try Fixtures.open(RestrictedFixture.allowingAssembly)
        let page = try firstPage(file.pdf)
        fill("山田", in: area, on: page, model, undoManager)
        XCTAssertTrue(try firstPage(file.pdf) === page)
        XCTAssertTrue(page.annotations.isEmpty)
        XCTAssertEqual(model.revision, 0)
    }

    /// The stamp's look holds letters with their font, not a picture of them.
    func testPlacedTextIsTextInTheFile() throws {
        let (model, undoManager, file) = try Fixtures.open(try plainData())
        fill("髙橋", in: area, on: try firstPage(file.pdf), model, undoManager)
        let data = try XCTUnwrap(file.pdf.dataRepresentation())
        let document = try XCTUnwrap(CGDataProvider(data: data as CFData).flatMap(CGPDFDocument.init))
        let page = try XCTUnwrap(document.page(at: 1)?.dictionary)
        var annotations: CGPDFArrayRef?, stamp: CGPDFDictionaryRef?, looks: CGPDFDictionaryRef?
        XCTAssertTrue(CGPDFDictionaryGetArray(page, "Annots", &annotations))
        XCTAssertTrue(CGPDFArrayGetDictionary(try XCTUnwrap(annotations), 0, &stamp))
        XCTAssertTrue(CGPDFDictionaryGetDictionary(try XCTUnwrap(stamp), "AP", &looks))
        var look: CGPDFStreamRef?, resources: CGPDFDictionaryRef?, fonts: CGPDFDictionaryRef?, pictures: CGPDFDictionaryRef?
        XCTAssertTrue(CGPDFDictionaryGetStream(try XCTUnwrap(looks), "N", &look))
        let lookDictionary = try XCTUnwrap(CGPDFStreamGetDictionary(try XCTUnwrap(look)))
        XCTAssertTrue(CGPDFDictionaryGetDictionary(lookDictionary, "Resources", &resources))
        XCTAssertTrue(CGPDFDictionaryGetDictionary(try XCTUnwrap(resources), "Font", &fonts))
        XCTAssertFalse(CGPDFDictionaryGetDictionary(try XCTUnwrap(resources), "XObject", &pictures))
    }
}

private extension ViewerModel {
    /// Finishes the sheet as its button does, with the text typed in it.
    func finishOneLineText(_ typed: String) {
        finishFillInText(OneLineText(typed, rotation: fillInTextEntry?.rotation ?? 0))
    }
}
