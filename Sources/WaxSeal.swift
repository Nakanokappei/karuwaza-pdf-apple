import CoreText
import Foundation

// The wax seal (封蝋): a lump of wax with initials or a simple design pressed into it. Unlike ink it
// is opaque and stands on the paper, so it is drawn as a height at each pixel, lit from the upper left.

extension Seal {
    /// What is pressed into the wax. The designs are plain shapes, none a coat of arms. The names
    /// are written into the kept files, as those of the colors are.
    enum WaxDesign: String, Codable, CaseIterable, Identifiable, Sendable {
        case initials, star, heart, flower, leaf
        case crown, shield, fleurDeLis, key, anchor, crossedSwords, sun, moonAndStar, laurelWreath, rose
        case tree, fourLeafClover, bee, feather, horseshoe, snowflake, compassRose, cherryBlossom, dove, pawPrint
        var id: Self { self }
    }

    /// The typeface of the initials. Japanese characters are in Mincho whichever it is, as none has them.
    /// The names are written into the kept files.
    enum WaxTypeface: String, Codable, CaseIterable, Identifiable, Sendable {
        case roman, script, copperplate
        /// As on old charters and coats of arms.
        case blackletter
        var id: Self { self }

        /// The name of its font. Every Mac, iPhone and iPad has the first three; the last comes with the app.
        var fontName: String {
            switch self {
            case .roman: "Baskerville-Bold"
            case .script: "SnellRoundhand-Black"
            case .copperplate: "Copperplate-Bold"
            case .blackletter: BundledFont.blackletter.name
            }
        }

        /// How much thicker its lines are made, for a picture of side 1, so that thin ones still catch the light.
        fileprivate var addedLineWidth: CGFloat {
            switch self {
            case .roman, .blackletter: 0
            case .script: 0.0065
            case .copperplate: 0.0043
            }
        }
    }

    enum WaxColor: String, Codable, CaseIterable, Identifiable, Sendable {
        case red, burgundy, green, navy, gold
        var id: Self { self }

        /// Red, green and blue, 0 to 255, where the light falls straight on it.
        var components: SIMD3<Float> {
            switch self {
            case .red: SIMD3(186, 24, 30)
            case .burgundy: SIMD3(112, 18, 38)
            case .green: SIMD3(24, 92, 62)
            case .navy: SIMD3(30, 48, 104)
            case .gold: SIMD3(196, 148, 58)
            }
        }
    }

    /// Whether the initials are letters the typefaces for them have.
    var hasLatinInitials: Bool { initials.allSatisfy(\.isASCII) }

    /// Roman letters, as on engraved seals, each in its place; anything that is not a letter as on the
    /// other seals. The other typefaces are drawn as a line (drawWaxInitials), as their letters reach over one another.
    var waxInitialPlaces: [Place] {
        let letters = Array(initials.trimmingCharacters(in: .whitespacesAndNewlines))
        let isLatin = hasLatinInitials
        guard !isLatin || waxTypeface == .roman else { return [] }
        // A capital is lower than the square of a Japanese character, so its place is higher.
        let size = isLatin ? CGSize(width: 0.42, height: 0.42) : CGSize(width: 0.40, height: 0.32)
        return Self.places(ofLine: letters, in: CGRect(x: 0.5 - size.width / 2, y: 0.5 - size.height / 2, width: size.width,
                                                       height: size.height), font: isLatin ? waxTypeface.fontName : SealGlyph.mincho)
    }

    /// Draws initials in a typeface other than Roman into a square of side 1, as large as fits the middle.
    func drawWaxInitials(in context: CGContext) {
        let text = initials.trimmingCharacters(in: .whitespacesAndNewlines)
        guard hasLatinInitials, waxTypeface != .roman, !text.isEmpty else { return }
        let font = waxTypeface == .blackletter ? BundledFont.blackletter.font(size: 100) : nil
        let line = CTLineCreateWithAttributedString(NSAttributedString(string: text, attributes: [
            .init(kCTFontAttributeName as String): font ?? CTFontCreateWithName(waxTypeface.fontName as CFString, 100, nil),
        ]))
        let outline = CGMutablePath()
        for run in CTLineGetGlyphRuns(line) as? [CTRun] ?? [] {
            guard let used = (CTRunGetAttributes(run) as NSDictionary)[kCTFontAttributeName].map({ $0 as! CTFont }) else { continue }
            var glyphs = [CGGlyph](repeating: 0, count: CTRunGetGlyphCount(run))
            var positions = [CGPoint](repeating: .zero, count: glyphs.count)
            CTRunGetGlyphs(run, CFRange(), &glyphs)
            CTRunGetPositions(run, CFRange(), &positions)
            for (glyph, position) in zip(glyphs, positions) {
                guard let path = CTFontCreatePathForGlyph(used, glyph, nil) else { continue }
                outline.addPath(path, transform: CGAffineTransform(translationX: position.x, y: position.y))
            }
        }
        // By what is drawn and not by the letters' widths, over which a script reaches far.
        let drawn = outline.boundingBoxOfPath
        guard drawn.width > 0, drawn.height > 0 else { return }
        let scale = min(0.43 / drawn.width, 0.32 / drawn.height, 0.46 / hypot(drawn.width, drawn.height))
        context.saveGState()
        context.translateBy(x: 0.5, y: 0.5)
        context.scaleBy(x: scale, y: scale)
        context.translateBy(x: -drawn.midX, y: -drawn.midY)
        context.addPath(outline)
        context.setLineJoin(.round)
        context.setLineWidth(waxTypeface.addedLineWidth / scale)
        context.drawPath(using: waxTypeface.addedLineWidth > 0 ? .fillStroke : .fill)
        context.restoreGState()
    }
}

