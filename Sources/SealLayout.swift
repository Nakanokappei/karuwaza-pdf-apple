import CoreGraphics
import Foundation
import os

// How the text of a square seal, or in the middle of a round one, is laid out when it is fitted to the face (章法 and
// 布字 to those who cut seals). The characters are never bent to the shape of the seal: each is only moved and made
// wider, narrower, higher or lower, so that its strokes stay as they are written. What the seal's shape decides is how
// large a part of the face each gets.
//
// It goes in steps. Each way to divide the text into columns is tried; for each, the lines between columns
// and between characters are moved to where the characters come out largest and least distorted; and then each
// character grows into the room its neighbors' outlines leave, past the straight line between them. The division
// that comes out best is taken. Last, its straight strokes are lengthened (SealStrokes.swift): in place of some of the
// scaling, so that those of a wide or high character stay as thick as the others, and into the room that is still
// empty. Nothing is left to chance, so the same text is always laid out alike, and nothing here
// knows about ink.

/// The layout of one text on the face of one seal. All measures are for a picture of side 1, from the middle of the seal.
struct SealLayout {
    typealias Vector = SIMD2<Double>

    /// The part inside the seal's line.
    enum Face: Hashable, Sendable {
        case circle(radius: CGFloat)
        case square(half: CGFloat)

        var isCircle: Bool { if case .circle = self { true } else { false } }

        /// From the middle to the nearest of the line.
        var reach: Double {
            switch self {
            case .circle(let radius): Double(radius)
            case .square(let half): Double(half)
            }
        }

        /// How far a point is inside the line; negative outside.
        func depth(of point: Vector) -> Double {
            switch self {
            case .circle(let radius): Double(radius) - (point * point).sum().squareRoot()
            case .square(let half): Double(half) - max(abs(point.x), abs(point.y))
            }
        }

        /// How far the face goes up and down from its middle line at a distance from the middle.
        func chord(at x: Double) -> Double {
            switch self {
            case .circle(let radius): max(Double(radius) * Double(radius) - x * x, 0).squareRoot()
            case .square(let half): Double(half)
            }
        }
    }

    // MARK: - What makes a layout good

    /// Left free along the seal's line, as part of the way from the middle to it.
    static let marginAtLine = 0.05
    /// Left free between characters, likewise, for a seal with one; the more there are in a row, the less.
    static let gapBetweenCharacters = 0.1
    /// A character never gets this many times as wide for its height as it is written, or the other way.
    static let largestStretch = 2.0
    /// What stretching a character costs against the size it wins.
    private static let costOfStretch = 0.5
    /// What it costs to stand off the middle of its part: more to the side, where a column would no longer be straight.
    private static let costOfStandingOff = Vector(10, 4)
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
        /// How many points there were on its outline, about its length: a measure of how many strokes it has.
        private(set) var strokes = 1.0
        /// How much its size counts: a character with many strokes needs more room to stay legible.
        var weight = 1.0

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
            strokes = Double(outline.count)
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

    /// A rectangle that one character has to itself. Where it ends at the seal's line it has no end of its own.
    private struct Region {
        var low: Vector, high: Vector
        /// Its middle, as far as it is on the face.
        var middle: Vector
    }

    private let face: Face
    private var columns: [[Shape]]
    private let gap: Double
    /// The lines between columns, from the right, and in each column those between its characters, from the top.
    private var columnLines: [Double]
    private var rowLines: [[Double]]
    private var placements: [[Placement]] = []

    private init(_ columns: [[Shape]], on face: Face) {
        self.face = face
        self.columns = columns
        let count = columns.count, reach = face.reach
        let most = Double(max(count, columns.map(\.count).max() ?? 1))
        gap = reach * Self.gapBetweenCharacters / most.squareRoot() / (most > 1 ? 1.2 : 1)
        columnLines = (1..<max(count, 1)).map { reach - 2 * reach * Double($0) / Double(count) }
        rowLines = columns.enumerated().map { index, characters in
            let chord = face.chord(at: reach - 2 * reach * (Double(index) + 0.5) / Double(count))
            return (1..<max(characters.count, 1)).map { chord - 2 * chord * Double($0) / Double(characters.count) }
        }
        placements = columns.indices.map { column in columns[column].indices.map { fitted(column, $0) } }
    }

