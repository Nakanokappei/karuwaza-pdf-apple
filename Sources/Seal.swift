import CoreText
import Foundation

// A stamp (スタンプ), called a seal in the code (docs/glossary.md): a company's square one with its
// name, its round one with the name around
// a title, a date stamp as an office receives papers with (DateStamp.swift), or a wax seal
// (WaxSeal.swift). A seal is kept as what it is made from (SealStore), and its face is drawn here
// from that; pressing it is in StampImpression.swift. It is only how a stamped seal looks; nothing here signs a file, and the sheet
// (SealSheet.swift) says so. How it goes on a page is in FillInPicture.swift.

/// A seal with all it takes to draw it, but for the date of a date stamp, which is given each time it
/// is pressed. The same seal always gives the same picture, so the one placed on a page is the one
/// seen in the sheet. The names of its properties and cases are
/// written into the kept files, so renaming one loses what is kept.
struct Seal: Codable, Identifiable, Equatable, Sendable {
    enum Shape: String, Codable, CaseIterable, Identifiable, Sendable {
        /// 角印: a square frame, the text in columns from the right.
        case square
        /// 丸印: two circles, one text around between them and another in columns inside.
        case round
        /// 日付印（丸）: a circle in three bands, an organization's name, the date and a word such as 受領.
        case roundDateStamp
        /// 日付印（四角）: the same three bands in a wide rectangle.
        case rectangularDateStamp
        /// 封蝋: a lump of wax with initials or a simple design pressed into it.
        case waxSeal
        var id: Self { self }

        var isDateStamp: Bool { self == .roundDateStamp || self == .rectangularDateStamp }

        /// The usual size of a seal of this shape, in millimeters.
        var usualSize: Double {
            switch self {
            case .square: 21
            case .round: 18
            case .roundDateStamp: 27
            case .rectangularDateStamp: 40
            case .waxSeal: 25
            }
        }

        /// The sizes a seal of this shape can have, in millimeters.
        var sizes: ClosedRange<Double> {
            switch self {
            case .square, .round: 10...30
            case .roundDateStamp: 18...40
            case .rectangularDateStamp: 25...50
            case .waxSeal: 15...40
            }
        }

        /// Its height for a width of 1.
        var aspect: CGFloat { self == .rectangularDateStamp ? 0.64 : 1 }
    }

    /// The ink's color.
    enum Ink: String, Codable, CaseIterable, Identifiable, Sendable {
        case vermilion, darkVermilion, brightVermilion, orange, black, blue
        var id: Self { self }

        /// Red, green and blue, 0 to 255.
        var components: SIMD3<Float> {
            switch self {
            case .vermilion: SIMD3(200, 16, 46)
            case .darkVermilion: SIMD3(168, 28, 32)
            case .brightVermilion: SIMD3(230, 0, 18)
            case .orange: SIMD3(235, 97, 1)
            case .black: SIMD3(38, 38, 42)
            case .blue: SIMD3(30, 64, 150)
            }
        }
    }

    /// How the ink lies on the paper. One choice instead of a slider for each thing that wears an
    /// impression: they come together on paper, and most settings of their own look wrong.
    enum Texture: String, Codable, CaseIterable, Identifiable, Sendable {
        case even, natural, faint
        var id: Self { self }
    }

    var id = UUID()
    /// When it was made, which orders the kept seals.
    var madeAt = Date()
    var shape = Shape.square
    /// The text in columns: all of a square seal's, or the middle of a round one's.
    var text = ""
    /// The text around the middle of a round seal. A square seal keeps it unused.
    var ringText = ""
    var ink = Ink.vermilion
    var texture = Texture.natural
    /// How it is inked and pressed, when that was set by hand; nil is as usual for its texture.
    var inkPress: InkPress?
    /// The paper it is made for, when that was set by hand; nil is as usual for its texture.
    var paper: StampPaper?
    /// The name in the upper band of a date stamp.
    var organization = ""
    /// The word in the lower band of a date stamp, such as 受領 or RECEIVED.
    var wording = ""
    /// How a date stamp writes the date. The date itself is not kept, so that a stamp made one day
    /// is not pressed with that day's date on another.
    var dateStyle = DateStyle.yearMonthDay
    /// The letters in a wax seal whose design is initials.
    var initials = ""
    var waxDesign = WaxDesign.initials
    var waxColor = WaxColor.red
    /// Picks where the ink is thin, or how the wax ran; another number is another pressing of the same seal.
    var pressing: UInt32 = 1
    /// The length of its side, its width or its diameter on paper, in millimeters.
    var size = Shape.square.usualSize

