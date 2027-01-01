import CoreGraphics
import Foundation
import os

// How the text of a square seal, or in the middle of a round one, is laid out on the face (章法 and 布字 to those who cut
// seals). The characters are never bent to the shape of the seal: each is only moved and made
// wider, narrower, higher or lower, so that its strokes stay as they are written.
//
// It goes in steps. First all characters, as they are written and in one size, stand in their columns and are
// enlarged together until one of them comes to the outer edge of the seal's line somewhere. That is the size of the
// text, and where it ends unless the text is fitted to the seal. If it is, each character then grows into the room that is left around it, and none gets smaller. Each way to divide
// the text into columns is laid out so, and the one that comes out best is taken. Last, straight strokes are lengthened
// (SealStrokes.swift): in place of some of the growing to one side, so that the strokes of a wide or high character stay
// as thick as the others, and into the room that is still empty; and all together are moved to the middle. Nothing is
// left to chance, so the same text is always laid out alike, and nothing here knows about ink.

/// The layout of one text on the face of one seal. All measures are for a picture of side 1, from the middle of the seal.
struct SealLayout {
    typealias Vector = SIMD2<Double>

    /// The seal up to the outer edge of its line, which the strokes that reach it share.
    enum Face: Hashable, Sendable {
        case circle(radius: CGFloat)
        case square(half: CGFloat)

        var isCircle: Bool { if case .circle = self { true } else { false } }

        /// From the middle to the nearest of the edge.
        var reach: Double {
            switch self {
            case .circle(let radius): Double(radius)
            case .square(let half): Double(half)
            }
        }

        /// How far a point is inside the edge; negative outside.
        func depth(of point: Vector) -> Double {
            switch self {
            case .circle(let radius): return Double(radius) - (point * point).sum().squareRoot()
            case .square(let half):
                let inside = Vector(Double(half) - abs(point.x), Double(half) - abs(point.y))
                let corner = Double(Seal.squareCorner + Seal.frameWidth / 2)
                guard inside.max() < corner else { return inside.min() }
                let way = Vector(repeating: corner) - inside
                return corner - (way * way).sum().squareRoot()
            }
        }
    }

    // MARK: - What makes a layout good

    /// Left free between characters, as part of the way from the middle to the seal's edge, for a seal with one; the more
    /// there are in a row, the less.
    static let gapBetweenCharacters = 0.1
    /// How much of the gap stays free once the characters no longer have one size. Without this, one that reaches the
    /// edge above could not get wider either, as the width of its strokes grows a little with it.
    private static let gapAfterwards = 0.9
    /// Left free along the edge, as part of the way to it, which is too little to be seen: as curves are measured in straight
    /// pieces, something could go over it otherwise. While all have one size it is more, for the same reason as the gap.
    private static let marginAtEdge = 0.003, marginAtEdgeInOneSize = 0.008
    /// A character never gets this many times as wide for its height as it is written, or the other way.
    static let largestStretch = 1.5
    /// Nor does it get this many times as large as it was when all had one size: one alone in its column would dwarf the others.
    private static let largestGrowth = 1.35
    /// What stretching a character costs against the size it wins.
    private static let costOfStretch = 0.5
    /// What it costs to get away from where it stood among the others in one size: more to the side, where a column would
    /// no longer be straight.
    private static let costOfMovingAway = Vector(10, 4)
    /// What the largest empty place costs, and standing heavier on one side.
    private static let costOfEmptiness = 1.2, costOfImbalance = 1.5
    /// What it costs that some characters are much smaller than others.
    private static let costOfUnevenness = 0.5
    /// What it costs for each column more than there are characters in the longest, which would be read across.
    private static let costOfReadingAcross = 0.4
    /// How much longer a stretch of straight strokes gets, as part of its length, and all of them as part of the
    /// character's width or height; more would no longer be the same character.
    private static let largestLengthening = 1.0, largestLengtheningOfAll = 0.4
    /// Half as high or wide as a character can be and still be only one line.
    private static let halfALine = 14.0
    /// How far the boxes around two neighbors may reach into each other, where their strokes leave room.
    private static let largestInterlocking = 0.12

    // MARK: - Characters

