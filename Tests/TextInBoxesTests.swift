import PDFKit
import XCTest
@testable import KaruwazaPDF

/// Fit Text in Boxes: which characters go in which box, the size they get, both ways of putting
/// them on the page, and typing them again (TextInBoxes.swift, FillInText.swift).
@MainActor
final class TextInBoxesTests: XCTestCase {
    private let area = CGRect(x: 40, y: 60, width: 210, height: 30)

    // MARK: - Helpers

    private func boxed(_ typed: String, _ boxCount: Int, _ alignment: TextInBoxes.Alignment = .left,
                       leavesOutHyphens: Bool = true, rotation: Int = 0) -> TextInBoxes? {
        TextInBoxes(typed, boxCount: boxCount, alignment: alignment, leavesOutHyphens: leavesOutHyphens, rotation: rotation)
    }

    /// Drags over the area with the tool and finishes the sheet as its button does.
    private func fill(_ typed: String, _ boxCount: Int, _ alignment: TextInBoxes.Alignment = .left, in area: CGRect,
                      on page: PDFPage, _ model: ViewerModel, _ undoManager: UndoManager) {
        model.annotationTool = .textInBoxes
        Fixtures.asOneStep(undoManager) {
            Fixtures.drag(over: area, on: page, model)
            finish(typed, boxCount, alignment, model)
        }
    }

    private func finish(_ typed: String, _ boxCount: Int, _ alignment: TextInBoxes.Alignment, _ model: ViewerModel) {
        model.finishFillInText(boxed(typed, boxCount, alignment, rotation: model.fillInTextEntry?.rotation ?? 0))
    }

    private func plainData() throws -> Data {
        try XCTUnwrap(Fixtures.document(pages: [{ _ in }]).dataRepresentation())
    }

    private func firstPage(_ document: PDFDocument) throws -> PDFPage {
        try XCTUnwrap(document.page(at: 0))
    }

    private func placedText(on page: PDFPage) throws -> (text: TextInBoxes, annotation: PDFAnnotation) {
        XCTAssertEqual(page.annotations.count, 1)
        let annotation = try XCTUnwrap(page.annotations.first)
        return (try XCTUnwrap(TextInBoxes(of: annotation)), annotation)
    }

    /// Checks that exactly the boxes in `filled` have ink, each in its middle. The characters used
    /// must be ones whose ink is in the middle of their own width, such as 国 and 0.
    private func assertBoxes(_ filled: Set<Int>, of boxCount: Int, in area: CGRect, on page: PDFPage, _ message: String) throws {
        let picture = try Picture(of: page)
        let shown = area.applying(PageRedraw.shownSpace(of: page).inverted())
        let width = shown.width / CGFloat(boxCount)
        for index in 0..<boxCount {
            let box = CGRect(x: shown.minX + width * CGFloat(index), y: shown.minY, width: width, height: shown.height)
            let ink = picture.inkBox(in: box)
            XCTAssertEqual(!ink.isNull, filled.contains(index), "\(message): box \(index)")
            guard !ink.isNull else { continue }
            XCTAssertEqual(ink.midX, box.midX, accuracy: 0.8, "\(message): box \(index) across")
            XCTAssertEqual(ink.midY, box.midY, accuracy: box.height * 0.06 + 0.6, "\(message): box \(index) up")
        }
    }

    // MARK: - What is typed

    /// A number loses its hyphens, whichever kind the keyboard gave; other text keeps them.
    func testHyphensAreLeftOutOfNumbersOnly() {
        func characters(_ typed: String, _ leavesOut: Bool = true) -> String {
            String(TextInBoxes.characters(in: typed, leavingOutHyphens: leavesOut))
        }
        for hyphen in "-‐‑‒–—―−﹣－ーｰ" {
            XCTAssertEqual(characters("123\(hyphen)4567"), "1234567", "U+\(String(hyphen.unicodeScalars.first!.value, radix: 16))")
        }
        XCTAssertEqual(characters("03-1234-5678"), "0312345678")
        XCTAssertEqual(characters(" １２３ー４５６７ "), "１２３４５６７")
        for kept in ["スーパー", "ｽｰﾊﾟｰ", "ー", "-500", "123-", "1--2", "港区1-2-3", "A-1", "一ー二", "2 - 3", "1234567"] {
            XCTAssertEqual(characters(kept), kept)
        }
        XCTAssertEqual(characters("123-4567", false), "123-4567")
    }

