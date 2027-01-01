import CoreGraphics

// The figures among the designs of a wax seal (WaxSeal.swift). All are drawn for this app; none is taken
// from the arms of a family or an institution.

extension Seal.WaxDesign {
    /// Draws a figure about the origin, within 1 of it, with y upward: white is what stands out of the wax,
    /// black what is cut into that again. Returns false for the designs that are not among these.
    @discardableResult
    func drawFigure(in context: CGContext) -> Bool {
        let pen = FigurePen(context: context)
        pen.raise()
        switch self {
        case .initials, .star, .heart, .flower, .leaf: return false
        case .crown:
            pen.fill("M -.8 .35 L -.64 -.26 L .64 -.26 L .8 .35 L .4 -.02 L 0 .62 L -.4 -.02 Z")
            pen.fill("M -.66 -.62 L .66 -.62 L .66 -.36 L -.66 -.36 Z")
            for (x, y) in [(-0.8, 0.42), (0, 0.72), (0.8, 0.42)] { pen.dot(x, y, radius: 0.11) }
            pen.cut()
            for x in [-0.4, 0, 0.4] { pen.dot(x, -0.49, radius: 0.06) }
        case .shield:
            let shield = "M -.72 .78 L .72 .78 L .72 .05 C .72 -.5 .32 -.78 0 -.95 C -.32 -.78 -.72 -.5 -.72 .05 Z"
            pen.fill(shield)
            pen.cut()
            context.scaleBy(x: 0.8, y: 0.82)
            pen.fill(shield)
            context.addPath(FigurePen.path(shield))
            context.clip()
            pen.raise()
            pen.fill("M -1 -.2 L 0 .42 L 1 -.2 L 1 -.62 L 0 0 L -1 -.62 Z")
        case .fleurDeLis:
            pen.fill("M 0 1 C .1 .75 .32 .5 .32 .2 C .32 -.05 .12 -.2 .1 -.35 L -.1 -.35 C -.12 -.2 -.32 -.05 -.32 .2 C -.32 .5 -.1 .75 0 1 Z")
            pen.fillBothSides("M .2 -.3 C .24 .1 .45 .52 .72 .5 C 1 .46 .98 .06 .72 -.06 C .8 .12 .7 .24 .6 .18 C .47 .08 .42 -.15 .42 -.3 Z")
            pen.fill("M -.5 -.46 L .5 -.46 L .5 -.28 L -.5 -.28 Z")
            pen.fill("M 0 -.95 L .15 -.46 L -.15 -.46 Z")
            pen.fillBothSides("M .2 -.46 C .22 -.64 .36 -.8 .54 -.72 C .45 -.66 .4 -.54 .4 -.46 Z")
        case .key:
            context.rotate(by: -38 * .pi / 180)
            pen.ring(0, 0.58, radius: 0.29, width: 0.16)
            pen.fill("M -.08 -.92 L .08 -.92 L .08 .3 L -.08 .3 Z")
            pen.fill("M -.18 .12 L .18 .12 L .18 .23 L -.18 .23 Z")
            pen.fill("M 0 -.9 L .44 -.9 L .44 -.72 L 0 -.72 Z")
            pen.fill("M 0 -.6 L .36 -.6 L .36 -.44 L 0 -.44 Z")
        case .anchor:
            pen.ring(0, 0.76, radius: 0.15, width: 0.1)
            pen.fill("M -.07 -.85 L .07 -.85 L .07 .62 L -.07 .62 Z")
            pen.fill("M -.44 .34 L .44 .34 L .44 .48 L -.44 .48 Z")
            pen.stroke("M -.7 -.28 C -.6 -.7 -.25 -.82 0 -.86 C .25 -.82 .6 -.7 .7 -.28", width: 0.14)
            pen.fillBothSides("M .94 -.34 L .74 .06 L .48 -.3 Z")
        case .crossedSwords:
            let sword = "M -.075 -.5 L -.075 .8 L 0 1 L .075 .8 L .075 -.5 L .27 -.5 L .27 -.62 L .06 -.62 L .06 -.84 L -.06 -.84 L -.06 -.62 L -.27 -.62 L -.27 -.5 Z"
            pen.turned(by: 45) {
                pen.fill(sword)
                pen.dot(0, -0.9, radius: 0.1)
            }
            pen.turned(by: -45) {
                // A gap in the sword below, so that this one is seen to lie over it.
                pen.cut()
                pen.fill("M -.15 -.3 L -.15 .3 L .15 .3 L .15 -.3 Z")
                pen.raise()
                pen.fill(sword)
                pen.dot(0, -0.9, radius: 0.1)
            }
        case .sun:
            pen.dot(0, 0, radius: 0.4)
            pen.around(16) { ray in
                pen.fill(ray.isMultiple(of: 2) ? "M -.1 .48 L .1 .48 L 0 .98 Z" : "M -.07 .48 L .07 .48 L 0 .78 Z")
            }
        case .moonAndStar:
            pen.dot(-0.08, 0, radius: 0.8)
            pen.cut()
            pen.dot(0.22, 0.14, radius: 0.66)
            pen.raise()
            context.addLines(between: (0..<10).map { index in
                let angle = CGFloat(index) * .pi / 5, radius: CGFloat = index.isMultiple(of: 2) ? 0.34 : 0.143
                return CGPoint(x: 0.34 + radius * sin(angle), y: 0.16 + radius * cos(angle))
            })
            context.fillPath()
        case .laurelWreath:
            for side in [1.0, -1.0] {
                context.saveGState()
                context.scaleBy(x: side, y: 1)
                context.setLineWidth(0.05)
                context.addArc(center: .zero, radius: 0.74, startAngle: -.pi / 2, endAngle: .pi / 3, clockwise: false)
                context.strokePath()
                for pair in 0..<8 {
                    pen.turned(by: -76 + CGFloat(pair) * 19.5) {
                        for (distance, lean) in [(0.88, -28.0), (0.6, 28.0)] {
                            context.saveGState()
                            context.translateBy(x: distance, y: 0.02)
                            pen.turned(by: lean) { pen.fill("M 0 -.17 C .11 -.05 .09 .1 0 .2 C -.09 .1 -.11 -.05 0 -.17 Z") }
                            context.restoreGState()
                        }
                    }
                }
                context.restoreGState()
            }
        case .rose:
            pen.around(5, from: 36) { _ in pen.fill("M -.16 .6 L 0 1 L .16 .6 Z") }
            pen.around(5) { _ in pen.dot(0, 0.5, radius: 0.37) }
            pen.cut()
            pen.around(5, from: 36) { _ in pen.stroke("M 0 .4 L 0 .74", width: 0.06) }
            pen.dot(0, 0, radius: 0.52)
            pen.raise()
            pen.around(5) { _ in pen.dot(0, 0.25, radius: 0.21) }
            pen.cut()
            pen.around(5, from: 36) { _ in pen.stroke("M 0 .1 L 0 .4", width: 0.055) }
            pen.dot(0, 0, radius: 0.2)
            pen.raise()
            pen.dot(0, 0, radius: 0.13)
        case .tree:
            for (x, y, radius) in [(0, 0.5, 0.4), (-0.44, 0.18, 0.35), (0.44, 0.18, 0.35), (0, 0.1, 0.42)] { pen.dot(x, y, radius: radius) }
            pen.fill("M -.12 -.2 L .12 -.2 C .12 -.6 .2 -.8 .42 -.92 L -.42 -.92 C -.2 -.8 -.12 -.6 -.12 -.2 Z")
            pen.cut()
            pen.stroke("M 0 -.28 L 0 .5 M 0 -.05 L .36 .22 M 0 -.05 L -.36 .22 M 0 .2 L .2 .48 M 0 .2 L -.2 .48", width: 0.055)
        case .fourLeafClover:
            pen.stroke("M 0 0 Q .02 -.6 .3 -.95", width: 0.1)
            pen.around(4, from: 45) { _ in
                pen.raise()
                pen.fill("M 0 .1 C -.5 .36 -.5 .9 -.22 .9 C -.1 .9 0 .8 0 .7 C 0 .8 .1 .9 .22 .9 C .5 .9 .5 .36 0 .1 Z")
                pen.cut()
                pen.stroke("M 0 .2 L 0 .48", width: 0.045)
            }
        case .bee:
            pen.fillBothSides("M .1 .38 C .45 .9 1.08 .74 .96 .34 C .88 .08 .4 .1 .1 .24 Z")
            pen.fillBothSides("M .14 .16 C .5 .16 .82 -.02 .72 -.26 C .56 -.42 .26 -.12 .14 .02 Z")
            // A gap around the body, which lies over the wings.
            pen.cut()
            pen.fill("M 0 .36 C .46 .3 .42 -.6 0 -1 C -.42 -.6 -.46 .3 0 .36 Z")
            pen.dot(0, 0.34, radius: 0.27)
            pen.raise()
            pen.fill("M 0 .2 C .36 .2 .34 -.55 0 -.92 C -.34 -.55 -.36 .2 0 .2 Z")
            pen.dot(0, 0.34, radius: 0.21)
            pen.dot(0, 0.65, radius: 0.15)
            pen.stroke("M .05 .72 Q .12 .92 .28 .95 M -.05 .72 Q -.12 .92 -.28 .95", width: 0.045)
            pen.cut()
            pen.stroke("M -.4 -.06 Q 0 -.16 .4 -.06 M -.4 -.28 Q 0 -.38 .4 -.28 M -.4 -.5 Q 0 -.6 .4 -.5", width: 0.08)
        case .feather:
            context.rotate(by: -35 * .pi / 180)
            pen.fill("M .05 1 C .42 .7 .42 .05 .1 -.5 L -.1 -.5 C -.38 0 -.36 .6 .05 1 Z")
            pen.stroke("M 0 -.45 L -.02 -.98", width: 0.08)
            pen.cut()
            pen.stroke("M .02 .78 L 0 -.5", width: 0.05)
            pen.stroke("M 0 -.2 L .3 .1 M 0 .12 L .34 .42 M 0 -.2 L -.28 .08 M 0 .12 L -.3 .38", width: 0.045)
        case .horseshoe:
            let middle = CGPoint(x: 0, y: 0.1), radius: CGFloat = 0.66
            context.setLineCap(.butt)
            context.setLineWidth(0.34)
            context.addArc(center: middle, radius: radius, startAngle: -1.05, endAngle: .pi + 1.05, clockwise: false)
            context.strokePath()
            pen.cut()
            for nail in 0..<7 {
                let angle = (-35 + CGFloat(nail) * 250 / 6) * .pi / 180
                pen.dot(middle.x + radius * cos(angle), middle.y + radius * sin(angle), radius: 0.06)
            }
        case .snowflake:
            pen.around(6) { _ in
                pen.stroke("M 0 0 L 0 .94 M 0 .5 L .24 .72 M 0 .5 L -.24 .72 M 0 .24 L .17 .4 M 0 .24 L -.17 .4", width: 0.085)
            }
        case .compassRose:
            pen.ring(0, 0, radius: 0.62, width: 0.06)
            pen.around(4, from: 45) { _ in pen.fill("M 0 .7 L .15 .15 L -.15 .15 Z") }
            pen.around(4) { _ in
                pen.cut()
                pen.fill("M 0 1.1 L .24 .2 L 0 0 L -.24 .2 Z")
                pen.raise()
                pen.fill("M 0 1 L .18 .18 L 0 0 L -.18 .18 Z")
                pen.cut()
                pen.stroke("M 0 .84 L 0 .1", width: 0.03)
            }
        case .cherryBlossom:
            pen.around(5) { _ in
                pen.raise()
                pen.fill("M 0 .1 C -.5 .32 -.44 .84 -.15 .97 L 0 .8 L .15 .97 C .44 .84 .5 .32 0 .1 Z")
                pen.cut()
                pen.stroke("M 0 .16 L 0 .46", width: 0.045)
                pen.dot(0, 0.5, radius: 0.05)
            }
            pen.raise()
            pen.dot(0, 0, radius: 0.1)
        case .dove:
            pen.fill("M .98 .26 L .8 .4 C .7 .58 .44 .52 .36 .32 C .2 .5 0 .9 -.42 .96 C -.3 .7 -.36 .42 -.26 .12 C -.5 -.04 -.75 -.1 -1 -.12 C -.84 -.24 -.78 -.28 -.7 -.3 C -.8 -.38 -.84 -.42 -.88 -.5 C -.7 -.48 -.56 -.46 -.45 -.44 C -.1 -.52 .52 -.4 .68 .08 C .74 .18 .84 .22 .98 .26 Z")
            pen.cut()
            pen.dot(0.66, 0.34, radius: 0.045)
            pen.stroke("M -.2 .1 C 0 .04 .14 .1 .24 .24", width: 0.05)
        case .pawPrint:
            pen.fill("M 0 .1 C .3 .1 .62 -.3 .56 -.56 C .48 -.86 .2 -.7 0 -.7 C -.2 -.7 -.48 -.86 -.56 -.56 C -.62 -.3 -.3 .1 0 .1 Z")
            for (x, y, lean) in [(-0.68, 0.14, 20.0), (-0.26, 0.54, 8), (0.26, 0.54, -8), (0.68, 0.14, -20)] {
                context.saveGState()
                context.translateBy(x: x, y: y)
                pen.turned(by: lean) { context.fillEllipse(in: CGRect(x: -0.16, y: -0.23, width: 0.32, height: 0.46)) }
                context.restoreGState()
            }
        }
        return true
    }
}