    /// The outline of one character, measured from the middle of it in the size the font is laid out in.
    private struct Shape {
        /// The corners of the smallest shape without hollows around it: if these are on the face, all of it is.
        var hull: [Vector]
        /// Points along the outline, close enough to tell whether another comes near.
        var points: [Vector]
        /// Half its width and height.
        var half: Vector
        var addedLineWidth: Double
        /// Where its strokes can be lengthened, and how much they are.
        private(set) var lengthening: StrokeLengthening?
        /// What these are when they are not, measured as the font does, and the box around them.
        private var written: (hull: [Vector], points: [Vector], box: CGRect) = ([], [], .zero)
        init(of character: Character, font: String) {
            let glyph = SealGlyph(of: character, isVertical: true, font: font)
            addedLineWidth = glyph.addedLineWidth(scaledBy: CGSize(width: 1, height: 1))
            guard !glyph.outline.isEmpty else {
                // A full-width space is a blank as large as a character.
                half = Vector(45, 45)
                hull = [Vector(-45, -45), Vector(45, -45), Vector(45, 45), Vector(-45, 45)]
                points = []
                return
            }
            let box = glyph.outline.boundingBoxOfPath
            let middle = Vector(box.midX, box.midY)
            half = Vector(box.width / 2, box.height / 2)
            let lengthening = StrokeLengthening(of: glyph.outline)
            let outline = glyph.outline.points(every: 4)
            // Twice as many where it may get twice as long.
            let between = glyph.outline.points(every: 2).filter { point in
                lengthening.across.contains { ($0.low...$0.high).contains(point.x) } || lengthening.upward.contains { ($0.low...$0.high).contains(point.y) }
            }
            written = (Self.hull(of: outline), outline + between, box)
            points = written.points.map { $0 - middle }
            hull = written.hull.map { $0 - middle }
            self.lengthening = lengthening
        }

        /// The same character with its strokes lengthened, and how far the middle of it has moved from that, where what
        /// is at the left and the bottom of them stays.
        func lengthened(_ lengthening: StrokeLengthening) -> (shape: Shape, shift: Vector) {
            var shape = self
            let before = self.lengthening?.moved(written.box) ?? written.box, box = lengthening.moved(written.box)
            let middle = Vector(box.midX, box.midY)
            func moved(_ point: Vector) -> Vector {
                let moved = lengthening.moved(CGPoint(x: point.x, y: point.y))
                return Vector(moved.x, moved.y) - middle
            }
            shape.lengthening = lengthening
            shape.hull = written.hull.map(moved)
            shape.points = written.points.map(moved)
            shape.half = Vector(box.width / 2, box.height / 2)
            return (shape, middle - Vector(before.midX, before.midY))
        }

        /// The points at the top or the foot of the strokes that go up through a stretch, where there is nothing else beyond it.
        func end(after stretch: StrokeLengthening.Stretch, isHigh: Bool, noLongerThan longest: Double,
                 norWiderThan widest: Double) -> [Vector]? {
            let edge = Double(isHigh ? stretch.high : stretch.low)
            guard abs(Double(isHigh ? written.box.maxY : written.box.minY) - edge) <= longest else { return nil }
            let end = zip(written.points, points).filter { isHigh ? $0.0.y >= edge - 1 : $0.0.y <= edge + 1 }
            guard let left = end.map(\.0.x).min(), let right = end.map(\.0.x).max(), right - left <= widest else { return nil }
            return end.map(\.1)
        }

        private static func hull(of points: [Vector]) -> [Vector] {
            let sorted = points.sorted { ($0.x, $0.y) < ($1.x, $1.y) }
            guard sorted.count > 2 else { return sorted }
            func half(_ points: some Sequence<Vector>) -> [Vector] {
                var corners: [Vector] = []
                for point in points {
                    while corners.count > 1 {
                        let a = corners[corners.count - 1] - corners[corners.count - 2], b = point - corners[corners.count - 1]
                        if a.x * b.y - a.y * b.x > 0 { break }
                        corners.removeLast()
                    }
                    corners.append(point)
                }
                return corners.dropLast()
            }
            return half(sorted) + half(sorted.reversed())
        }
    }

    /// Where a character is, and how much it is scaled each way.
    private struct Placement {
        var center: Vector
        var scale: Vector
        var value = -Double.infinity

        /// How much wider it is than written, or lower if negative.
        var stretch: Double { log(scale.x / scale.y) }
    }