    /// A box takes a character as it is seen, however many code points it is made of.
    func testCharactersAreCountedAsSeen() {
        for (typed, count) in [("か\u{3099}き\u{3099}", 2), ("がぎ", 2), ("葛\u{E0100}城", 2), ("𠮷野家", 3), ("e\u{301}", 1), ("👨‍👩‍👧", 1),
                               ("ｶﾞ", 1), ("カ゛", 2)] {
            XCTAssertEqual(TextInBoxes.characters(in: typed, leavingOutHyphens: true).count, count, typed)
            XCTAssertNotNil(boxed(typed, count))
            XCTAssertNil(boxed(typed, count - 1), typed)
        }
    }

    /// Plain spaces around the text go; a full-width space is an empty box wherever it is.
    func testSpacesAndLines() {
        XCTAssertEqual(boxed(" 山田\r\n花子\n", 9)?.characters, Array("山田 花子"))
        XCTAssertEqual(boxed("　山田　", 4)?.characters, Array("　山田　"))
        XCTAssertNil(boxed(" 　\n", 9))
        XCTAssertNil(boxed("", 9))
    }

    func testBoxCountIsReadFromWhatIsTyped() {
        for (typed, count) in [("7", 7), ("７", 7), (" １２ ", 12), ("", nil), ("0", nil), ("-3", nil), ("七", nil), ("1.5", nil)] {
            XCTAssertEqual(TextInBoxes.boxCount(typed: typed), count, typed)
        }
    }

    // MARK: - The size

    /// One size for all: the height of the area sets it for wide boxes, the width of a box for
    /// narrow ones, and the widest character for the narrower ones beside it.
    func testOneSizeFitsTheBoxes() throws {
        let kanji = try XCTUnwrap(boxed("国国", 4))
        XCTAssertEqual(kanji.fontSize(fitting: CGSize(width: 1000, height: 20)), 14.4, accuracy: 0.6)
        XCTAssertEqual(kanji.fontSize(fitting: CGSize(width: 80, height: 1000)), 18, accuracy: 0.5)
        let narrow = CGSize(width: 40, height: 30)
        let digits = try XCTUnwrap(boxed("11", 4)), mixed = try XCTUnwrap(boxed("1国", 4))
        XCTAssertGreaterThan(digits.fontSize(fitting: narrow), kanji.fontSize(fitting: narrow))
        XCTAssertEqual(mixed.fontSize(fitting: narrow), kanji.fontSize(fitting: narrow), accuracy: 0.01)
        // An empty box is no reason for smaller characters.
        XCTAssertEqual(try XCTUnwrap(boxed("1　1", 4)).fontSize(fitting: narrow), digits.fontSize(fitting: narrow), accuracy: 0.01)
    }

    // MARK: - On the page