/// Draws the parts of a figure. Outlines are written as in SVG, with a space between everything, and with
/// absolute places only.
private struct FigurePen {
    let context: CGContext

    /// What is drawn from now on stands out of the wax.
    func raise() { setGray(1) }
    /// What is drawn from now on is cut into what stands out.
    func cut() { setGray(0) }

    private func setGray(_ gray: CGFloat) {
        context.setFillColor(gray: gray, alpha: 1)
        context.setStrokeColor(gray: gray, alpha: 1)
    }

    func fill(_ outline: String) {
        context.addPath(Self.path(outline))
        context.fillPath()
    }

    /// Fills an outline at the right and its mirror image at the left.
    func fillBothSides(_ outline: String) {
        fill(outline)
        context.saveGState()
        context.scaleBy(x: -1, y: 1)
        fill(outline)
        context.restoreGState()
    }

    func stroke(_ outline: String, width: CGFloat) {
        context.setLineCap(.round)
        context.setLineJoin(.round)
        context.setLineWidth(width)
        context.addPath(Self.path(outline))
        context.strokePath()
    }

    func dot(_ x: CGFloat, _ y: CGFloat, radius: CGFloat) {
        context.fillEllipse(in: CGRect(x: x - radius, y: y - radius, width: radius * 2, height: radius * 2))
    }

