import PDFKit
import XCTest
@testable import KaruwazaPDF

/// Add Stamp: how a seal is laid out and drawn, how it is kept, and how it is put on a page
/// (Seal.swift, SealSheet.swift, FillInPicture.swift). All names are made up.
@MainActor
final class SealTests: XCTestCase {
    private func made(_ text: String, _ shape: Seal.Shape = .square, around ringText: String = "",
                      nthPressing: Int = 1, ink: Seal.Ink = .black) -> Seal {
        var seal = Seal()
        seal.shape = shape
        seal.text = text
        seal.ringText = ringText
        // The same grain each time the tests run.
        seal.id = UUID(uuidString: "11111111-2222-3333-4444-555555555555")!
        seal.nthPressing = nthPressing
        seal.ink = ink
        return seal
    }

    /// The picture's red, green, blue and alpha, from the top left.
    private func pixels(of seal: Seal) throws -> [UInt8] {
        let data = try XCTUnwrap(seal.picture()?.dataProvider?.data as Data?)
        XCTAssertEqual(data.count, Seal.pictureSide * Seal.pictureSide * 4)
        return [UInt8](data)
    }

    private func reread(_ document: PDFDocument) throws -> PDFDocument {
        try XCTUnwrap(document.dataRepresentation().flatMap(PDFDocument.init(data:)))
    }

    // MARK: - Layout

    func testTextIsDividedIntoColumns() {
        func columns(_ text: String) -> [String] { Seal.columns(of: text).map { String($0) } }
        // Where the person says, however they type it.
        for text in ["株式会社\nアルファ\n之印", "株式会社/アルファ/之印", "株式会社／アルファ／之印", "株式会社|アルファ｜之印", "株式会社 アルファ 之印\n"] {
            XCTAssertEqual(columns(text), ["株式会社", "アルファ", "之印"], text)
        }
        // By itself, in about as many columns as characters in each, the longer ones first.
        XCTAssertEqual(columns("株式会社アルファ之印"), ["株式会社", "アルフ", "ァ之印"])
        XCTAssertEqual(columns("代表者印"), ["代表", "者印"])
        XCTAssertEqual(columns("代表印"), ["代表印"])
        // One line ended by hand stays one column.
        XCTAssertEqual(columns("代表者印\n"), ["代表者印"])
        // A full-width space is a blank, not a division.
        XCTAssertEqual(columns("　之印/社"), ["　之印", "社"])
        XCTAssertEqual(columns(""), [])
        XCTAssertTrue(made("　").isBlank)
        XCTAssertFalse(made("", .round, around: "株式会社アルファ").isBlank)
        XCTAssertTrue(made("", .square, around: "株式会社アルファ").isBlank, "a square seal has no text around")
    }

    /// Unless the text is fitted to the seal, all characters have one size, in columns from the right, as large as it gets
    /// until one comes to the outer edge of the line around them.
    func testTextKeepsOneSizeAndReachesTheLine() throws {
        for (shape, hasOuterRing) in [(Seal.Shape.square, false), (.round, false), (.round, true)] {
            for text in ["印", "中野", "佐々木", "中野勝平", "中野之印章", "中野商事/之印"] {
                var seal = made(text, shape)
                seal.hasOuterRing = hasOuterRing
                let places = seal.places(on: .now), what = "\(text), \(shape), \(hasOuterRing)"
                XCTAssertEqual(String(places.map(\.character)), text.replacingOccurrences(of: "/", with: ""), what)
                let scales = try places.map { try XCTUnwrap($0.scale) }
                XCTAssertTrue(scales.allSatisfy { $0 == scales[0] && $0.width == $0.height }, "\(what): one size, and not stretched")
                for (place, next) in zip(places, places.dropFirst()) {
                    XCTAssertTrue(next.center.y < place.center.y || next.center.x < place.center.x, what)
                }
                let edge = hasOuterRing ? seal.middleCircle.radius + Seal.frameWidth * 0.3 : Seal.extent / 2
                let face: SealLayout.Face = shape == .square ? .square(half: edge) : .circle(radius: edge)
                var nearest = Double.infinity
                for place in places {
                    let glyph = SealGlyph(of: place.character, isVertical: true, font: place.font), scale = try XCTUnwrap(place.scale)
                    let added = glyph.addedLineWidth(scaledBy: scale)
                    glyph.outline(at: place, scaled: scale).flattened(threshold: 0.0005).applyWithBlock { element in
                        guard element.pointee.type != .closeSubpath else { return }
                        let point = element.pointee.points[0]
                        nearest = min(nearest, face.depth(of: SIMD2(Double(point.x) - 0.5, Double(point.y) - 0.5)) - Double(added) / 2)
                    }
                }
                XCTAssertGreaterThan(nearest, -0.001, "\(what): does not go over the edge")
                XCTAssertLessThan(nearest, edge * 0.015, "\(what): reaches the outer edge of the line")
            }
        }
    }