    private let face: Face
    private var columns: [[Shape]]
    private let gap: Double
    private var placements: [[Placement]] = []
    /// The size all had at first, and where the middle of each character was then.
    private var oneSize = 0.0
    private var starts: [[Vector]] = []

    private init(_ columns: [[Shape]], on face: Face) {
        self.face = face
        self.columns = columns
        let most = Double(max(columns.count, columns.map(\.count).max() ?? 1))
        gap = face.reach * Self.gapBetweenCharacters / most.squareRoot() / (most > 1 ? 1.2 : 1)
        enlargeTogether()
    }

    // MARK: - All in one size

    /// The characters in columns around the middle of the seal, all scaled alike, with only the gap between them. A column
    /// with fewer is spread to this part of the height of the longest.
    private func inOneSize(_ scale: Double, spread: [Double]) -> [[Placement]] {
        let half = columns.map { $0.map { $0.half * scale + $0.addedLineWidth * scale / 2 } }
        let widths = half.map { ($0.map(\.x).max() ?? 0) * 2 }
        let heights = half.map { $0.reduce(0) { $0 + $1.y * 2 } + gap * Double(max($0.count - 1, 0)) }
        let highest = heights.max() ?? 0
        var right = (widths.reduce(0, +) + gap * Double(max(columns.count - 1, 0))) / 2
        return columns.indices.map { column in
            let room = (highest - heights[column]) * spread[column] / Double(max(columns[column].count, 1))
            var top = heights[column] / 2 + room * Double(columns[column].count) / 2
            defer { right -= widths[column] + gap }
            return half[column].map { half in
                defer { top -= half.y * 2 + room + gap }
                return Placement(center: Vector(right - widths[column] / 2, top - room / 2 - half.y), scale: Vector(repeating: scale))
            }
        }
    }

    private func isOnFace(_ placements: [Placement], in column: Int) -> Bool {
        zip(columns[column], placements).allSatisfy { isOnFace($0, $1, margin: Self.marginAtEdgeInOneSize) }
    }

    /// Makes all characters larger alike until one of them comes to the outer edge of the seal's line.
    private mutating func enlargeTogether() {
        var spread = columns.map { _ in 0.0 }
        var fits = 0.0001, tooLarge = face.reach / 10
        for _ in 0..<30 {
            let scale = (fits + tooLarge) / 2
            let tried = inOneSize(scale, spread: spread)
            if columns.indices.allSatisfy({ isOnFace(tried[$0], in: $0) }) { fits = scale } else { tooLarge = scale }
        }
        // Then a shorter column is spread as far as the edge lets it.
        for column in columns.indices {
            for part in [1, 0.8, 0.6, 0.4, 0.2] {
                spread[column] = part
                if isOnFace(inOneSize(fits, spread: spread)[column], in: column) { break }
                spread[column] = 0
            }
        }
        oneSize = fits
        placements = inOneSize(fits, spread: spread)
        starts = placements.map { $0.map(\.center) }
    }

    private func isOnFace(_ shape: Shape, _ placement: Placement, margin: Double = marginAtEdge) -> Bool {
        let margin = face.reach * margin + shape.addedLineWidth * (placement.scale.x * placement.scale.y).squareRoot() / 2
        return shape.hull.allSatisfy { face.depth(of: placement.center + $0 * placement.scale) >= margin }
    }

    /// What it costs a character to get away from where it started, so that those of a column keep to one line.
    private func costOfMovingAway(_ placement: Placement, from start: Vector) -> Double {
        let off = (placement.center - start) / face.reach
        return (Self.costOfMovingAway * off * off).sum()
    }

    /// How good a character's size and proportions are.
    private static func value(of placement: Placement) -> Double {
        // Logarithms, so that what one character gains never makes up for another that vanishes.
        log(placement.scale.x * placement.scale.y) - costOfStretch * placement.stretch * placement.stretch
    }

    /// One way to grow: wider or higher, to one side or to both.
    private struct Growth {
        var growth: Vector
        /// The side that stays: -1 is the left or the bottom, 1 the right or the top, and 0 neither.
        var anchor: Vector

        func applied(to placement: Placement, of half: Vector, step: Double) -> Placement {
            var grown = placement
            grown.scale = placement.scale * Vector(exp(growth.x * step), exp(growth.y * step))
            grown.center += anchor * half * (placement.scale - grown.scale)
            return grown
        }
    }