    func ring(_ x: CGFloat, _ y: CGFloat, radius: CGFloat, width: CGFloat) {
        context.setLineWidth(width)
        context.strokeEllipse(in: CGRect(x: x - radius, y: y - radius, width: radius * 2, height: radius * 2))
    }

    /// Draws turned counterclockwise about the origin.
    func turned(by degrees: CGFloat, _ draw: () -> Void) {
        context.saveGState()
        context.rotate(by: degrees * .pi / 180)
        draw()
        context.restoreGState()
    }

    /// Draws the same part several times, evenly around the origin.
    func around(_ count: Int, from start: CGFloat = 0, _ draw: (Int) -> Void) {
        for index in 0..<count { turned(by: start + 360 * CGFloat(index) / CGFloat(count)) { draw(index) } }
    }

    static func path(_ outline: String) -> CGPath {
        let path = CGMutablePath()
        var parts = outline.split(separator: " ")[...]
        func point() -> CGPoint {
            let place = parts.prefix(2).compactMap { Double($0) }
            parts = parts.dropFirst(2)
            assert(place.count == 2, "not a place in \(outline)")
            return place.count == 2 ? CGPoint(x: place[0], y: place[1]) : .zero
        }
        while let command = parts.popFirst() {
            switch command {
            case "M": path.move(to: point())
            case "L": path.addLine(to: point())
            case "Q":
                let control = point()
                path.addQuadCurve(to: point(), control: control)
            case "C":
                let first = point(), second = point()
                path.addCurve(to: point(), control1: first, control2: second)
            case "Z": path.closeSubpath()
            default: assertionFailure("\(command) in \(outline)")
            }
        }
        return path
    }
}
