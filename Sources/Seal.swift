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
        /// 丸印: two circles, one text around between them and another in columns inside; or, without the
        /// outer ring, one circle around the columns.
        case round
        /// 日付印（丸）: a circle in three bands, an organization's name, the date and a word such as 受領.
        case roundDateStamp
        /// 日付印（四角）: the same three bands in a wide rectangle.
        case rectangularDateStamp
        /// 封蝋: a lump of wax with initials or a simple design pressed into it.
        case waxSeal
        /// A face made from a picture, such as one of a stamp the person has.
        case custom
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
            case .custom: 21
            }
        }

        /// The sizes a seal of this shape can have, in millimeters.
        var sizes: ClosedRange<Double> {
            switch self {
            case .square, .round: 10...30
            case .roundDateStamp: 18...40
            case .rectangularDateStamp: 25...50
            case .waxSeal: 15...40
            case .custom: 10...50
            }
        }

        /// Its height for a width of 1.
        var aspect: CGFloat { self == .rectangularDateStamp ? 0.64 : 1 }
    }

    /// The ink's color.
    enum Ink: String, Codable, CaseIterable, Identifiable, Sendable {
        case vermilion
        /// Called blue at first, which stamps kept since then still have in their files.
        case indigo = "blue"
        case black
        var id: Self { self }

        /// Red, green and blue, 0 to 255.
        var components: SIMD3<Float> {
            switch self {
            case .vermilion: SIMD3(200, 16, 46)
            case .indigo: SIMD3(24, 66, 120)
            case .black: SIMD3(38, 38, 42)
            }
        }

        /// Reads the color of a kept stamp. The other reds there were at first have become vermilion.
        init(from decoder: any Decoder) throws {
            let name = try decoder.singleValueContainer().decode(String.self)
            let isFormerRed = ["darkVermilion", "brightVermilion", "orange"].contains(name)
            guard let ink = isFormerRed ? .vermilion : Self(rawValue: name) else {
                throw DecodingError.dataCorrupted(.init(codingPath: decoder.codingPath, debugDescription: "An ink color not known here"))
            }
            self = ink
        }
    }

    /// The typeface of its characters: one of the three with Japanese characters that every Mac, iPhone and
    /// iPad has, or one that comes with the app, so that a seal looks the same on each.
    enum Typeface: String, Codable, CaseIterable, Identifiable, Sendable {
        case mincho, gothic, roundGothic
        /// 隷書, the script of old inscriptions that seals are often cut in.
        case clerical
        var id: Self { self }

        /// Those a seal of a shape can have: the thin figures of Clerical are not for a date.
        static func choices(for shape: Shape) -> [Self] { allCases.filter { $0 != .clerical || !shape.isDateStamp } }

        /// The name of its font, in the weight that suits a seal.
        var fontName: String {
            switch self {
            case .mincho: SealGlyph.mincho
            case .gothic: "HiraginoSans-W6"
            case .roundGothic: SealGlyph.roundGothic
            case .clerical: SealGlyph.clerical
            }
        }
    }

    /// What it is cut from, which decides how its ink lies on the paper (InkTransfer).
    enum Material: String, Codable, CaseIterable, Identifiable, Sendable {
        case stone
        /// Called resin at first, which stamps kept since then still have in their files.
        case buffaloHorn = "resin"
        case boxwood
        /// Soaked with its own ink, unlike the others, which are dabbed with it.
        case rubber
        var id: Self { self }

        /// Whether its ink gets less from one pressing to the next.
        var runsOutOfInk: Bool { self != .rubber }
    }

    /// How large the circle in the middle of a round seal is, inside its outer ring.
    enum MiddleCircle: String, Codable, CaseIterable, Identifiable, Sendable {
        case small, medium, large
        var id: Self { self }

        /// For a picture of side 1. The larger it is, the smaller the characters around it are.
        var radius: CGFloat {
            switch self {
            case .small: 0.2
            case .medium: 0.245
            case .large: 0.3
            }
        }
    }

    /// How many pressings there are from one inking to the next.
    static let nthPressings = 1...4

    var id = UUID()
    /// When it was made, which orders the kept seals.
    var madeAt = Date()
    var shape = Shape.square
    /// The text in columns: all of a square seal's, or the middle of a round one's.
    var text = ""
    /// The text around the middle of a round seal. A seal without an outer ring keeps it unused.
    var ringText = ""
    /// Whether a round seal has a ring with a text around its middle, or is one circle only.
    var hasOuterRing = true
    var middleCircle = MiddleCircle.medium
    /// The face of a custom stamp; the others keep it unused.
    var facePicture: FacePicture?
    /// The typeface chosen for it; nil is the usual one of its shape.
    var typeface: Typeface?
    var ink = Ink.vermilion
    /// What was chosen for it; a date stamp keeps it unused (usedMaterial).
    var material = Material.boxwood
    /// Which pressing it shows since the face was inked, the first being 1. Rubber keeps it unused.
    var nthPressing = 1
    /// How it is pressed, when that was set by hand; nil leaves it to chance, close to the usual.
    var inkPress: InkPress?
    /// The name in the upper band of a date stamp.
    var organization = ""
    /// The word in the lower band of a date stamp, such as 受領 or RECEIVED.
    var wording = ""
    /// How a date stamp writes the date. The date itself is not kept, so that a stamp made one day
    /// is not pressed with that day's date on another.
    var dateStyle = DateStyle.yearMonthDay
    /// The letters in a wax seal whose design is initials.
    var initials = ""
    var waxTypeface = WaxTypeface.roman
    var waxDesign = WaxDesign.initials
    var waxColor = WaxColor.red
    /// Picks where the ink is thin, or how the wax ran; another number is another pressing of the same seal.
    var pressing: UInt32 = 1
    /// The length of its side, its width or its diameter on paper, or of a custom one's longer side, in millimeters.
    var size = Shape.square.usualSize

    /// Date stamps are always rubber.
    var usedMaterial: Material { shape.isDateStamp ? .rubber : material }

    /// The one chosen, or else Mincho as on carved seals, and on date stamps the Gothic of rubber ones,
    /// legible at the size of a long name in a narrow band. One chosen that the shape cannot have waits
    /// for a shape that can.
    var usedTypeface: Typeface {
        if let typeface, Typeface.choices(for: shape).contains(typeface) { return typeface }
        return shape.isDateStamp ? .gothic : .mincho
    }

    /// How it is pressed: as set by hand, or close to the usual.
    var usedInkPress: InkPress { inkPress ?? .usual(pressing: pressing) }

    /// Picks what is uneven about its face, such as the grain of its stone. It goes with the stamp, so that
    /// the same places are thin each time it is pressed. Not a hash value, which is another at every launch.
    var faceSeed: UInt32 {
        withUnsafeBytes(of: id.uuid) { $0.reduce(2_166_136_261) { ($0 ^ UInt32($1)) &* 16_777_619 } }
    }

    /// The part of a square of side 1 its picture takes up, in the middle of it.
    var extentInSquare: CGSize {
        guard shape == .custom else { return CGSize(width: 1, height: shape.aspect) }
        guard let proportions = facePicture?.proportions else { return CGSize(width: 1, height: 1) }
        // With as much paper around it as the others have.
        return CGSize(width: proportions.width * Self.extent + 1 - Self.extent, height: proportions.height * Self.extent + 1 - Self.extent)
    }

    /// The size in points, 72 to an inch.
    var sizeInPoints: CGSize { CGSize(widthMm: size * extentInSquare.width, heightMm: size * extentInSquare.height) }

    /// The texts this shape shows, as they are read; the others are kept unused.
    private var texts: [String] {
        let middle = columns.map { String($0) }.joined()
        return switch shape {
        case .square: [middle]
        case .round: hasOuterRing ? [String(ringCharacters), middle] : [middle]
        case .roundDateStamp, .rectangularDateStamp:
            [organization, wording].map { Self.lines(of: $0).map { String($0) }.joined(separator: " ") }
        case .waxSeal: waxDesign == .initials ? [initials] : []
        case .custom: []
        }
    }

    /// Whether there is nothing to press: each shape needs one of its texts, but for a wax seal with a design
    /// and a custom stamp, which needs its picture.
    var isBlank: Bool {
        if shape == .custom { return facePicture == nil }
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

    /// The characters Clerical does not have, each once, which are in Mincho instead.
    var charactersInMinchoInstead: [Character] {
        guard shape != .waxSeal, usedTypeface == .clerical else { return [] }
        let cut = texts.joined().filter { !$0.isWhitespace && !charactersWithoutOutline.contains($0) }
        return cut.enumerated().filter { index, character in
            SealGlyph.isMissingInClerical(character) && !cut.prefix(index).contains(character)
        }.map(\.element)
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
    static let frameWidth: CGFloat = 0.036
    /// How far around the text goes; the gap is at the bottom.
    private static let sweep: CGFloat = 300 * .pi / 180

    /// Where every character of the seal goes. `date` is what a date stamp says.
    func places(on date: Date) -> [Place] {
        let middle = CGPoint(x: 0.5, y: 0.5)
        switch shape {
        case .square:
            let side = (Self.extent - Self.frameWidth * 2) * 0.93
            return Self.places(of: columns, in: CGRect(x: middle.x - side / 2, y: middle.y - side / 2, width: side, height: side),
                               font: usedTypeface.fontName)
        case .round where !hasOuterRing:
            return Self.places(of: columns, in: Self.area(for: columns, inCircleAround: middle), font: usedTypeface.fontName)
        case .round:
            // The largest square in the inner circle, a little over its line's inside: characters
            // seldom reach into their corners.
            let side = middleCircle.radius * 2.0.squareRoot() * 0.97
            let ring = Self.places(of: ringCharacters, around: middle, from: middleCircle.radius + 0.01,
                                   to: Self.extent / 2 - Self.frameWidth, font: usedTypeface.fontName)
            return ring + Self.places(of: columns, in: CGRect(x: middle.x - side / 2, y: middle.y - side / 2,
                                                              width: side, height: side),
                                     font: usedTypeface.fontName)
        case .roundDateStamp, .rectangularDateStamp:
            return dateStampPlaces(on: date)
        case .waxSeal:
            return waxDesign == .initials ? waxInitialPlaces : []
        case .custom:
            return []
        }
    }

    /// The area for the columns of a seal that is one circle. It reaches the circle with its corners, and is
    /// as much higher than wide as the columns are longer than many: a surname in one column stands tall, as
    /// on a personal seal, rather than being pulled wide.
    private static func area(for columns: [[Character]], inCircleAround center: CGPoint) -> CGRect {
        let longest = CGFloat(max(columns.map(\.count).max() ?? 1, 1))
        let aspect = min(max((CGFloat(max(columns.count, 1)) / longest).squareRoot(), 0.55), 1.8)
        let diagonal = (extent - frameWidth * 2) * 0.97
        let height = diagonal / (1 + aspect * aspect).squareRoot()
        return CGRect(x: center.x - height * aspect / 2, y: center.y - height / 2, width: height * aspect, height: height)
    }

    /// Columns from the right, each divided evenly by its own number of characters: a column of
    /// two has larger characters than one of four, and all reach from the top to the bottom.
    static func places(of columns: [[Character]], in area: CGRect, font: String = SealGlyph.mincho) -> [Place] {
        columns.enumerated().flatMap { column, characters in
            let width = area.width / CGFloat(columns.count), height = area.height / CGFloat(characters.count)
            return characters.enumerated().map { row, character in
                Place(character: character,
                      center: CGPoint(x: area.maxX - width * (CGFloat(column) + 0.5), y: area.maxY - height * (CGFloat(row) + 0.5)),
                      size: CGSize(width: width * 0.95, height: height * 0.95), isStretched: true, isVertical: true, font: font)
            }
        }
    }

    /// Characters clockwise on an arc whose middle is at the top, their heads outward.
    static func places(of characters: [Character], around center: CGPoint, from inner: CGFloat, to outer: CGFloat,
                       font: String = SealGlyph.mincho) -> [Place] {
        let radius = (inner + outer) / 2
        let step = sweep / CGFloat(characters.count)
        return characters.enumerated().map { index, character in
            // Clockwise from the top.
            let angle = step * (CGFloat(index) + 0.5) - sweep / 2
            return Place(character: character,
                         center: CGPoint(x: center.x + radius * sin(angle), y: center.y + radius * cos(angle)),
                         size: CGSize(width: radius * step * 0.9, height: (outer - inner) * 0.8), angle: -angle, isStretched: false, font: font)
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
        let characters = shape.isDateStamp ? datePlaces(on: date).map { place in
            SealFace.DateCharacter(character: place.character, area: CGRect(
                x: (place.center.x - place.size.width / 2) * CGFloat(side), y: (1 - place.center.y - place.size.height / 2) * CGFloat(side),
                width: place.size.width * CGFloat(side), height: place.size.height * CGFloat(side)))
        } : []
        return SealFace(side: side, covered: Array(UnsafeBufferPointer(start: data, count: side * side)), dateCharacters: characters)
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
            if hasOuterRing {
                context.setLineWidth(Self.frameWidth * 0.6)
                context.strokeEllipse(in: CGRect(x: 0.5, y: 0.5, width: 0, height: 0)
                    .insetBy(dx: -middleCircle.radius, dy: -middleCircle.radius))
            }
        case .roundDateStamp, .rectangularDateStamp:
            drawDateStampFrame(in: context)
        case .waxSeal:
            if waxDesign == .initials { drawWaxInitials(in: context) } else { waxDesign.draw(in: context) }
        case .custom:
            if let image = facePicture?.image {
                let part = extentInSquare, paper = 1 - Self.extent
                context.interpolationQuality = .high
                context.draw(image, in: CGRect(x: 0.5 - (part.width - paper) / 2, y: 0.5 - (part.height - paper) / 2,
                                               width: part.width - paper, height: part.height - paper))
            }
        }
        for place in places(on: date) {
            SealGlyph(of: place.character, isVertical: place.isVertical, font: place.font).draw(at: place, in: context)
        }
    }
}

/// A font that comes with the app, in Sources/Fonts with its own terms. It is read from its file and not
/// registered, so it is in no list of fonts.
struct BundledFont: Sendable {
    /// Aoyagi Reisho Shimo, written by Aoyagi Kozan and made into a font by SIMO. Whoever passes it on may not
    /// charge for it, and has to pass on the two documents beside it as well.
    static let clerical = BundledFont(name: "aoyagireisyosimo2", file: "aoyagireisyosimo_ttf_2_01")
    /// UnifrakturCook by j. 'mach' wust and Peter Wiegel, under the SIL Open Font License beside it.
    static let blackletter = BundledFont(name: "UnifrakturCook-Bold", file: "UnifrakturCook-Bold")

    /// Its PostScript name.
    let name: String
    let file: String

    /// Nil if the file is not there.
    func font(size: CGFloat) -> CTFont? {
        Bundle.main.url(forResource: file, withExtension: "ttf")
            .flatMap { CTFontManagerCreateFontDescriptorsFromURL($0 as CFURL) as? [CTFontDescriptor] }?.first
            .map { CTFontCreateWithFontDescriptor($0, size, nil) }
    }
}

/// The outline of one character of a seal.
struct SealGlyph {
    /// The heaviest Mincho every Mac, iPhone and iPad has.
    static let mincho = "HiraMinProN-W6"
    /// The only weight there is of it.
    static let roundGothic = "HiraMaruProN-W4"
    static let clerical = BundledFont.clerical.name
    private static let fontSize: CGFloat = 100

    /// Clerical in the size characters are laid out in, kept as it is asked for each character. Never changed,
    /// so any thread may use it.
    nonisolated(unsafe) private static let clericalFont = BundledFont.clerical.font(size: fontSize)

    /// Whether Clerical cannot draw a character. For thousands it says it can, but has an empty outline.
    static func isMissingInClerical(_ character: Character) -> Bool {
        guard let clericalFont else { return true }
        var units = Array(String(character).utf16)
        var glyphs = [CGGlyph](repeating: 0, count: units.count)
        guard CTFontGetGlyphsForCharacters(clericalFont, &units, &glyphs, units.count) else { return true }
        return CTFontCreatePathForGlyph(clericalFont, glyphs[0], nil)?.isEmpty ?? true
    }

    /// How much thicker its lines are made, as cut ones are thicker than printed ones, in the size
    /// it is laid out in: a larger character gets thicker lines. Only those of the fonts with thin lines,
    /// as others are thick already and would close up.
    private let addedLineWidth: CGFloat
    /// How much of its place's height a character takes up in the font.
    private let inkHeight: CGFloat
    /// How wide the character is for a place of height 1, unstretched.
    var widthForHeight: CGFloat { width / inkHeight }
    /// Never stretched more than this one way than the other.
    private static let largestStretch: CGFloat = 2.8

    let outline: CGPath
    private let width: CGFloat
    /// The middle of the font's square above the baseline.
    private let middle: CGFloat

    /// `isVertical` picks the shape a character has in a column: a long vowel mark stands there. One that
    /// Clerical does not have is in Mincho, rather than in whatever the system would choose.
    init(of character: Character, isVertical: Bool, font chosenFont: String = Self.mincho) {
        let fontName = chosenFont == Self.clerical && Self.isMissingInClerical(character) ? Self.mincho : chosenFont
        // The characters of Clerical are wide and low: measured over the common kanji, 0.80 of the font's
        // size high where those of Mincho are 0.92, and their middle is lower.
        inkHeight = Self.fontSize * (fontName == Self.clerical ? 0.78 : 0.9)
        middle = Self.fontSize * (fontName == Self.clerical ? 0.354 : 0.38)
        addedLineWidth = switch fontName {
        case Self.mincho, Self.clerical: Self.fontSize * 0.045
        case Self.roundGothic: Self.fontSize * 0.05
        default: 0
        }
        let font = fontName == Self.clerical ? Self.clericalFont! : CTFontCreateWithName(fontName as CFString, Self.fontSize, nil)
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
        if isVertical, fontName == Self.clerical, Self.turnedInColumns.contains(character) {
            // Clerical has no other shape of it for a column, so it is turned clockwise around its middle.
            var turn = CGAffineTransform(translationX: width / 2, y: middle).rotated(by: -.pi / 2).translatedBy(x: -width / 2, y: -middle)
            self.outline = outline.copy(using: &turn) ?? outline
        } else {
            self.outline = outline
        }
    }

    /// Long vowel marks, dashes and brackets, which follow the direction of the text.
    private static let turnedInColumns: Set<Character> = ["ー", "―", "－", "～", "〜", "…", "（", "）", "「", "」", "『", "』", "【", "】"]

    func draw(at place: Seal.Place, in context: CGContext) {
        var scale = CGSize(width: place.size.width / width, height: place.size.height / inkHeight)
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
        context.translateBy(x: -width / 2, y: -middle)
        context.addPath(outline)
        context.setLineWidth(addedLineWidth)
        context.setLineJoin(.round)
        // A line of width 0 would still be drawn, as thin as the picture allows.
        context.drawPath(using: addedLineWidth > 0 ? .fillStroke : .fill)
        context.restoreGState()
    }
}

extension Seal {
    private enum CodingKeys: String, CodingKey {
        case id, madeAt, shape, text, ringText, hasOuterRing, middleCircle, facePicture, typeface, ink, material, nthPressing, inkPress, organization, wording, dateStyle
        case initials, waxTypeface, waxDesign, waxColor, pressing, size
        /// What earlier versions have instead of the material and the pressing.
        case texture
    }

    /// How the ink looked in versions before there were materials. Files still say it, as those versions do
    /// not read a stamp without it.
    private enum Texture: String, Codable {
        case even, natural, faint

        /// The pressing that looks most like it, with boxwood.
        var nthPressing: Int {
            switch self {
            case .even: 1
            case .natural: 2
            case .faint: 3
            }
        }

        init(nthPressing: Int) { self = nthPressing <= 1 ? .even : nthPressing == 2 ? .natural : .faint }
    }

    /// Writes all it is made from.
    func encode(to encoder: any Encoder) throws {
        var kept = encoder.container(keyedBy: CodingKeys.self)
        try kept.encode(id, forKey: .id)
        try kept.encode(madeAt, forKey: .madeAt)
        try kept.encode(shape, forKey: .shape)
        try kept.encode(text, forKey: .text)
        try kept.encode(ringText, forKey: .ringText)
        try kept.encode(hasOuterRing, forKey: .hasOuterRing)
        try kept.encode(middleCircle, forKey: .middleCircle)
        try kept.encodeIfPresent(facePicture, forKey: .facePicture)
        try kept.encodeIfPresent(typeface, forKey: .typeface)
        try kept.encode(ink, forKey: .ink)
        try kept.encode(material, forKey: .material)
        try kept.encode(nthPressing, forKey: .nthPressing)
        try kept.encode(Texture(nthPressing: usedMaterial.runsOutOfInk ? nthPressing : 1), forKey: .texture)
        try kept.encodeIfPresent(inkPress, forKey: .inkPress)
        try kept.encode(organization, forKey: .organization)
        try kept.encode(wording, forKey: .wording)
        try kept.encode(dateStyle, forKey: .dateStyle)
        try kept.encode(initials, forKey: .initials)
        try kept.encode(waxTypeface, forKey: .waxTypeface)
        try kept.encode(waxDesign, forKey: .waxDesign)
        try kept.encode(waxColor, forKey: .waxColor)
        try kept.encode(pressing, forKey: .pressing)
        try kept.encode(size, forKey: .size)
    }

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
        let texture = try kept.decode(Texture.self, forKey: .texture)
        // One kept before there were materials becomes boxwood, at the pressing that looks most like it did.
        material = try kept.decodeIfPresent(Material.self, forKey: .material) ?? .boxwood
        nthPressing = try kept.decodeIfPresent(Int.self, forKey: .nthPressing) ?? texture.nthPressing
        nthPressing = min(max(nthPressing, Self.nthPressings.lowerBound), Self.nthPressings.upperBound)
        pressing = try kept.decode(UInt32.self, forKey: .pressing)
        size = try kept.decode(Double.self, forKey: .size)
        hasOuterRing = try kept.decodeIfPresent(Bool.self, forKey: .hasOuterRing) ?? hasOuterRing
        middleCircle = try kept.decodeIfPresent(MiddleCircle.self, forKey: .middleCircle) ?? middleCircle
        facePicture = try kept.decodeIfPresent(FacePicture.self, forKey: .facePicture)
        typeface = try kept.decodeIfPresent(Typeface.self, forKey: .typeface)
        organization = try kept.decodeIfPresent(String.self, forKey: .organization) ?? organization
        wording = try kept.decodeIfPresent(String.self, forKey: .wording) ?? wording
        dateStyle = try kept.decodeIfPresent(DateStyle.self, forKey: .dateStyle) ?? dateStyle
        initials = try kept.decodeIfPresent(String.self, forKey: .initials) ?? initials
        waxTypeface = try kept.decodeIfPresent(WaxTypeface.self, forKey: .waxTypeface) ?? waxTypeface
        waxDesign = try kept.decodeIfPresent(WaxDesign.self, forKey: .waxDesign) ?? waxDesign
        waxColor = try kept.decodeIfPresent(WaxColor.self, forKey: .waxColor) ?? waxColor
        inkPress = try kept.decodeIfPresent(InkPress.self, forKey: .inkPress)
    }
}