    // MARK: - Parts of the face

    private func region(_ column: Int, _ row: Int) -> Region {
        let reach = face.reach, rows = rowLines[column]
        let right = column == 0 ? reach : columnLines[column - 1], left = column == columns.count - 1 ? -reach : columnLines[column]
        let chord = face.chord(at: (left + right) / 2)
        let top = row == 0 ? chord : rows[row - 1], bottom = row == rows.count ? -chord : rows[row]
        return Region(low: Vector(column == columns.count - 1 ? -reach : left + gap / 2, row == rows.count ? -reach : bottom + gap / 2),
                      high: Vector(column == 0 ? reach : right - gap / 2, row == 0 ? reach : top - gap / 2),
                      middle: Vector(left + right, bottom + top) / 2)
    }

    private func isOnFace(_ shape: Shape, _ placement: Placement) -> Bool {
        let margin = face.reach * Self.marginAtLine + shape.addedLineWidth * (placement.scale.x * placement.scale.y).squareRoot() / 2
        return shape.hull.allSatisfy { face.depth(of: placement.center + $0 * placement.scale) >= margin }
    }

    /// The largest and least distorted a character can be in its part of the face.
    private func fitted(_ column: Int, _ row: Int) -> Placement {
        let region = region(column, row), shape = columns[column][row]
        let size = region.high - region.low
        guard size.x > 0, size.y > 0 else { return Placement(center: region.middle, scale: Vector(0.0001, 0.0001)) }

        func value(_ placement: Placement) -> Double? {
            guard abs(placement.stretch) <= log(Self.largestStretch) else { return nil }
            let half = shape.half * placement.scale + shape.addedLineWidth * (placement.scale.x * placement.scale.y).squareRoot() / 2
            guard placement.center.x - half.x >= region.low.x, placement.center.x + half.x <= region.high.x,
                  placement.center.y - half.y >= region.low.y, placement.center.y + half.y <= region.high.y,
                  isOnFace(shape, placement) else { return nil }
            return Self.value(of: shape, placement) - costOfStandingOff(placement, in: region)
        }

        // From a small one in the middle, always larger.
        var best = Placement(center: region.middle, scale: Vector(repeating: size.min() * 0.3 / 100))
        for _ in 0..<16 {
            if let value = value(best) { best.value = value; break }
            best.scale *= 0.6
            best.center *= 0.95
        }
        guard best.value.isFinite else { return best }
        for step in [0.3, 0.1, 0.03, 0.01] {
            for _ in 0..<40 {
                var next = best
                for move in Self.moves {
                    var tried = move.applied(to: best, of: shape.half, step: step, within: size)
                    if let value = value(tried), value > next.value + 1e-6 { tried.value = value; next = tried }
                }
                if next.value == best.value { break }
                best = next
            }
        }
        return best
    }

    /// What it costs a character to stand off the middle of its part, so that those of a column keep to one line.
    private func costOfStandingOff(_ placement: Placement, in region: Region) -> Double {
        let size = region.high - region.low
        // In a wide part as far off as in a narrow one shows as much.
        let off = (placement.center - region.middle) / Vector(min(size.x, face.reach), min(size.y, face.reach))
        return (Self.costOfStandingOff * off * off).sum()
    }

    /// How good a character's size and proportions are.
    private static func value(of shape: Shape, _ placement: Placement) -> Double {
        // Logarithms, so that what one character gains never makes up for another that vanishes.
        shape.weight * log(placement.scale.x * placement.scale.y) - costOfStretch * placement.stretch * placement.stretch
    }

    /// One change to a placement: growing or shrinking each way while one side stays where it is, or moving.
    private struct Move {
        var growth = Vector.zero
        /// The side that stays: -1 is the left or the bottom, 1 the right or the top.
        var anchor = Vector.zero
        var shift = Vector.zero