    /// How it is inked and pressed: as set by hand, or as usual for its texture.
    var usedInkPress: InkPress { inkPress ?? .usual(for: texture, pressing: pressing) }

    /// The paper it is pressed on: as set by hand, or as usual for its texture.
    var usedPaper: StampPaper { paper ?? .usual(for: texture) }
    /// Whether it looks a little different each time it is pressed.
    var isLeftToChance: Bool {
        shape == .waxSeal || texture != .even || usedPaper != .usual(for: .even)
    }

    /// The size in points, 72 to an inch.
    var sizeInPoints: CGSize { CGSize(widthMm: size, heightMm: size * shape.aspect) }

    /// The texts this shape shows, as they are read; the others are kept unused.
    private var texts: [String] {
        let middle = columns.map { String($0) }.joined()
        return switch shape {
        case .square: [middle]
        case .round: [String(ringCharacters), middle]
        case .roundDateStamp, .rectangularDateStamp:
            [organization, wording].map { Self.lines(of: $0).map { String($0) }.joined(separator: " ") }
        case .waxSeal: waxDesign == .initials ? [initials] : []
        }
    }

    /// Whether there is nothing to press: each shape needs one of its texts, but for a wax seal with a design.
    var isBlank: Bool {
        if shape == .waxSeal, waxDesign != .initials { return false }
        return texts.joined().allSatisfy(\.isWhitespace)
    }

    /// Its words, to tell kept seals apart by when they are read out.
    var name: String { texts.filter { !$0.isEmpty }.joined(separator: " ") }

    // MARK: - Text

    /// The characters around, without what a line break or a space at either end would leave.
    var ringCharacters: [Character] {
        Array(ringText.split(whereSeparator: \.isNewline).joined().trimmingCharacters(in: Self.halfWidthSpaces))
    }

    /// The text's columns, the first at the right.
    var columns: [[Character]] { Self.columns(of: text) }

    private static let halfWidthSpaces = CharacterSet(charactersIn: " \t")

    /// Divides a text into columns: where a line ends or one of the marks people type for it
    /// stands (/ ／ | ｜ or a space), or, without any, into about as many columns as characters in
    /// each. A full-width space divides nothing: it is a blank as large as a character.
    static func columns(of text: String) -> [[Character]] {
        let columns = text.split { $0.isNewline || "/／|｜ \t".contains($0) }.map(Array.init)
        guard columns.count == 1, !text.contains(where: { $0.isNewline || "/／|｜".contains($0) }) else { return columns }
        let characters = columns[0]
        // Up to three characters are one column, as in a surname's seal.
        let count = characters.count <= 3 ? 1 : Int(Double(characters.count).squareRoot().rounded())
        let shortest = characters.count / count, longer = characters.count % count
        var rest = characters[...]
        return (0..<count).map { index in
            let column = Array(rest.prefix(shortest + (index < longer ? 1 : 0)))
            rest = rest.dropFirst(column.count)
            return column
        }
    }

    /// The characters no font here has an outline for, such as emoji, which cannot be drawn in ink.
    var charactersWithoutOutline: [Character] {
        texts.joined().filter { !$0.isWhitespace && SealGlyph(of: $0, isVertical: false).outline.isEmpty }.map { $0 }
    }

    // MARK: - Layout