    /// The text around runs clockwise, evenly to both sides of the top, heads outward.
    func testTextAroundRunsClockwiseWithHeadsOutward() throws {
        let center = CGPoint(x: 0.5, y: 0.5)
        let places = Seal.places(of: Array("一二三四五"), around: center, from: 0.3, to: 0.4)
        XCTAssertEqual(places[2].center.x, 0.5, accuracy: 0.0001)
        XCTAssertEqual(places[2].center.y, 0.85, accuracy: 0.0001, "the middle character is at the top")
        XCTAssertEqual(places[2].angle, 0, accuracy: 0.0001)
        XCTAssertLessThan(places[0].center.x, 0.5, "it begins at the left")
        XCTAssertLessThan(places[0].center.y, 0.5)
        for (left, right) in zip(places, places.reversed()) {
            XCTAssertEqual(left.center.x - 0.5, 0.5 - right.center.x, accuracy: 0.0001)
            XCTAssertEqual(left.center.y, right.center.y, accuracy: 0.0001)
        }
        for place in places {
            // Turned by its angle, "up" points from the center to the character.
            XCTAssertEqual(-sin(place.angle), (place.center.x - 0.5) / 0.35, accuracy: 0.0001)
            XCTAssertEqual(cos(place.angle), (place.center.y - 0.5) / 0.35, accuracy: 0.0001)
        }
        // The gap at the bottom.
        XCTAssertFalse(Seal.places(of: Array(repeating: "一", count: 40), around: center, from: 0.3, to: 0.4)
            .contains { $0.center.y < 0.2 })
    }

    // MARK: - Outer ring

    /// Without its ring a round seal is one circle with the text in it; the text around waits for the ring.
    func testRoundSealWithoutOuterRing() throws {
        var seal = made("見本", .round, around: "株式会社アルファ😀")
        let withRing = try XCTUnwrap(seal.face()).covered
        seal.hasOuterRing = false
        XCTAssertEqual(seal.name, "見本")
        XCTAssertEqual(seal.charactersWithoutOutline, [])
        XCTAssertNotEqual(try XCTUnwrap(seal.face()).covered, withRing)
        seal.text = ""
        XCTAssertTrue(seal.isBlank, "the text around is not shown")
        XCTAssertEqual(try JSONDecoder().decode(Seal.self, from: JSONEncoder().encode(seal)), seal)
        seal.hasOuterRing = true
        XCTAssertFalse(seal.isBlank)
    }

    /// The larger the circle in the middle, the larger the text in it and the smaller the one around it.
    func testCircleInTheMiddle() throws {
        var seal = made("印", .round, around: "株")
        var middle: [CGFloat] = [], around: [CGFloat] = []
        for circle in Seal.MiddleCircle.allCases {
            seal.middleCircle = circle
            let places = seal.places(on: .now)
            around.append(places[0].size.height)
            middle.append(places[1].size.height)
            XCTAssertEqual(try JSONDecoder().decode(Seal.self, from: JSONEncoder().encode(seal)), seal)
        }
        XCTAssertEqual(middle, middle.sorted())
        XCTAssertEqual(around, around.sorted(by: >))
        XCTAssertEqual(Set(middle).count, 3)
        XCTAssertEqual(Seal.MiddleCircle.allCases.map(\.rawValue), ["small", "medium", "large"], "written into the kept files")
    }