    /// From the left, from the right and with an empty box, however the page is turned and
    /// whichever way it is put on the page, each character is in the middle of its box, also in
    /// the saved file.
    func testCharactersAreInTheMiddleOfTheirBoxesOnTurnedPages() throws {
        for (way, data) in [("annotation", try plainData()), ("page", RestrictedFixture.allowingContentChanges)] {
            for rotation in [0, 90, 180, 270] {
                let area = rotation % 180 == 0 ? area : CGRect(x: 200, y: 10, width: 30, height: 175)
                for (typed, alignment, filled) in [("国国国", TextInBoxes.Alignment.left, Set(0...2)), ("50000", .right, Set(2...6)),
                                                   ("国　国", .left, [0, 2]), ("000-0000", .left, Set(0...6))] {
                    let (model, undoManager, file) = try Fixtures.open(data)
                    try firstPage(file.pdf).rotation = rotation
                    // Only 0 has its ink in the middle; the 5 tells nothing about the place.
                    fill(typed.replacingOccurrences(of: "5", with: "0"), 7, alignment, in: area,
                         on: try firstPage(file.pdf), model, undoManager)
                    XCTAssertNil(model.editFailure)
                    let saved = try XCTUnwrap(file.pdf.dataRepresentation().flatMap(PDFDocument.init(data:)))
                    for (state, document) in [("placed", file.pdf), ("saved", saved)] {
                        let page = try firstPage(document)
                        let message = "\(way) \(state) turned \(rotation) \(typed)"
                        XCTAssertEqual(page.annotations.count, way == "page" ? 0 : 1, message)
                        try assertBoxes(filled, of: 7, in: area, on: page, message)
                    }
                }
            }
        }
    }

    /// The first character is at the left and upright as shown, on turned pages too.
    func testCharactersAreUprightAndInOrder() throws {
        for rotation in [0, 90, 180, 270] {
            let area = CGRect(x: 60, y: 40, width: 120, height: 120)
            let (model, undoManager, file) = try Fixtures.open(try plainData())
            let page = try firstPage(file.pdf)
            page.rotation = rotation
            fill("L.", 2, in: area, on: page, model, undoManager)
            let picture = try Picture(of: page)
            let shown = area.applying(PageRedraw.shownSpace(of: page).inverted())
            let first = picture.inkBox(in: shown.divided(atDistance: 60, from: .minXEdge).slice)
            let second = picture.inkBox(in: shown.divided(atDistance: 60, from: .minXEdge).remainder)
            XCTAssertTrue(picture.isInk(in: first, at: 0.05, 0.9), "turned \(rotation)")
            XCTAssertTrue(picture.isInk(in: first, at: 0.9, 0.04), "turned \(rotation)")
            XCTAssertFalse(picture.isInk(in: first, at: 0.9, 0.9), "turned \(rotation)")
            XCTAssertLessThan(second.height, first.height / 3, "turned \(rotation)")
            XCTAssertEqual(second.minY, first.minY, accuracy: 1.5, "one baseline, turned \(rotation)")
        }
    }

    /// Letters that reach far, or come from other fonts, stay in their boxes; the area ends at the crop box.
    func testInkStaysInsideTheArea() throws {
        for typed in ["gjpqy|()Å", "ﾌｧｲﾙ", "か\u{3099}き\u{3099}", "葛\u{E0100}城", "😀한글", "WMＷ"] {
            let (model, undoManager, file) = try Fixtures.open(try plainData())
            let page = try firstPage(file.pdf)
            fill(typed, 9, in: area, on: page, model, undoManager)
            try Picture.assertInkIsInside(area, on: page, typed)
        }
        let document = Fixtures.document(pages: [{ _ in }])
        let page = try firstPage(document)
        page.setBounds(CGRect(x: 20, y: 20, width: 200, height: 100), for: .cropBox)
        let (model, undoManager) = Fixtures.model(for: document, mode: .viewing)
        fill("国国", 2, in: CGRect(x: 150, y: 90, width: 140, height: 100), on: page, model, undoManager)
        XCTAssertEqual(try placedText(on: page).annotation.bounds, CGRect(x: 150, y: 90, width: 70, height: 30))
    }