    /// Where one character goes, in a square of side 1 measured from the bottom left.
    struct Place: Equatable {
        let character: Character
        let center: CGPoint
        let size: CGSize
        /// Turned counterclockwise by this, in radians.
        var angle: CGFloat = 0
        /// Whether the character is stretched to fill its place, as those in columns are.
        let isStretched: Bool
        /// Whether it stands in a column, where a long vowel mark has another shape.
        var isVertical = false
        var font = SealGlyph.mincho
    }

    /// The part of the picture's side that is the seal: a little paper is left around it, so that
    /// no edge is cut.
    static let extent: CGFloat = 0.98
    private static let frameWidth: CGFloat = 0.036
    /// The radius of the round seal's inner circle.
    private static let innerRadius: CGFloat = 0.245
    /// How far around the text goes; the gap is at the bottom.
    private static let sweep: CGFloat = 300 * .pi / 180

    /// Where every character of the seal goes. `date` is what a date stamp says.
    func places(on date: Date) -> [Place] {
        let middle = CGPoint(x: 0.5, y: 0.5)
        switch shape {
        case .square:
            let side = (Self.extent - Self.frameWidth * 2) * 0.93
            return Self.places(of: columns, in: CGRect(x: middle.x - side / 2, y: middle.y - side / 2, width: side, height: side))
        case .round:
            // The largest square in the inner circle, a little over its line's inside: characters
            // seldom reach into their corners.
            let side = Self.innerRadius * 2.0.squareRoot() * 0.97
            let ring = Self.places(of: ringCharacters, around: middle, from: Self.innerRadius + 0.01,
                                   to: Self.extent / 2 - Self.frameWidth)
            return ring + Self.places(of: columns, in: CGRect(x: middle.x - side / 2, y: middle.y - side / 2,
                                                              width: side, height: side))
        case .roundDateStamp, .rectangularDateStamp:
            return dateStampPlaces(on: date)
        case .waxSeal:
            return waxDesign == .initials ? waxInitialPlaces : []
        }
    }

    /// Columns from the right, each divided evenly by its own number of characters: a column of
    /// two has larger characters than one of four, and all reach from the top to the bottom.
    static func places(of columns: [[Character]], in area: CGRect) -> [Place] {
        columns.enumerated().flatMap { column, characters in
            let width = area.width / CGFloat(columns.count), height = area.height / CGFloat(characters.count)
            return characters.enumerated().map { row, character in
                Place(character: character,
                      center: CGPoint(x: area.maxX - width * (CGFloat(column) + 0.5), y: area.maxY - height * (CGFloat(row) + 0.5)),
                      size: CGSize(width: width * 0.95, height: height * 0.95), isStretched: true, isVertical: true)
            }
        }
    }

    /// Characters clockwise on an arc whose middle is at the top, their heads outward.
    static func places(of characters: [Character], around center: CGPoint, from inner: CGFloat, to outer: CGFloat) -> [Place] {
        let radius = (inner + outer) / 2
        let step = sweep / CGFloat(characters.count)
        return characters.enumerated().map { index, character in
            // Clockwise from the top.
            let angle = step * (CGFloat(index) + 0.5) - sweep / 2
            return Place(character: character,
                         center: CGPoint(x: center.x + radius * sin(angle), y: center.y + radius * cos(angle)),
                         size: CGSize(width: radius * step * 0.9, height: (outer - inner) * 0.8), angle: -angle, isStretched: false)
        }
    }

    // MARK: - Picture

    /// The picture's width in pixels: 720 dpi at 18 mm, 430 dpi at 30 mm and 260 dpi at 50 mm.
    static let pictureSide = 512

    /// The seal pressed once, a date stamp with `date`. `seed` picks what is left to chance; without one it
    /// is pressed as it was seen when it was made.
    func pressed(on date: Date = .now, seed: UInt32? = nil) -> StampImpression {
        StampImpression(seal: self, date: date, seed: seed ?? pressing)
    }

    /// The picture of that.
    func picture(on date: Date = .now, seed: UInt32? = nil) -> CGImage? { pressed(on: date, seed: seed).picture() }