    /// One kept before there was the choice has its ring, and the circle it had.
    func testSealKeptBeforeTheRingWasAChoice() throws {
        let kept = #"{"id":"11111111-2222-3333-4444-555555555555","ink":"black","madeAt":100,"pressing":77,"ringText":"株式会社アルファ","shape":"round","size":18,"text":"代表者印","texture":"even"}"#
        let seal = try JSONDecoder().decode(Seal.self, from: Data(kept.utf8))
        XCTAssertTrue(seal.hasOuterRing)
        XCTAssertEqual(seal.middleCircle, .medium)
        XCTAssertFalse(seal.fitsTextToSeal)
    }

    // MARK: - Typeface

    /// Mincho, or Gothic on a date stamp, until another is chosen, which then stays whatever the shape.
    func testTypefaceIsTheUsualOneOfTheShapeUntilChosen() throws {
        for shape in Seal.Shape.allCases where shape != .waxSeal && shape != .custom {
            var seal = made("代表者印", shape, around: "株式会社アルファ")
            (seal.organization, seal.wording) = ("みほん商事", "受領")
            XCTAssertEqual(seal.usedTypeface, shape.isDateStamp ? .gothic : .mincho)
            XCTAssertEqual(Set(seal.places(on: .now).map(\.font)), [seal.usedTypeface.fontName])
            var faces: [[UInt8]] = []
            for typeface in Seal.Typeface.choices(for: shape) {
                seal.typeface = typeface
                XCTAssertEqual(Set(seal.places(on: .now).map(\.font)), [typeface.fontName], "\(shape)")
                faces.append(try XCTUnwrap(seal.face()).covered)
                XCTAssertEqual(try JSONDecoder().decode(Seal.self, from: JSONEncoder().encode(seal)), seal)
            }
            XCTAssertEqual(Set(faces).count, shape.isDateStamp ? 3 : 4, "\(shape)")
        }
    }

    /// Each font is there, as the system would put another in its place without a word.
    func testFontsOfTheTypefacesAreThere() {
        for typeface in Seal.Typeface.allCases where typeface != .clerical {
            XCTAssertEqual(CTFontCopyPostScriptName(CTFontCreateWithName(typeface.fontName as CFString, 20, nil)) as String, typeface.fontName)
        }
        XCTAssertEqual(Seal.Typeface.allCases.map(\.rawValue), ["mincho", "gothic", "roundGothic", "clerical"], "written into the kept files")
    }

    /// Clerical is there with its terms; a date stamp does not have it, but keeps it for another shape.
    func testClericalIsForSealsOnly() throws {
        for (name, type) in [("aoyagireisyosimo_ttf_2_01", "ttf"), ("フォントの使用方法", "txt"), ("フォントの解説", "pdf")] {
            XCTAssertNotNil(Bundle.main.url(forResource: name, withExtension: type), name)
        }
        var seal = made("代表者印", .round, around: "株式会社アルファ")
        seal.typeface = .clerical
        XCTAssertEqual(seal.usedTypeface, .clerical)
        XCTAssertEqual(seal.charactersInMinchoInstead, [])
        seal.shape = .roundDateStamp
        XCTAssertEqual(seal.usedTypeface, .gothic)
        seal.shape = .square
        XCTAssertEqual(seal.usedTypeface, .clerical)
    }

    /// A character Clerical lacks, or has with nothing in it, is named once and drawn in Mincho.
    func testCharactersMissingInClericalAreInMincho() throws {
        var seal = made("髙﨑髙橋", .round, around: "德山😀")
        XCTAssertEqual(seal.charactersInMinchoInstead, [], "Mincho has them")
        seal.typeface = .clerical
        XCTAssertEqual(seal.charactersInMinchoInstead, ["德", "髙", "﨑"])
        XCTAssertEqual(seal.charactersWithoutOutline, ["😀"])
        for character: Character in ["髙", "德", "é"] {
            XCTAssertEqual(SealGlyph(of: character, isVertical: true, font: SealGlyph.clerical).outline,
                           SealGlyph(of: character, isVertical: true).outline)
        }
        XCTAssertNotEqual(SealGlyph(of: "橋", isVertical: true, font: SealGlyph.clerical).outline, SealGlyph(of: "橋", isVertical: true).outline)
    }

