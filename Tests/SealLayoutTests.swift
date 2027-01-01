import XCTest
@testable import KaruwazaPDF

/// The layout of a seal's text when it is fitted to the face (SealLayout.swift). What is checked is the outlines
/// themselves, not the boxes around them. All names are made up.
@MainActor
final class SealLayoutTests: XCTestCase {
    /// One character to more than ten, with few strokes and with many.
    private static let texts = ["印", "中野", "齋藤", "佐々木", "一ノ瀬", "中野之印", "中野勝平", "山田太郎", "中野之印章", "株式会社中野",
                                "株式会社中野商事", "株式会社中野商事之印", "株式会社中野商事代表取締役"]

    private static let faces: [(name: String, face: SealLayout.Face)] = [
        ("one circle", .circle(radius: 0.454)), ("in a ring", .circle(radius: Seal.MiddleCircle.small.radius - 0.011)), ("square", .square(half: 0.454)),
    ]

    /// What is drawn for a character, with its added line width, measured from the middle of the seal.
    private func drawn(_ place: Seal.Place) throws -> CGPath {
        let scale = try XCTUnwrap(place.scale)
        let glyph = SealGlyph(of: place.character, isVertical: true, font: place.font)
        let path = CGMutablePath()
        var toMiddle = CGAffineTransform(translationX: -0.5, y: -0.5)
        let outline = try XCTUnwrap(glyph.outline(at: place, scaled: scale).copy(using: &toMiddle))
        path.addPath(outline)
        let added = glyph.addedLineWidth(scaledBy: scale)
        if added > 0 { path.addPath(outline.copy(strokingWithWidth: added, lineCap: .round, lineJoin: .round, miterLimit: 1)) }
        return path
    }

    private func check(_ text: String, font: String) throws {
        for (name, face) in Self.faces {
            let what = "\(text), \(name), \(font)"
            let places = SealLayout.places(of: text, inside: face, font: font)
            XCTAssertEqual(String(places.map(\.character)), text, "\(what): read in the same order")
            let paths = try places.map(drawn)
            for (place, path) in zip(places, paths) {
                let scale = try XCTUnwrap(place.scale)
                XCTAssertLessThanOrEqual(max(scale.width / scale.height, scale.height / scale.width), SealLayout.largestStretch * 1.001, what)
                var farthest = Double.infinity
                path.flattened(threshold: 0.0005).applyWithBlock { element in
                    guard element.pointee.type != .closeSubpath else { return }
                    let point = element.pointee.points[0]
                    farthest = min(farthest, face.depth(of: SIMD2(Double(point.x), Double(point.y))))
                }
                XCTAssertGreaterThan(farthest, face.reach * SealLayout.marginAtLine * 0.8, "\(what): \(place.character) keeps clear of the line")
            }
            for first in paths.indices {
                for second in paths.indices where second > first {
                    XCTAssertFalse(paths[first].intersects(paths[second]), "\(what): \(places[first].character) touches \(places[second].character)")
                }
            }
            // Columns from the right, each read from the top.
            for (place, next) in zip(places, places.dropFirst()) {
                XCTAssertTrue(next.center.y < place.center.y || next.center.x < place.center.x, what)
            }
            // Together they reach to both sides and up and down.
            let whole = paths.dropFirst().reduce(paths[0].boundingBoxOfPath) { $0.union($1.boundingBoxOfPath) }
            XCTAssertGreaterThan(max(whole.width, whole.height), face.reach * 1.4, "\(what): fills the face")
            XCTAssertLessThan(hypot(whole.midX, whole.midY), face.reach * 0.12, "\(what): stands in the middle")
        }
    }

    func testMincho() throws { for text in Self.texts { try check(text, font: Seal.Typeface.mincho.fontName) } }
    func testGothic() throws { for text in Self.texts { try check(text, font: Seal.Typeface.gothic.fontName) } }
    func testRoundGothic() throws { for text in Self.texts { try check(text, font: Seal.Typeface.roundGothic.fontName) } }
    func testClerical() throws { for text in Self.texts { try check(text, font: Seal.Typeface.clerical.fontName) } }

    // MARK: - Strokes