    /// What is cut into the seal, a date stamp's with `date`; nil without the memory to draw it.
    func face(on date: Date = .now) -> SealFace? {
        let side = Self.pictureSide
        guard let shapes = CGContext(data: nil, width: side, height: side, bitsPerComponent: 8, bytesPerRow: side,
                                     space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.none.rawValue)
        else { return nil }
        // White on black: a pixel's value is how much of it the seal covers.
        shapes.scaleBy(x: CGFloat(side), y: CGFloat(side))
        shapes.setFillColor(gray: 1, alpha: 1)
        shapes.setStrokeColor(gray: 1, alpha: 1)
        draw(in: shapes, on: date)
        guard let data = shapes.data?.assumingMemoryBound(to: UInt8.self) else { return nil }
        return SealFace(side: side, covered: Array(UnsafeBufferPointer(start: data, count: side * side)))
    }

    /// Draws the frame and the characters, evenly, into a square of side 1. Of a wax seal, what
    /// stands out where the wax was pressed.
    private func draw(in context: CGContext, on date: Date) {
        let edge = CGRect(x: 0, y: 0, width: 1, height: 1).insetBy(dx: (1 - Self.extent) / 2, dy: (1 - Self.extent) / 2)
        let frame = edge.insetBy(dx: Self.frameWidth / 2, dy: Self.frameWidth / 2)
        context.setLineWidth(Self.frameWidth)
        switch shape {
        case .square:
            // Corners of a cut stone are never quite sharp.
            context.addPath(CGPath(roundedRect: frame, cornerWidth: 0.012, cornerHeight: 0.012, transform: nil))
            context.strokePath()
        case .round:
            context.strokeEllipse(in: frame)
            context.setLineWidth(Self.frameWidth * 0.6)
            context.strokeEllipse(in: CGRect(x: 0.5, y: 0.5, width: 0, height: 0)
                .insetBy(dx: -Self.innerRadius, dy: -Self.innerRadius))
        case .roundDateStamp, .rectangularDateStamp:
            drawDateStampFrame(in: context)
        case .waxSeal:
            drawWaxDesign(in: context)
        }
        for place in places(on: date) {
            SealGlyph(of: place.character, isVertical: place.isVertical, font: place.font).draw(at: place, in: context)
        }
    }
}

/// The outline of one character of a seal.
struct SealGlyph {
    /// The heaviest Mincho every Mac, iPhone and iPad has.
    static let mincho = "HiraMinProN-W6"
    private static let fontSize: CGFloat = 100
    /// How much thicker its lines are made, as cut ones are thicker than printed ones, in the size
    /// it is laid out in: a larger character gets thicker lines. Only the Mincho's, as the lines of
    /// the other fonts are thick already and would close up.
    private let addedLineWidth: CGFloat
    /// How much of its place's height a character takes up in the font.
    private static let inkHeight = fontSize * 0.9
    /// How wide the character is for a place of height 1, unstretched.
    var widthForHeight: CGFloat { width / Self.inkHeight }
    /// Never stretched more than this one way than the other.
    private static let largestStretch: CGFloat = 2.8

    let outline: CGPath
    private let width: CGFloat
    /// The middle of the font's square above the baseline.
    private static let middle = fontSize * 0.38