        func applied(to placement: Placement, of half: Vector, step: Double, within size: Vector) -> Placement {
            var moved = placement
            moved.scale = placement.scale * Vector(exp(growth.x * step), exp(growth.y * step))
            moved.center += anchor * half * (placement.scale - moved.scale) + shift * size * step / 2
            return moved
        }
    }

    private static let moves: [Move] = {
        var moves: [Move] = []
        for side in [-1.0, 1] {
            for growth in [-1.0, 1] {
                moves.append(Move(growth: Vector(growth, 0), anchor: Vector(side, 0)))
                moves.append(Move(growth: Vector(0, growth), anchor: Vector(0, side)))
                // Along a round line one way grows only if the other shrinks.
                moves.append(Move(growth: Vector(growth, -growth), anchor: Vector(side, side)))
                moves.append(Move(growth: Vector(growth, -growth), anchor: Vector(side, -side)))
            }
            moves.append(Move(shift: Vector(side, 0)))
            moves.append(Move(shift: Vector(0, side)))
        }
        return moves
    }()

    // MARK: - Dividing the face

    /// Moves the lines between columns and characters while the characters get better from it.
    private mutating func moveLines(steps: [Double]) {
        for step in steps.map({ $0 * face.reach }) {
            for _ in 0..<12 {
                var isBetter = false
                for column in columns.indices {
                    for row in rowLines[column].indices {
                        for change in [step, -step] where moveRowLine(column, row, by: change) { isBetter = true; break }
                    }
                }
                for line in columnLines.indices {
                    for change in [step, -step] where moveColumnLine(line, by: change) { isBetter = true; break }
                }
                if !isBetter { break }
            }
        }
    }

    private mutating func moveRowLine(_ column: Int, _ row: Int, by change: Double) -> Bool {
        let before = self
        rowLines[column][row] += change
        for index in [row, row + 1] { placements[column][index] = fitted(column, index) }
        return isKept(over: before, in: [column])
    }

    private mutating func moveColumnLine(_ line: Int, by change: Double) -> Bool {
        let before = self
        columnLines[line] += change
        for column in [line, line + 1] { placements[column] = columns[column].indices.map { fitted(column, $0) } }
        return isKept(over: before, in: [line, line + 1])
    }

    /// Goes back to the layout before unless this one is better in the columns that changed.
    private mutating func isKept(over before: SealLayout, in changed: [Int]) -> Bool {
        func value(_ layout: SealLayout) -> Double { changed.reduce(0) { $0 + layout.placements[$1].reduce(0) { $0 + $1.value } } }
        if value(self) > value(before) + 1e-4 { return true }
        self = before
        return false
    }

    // MARK: - Into each other's room