    /// Too many characters are neither placed nor cut off: the sheet stays open until they fit.
    func testOverflowIsNotPlaced() throws {
        let (model, undoManager, file) = try Fixtures.open(try plainData())
        let page = try firstPage(file.pdf)
        fill("12345678", 7, in: area, on: page, model, undoManager)
        XCTAssertTrue(page.annotations.isEmpty)
        XCTAssertNotNil(model.fillInTextEntry)
        XCTAssertEqual(model.revision, 0)
        // With its hyphen it would overflow; without, it fits.
        Fixtures.asOneStep(undoManager) { finish("123-4567", 7, .left, model) }
        XCTAssertNil(model.fillInTextEntry)
        XCTAssertEqual(try placedText(on: page).text.characters, Array("1234567"))
        XCTAssertEqual(model.annotationTool, .textInBoxes, "the next blank can be filled in")
    }

    // MARK: - As an annotation

    /// Placed, saved twice, read back and typed again; moved, resized, recolored and deleted; each
    /// one undo step.
    func testPlacedTextCanBeTypedAgainAfterSaving() throws {
        for typed in ["123-4567", "　山田　花子　", "か\u{3099}葛\u{E0100}", "90 (a)\\b", "7 left withHyphens"] {
            let (model, undoManager, file) = try Fixtures.open(try plainData())
            let page = try firstPage(file.pdf)
            fill(typed, 20, .right, in: area, on: page, model, undoManager)
            let original = try placedText(on: page)
            XCTAssertEqual(undoManager.undoActionName, String(localized: "Fit Text in Boxes"))
            undoManager.undo()
            XCTAssertTrue(page.annotations.isEmpty)
            undoManager.redo()
            XCTAssertTrue(page.annotations.first === original.annotation)

            let once = try XCTUnwrap(file.passwordProtection.savedData(of: file.pdf))
            let twice = try XCTUnwrap(try Fixtures.open(once).2.pdf.dataRepresentation())
            let (again, undoAgain, reopened) = try Fixtures.open(twice)
            let savedPage = try firstPage(reopened.pdf)
            let placed = try placedText(on: savedPage)
            XCTAssertEqual(placed.text, original.text)
            // Equal strings may still differ in their code points.
            XCTAssertEqual(Array(placed.text.text.unicodeScalars), Array(typed.unicodeScalars))
            XCTAssertEqual(placed.text.boxCount, 20)
            XCTAssertEqual(placed.text.alignment, .right)
            XCTAssertTrue(placed.text.leavesOutHyphens)
            XCTAssertEqual(CommentItem(annotation: placed.annotation, pageIndex: 0).kindName,
                           String(localized: "Fit Text in Boxes"))
            XCTAssertTrue(again.canChange(placed.annotation))

            again.annotationTool = .selectAnnotation
            again.selectedAnnotation = PlacedAnnotation(annotation: placed.annotation, page: savedPage)
            // The same text in other boxes is a change too.
            Fixtures.asOneStep(undoAgain) {
                again.editFillInText(placed.text, of: placed.annotation)
                XCTAssertEqual(again.fillInTextEntry?.tool, .textInBoxes)
                finish("国国", 7, .right, again)
            }
            let retyped = try placedText(on: savedPage)
            XCTAssertEqual(retyped.annotation.bounds, area)
            XCTAssertTrue(again.selectedAnnotation?.annotation === retyped.annotation)
            try assertBoxes([5, 6], of: 7, in: area, on: savedPage, "typed again")

            // The boxes follow the area's size, and the characters are set anew, not stretched.
            let resized = CGRect(x: 40, y: 60, width: 105, height: 60)
            Fixtures.asOneStep(undoAgain) { again.setBounds(resized, of: retyped.annotation) }
            try assertBoxes([5, 6], of: 7, in: resized, on: savedPage, "resized")
            let ink = try Picture(of: savedPage).inkBox(in: CGRect(x: 130, y: 60, width: 15, height: 60))
            XCTAssertEqual(ink.width, ink.height, accuracy: 1.5, "not stretched")

            Fixtures.asOneStep(undoAgain) { again.setBounds(resized.offsetBy(dx: 20, dy: 10), of: try! placedText(on: savedPage).annotation) }
            Fixtures.asOneStep(undoAgain) { again.setColor(.red, of: try! placedText(on: savedPage).annotation) }
            Fixtures.asOneStep(undoAgain) { again.deleteComment(try! placedText(on: savedPage).annotation) }
            XCTAssertTrue(savedPage.annotations.isEmpty)
            for _ in 0..<5 { undoAgain.undo() }
            XCTAssertFalse(undoAgain.canUndo)
            XCTAssertTrue(savedPage.annotations.first === placed.annotation)
        }
    }