extension Seal.WaxDesign {

    /// Draws the design, but for initials, into the middle of a square of side 1.
    func draw(in context: CGContext) {
        context.saveGState()
        defer { context.restoreGState() }
        context.translateBy(x: 0.5, y: 0.5)
        switch self {
        case .initials: break
        case .star:
            context.addLines(between: (0..<10).map { index in
                let angle = CGFloat(index) * .pi / 5, radius: CGFloat = index.isMultiple(of: 2) ? 0.2 : 0.085
                return CGPoint(x: radius * sin(angle), y: radius * cos(angle))
            })
            context.fillPath()
        case .heart:
            context.move(to: CGPoint(x: 0, y: -0.175))
            context.addCurve(to: CGPoint(x: 0, y: 0.085), control1: CGPoint(x: -0.33, y: 0.05), control2: CGPoint(x: -0.13, y: 0.25))
            context.addCurve(to: CGPoint(x: 0, y: -0.175), control1: CGPoint(x: 0.13, y: 0.25), control2: CGPoint(x: 0.33, y: 0.05))
            context.fillPath()
        case .flower:
            for petal in 0..<6 {
                context.saveGState()
                context.rotate(by: CGFloat(petal) * .pi / 3)
                context.fillEllipse(in: CGRect(x: -0.045, y: 0.065, width: 0.09, height: 0.135))
                context.restoreGState()
            }
            context.fillEllipse(in: CGRect(x: -0.038, y: -0.038, width: 0.076, height: 0.076))
        case .leaf:
            context.rotate(by: -.pi / 5)
            context.move(to: CGPoint(x: 0, y: -0.15))
            context.addCurve(to: CGPoint(x: 0, y: 0.21), control1: CGPoint(x: -0.17, y: -0.06), control2: CGPoint(x: -0.12, y: 0.12))
            context.addCurve(to: CGPoint(x: 0, y: -0.15), control1: CGPoint(x: 0.12, y: 0.12), control2: CGPoint(x: 0.17, y: -0.06))
            context.fillPath()
            // The stalk stands out, the veins are cut into the leaf.
            context.setLineCap(.round)
            context.setLineWidth(0.018)
            context.strokeLineSegments(between: [CGPoint(x: 0, y: -0.15), CGPoint(x: 0, y: -0.21)])
            context.setStrokeColor(gray: 0, alpha: 1)
            context.setLineWidth(0.013)
            var veins = [CGPoint(x: 0, y: -0.15), CGPoint(x: 0, y: 0.17)]
            for y in [-0.09, -0.02, 0.05] {
                for side in [-1.0, 1.0] { veins += [CGPoint(x: 0, y: y), CGPoint(x: side * 0.065, y: y + 0.06)] }
            }
            context.strokeLineSegments(between: veins)
        default:
            context.scaleBy(x: 0.215, y: 0.215)
            drawFigure(in: context)
        }
    }
}

/// Turns what stands out into a lump of wax: its outline and height, the light on it, and its shadow
/// on the paper. All lengths are in parts of the picture's side.
struct Wax {
    let color: Seal.WaxColor
    let pressing: UInt32

    /// The radius of the metal seal that was pressed in, inside which the wax is flat.
    private static let pressedRadius: Float = 0.315
    /// The mean radius of the lump; it runs a little further out in places.
    private static let radius: Float = 0.435
    private static let floorHeight: Float = 0.022
    private static let rimHeight: Float = 0.052
    /// How far the design stands out of the floor.
    private static let designHeight: Float = 0.016