    private static let growths = [0.0, -1, 1].flatMap { side in
        [Growth(growth: Vector(1, 0), anchor: Vector(side, 0)), Growth(growth: Vector(0, 1), anchor: Vector(0, side))]
    }

    // MARK: - Into the room that is left

    /// Lets each character grow up to where the seal's edge or the strokes of another come near, all a little at a time,
    /// so that none takes what others could have.
    private mutating func growIntoRoom() {
        for step in [0.03, 0.01] {
            for _ in 0..<40 {
                var isBetter = false
                for (column, row) in drawn {
                    let shape = columns[column][row], start = starts[column][row]
                    var best = placements[column][row]
                    best.value = Self.value(of: best) - costOfMovingAway(best, from: start)
                    let before = best.value
                    for growth in Self.growths {
                        var tried = growth.applied(to: placements[column][row], of: shape.half, step: step)
                        tried.value = Self.value(of: tried) - costOfMovingAway(tried, from: start)
                        guard tried.value > best.value + 1e-6, abs(tried.stretch) <= log(Self.largestStretch),
                              (tried.scale.x * tried.scale.y).squareRoot() <= oneSize * Self.largestGrowth, isOnFace(shape, tried),
                              isClear(tried, of: shape, at: column, row) else { continue }
                        best = tried
                    }
                    guard best.value > before else { continue }
                    placements[column][row] = best
                    isBetter = true
                }
                if !isBetter { break }
            }
        }
    }

    /// Whether the strokes of a character leave the gap to those of all others.
    private func isClear(_ placement: Placement, of shape: Shape, at column: Int, _ row: Int) -> Bool {
        columns.indices.allSatisfy { otherColumn in
            columns[otherColumn].indices.allSatisfy { ($0 == row && otherColumn == column) || isClear(placement, of: shape, from: otherColumn, $0) }
        }
    }

    /// Whether the strokes of a character leave the gap to those of another.
    private func isClear(_ placement: Placement, of shape: Shape, from column: Int, _ row: Int) -> Bool {
        let other = columns[column][row], there = placements[column][row]
        let lines = (shape.addedLineWidth * (placement.scale.x * placement.scale.y).squareRoot()
            + other.addedLineWidth * (there.scale.x * there.scale.y).squareRoot()) / 2
        let nearest = gap * Self.gapAfterwards + lines
        let half = shape.half * placement.scale, otherHalf = other.half * there.scale
        let apart = placement.center - there.center
        let between = Vector(abs(apart.x), abs(apart.y)) - half - otherHalf
        if between.max() >= nearest { return true }
        // Not so far that one would stand in a hollow of the other.
        let least = Vector(min(half.x, otherHalf.x), min(half.y, otherHalf.y)) * 2
        guard between.x >= -least.x * Self.largestInterlocking || between.y >= -least.y * Self.largestInterlocking else { return false }
        let reach = otherHalf + nearest
        let near = shape.points.lazy.map { $0 * placement.scale + apart }.filter { abs($0.x) < reach.x && abs($0.y) < reach.y }
        let others = other.points.map { $0 * there.scale }
        return near.allSatisfy { point in
            others.allSatisfy { let way = $0 - point; return (way * way).sum() >= nearest * nearest }
        }
    }

    // MARK: - Lengthening strokes

    /// Every character with a stroke, in the order they are read.
    private var drawn: [(column: Int, row: Int)] {
        columns.indices.flatMap { column in columns[column].indices.map { (column, $0) } }.filter { !columns[$0.0][$0.1].points.isEmpty }
    }

    /// Takes a character as it was changed, unless it would go over the edge or come too near to another.
    private mutating func take(_ shape: Shape, _ placement: Placement, at column: Int, _ row: Int) -> Bool {
        guard isOnFace(shape, placement), isClear(placement, of: shape, at: column, row) else { return false }
        columns[column][row] = shape
        placements[column][row] = placement
        return true
    }