    /// Saving the sheet unchanged is no undo step; each of its settings is a change.
    func testOnlyAChangeIsAnUndoStep() throws {
        let (model, undoManager, file) = try Fixtures.open(try plainData())
        let page = try firstPage(file.pdf)
        fill("123-4567", 9, in: area, on: page, model, undoManager)
        let placed = try placedText(on: page)
        model.editFillInText(placed.text, of: placed.annotation)
        finish("123-4567 ", 9, .left, model)
        XCTAssertNil(model.fillInTextEntry)
        XCTAssertTrue(page.annotations.first === placed.annotation)
        for changed in [boxed("123-4567", 8), boxed("123-4567", 9, .right), boxed("123-4567", 9, leavesOutHyphens: false)] {
            Fixtures.asOneStep(undoManager) {
                model.editFillInText(placed.text, of: placed.annotation)
                model.finishFillInText(changed)
            }
            XCTAssertEqual(try placedText(on: page).text, changed)
            XCTAssertEqual(undoManager.undoActionName, String(localized: "Edit Text"))
            undoManager.undo()
            XCTAssertTrue(page.annotations.first === placed.annotation)
        }
    }

    /// A value this app did not write is taken for some other stamp.
    func testUnreadableValuesAreNoText() {
        for value in ["", "0", "0 7 left withHyphens", "0 0 left withHyphens 1", "0 2 left withHyphens 123", "0 7 middle withHyphens 1",
                      "x 7 left withHyphens 1"] {
            let stamp = PDFAnnotation(bounds: area, forType: .stamp, withProperties: nil)
            stamp.setValue(value, forAnnotationKey: TextInBoxes.markerKey)
            XCTAssertNil(TextInBoxes(of: stamp), value)
        }
    }

    // MARK: - Into the page

    /// Where only the contents may be changed the characters become part of the page, as text, in
    /// one step to undo; where neither is allowed nothing is asked for or placed.
    func testPermissionsDecideThePlacement() throws {
        let (model, undoManager, file) = try Fixtures.open(RestrictedFixture.allowingContentChanges)
        let original = try firstPage(file.pdf)
        fill("国国国", 7, .right, in: area, on: original, model, undoManager)
        XCTAssertEqual(undoManager.undoActionName, String(localized: "Fit Text in Boxes"))
        let saved = try XCTUnwrap(file.passwordProtection.savedData(of: file.pdf).flatMap(PDFDocument.init(data:)))
        XCTAssertFalse(saved.allowsCommenting)
        let page = try firstPage(saved)
        XCTAssertTrue(page.annotations.isEmpty)
        XCTAssertEqual(page.string?.filter { !$0.isWhitespace }, "国国国")
        try assertBoxes([4, 5, 6], of: 7, in: area, on: page, "saved")
        undoManager.undo()
        XCTAssertTrue(try firstPage(file.pdf) === original)
        XCTAssertFalse(undoManager.canUndo)

        let (forbidden, undoForbidden, forbiddenFile) = try Fixtures.open(RestrictedFixture.allowingAssembly)
        let untouched = try firstPage(forbiddenFile.pdf)
        fill("国", 7, in: area, on: untouched, forbidden, undoForbidden)
        XCTAssertTrue(try firstPage(forbiddenFile.pdf) === untouched)
        XCTAssertTrue(untouched.annotations.isEmpty)
        XCTAssertEqual(forbidden.revision, 0)
    }
}