    /// The wax's red, green, blue and alpha at each pixel. `design` is how much of it stands out.
    func press(_ design: UnsafeBufferPointer<UInt8>, side: Int) -> [UInt8] {
        var noise = SealNoise(seed: pressing)
        // The outline in small steps around: a circle with a few slow waves, the slower the larger.
        let steps = 720
        var outline = [Float](repeating: Self.radius, count: steps)
        for count in 2...6 {
            let wave = (0.4 + 0.6 * noise.next()) * 0.034 / Float(count)
            let start = noise.next() * 2 * Float.pi
            for step in 0..<steps {
                let angle = Float(step) / Float(steps) * 2 * Float.pi
                outline[step] += wave * cos(Float(count) * angle + start)
            }
        }
        let uneven = noise.layered(side: side, cells: 6, layers: 3)
        let unit = 1 / Float(side)

        // How far inside the lump's edge each pixel is, less than 0 outside.
        var inside = [Float](repeating: 0, count: side * side)
        var height = inside
        // Blurred, so that its edges slope and catch the light.
        let raised = SealInk.blurred(SealInk.blurred(design.map { Float($0) / 255 }, side: side, reach: 2), side: side, reach: 2)
        for y in 0..<side {
            for x in 0..<side {
                let index = y * side + x
                let right = (Float(x) + 0.5) * unit - 0.5, up = 0.5 - (Float(y) + 0.5) * unit
                let distance = (right * right + up * up).squareRoot()
                let around = (atan2(up, right) / (2 * .pi) + 1) * Float(steps)
                let edge = outline[Int(around) % steps]
                inside[index] = edge - distance
                guard distance < edge else { continue }
                if distance < Self.pressedRadius {
                    // A thin line near the metal's edge, as engraved seals have.
                    let line = max(0, 1 - abs(distance - Self.pressedRadius * 0.9) / 0.006)
                    height[index] = Self.floorHeight + Self.designHeight * max(raised[index], line * 0.6)
                } else {
                    // The wax the metal pushed out: round toward the paper, steep toward the middle.
                    let share = (edge - distance) / (edge - Self.pressedRadius)
                    let top = Self.rimHeight * (0.82 + 0.36 * uneven[index])
                    if share < 0.6 {
                        let slope: Float = 1 - share / 0.6
                        height[index] = top * max(0, 1 - slope * slope).squareRoot()
                    } else {
                        let fall = (share - 0.6) / 0.4
                        height[index] = top + (Self.floorHeight - top) * fall * fall * fall
                    }
                }
            }
        }
        height = SealInk.blurred(height, side: side, reach: 2)
        // Lower than what is around it, a place gets less light.
        let around = SealInk.blurred(height, side: side, reach: 9)

        let light = SIMD3<Float>(-0.48, 0.58, 0.66)
        // Halfway between the light and the eye, which is straight above.
        let halfway = SIMD3<Float>(-0.263, 0.318, 0.911)
        let base = color.components
        var pixels = [UInt8](repeating: 0, count: side * side * 4)
        for y in 1..<side - 1 {
            for x in 1..<side - 1 {
                let index = y * side + x
                // The edge, smooth over a pixel.
                let covered = min(1, max(0, inside[index] / unit + 0.5))
                // The shadow falls to the lower right, away from the light.
                let shadow = shadow(inside, x: x, y: y, side: side)
                guard covered > 0 || shadow > 0 else { continue }
                var shown = SIMD3<Float>(repeating: 0)
                if covered > 0 {
                    let slope = SIMD2(height[index + 1] - height[index - 1], height[index - side] - height[index + side]) / (2 * unit)
                    let length = (1 + (slope * slope).sum()).squareRoot()
                    let normal = SIMD3(-slope.x, -slope.y, 1) / length
                    let facing = max(0, (normal * light).sum())
                    var shine = max(0, (normal * halfway).sum())
                    // To the 32nd power: a small bright spot, as on something smooth.
                    for _ in 0..<5 { shine *= shine }
                    let hollow = min(0.45, max(0, (around[index] - height[index]) * 26))
                    let lit = (0.34 + 0.98 * facing) * (1 - hollow) * (0.96 + 0.08 * uneven[index])
                    shown = base * lit + SIMD3(repeating: 150) * shine * (1 - hollow)
                }
                // The wax lies over its shadow, which is black.
                let alpha = covered + shadow * (1 - covered)
                shown *= covered / alpha
                for channel in 0..<3 { pixels[index * 4 + channel] = UInt8(min(255, max(0, shown[channel]))) }
                pixels[index * 4 + 3] = UInt8(alpha * 255)
            }
        }
        return pixels
    }

    /// How dark the paper is at a pixel, 0 to 1: darkest at the wax and gone a little way from it.
    private func shadow(_ inside: [Float], x: Int, y: Int, side: Int) -> Float {
        let shift = side / 90
        guard x >= shift, y >= shift else { return 0 }
        let depth = min(1, max(0, 1 + inside[(y - shift) * side + x - shift] / 0.022))
        return depth * depth * 0.38
    }
}