    /// Makes up for the stretching of characters: one that was made wider is scaled less and has its level strokes
    /// lengthened instead, so that it is as wide as before and its upright ones are about as thick as all others are.
    private mutating func evenOutStrokes() {
        let sizes = drawn.map { log(placements[$0.column][$0.row].scale.x * placements[$0.column][$0.row].scale.y) / 2 }
        let usual = exp(sizes.reduce(0, +) / Double(max(sizes.count, 1)))
        for (column, row) in drawn {
            let shape = columns[column][row]
            // A character that is a single line, such as 一, would become a beam where it has the room of another.
            var thin = placements[column][row]
            if shape.half.y < Self.halfALine { thin.scale.y = min(thin.scale.y, usual * 1.1) }
            if shape.half.x < Self.halfALine { thin.scale.x = min(thin.scale.x, usual * 1.1) }
            if thin.scale != placements[column][row].scale { _ = take(shape, thin, at: column, row) }
            let placement = placements[column][row]
            guard let lengthening = shape.lengthening else { continue }
            let isWide = placement.stretch > 0
            let way = isWide ? \StrokeLengthening.across : \.upward
            let length = lengthening[keyPath: way].reduce(0) { $0 + $1.length }
            let size = isWide ? shape.half.x * 2 : shape.half.y * 2
            guard length > 0, placement.scale.max() > usual else { continue }
            let wanted = max(usual, placement.scale.min())
            let most = min(placement.scale.max() / wanted - 1, Double(length) * Self.largestLengthening / size, Self.largestLengtheningOfAll)
            for part in [1, 0.7, 0.4] {
                var changed = lengthening, smaller = placement
                for index in changed[keyPath: way].indices {
                    changed[keyPath: way][index].added = changed[keyPath: way][index].length / length * size * most * part
                }
                if isWide { smaller.scale.x /= 1 + most * part } else { smaller.scale.y /= 1 + most * part }
                if take(shape.lengthened(changed).shape, smaller, at: column, row) { break }
            }
        }
    }

    /// Lengthens strokes into the room that is left, all a little at a time, so that none takes what others could have.
    private mutating func lengthenStrokes() {
        for _ in 0..<16 {
            var isLonger = false
            for (column, row) in drawn {
                for way in [\StrokeLengthening.across, \.upward] {
                    for index in columns[column][row].lengthening?[keyPath: way].indices ?? 0..<0 {
                        for isLowStill in [true, false] where lengthen(way, index, of: column, row, isLowStill: isLowStill) { isLonger = true }
                    }
                }
            }
            if !isLonger { break }
        }
    }

    /// Lengthens one stretch of a character by a step to one side.
    private mutating func lengthen(_ way: WritableKeyPath<StrokeLengthening, [StrokeLengthening.Stretch]>, _ index: Int,
                                   of column: Int, _ row: Int, isLowStill: Bool) -> Bool {
        let shape = columns[column][row]
        guard var lengthening = shape.lengthening else { return false }
        let isAcross = way == \.across
        let stretch = lengthening[keyPath: way][index], step = stretch.length * 0.06
        let all = lengthening[keyPath: way].reduce(0) { $0 + $1.added }, size = (isAcross ? shape.half.x : shape.half.y) * 2
        guard Double(stretch.added + step) <= Double(stretch.length) * Self.largestLengthening,
              Double(all + step) <= (size - Double(all)) * Self.largestLengtheningOfAll else { return false }
        lengthening[keyPath: way][index].added += step
        var (longer, shift) = shape.lengthened(lengthening)
        if !isLowStill { shift -= isAcross ? Vector(step, 0) : Vector(0, step) }
        var placement = placements[column][row]
        placement.center += shift * placement.scale
        return take(longer, placement, at: column, row)
    }

    /// Moves all characters together to the middle of the seal, as far as the edge lets them: some grew more than others.
    private mutating func moveToMiddle() {
        var low = Vector(repeating: .infinity), high = Vector(repeating: -.infinity)
        for (column, row) in drawn {
            let placement = placements[column][row], half = columns[column][row].half * placement.scale
            low = pointwiseMin(low, placement.center - half)
            high = pointwiseMax(high, placement.center + half)
        }
        guard low.x.isFinite else { return }
        for part in [1, 0.75, 0.5, 0.25] {
            let moved = placements.map { $0.map { Placement(center: $0.center - (low + high) / 2 * part, scale: $0.scale) } }
            if drawn.allSatisfy({ isOnFace(columns[$0.column][$0.row], moved[$0.column][$0.row]) }) {
                placements = moved
                return
            }
        }
    }

    // MARK: - Joining strokes