    /// The widest and the number of the strokes a level line across an outline meets.
    private func strokes(of outline: CGPath, at level: CGFloat) -> (count: Int, widest: CGFloat) {
        let box = outline.boundingBoxOfPath
        var count = 0, widest: CGFloat = 0, width: CGFloat = 0
        for x in stride(from: box.minX - 1, through: box.maxX + 1, by: 0.25) {
            if outline.contains(CGPoint(x: x, y: level)) {
                if width == 0 { count += 1 }
                width += 0.25
                widest = max(widest, width)
            } else { width = 0 }
        }
        return (count, widest)
    }

    /// Strokes get longer and not thicker, and as many there are as before.
    func testLongerStrokesAreNotThicker() throws {
        for font in [SealGlyph.mincho, Seal.Typeface.gothic.fontName] {
            for character in "中平田山事社" {
                let outline = SealGlyph(of: character, isVertical: true, font: font).outline
                var lengthening = StrokeLengthening(of: outline)
                XCTAssertEqual(lengthening.moved(outline), outline, "not lengthened yet")
                XCTAssertFalse(lengthening.upward.isEmpty || lengthening.across.isEmpty, "\(character), \(font)")
                for index in lengthening.upward.indices { lengthening.upward[index].added = lengthening.upward[index].length }
                let longer = lengthening.moved(outline)
                let added = lengthening.upward.reduce(0) { $0 + $1.added }
                XCTAssertEqual(longer.boundingBoxOfPath.height, outline.boundingBoxOfPath.height + added, accuracy: 0.5)
                XCTAssertEqual(longer.boundingBoxOfPath.width, outline.boundingBoxOfPath.width, accuracy: 0.5)
                for stretch in lengthening.upward {
                    let middle = (stretch.low + stretch.high) / 2
                    let before = strokes(of: outline, at: middle), after = strokes(of: longer, at: lengthening.moved(CGPoint(x: 0, y: middle)).y)
                    XCTAssertEqual(before.count, stretch.strokes, "\(character), \(font)")
                    XCTAssertEqual(after.count, before.count, "\(character), \(font)")
                    XCTAssertEqual(after.widest, before.widest, accuracy: 0.6, "\(character), \(font)")
                }
            }
        }
        // Strokes that are all curved or leaning stay as they are.
        XCTAssertEqual(StrokeLengthening(of: SealGlyph(of: "ノ", isVertical: true).outline), StrokeLengthening(across: [], upward: []))
    }

    /// The single stroke that stands out of a character runs into the line and the next character; nothing goes through the line.
    func testEndsOfStrokesAreJoined() throws {
        let line = Seal.frameWidth, font = Seal.Typeface.gothic.fontName
        for face in [SealLayout.Face.circle(radius: 0.454), .square(half: 0.454)] {
            let apart = SealLayout.places(of: "中野", inside: face, font: font)
            let joined = SealLayout.places(of: "中野", inside: face, font: font, joinedTo: line)
            XCTAssertNotEqual(joined, apart)
            let paths = try joined.map(drawn)
            XCTAssertTrue(paths[0].intersects(paths[1]), "the foot of 中 reaches 野")
            for (path, touches) in zip(paths, [true, false]) {
                var least = Double.infinity
                path.flattened(threshold: 0.0005).applyWithBlock { element in
                    guard element.pointee.type != .closeSubpath else { return }
                    least = min(least, face.depth(of: SIMD2(Double(element.pointee.points[0].x), Double(element.pointee.points[0].y))))
                }
                XCTAssertEqual(least < 0, touches)
                XCTAssertGreaterThan(least, -line, "not through the line")
            }
            XCTAssertEqual(SealLayout.places(of: "田", inside: face, font: font, joinedTo: line), SealLayout.places(of: "田", inside: face, font: font),
                           "with two feet longer it would be another character")
        }
        // In Mincho there is a place to lengthen 平 right under its level stroke at the top, too.
        func strokes(joinedTo line: CGFloat?) throws -> [StrokeLengthening.Stretch] {
            try XCTUnwrap(SealLayout.places(of: "平", inside: .circle(radius: 0.454), font: SealGlyph.mincho, joinedTo: line).first?.lengthening).upward
        }
        let apart = try strokes(joinedTo: nil), joined = try strokes(joinedTo: line)
        XCTAssertGreaterThan(apart.count, 1)
        XCTAssertEqual(joined.last, apart.last, "the level stroke at the top of 平 stays where it is")
        XCTAssertNotEqual(joined.first, apart.first, "its foot is joined")
        var seal = Seal()
        seal.joinsStrokes = true
        XCTAssertEqual(try JSONDecoder().decode(Seal.self, from: JSONEncoder().encode(seal)), seal)
    }

