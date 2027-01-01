import CoreGraphics
import Foundation

// Lengthening the strokes of a seal's characters, as they are when one is cut by hand: a stroke that is drawn
// longer stays as thick as it was, which scaling the character cannot do. A font does not say what its strokes are, so
// only what the outline itself shows is used: the places where a line across the character meets nothing but
// straight strokes that run the other way. The character is drawn apart there, and its strokes with it.

/// How the straight strokes of one character are lengthened, in the size the font is laid out in.
struct StrokeLengthening: Equatable, Sendable {
    /// A part of the character, from one level to another, where there are only straight strokes along this way.
    struct Stretch: Equatable, Sendable {
        let low: CGFloat, high: CGFloat
        /// How many strokes there are side by side.
        let strokes: Int
        /// How much longer it is made.
        var added: CGFloat = 0

        var length: CGFloat { high - low }
    }

    /// Those of the strokes from left to right, and of those from the bottom up.
    var across: [Stretch]
    var upward: [Stretch]

    /// Where a point of the character is when the strokes are lengthened.
    func moved(_ point: CGPoint) -> CGPoint { CGPoint(x: Self.moved(point.x, by: across), y: Self.moved(point.y, by: upward)) }

    private static func moved(_ level: CGFloat, by stretches: [Stretch]) -> CGFloat {
        stretches.reduce(level) { $0 + $1.added * min(max((level - $1.low) / $1.length, 0), 1) }
    }

    func moved(_ box: CGRect) -> CGRect {
        let low = moved(CGPoint(x: box.minX, y: box.minY)), high = moved(CGPoint(x: box.maxX, y: box.maxY))
        return CGRect(x: low.x, y: low.y, width: high.x - low.x, height: high.y - low.y)
    }

    /// The outline with its strokes lengthened.
    func moved(_ outline: CGPath) -> CGPath {
        guard (across + upward).contains(where: { $0.added != 0 }) else { return outline }
        let path = CGMutablePath()
        // In short straight lines, as the ends of a curve can be in different parts.
        outline.flattened(threshold: 0.1).applyWithBlock { element in
            switch element.pointee.type {
            case .moveToPoint: path.move(to: moved(element.pointee.points[0]))
            case .addLineToPoint: path.addLine(to: moved(element.pointee.points[0]))
            case .closeSubpath: path.closeSubpath()
            default: break
            }
        }
        return path
    }
}

extension StrokeLengthening {
    /// Thicker than any one stroke of a font, in a size of 100: where a line meets more, it runs along a stroke.
    private static let thickestStroke: CGFloat = 24
    /// How far a stroke may lean and still be straight.
    private static let largestLean: CGFloat = 0.06
    /// Shorter places than this are the joints and ends of strokes.
    private static let shortest: CGFloat = 3

    /// Finds the places in an outline where its strokes can be lengthened, none of them lengthened yet.
    init(of outline: CGPath) {
        var lines: [(from: CGPoint, to: CGPoint)] = []
        var start = CGPoint.zero, last = CGPoint.zero
        outline.flattened(threshold: 0.1).applyWithBlock { element in
            switch element.pointee.type {
            case .moveToPoint:
                start = element.pointee.points[0]
                last = start
            case .addLineToPoint:
                lines.append((last, element.pointee.points[0]))
                last = element.pointee.points[0]
            case .closeSubpath:
                lines.append((last, start))
                last = start
            default: break
            }
        }
        let turned = lines.map { (from: CGPoint(x: $0.from.y, y: $0.from.x), to: CGPoint(x: $0.to.y, y: $0.to.x)) }
        across = Self.stretches(crossedBy: turned)
        upward = Self.stretches(crossedBy: lines)
    }

    /// The stretches from the bottom up of an outline made of lines.
    private static func stretches(crossedBy lines: [(from: CGPoint, to: CGPoint)]) -> [Stretch] {
        guard let lowest = lines.map({ min($0.from.y, $0.to.y) }).min(), let highest = lines.map({ max($0.from.y, $0.to.y) }).max()
        else { return [] }
        var stretches: [Stretch] = []
        var open: (low: CGFloat, strokes: Int)?
        var level = lowest + 0.5
        while level < highest + 1 {
            let strokes = level < highest ? straightStrokes(at: level, in: lines) : nil
            if let (low, before) = open, strokes != before {
                if level - 1 - low >= shortest { stretches.append(Stretch(low: low, high: level - 1, strokes: before)) }
                open = nil
            }
            if open == nil, let strokes { open = (level, strokes) }
            level += 1
        }
        return stretches
    }

    /// How many strokes there are at a level, if all there is are straight ones.
    private static func straightStrokes(at level: CGFloat, in lines: [(from: CGPoint, to: CGPoint)]) -> Int? {
        var edges: [(x: CGFloat, turn: Int)] = []
        for (from, to) in lines where min(from.y, to.y) <= level && max(from.y, to.y) > level {
            let lean = (to.x - from.x) / (to.y - from.y)
            guard abs(lean) <= largestLean else { return nil }
            edges.append((from.x + lean * (level - from.y), to.y > from.y ? 1 : -1))
        }
        // An empty place, as between two parts of a character, is not a stroke to lengthen.
        guard !edges.isEmpty else { return nil }
        edges.sort { $0.x < $1.x }
        var inside = 0, entered: CGFloat = 0, strokes = 0
        for edge in edges {
            if inside == 0 { entered = edge.x }
            inside += edge.turn
            guard inside == 0 else { continue }
            if edge.x - entered > thickestStroke { return nil }
            strokes += 1
        }
        return strokes
    }
}