    /// How far a stroke may reach out to join another, as part of the way from the middle to the seal's edge.
    private static let farthestJoin = 0.3
    /// What is beyond the place where a stroke can be lengthened is its end only if it is no more than this.
    private static let longestEnd = 16.0
    /// Nor if it is wider than this: the level stroke at the top of 平 would be taken along into the next character.
    private static let widestEnd = 24.0

    /// Lengthens the top or the foot of characters until it runs into the next character or into the seal's line, which
    /// is this wide. Only a single upright stroke that stands out already does, such as both ends of 中 or the foot of 平, and
    /// only if it comes to one within a short way: with two feet longer, 田 would be another character.
    private mutating func joinStrokes(line: Double) {
        for (column, row) in drawn {
            for isHigh in [false, true] { join(isHigh: isHigh, of: column, row, line: line) }
        }
    }

    private mutating func join(isHigh: Bool, of column: Int, _ row: Int, line: Double) {
        let shape = columns[column][row], placement = placements[column][row]
        guard var lengthening = shape.lengthening, let index = isHigh ? lengthening.upward.indices.last : lengthening.upward.indices.first,
              lengthening.upward[index].strokes == 1,
              let end = shape.end(after: lengthening.upward[index], isHigh: isHigh, noLongerThan: Self.longestEnd, norWiderThan: Self.widestEnd) else { return }
        let ahead = Vector(0, isHigh ? 1 : -1)
        let tip = end.map { placement.center + $0 * placement.scale }
        let farthest = Self.farthestJoin * face.reach
        // To the line, and into it but never through it, with the width that is added to its strokes.
        let edge = shape.addedLineWidth * (placement.scale.x * placement.scale.y).squareRoot() / 2
        var wayToGo = Double.infinity
        for step in 0...60 {
            let reached = Double(step) / 60 * farthest
            if tip.contains(where: { face.depth(of: $0 + ahead * reached) < edge + line * 0.45 }) { wayToGo = reached; break }
        }
        // To another character straight ahead, and as far into its stroke as a thin one is wide.
        let beside = 2.5 * placement.scale.max()
        for (otherColumn, otherRow) in drawn where (otherColumn, otherRow) != (column, row) {
            let there = placements[otherColumn][otherRow]
            for point in columns[otherColumn][otherRow].points {
                let other = there.center + point * there.scale
                for from in tip {
                    let apart = other - from
                    let forward = apart.y * ahead.y
                    if abs(apart.x) <= beside, forward > 0 { wayToGo = min(wayToGo, forward + 3 * there.scale.min()) }
                }
            }
        }
        // None, where it is in the line already.
        guard wayToGo > 0, wayToGo <= farthest else { return }
        let added = wayToGo / placement.scale.y
        lengthening.upward[index].added += added
        var (longer, shift) = shape.lengthened(lengthening)
        if !isHigh { shift.y -= added }
        columns[column][row] = longer
        placements[column][row].center += shift * placement.scale
    }

    // MARK: - Judging the whole

    /// How good the layout is as a whole: the sizes and proportions, less what is left empty and how far the weight
    /// of the strokes is off the middle.
    private var score: Double {
        let count = Double(columns.reduce(0) { $0 + $1.count })
        let values = placements.flatMap { $0.map(Self.value) }.reduce(0, +)
        var drawn: [Vector] = []
        for (shapes, places) in zip(columns, placements) {
            for (shape, place) in zip(shapes, places) { drawn += shape.points.map { place.center + $0 * place.scale } }
        }
        guard !drawn.isEmpty else { return -.infinity }
        // The largest circle with nothing in it, among those around the points of a grid.
        let reach = face.reach, steps = 12
        var emptiest = 0.0
        for column in -steps...steps {
            for row in -steps...steps {
                let point = Vector(Double(column), Double(row)) * reach / Double(steps)
                var nearest = face.depth(of: point)
                guard nearest > emptiest else { continue }
                for other in drawn {
                    let way = other - point
                    nearest = min(nearest, (way * way).sum().squareRoot())
                    if nearest <= emptiest { break }
                }
                emptiest = max(emptiest, nearest)
            }
        }
        let middle = drawn.reduce(.zero, +) / Double(drawn.count)
        let longest = columns.map(\.count).max() ?? 1
        let sizes = placements.flatMap { $0.map { log($0.scale.x * $0.scale.y) / 2 } }
        let usual = sizes.reduce(0, +) / count
        let unevenness = (sizes.reduce(0) { $0 + ($1 - usual) * ($1 - usual) } / count).squareRoot()
        return values / count - Self.costOfEmptiness * emptiest / reach - Self.costOfImbalance * (middle * middle).sum().squareRoot() / reach
            - Self.costOfUnevenness * unevenness - Self.costOfReadingAcross * Double(max(columns.count - longest, 0))
    }