    /// A long vowel mark stands in a column and lies around the middle, in every typeface.
    func testLongVowelMarkStandsInColumns() {
        for typeface in Seal.Typeface.allCases {
            let standing = SealGlyph(of: "ー", isVertical: true, font: typeface.fontName).outline.boundingBox
            let lying = SealGlyph(of: "ー", isVertical: false, font: typeface.fontName).outline.boundingBox
            XCTAssertGreaterThan(standing.height, standing.width * 2, "\(typeface)")
            XCTAssertGreaterThan(lying.width, lying.height * 2, "\(typeface)")
        }
    }

    // MARK: - Picture

    /// Ink only where the seal has some, in its color, and nothing in between.
    func testPictureIsInkOnATransparentBackground() throws {
        let side = Seal.pictureSide
        // Only the upper right quarter holds a character.
        let pixels = try pixels(of: made("■　/　　", ink: .vermilion))
        func pixel(_ x: Double, _ y: Double) -> [UInt8] {
            let start = (Int(y * Double(side)) * side + Int(x * Double(side))) * 4
            return Array(pixels[start..<start + 4])
        }
        XCTAssertEqual(pixel(0.72, 0.28).prefix(3), [200, 16, 46])
        XCTAssertGreaterThan(pixel(0.72, 0.28)[3], 225)
        for (x, y) in [(0.28, 0.28), (0.28, 0.72), (0.72, 0.72), (0.002, 0.5)] { XCTAssertEqual(pixel(x, y)[3], 0, "\(x), \(y)") }
        XCTAssertGreaterThan(pixel(0.03, 0.5)[3], 225, "the frame")
    }

    /// The same seal gives the same picture, so what is placed is what was seen; pressing it again changes it.
    func testThePictureRepeatsForTheSamePressing() throws {
        var seal = made("代表者印", .round, around: "株式会社アルファ", nthPressing: 2)
        let first = try pixels(of: seal)
        XCTAssertEqual(first, try pixels(of: seal))
        seal.pressing = 2
        XCTAssertNotEqual(first, try pixels(of: seal))
    }

    /// A long vowel mark stands in a column and lies in the text around.
    func testLongVowelMarkStandsInAColumn() throws {
        let side = Seal.pictureSide
        let pixels = try pixels(of: made("ー"))
        // Along the middle of the seal, inside the frame.
        func reach(_ index: (Int) -> Int) -> Int { (40..<side - 40).filter { pixels[index($0) * 4 + 3] > 128 }.count }
        let down = (side / 2 - 60..<side / 2 + 60).map { x in reach { $0 * side + x } }.max()!
        let across = (side / 2 - 60..<side / 2 + 60).map { y in reach { y * side + $0 } }.max()!
        XCTAssertGreaterThan(down, across * 2)
        XCTAssertEqual(made("印", .round, around: "A😀").charactersWithoutOutline, ["😀"])
        XCTAssertEqual(made("髙﨑/ー　").charactersWithoutOutline, [])
    }

    // MARK: - Keeping