    /// Lines made by hand are kept as they are.
    func testColumnsDividedByHandAreKept() {
        for text in ["中/野勝平", "中野勝\n平", "中 野 勝平"] {
            XCTAssertEqual(Seal.possibleColumns(of: text, isRound: true), [Seal.columns(of: text)])
        }
        XCTAssertEqual(Seal.possibleColumns(of: "佐々木", isRound: true), [[["佐", "々", "木"]]])
        XCTAssertEqual(Seal.possibleColumns(of: "", isRound: true).flatMap { $0 }, [])
        XCTAssertEqual(SealLayout.places(of: "", inside: .circle(radius: 0.4), font: SealGlyph.mincho), [])
    }

    /// The same text is always laid out alike, whatever the ink, the material and the pressing.
    func testLayoutIsTheSameForEveryPressing() throws {
        var seal = Seal()
        seal.shape = .round
        seal.hasOuterRing = false
        seal.text = "中野之印"
        let even = seal.places(on: .now)
        seal.fitsTextToSeal = true
        let fitted = seal.places(on: .now)
        XCTAssertNotEqual(fitted, even)
        // Others come between, so that it is not only read back.
        for index in 0..<70 { _ = SealLayout.places(of: "印", inside: .circle(radius: 0.3 + CGFloat(index) / 1000), font: SealGlyph.mincho) }
        seal.pressing = 99
        seal.ink = .black
        seal.material = .stone
        seal.nthPressing = 4
        XCTAssertEqual(seal.places(on: .now), fitted)
        XCTAssertEqual(try JSONDecoder().decode(Seal.self, from: JSONEncoder().encode(seal)).places(on: .now), fitted)
    }

    /// A blank as large as a character, text too long for any seal, and characters nothing can draw.
    func testUnusualTexts() {
        XCTAssertEqual(SealLayout.places(of: "中　野", inside: .circle(radius: 0.4), font: SealGlyph.mincho).count, 3)
        XCTAssertEqual(SealLayout.places(of: String(repeating: "印", count: 60), inside: .circle(radius: 0.2), font: SealGlyph.mincho).count, 60)
        XCTAssertEqual(SealLayout.places(of: "😀", inside: .square(half: 0.4), font: SealGlyph.mincho).count, 1)
    }

    // MARK: - Fonts on this Mac

    /// A font chosen on this Mac is used and kept; where it is not there, the stamp has its typeface.
    func testFontOnThisMac() throws {
        var seal = Seal()
        seal.text = "印"
        XCTAssertEqual(seal.usedFontName, SealGlyph.mincho)
        seal.fontOnThisMac = "Helvetica"
        XCTAssertEqual(seal.usedFontName, "Helvetica")
        XCTAssertEqual(seal.charactersInMinchoInstead, ["印"], "Helvetica has no Japanese characters")
        XCTAssertEqual(SealGlyph(of: "印", isVertical: true, font: "Helvetica").outline, SealGlyph(of: "印", isVertical: true).outline)
        XCTAssertEqual(try JSONDecoder().decode(Seal.self, from: JSONEncoder().encode(seal)), seal)
        seal.fontOnThisMac = "NoSuchFont-Bold"
        XCTAssertTrue(seal.isFontMissing)
        XCTAssertEqual(seal.usedFontName, SealGlyph.mincho)
        XCTAssertEqual(seal.charactersInMinchoInstead, [])
    }

    #if os(macOS)
    func testFontsOnThisMacAreListed() async {
        let families = await InstalledFontFamily.all()
        XCTAssertTrue(families.contains { $0.hasKanji })
        XCTAssertFalse(families.first { $0.styles.contains { $0.id == "Helvetica" } }?.hasKanji ?? true)
        XCTAssertFalse(families.contains { $0.id.hasPrefix(".") }, "the system's own are not for choosing")
    }
    #endif
}