    // MARK: - The text

    private struct Text: Hashable { let text: String, face: Face, font: String, isFitted: Bool, line: CGFloat? }

    /// The layouts made last: a stamp is drawn again for each pressing and each change of its ink, with the same layout.
    private static let made = OSAllocatedUnfairLock(initialState: [Text: [Seal.Place]]())

    /// Where the characters of a text go on a face in the middle of the picture, in the order they are read. Unless the
    /// text is fitted, all characters keep one size. With the width of the seal's line, the ends of strokes are joined to
    /// the line and to other characters.
    static func places(of text: String, inside face: Face, font: String, isFitted: Bool = true, joinedTo line: CGFloat? = nil) -> [Seal.Place] {
        let wanted = Text(text: text, face: face, font: font, isFitted: isFitted, line: line)
        if let places = made.withLock({ $0[wanted] }) { return places }
        let places = newPlaces(of: text, inside: face, font: font, isFitted: isFitted, line: line)
        made.withLock {
            if $0.count >= 64 { $0.removeAll() }
            $0[wanted] = places
        }
        return places
    }

    private static func newPlaces(of text: String, inside face: Face, font: String, isFitted: Bool, line: CGFloat?) -> [Seal.Place] {
        let divisions = isFitted ? Seal.possibleColumns(of: text, isRound: face.isCircle) : [Seal.columns(of: text)]
        var shapes: [Character: Shape] = [:]
        for character in (divisions.first ?? []).flatMap({ $0 }) where shapes[character] == nil { shapes[character] = Shape(of: character, font: font) }
        let best = divisions.map { division in
            var layout = SealLayout(division.map { $0.map { shapes[$0]! } }, on: face)
            if isFitted { layout.growIntoRoom() }
            return (division: division, layout: layout, score: layout.score)
        }.max { $0.score < $1.score }
        guard var best else { return [] }
        // Only now, as longer strokes say nothing about which division suits the text.
        if isFitted {
            best.layout.evenOutStrokes()
            best.layout.lengthenStrokes()
            best.layout.moveToMiddle()
        }
        if let line { best.layout.joinStrokes(line: Double(line)) }
        return zip(best.division, zip(best.layout.columns, best.layout.placements)).flatMap { characters, column in
            zip(characters, zip(column.0, column.1)).map { character, placed in
                let (shape, placement) = placed
                return Seal.Place(character: character, center: CGPoint(x: 0.5 + placement.center.x, y: 0.5 + placement.center.y),
                                  size: CGSize(width: shape.half.x * 2 * placement.scale.x, height: shape.half.y * 2 * placement.scale.y),
                                  isStretched: true, isVertical: true, font: font,
                                  scale: CGSize(width: placement.scale.x, height: placement.scale.y), lengthening: shape.lengthening)
            }
        }
    }
}

private extension CGPath {
    /// Points along the path, no further apart than this.
    func points(every distance: Double) -> [SIMD2<Double>] {
        var points: [SIMD2<Double>] = []
        var start = SIMD2<Double>.zero, last = SIMD2<Double>.zero
        func addLine(to end: SIMD2<Double>) {
            let way = end - last
            let pieces = max(Int(((way * way).sum().squareRoot() / distance).rounded(.up)), 1)
            for piece in 1...pieces { points.append(last + way * Double(piece) / Double(pieces)) }
            last = end
        }
        // Without its curves there are only lines left in it.
        flattened(threshold: 0.5).applyWithBlock { element in
            let point = { SIMD2(Double(element.pointee.points[0].x), Double(element.pointee.points[0].y)) }
            switch element.pointee.type {
            case .moveToPoint:
                start = point()
                last = start
                points.append(start)
            case .addLineToPoint: addLine(to: point())
            case .closeSubpath: addLine(to: start)
            default: break
            }
        }
        return points
    }
}