    /// `isVertical` picks the shape a character has in a column: a long vowel mark stands there.
    init(of character: Character, isVertical: Bool, font fontName: String = Self.mincho) {
        addedLineWidth = fontName == Self.mincho ? Self.fontSize * 0.045 : 0
        let font = CTFontCreateWithName(fontName as CFString, Self.fontSize, nil)
        func line(isVertical: Bool) -> CTLine {
            CTLineCreateWithAttributedString(NSAttributedString(string: String(character), attributes: [
                .init(kCTFontAttributeName as String): font,
                .init(kCTVerticalFormsAttributeName as String): isVertical,
            ]))
        }
        var shaped = line(isVertical: false)
        width = max(CTLineGetTypographicBounds(shaped, nil, nil, nil), 1)
        // Letters narrower than the square of a Japanese character would lie on their side in
        // vertical text; on a seal they stand.
        if isVertical, width == Self.fontSize { shaped = line(isVertical: true) }
        let outline = CGMutablePath()
        var start: CGPoint?
        for run in CTLineGetGlyphRuns(shaped) as? [CTRun] ?? [] {
            // A character Hiragino lacks comes in a run with the font the system chose for it.
            let used = (CTRunGetAttributes(run) as NSDictionary)[kCTFontAttributeName].map { $0 as! CTFont } ?? font
            var glyphs = [CGGlyph](repeating: 0, count: CTRunGetGlyphCount(run))
            var positions = [CGPoint](repeating: .zero, count: glyphs.count)
            CTRunGetGlyphs(run, CFRange(), &glyphs)
            CTRunGetPositions(run, CFRange(), &positions)
            for (glyph, position) in zip(glyphs, positions) {
                // Vertical text is measured from the top middle of the character; its first glyph
                // is put where that of horizontal text is.
                let origin = start ?? position
                start = origin
                guard let path = CTFontCreatePathForGlyph(used, glyph, nil) else { continue }
                outline.addPath(path, transform: CGAffineTransform(translationX: position.x - origin.x, y: position.y - origin.y))
            }
        }
        self.outline = outline
    }

    func draw(at place: Seal.Place, in context: CGContext) {
        var scale = CGSize(width: place.size.width / width, height: place.size.height / Self.inkHeight)
        if place.isStretched {
            // A seal's characters are not kept square but fill their places, up to a limit.
            scale = CGSize(width: min(scale.width, scale.height * Self.largestStretch),
                           height: min(scale.height, scale.width * Self.largestStretch))
        } else {
            let even = min(scale.width, scale.height)
            scale = CGSize(width: even, height: even)
        }
        context.saveGState()
        context.translateBy(x: place.center.x, y: place.center.y)
        context.rotate(by: place.angle)
        context.scaleBy(x: scale.width, y: scale.height)
        context.translateBy(x: -width / 2, y: -Self.middle)
        context.addPath(outline)
        context.setLineWidth(addedLineWidth)
        context.setLineJoin(.round)
        // A line of width 0 would still be drawn, as thin as the picture allows.
        context.drawPath(using: addedLineWidth > 0 ? .fillStroke : .fill)
        context.restoreGState()
    }
}

extension Seal {
    /// Reads a kept seal. What later versions added is missing in one kept before, and then has the
    /// value a new seal has; the first properties must all be there, or the file is something else.
    init(from decoder: any Decoder) throws {
        let kept = try decoder.container(keyedBy: CodingKeys.self)
        self.init()
        id = try kept.decode(UUID.self, forKey: .id)
        madeAt = try kept.decode(Date.self, forKey: .madeAt)
        shape = try kept.decode(Shape.self, forKey: .shape)
        text = try kept.decode(String.self, forKey: .text)
        ringText = try kept.decode(String.self, forKey: .ringText)
        ink = try kept.decode(Ink.self, forKey: .ink)
        texture = try kept.decode(Texture.self, forKey: .texture)
        pressing = try kept.decode(UInt32.self, forKey: .pressing)
        size = try kept.decode(Double.self, forKey: .size)
        organization = try kept.decodeIfPresent(String.self, forKey: .organization) ?? organization
        wording = try kept.decodeIfPresent(String.self, forKey: .wording) ?? wording
        dateStyle = try kept.decodeIfPresent(DateStyle.self, forKey: .dateStyle) ?? dateStyle
        initials = try kept.decodeIfPresent(String.self, forKey: .initials) ?? initials
        waxDesign = try kept.decodeIfPresent(WaxDesign.self, forKey: .waxDesign) ?? waxDesign
        waxColor = try kept.decodeIfPresent(WaxColor.self, forKey: .waxColor) ?? waxColor
        inkPress = try kept.decodeIfPresent(InkPress.self, forKey: .inkPress)
        paper = try kept.decodeIfPresent(StampPaper.self, forKey: .paper)
    }
}