    /// Lets each character grow over the straight lines, up to where the strokes of another come near.
    private mutating func interlock() {
        let all = columns.indices.flatMap { column in columns[column].indices.map { (column, $0) } }
        for step in [0.04, 0.015] {
            for _ in 0..<8 {
                var isBetter = false
                for (column, row) in all where !columns[column][row].points.isEmpty {
                    let shape = columns[column][row], region = region(column, row)
                    var best = placements[column][row]
                    best.value = Self.value(of: shape, best) - costOfStandingOff(best, in: region)
                    let before = best.value
                    for move in Self.moves where move.growth.max() > 0 && move.growth.min() == 0 {
                        var tried = move.applied(to: placements[column][row], of: shape.half, step: step, within: .zero)
                        tried.value = Self.value(of: shape, tried) - costOfStandingOff(tried, in: region)
                        guard tried.value > best.value + 1e-6, abs(tried.stretch) <= log(Self.largestStretch), isOnFace(shape, tried),
                              all.allSatisfy({ $0 == (column, row) || isClear(tried, of: shape, from: $0.0, $0.1) })
                        else { continue }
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

    /// Whether the strokes of a character leave the gap to those of another.
    private func isClear(_ placement: Placement, of shape: Shape, from column: Int, _ row: Int) -> Bool {
        let other = columns[column][row], there = placements[column][row]
        let lines = (shape.addedLineWidth * (placement.scale.x * placement.scale.y).squareRoot()
            + other.addedLineWidth * (there.scale.x * there.scale.y).squareRoot()) / 2
        let nearest = gap + lines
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

    /// Takes a character as it was changed, unless it would come too near to the line or to another.
    private mutating func take(_ shape: Shape, _ placement: Placement, at column: Int, _ row: Int) -> Bool {
        guard isOnFace(shape, placement),
              drawn.allSatisfy({ $0 == (column, row) || isClear(placement, of: shape, from: $0.column, $0.row) }) else { return false }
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
        longer.weight = shape.weight
        var placement = placements[column][row]
        placement.center += shift * placement.scale
        return take(longer, placement, at: column, row)
    }

    // MARK: - Joining strokes

    /// How far a stroke may reach out to join another, as part of the way from the middle to the seal's line.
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
        // To the line, and into it but never through it.
        var wayToGo = Double.infinity
        for step in 1...60 {
            let reached = Double(step) / 60 * farthest
            if tip.contains(where: { face.depth(of: $0 + ahead * reached) < -line * 0.55 }) { wayToGo = reached; break }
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
        guard wayToGo <= farthest else { return }
        let added = wayToGo / placement.scale.y
        lengthening.upward[index].added += added
        var (longer, shift) = shape.lengthened(lengthening)
        if !isHigh { shift.y -= added }
        longer.weight = shape.weight
        columns[column][row] = longer
        placements[column][row].center += shift * placement.scale
    }

    // MARK: - Judging the whole

    /// How good the layout is as a whole: the sizes and proportions, less what is left empty and how far the weight
    /// of the strokes is off the middle.
    private var score: Double {
        let count = Double(columns.reduce(0) { $0 + $1.count })
        let values = zip(columns, placements).flatMap { zip($0, $1).map { Self.value(of: $0, $1) } }.reduce(0, +)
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

    private struct Text: Hashable { let text: String, face: Face, font: String, line: CGFloat? }

    /// The layouts made last: a stamp is drawn again for each pressing and each change of its ink, with the same layout.
    private static let made = OSAllocatedUnfairLock(initialState: [Text: [Seal.Place]]())

    /// Where the characters of a text go on a face in the middle of the picture, in the order they are read. With the
    /// width of the seal's line, the ends of strokes are joined to the line and to other characters.
    static func places(of text: String, inside face: Face, font: String, joinedTo line: CGFloat? = nil) -> [Seal.Place] {
        let wanted = Text(text: text, face: face, font: font, line: line)
        if let places = made.withLock({ $0[wanted] }) { return places }
        let places = newPlaces(of: text, inside: face, font: font, line: line)
        made.withLock {
            if $0.count >= 64 { $0.removeAll() }
            $0[wanted] = places
        }
        return places
    }

    private static func newPlaces(of text: String, inside face: Face, font: String, line: CGFloat?) -> [Seal.Place] {
        let divisions = Seal.possibleColumns(of: text, isRound: face.isCircle)
        var shapes: [Character: Shape] = [:]
        for character in (divisions.first ?? []).flatMap({ $0 }) where shapes[character] == nil { shapes[character] = Shape(of: character, font: font) }
        let usual = shapes.values.map(\.strokes).reduce(0, +) / Double(max(shapes.count, 1))
        for character in shapes.keys {
            shapes[character]!.weight = min(max((shapes[character]!.strokes / usual).squareRoot(), 0.75), 1.3)
        }
        // All are tried roughly, and the best few of them carefully.
        var tried = divisions.map { division in
            var layout = SealLayout(division.map { $0.map { shapes[$0]! } }, on: face)
            layout.moveLines(steps: [0.1])
            return (division: division, layout: layout, score: layout.score)
        }
        tried.sort { $0.score > $1.score }
        let best = tried.prefix(3).map { division, rough, _ in
            var layout = rough
            layout.moveLines(steps: [0.05, 0.02])
            layout.interlock()
            return (division: division, layout: layout, score: layout.score)
        }.max { $0.score < $1.score }
        guard var best else { return [] }
        // Only now, as longer strokes say nothing about which division suits the text.
        best.layout.evenOutStrokes()
        best.layout.lengthenStrokes()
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