    func testSealsAreKeptAndOneThatCannotBeReadHidesNoOther() throws {
        let folder = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: folder) }
        let store = SealStore(folder: folder)
        XCTAssertEqual(store.load(), [])
        var first = made("代表者印", .round, around: "株式会社アルファ", ink: .indigo)
        first.pressing = 77
        first.size = 18
        first.madeAt = Date(timeIntervalSinceReferenceDate: 100)
        var second = made("株式会社\nアルファ\n之印")
        second.id = UUID()
        second.madeAt = Date(timeIntervalSinceReferenceDate: 200)
        try store.save(second)
        try store.save(first)
        XCTAssertEqual(SealStore(folder: folder).load(), [first, second], "in the order they were made")

        // An edited seal takes the place of what it was.
        second.text = "合同会社\nみほん\n之印"
        try store.save(second)
        let unreadable = folder.appending(path: "Newer.json")
        try Data(#"{"shape":"oval"}"#.utf8).write(to: unreadable)
        XCTAssertEqual(store.load(), [first, second])
        store.delete(first)
        XCTAssertEqual(store.load(), [second])
        XCTAssertTrue(FileManager.default.fileExists(atPath: unreadable.path()))
    }

    // MARK: - On a page

    /// Upright and as large as on paper on a page turned any way, placed as an annotation or drawn
    /// into the page, also after saving twice; Undo takes it away.
    func testSealIsUprightAndLifeSizeOnATurnedPage() throws {
        var seal = made("■　/　　")
        seal.size = 24
        let side = 24 / 25.4 * 72
        let picture = try XCTUnwrap(FillInPicture.seal(seal))
        let plain = try XCTUnwrap(Fixtures.document(pages: [{ _ in }], mediaBox: CGRect(x: -12, y: 12, width: 300, height: 240))
            .dataRepresentation())
        for (data, placement) in [(plain, FillInPlacement.annotation), (RestrictedFixture.allowingContentChanges, .page)] {
            for rotation in [0, 90, 180, 270] {
                let message = "\(placement), turned \(rotation)"
                let (model, undoManager, file) = try Fixtures.open(data)
                XCTAssertEqual(model.fillInPlacement, placement)
                let page = try XCTUnwrap(file.pdf.page(at: 0))
                page.rotation = rotation
                let center = CGPoint(x: 130, y: 100)
                if placement == .annotation {
                    Fixtures.asOneStep(undoManager) { model.placePicture(picture, on: page, centeredAt: center) }
                } else {
                    model.placePictureOnCurrentPage(picture)
                    XCTAssertEqual(model.annotationTool, .seal, "it waits for its place")
                    // Dragged from elsewhere, it goes where the drag ends, no larger for it.
                    Fixtures.asOneStep(undoManager) { model.fillIn(on: page, from: CGPoint(x: 20, y: 30), to: center) }
                    XCTAssertEqual(model.annotationTool, .selectText)
                    XCTAssertNil(model.pictureToPlace)
                }
                XCTAssertNil(model.editFailure)
                XCTAssertEqual(undoManager.undoActionName, String(localized: "Add Stamp"))
                let once = try reread(file.pdf)
                for (state, document) in [("placed", file.pdf), ("saved", once), ("saved twice", try reread(once))] {
                    let shownPage = try XCTUnwrap(document.page(at: 0))
                    XCTAssertEqual(shownPage.annotations.count, placement == .annotation ? 1 : 0, message)
                    let ink = try Picture(of: shownPage).inkBox
                    // The frame stands a hundredth of the side inside the picture.
                    XCTAssertEqual(ink.width, side * 0.98, accuracy: 1, "\(message), \(state)")
                    XCTAssertEqual(ink.height, side * 0.98, accuracy: 1, "\(message), \(state)")
                    let shown = center.applying(PageRedraw.shownSpace(of: shownPage).inverted())
                    XCTAssertEqual(ink.midX, shown.x, accuracy: 1, "\(message), \(state)")
                    XCTAssertEqual(ink.midY, shown.y, accuracy: 1, "\(message), \(state)")
                    let drawn = try Picture(of: shownPage)
                    for (x, y, expected) in [(0.72, 0.72, true), (0.28, 0.72, false), (0.28, 0.28, false), (0.72, 0.28, false)] {
                        XCTAssertEqual(drawn.isInk(in: ink, at: x, y), expected, "\(message), \(state), at \(x), \(y)")
                    }
                }
                undoManager.undo()
                XCTAssertTrue(try Picture(of: try XCTUnwrap(file.pdf.page(at: 0))).inkBox.isNull, message)
            }
        }
    }

    /// What is printed under a seal shows through it, on the page and in the saved file.
    func testPrintShowsThroughTheSeal() throws {
        let document = Fixtures.document(pages: [{ context in
            context.setFillColor(CGColor(gray: 0, alpha: 1))
            context.fill(CGRect(x: 0, y: 0, width: 150, height: 200))
        }])
        let (model, undoManager) = Fixtures.model(for: document, mode: .viewing)
        let page = try XCTUnwrap(document.page(at: 0))
        let picture = try XCTUnwrap(FillInPicture.seal(made("■", ink: .vermilion)))
        Fixtures.asOneStep(undoManager) { model.placePicture(picture, on: page, centeredAt: CGPoint(x: 150, y: 100)) }
        for document in [document, try reread(document)] {
            let page = try XCTUnwrap(document.page(at: 0))
            XCTAssertLessThan(try Fixtures.color(of: page, at: CGPoint(x: 145, y: 100)).redComponent, 0.1, "black stays black")
            let ink = try Fixtures.color(of: page, at: CGPoint(x: 155, y: 100))
            XCTAssertGreaterThan(ink.redComponent, 0.7)
            XCTAssertLessThan(ink.greenComponent, 0.2)
        }
    }

    /// Known again after saving, moved, resized in proportion, deleted; and all of it undone.
    func testPlacedSealCanBeChangedAfterReopening() throws {
        let document = Fixtures.document(pages: [{ _ in }])
        let picture = try XCTUnwrap(FillInPicture.seal(made("印")))
        let (first, undoFirst) = Fixtures.model(for: document, mode: .viewing)
        Fixtures.asOneStep(undoFirst) { first.placePicture(picture, on: document.page(at: 0)!, centeredAt: CGPoint(x: 100, y: 100)) }
        let (model, undoManager, file) = try Fixtures.open(try XCTUnwrap(document.dataRepresentation()))
        let page = try XCTUnwrap(file.pdf.page(at: 0))
        let placed = try XCTUnwrap(page.annotations.first)
        XCTAssertEqual(FillInPicture.Kind(of: placed), .seal)
        XCTAssertEqual(CommentItem(annotation: placed, pageIndex: 0).kindName, String(localized: "Stamp"))
        XCTAssertTrue(model.canChange(placed))
        model.annotationTool = .selectAnnotation
        model.selectedAnnotation = PlacedAnnotation(annotation: placed, page: page)

        // Dragged by a corner mostly sideways, it grows only as far as it can stay square.
        let outline = CGRect(x: 10, y: 10, width: 60, height: 60)
        let start = AnnotationDragStart(kind: .resize(anchor: CGPoint(x: 10, y: 10)), rect: outline)
        XCTAssertEqual(model.draggedRect(for: start, from: CGPoint(x: 70, y: 70), to: CGPoint(x: 130, y: 100)),
                       CGRect(x: 10, y: 10, width: 90, height: 90))

        let before = placed.bounds
        Fixtures.asOneStep(undoManager) { model.setBounds(before.offsetBy(dx: 20, dy: 10), of: placed) }
        Fixtures.asOneStep(undoManager) { model.setBounds(CGRect(x: 50, y: 50, width: 90, height: 90), of: placed) }
        let ink = try Picture(of: try XCTUnwrap(try reread(file.pdf).page(at: 0))).inkBox
        XCTAssertEqual(ink.width, 90 * 0.98, accuracy: 1)
        XCTAssertEqual(ink.midX, 95, accuracy: 1)
        Fixtures.asOneStep(undoManager) { model.deleteComment(placed) }
        XCTAssertTrue(page.annotations.isEmpty)
        for _ in 0..<3 { undoManager.undo() }
        XCTAssertFalse(undoManager.canUndo)
        XCTAssertEqual(page.annotations.first?.bounds, before)
    }

    /// In a file that forbids both ways nothing is placed; a tool change forgets the waiting seal,
    /// and a tap beside the page places none.
    func testSealIsNotPlacedWhereItMayNotBe() throws {
        let picture = try XCTUnwrap(FillInPicture.seal(made("印")))
        let (closed, _, closedFile) = try Fixtures.open(RestrictedFixture.allowingAssembly)
        XCTAssertNil(closed.fillInPlacement)
        closed.placePictureOnCurrentPage(picture)
        XCTAssertEqual(closedFile.pdf.page(at: 0)?.annotations.count, 0)

        let (model, undoManager, file) = try Fixtures.open(RestrictedFixture.allowingContentChanges)
        let page = try XCTUnwrap(file.pdf.page(at: 0))
        model.placePictureOnCurrentPage(picture)
        XCTAssertNil(model.fillInArea(on: page, from: CGPoint(x: 100, y: 100), to: CGPoint(x: 400, y: 100)))
        XCTAssertEqual(model.fillInArea(on: page, from: .zero, to: .zero)?.origin, .zero, "kept inside at the corner")
        model.annotationTool = .check
        XCTAssertNil(model.pictureToPlace)
        XCTAssertFalse(undoManager.canUndo)
    }
}
