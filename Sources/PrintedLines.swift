import CoreGraphics

// Fit to Printed Lines: a rough drag with Fit Text on One Line or Fit Text in Boxes is a hint of
// where the text goes; the frame printed there says it exactly. The lines are looked for in a
// picture of that part of the page, so that a form drawn with lines and a scan go the same way.

/// An area fitted to the lines printed around it.
struct FittedArea: Equatable, Sendable {
    /// The frame, in the space the drag was given in.
    var area: CGRect
    /// How many even boxes the lines divide it into; nil unless every one of them was found. Never
    /// an estimate: a wrong number would look like an answer.
    var boxCount: Int?
    /// Whether it is divided into boxes that are not even, such as the 3 and 4 of a postal code.
    var hasUnevenBoxes = false
}

/// The lines printed in one part of a page, in a picture of it.
struct PrintedLines {
    /// What the area is for, which decides what counts as fitted.
    enum Purpose: Sendable {
        /// One line of text: each edge goes to the line beside it, if there is one, and the text
        /// keeps clear of it.
        case oneLine
        /// Text in boxes: all four edges must have a line, as the boxes are measured from them.
        case boxes
    }

    /// Pixels per point: a hairline still darkens a pixel by half. Less for a very large area.
    private static let usualScale: CGFloat = 3
    private static let mostPixels: CGFloat = 1_500_000
    /// How much darker than what is on both sides of it a line is, of 255. Paper noise is less.
    private static let contrast = 28
    /// The thickest line, in points. What is thicker is a filled area.
    private static let thickest: CGFloat = 2.5
    /// The gap between dots or dashes, in points, that still makes one line.
    private static let dashGap: CGFloat = 2.5
    /// How much of its length a line must cover, so that strokes of text are not taken for one.
    private static let coverage: CGFloat = 0.75
    /// The farthest an edge moves to a line, in points.
    private static let reach: CGFloat = 14

    /// The place of a line across its direction, in pixels.
    private typealias Line = CGFloat

    private let width: Int
    private let height: Int
    private let scale: CGFloat
    /// The part of the page in the picture. Rows are counted from its top.
    private let part: CGRect
    /// Whether each pixel is on a thin line running across, or running up.
    private let across: [Bool]
    private let up: [Bool]
    /// How much the lines slope, as on a sheet that lay askew in the scanner: pixels down for each
    /// pixel to the right.
    private let slope: CGFloat

    /// Fits a dragged area to the printed lines. `dragged` is in the page's space as shown, which
    /// `shownSpace` maps to the page's own, and `cropBox` is in the page's own. Nil when there are
    /// no lines to be sure of. Takes a few hundredths of a second, and longer on a page that is slow
    /// to draw, so not to be called on the main thread.
    static func fit(_ dragged: CGRect, for purpose: Purpose, on page: CGPDFPage, cropBox: CGRect,
                    shownSpace: CGAffineTransform) -> FittedArea? {
        let toShown = shownSpace.inverted()
        let part = dragged.insetBy(dx: -reach - thickest * 2, dy: -reach - thickest * 2)
            .intersection(cropBox.applying(toShown))
        guard !part.isNull, let lines = PrintedLines(part: part, drawing: { context in
            context.concatenate(toShown)
            // What the page hides must not be found.
            context.clip(to: cropBox)
            context.drawPDFPage(page)
        }) else { return nil }
        return lines.fit(dragged, for: purpose)
    }

    private init?(part: CGRect, drawing: (CGContext) -> Void) {
        let scale = min(Self.usualScale, (Self.mostPixels / max(part.width * part.height, 1)).squareRoot())
        let width = Int(part.width * scale), height = Int(part.height * scale)
        guard width > 8, height > 8, let context = CGContext.paper(width: width, height: height) else { return nil }
        context.scaleBy(x: scale, y: scale)
        context.translateBy(x: -part.minX, y: -part.minY)
        drawing(context)
        guard let memory = context.data else { return nil }
        let bytesPerRow = context.bytesPerRow
        let pixels = memory.assumingMemoryBound(to: UInt8.self)
        var darkness = [UInt8](repeating: 0, count: width * height)
        for y in 0..<height {
            for x in 0..<width {
                // By the darkest color, as many forms are printed in light green or orange.
                let pixel = pixels + y * bytesPerRow + x * 4
                darkness[y * width + x] = 255 - min(pixel[0], pixel[1], pixel[2])
            }
        }
        let side = max(Int((Self.thickest * scale).rounded(.up)), 2)
        let across = Self.thinLines(in: darkness, count: width * height, step: width, side: side) { $0 / width }
        let up = Self.thinLines(in: darkness, count: width * height, step: 1, side: side) { $0 % width }
        (self.width, self.height, self.scale, self.part) = (width, height, scale, part)
        (self.across, self.up) = (across, up)
        slope = Self.slope(across: across, up: up, width: width, height: height)
    }

    /// The pixels darker than something close by on both sides, `step` apart: a line, but not the
    /// edge or the inside of a filled area. `place` gives a pixel's place in that direction.
    private static func thinLines(in darkness: [UInt8], count: Int, step: Int, side: Int, place: (Int) -> Int) -> [Bool] {
        let last = place(count - 1)
        var found = [Bool](repeating: false, count: count)
        darkness.withUnsafeBufferPointer { darkness in
            for index in 0..<count where Int(darkness[index]) >= contrast {
                let limit = Int(darkness[index]) - contrast
                let place = place(index)
                // At the picture's edge one side is missing, and nothing can be told.
                let isClearBefore = (1...side).contains { $0 <= place && Int(darkness[index - $0 * step]) <= limit }
                found[index] = isClearBefore
                    && (1...side).contains { place + $0 <= last && Int(darkness[index + $0 * step]) <= limit }
            }
        }
        return found
    }

    /// The slope at which the lines fall best onto single rows and columns: up to 2 degrees, more
    /// than a sheet in a scanner usually has. Level unless a slope is clearly better.
    private static func slope(across: [Bool], up: [Bool], width: Int, height: Int) -> CGFloat {
        let rows = across.indices.filter { across[$0] }.map { (along: $0 % width - width / 2, place: $0 / width) }
        let columns = up.indices.filter { up[$0] }.map { (along: height / 2 - $0 / width, place: $0 % width) }
        func sharpness(_ slope: CGFloat) -> Int {
            [(rows, height), (columns, width)].reduce(0) { sum, lines in
                var counts = [Int](repeating: 0, count: lines.1)
                for pixel in lines.0 {
                    let place = pixel.place - Int((CGFloat(pixel.along) * slope).rounded())
                    if counts.indices.contains(place) { counts[place] += 1 }
                }
                return sum + counts.reduce(0) { $0 + $1 * $1 }
            }
        }
        let level = sharpness(0)
        let best = (-20...20).map { tan(CGFloat($0) / 10 * .pi / 180) }
            .map { (slope: $0, sharpness: sharpness($0)) }.max { $0.sharpness < $1.sharpness }!
        return best.sharpness * 10 > level * 11 ? best.slope : 0
    }

    // MARK: - Lines

    /// Where a line that is at `row` in the middle of the picture is at `x`, and the same for one
    /// running up.
    private func row(_ row: Int, at x: Int) -> Int { row + Int((CGFloat(x - width / 2) * slope).rounded()) }
    private func column(_ column: Int, at y: Int) -> Int { column + Int((CGFloat(height / 2 - y) * slope).rounded()) }

    /// Whether a line passes a place, one pixel off at most.
    private func isLineAcross(_ row: Int, at x: Int) -> Bool {
        let y = self.row(row, at: x)
        return (y - 1...y + 1).contains { (0..<height).contains($0) && across[$0 * width + x] }
    }

    private func isLineUp(_ column: Int, at y: Int) -> Bool {
        let x = self.column(column, at: y)
        return (x - 1...x + 1).contains { (0..<width).contains($0) && up[y * width + $0] }
    }

    /// How many of the pixels a line has, with the gaps between its dots or dashes.
    private func covered(_ places: some Sequence<Int>, _ isLine: (Int) -> Bool) -> Int {
        let gap = Int(Self.dashGap * scale)
        var covered = 0, sinceLast = gap + 1
        for place in places {
            sinceLast += 1
            guard isLine(place) else { continue }
            covered += sinceLast <= gap + 1 ? sinceLast : 1
            sinceLast = 0
        }
        return covered
    }

    /// The middles of the runs of places at which there is a line.
    private static func middles(_ count: Int, isLine: (Int) -> Bool) -> [Line] {
        var lines: [Line] = [], start: Int?
        for place in 0...count {
            if place < count, isLine(place) {
                start = start ?? place
            } else if let first = start {
                lines.append(CGFloat(first + place) / 2)
                start = nil
            }
        }
        return lines
    }

    /// The lines running across the columns.
    private func linesAcross(_ columns: Range<Int>) -> [Line] {
        Self.middles(height) { row in
            CGFloat(covered(columns) { isLineAcross(row, at: $0) }) >= CGFloat(columns.count) * Self.coverage
        }
    }

    /// The lines running up through the rows, between a line above and one below. A short one
    /// counts when it stands on one of them or hangs from it, as the ticks between digits do; the
    /// strokes of text touch neither.
    private func linesUp(_ rows: Range<Int>) -> [Line] {
        let shortest = CGFloat(rows.count) * 0.2
        let gap = Int(Self.dashGap * scale)
        return Self.middles(width) { column in
            let isLine = { isLineUp(column, at: $0) }
            if CGFloat(covered(rows, isLine)) >= CGFloat(rows.count) * Self.coverage { return true }
            func attached(_ rows: some Sequence<Int>) -> Bool {
                var length = 0, missing = 0
                for row in rows {
                    length += 1
                    missing = isLine(row) ? 0 : missing + 1
                    if missing > gap { break }
                }
                return CGFloat(length - missing) >= shortest
            }
            return attached(rows) || attached(rows.reversed())
        }
    }

    /// Whether something is printed between rows, or between columns, that lie as the lines do. Only
    /// strokes in the direction of the lines count: those in the other are the lines beside it,
    /// and dots, which are in both, may be such a line's.
    private func hasPrint(betweenRows rows: Range<Int>, _ columns: Range<Int>) -> Bool {
        hasPrint(rows, columns) { place, x in
            let y = row(place, at: x)
            return (0..<height).contains(y) && across[y * width + x] && !up[y * width + x]
        }
    }

    private func hasPrint(betweenColumns columns: Range<Int>, _ rows: Range<Int>) -> Bool {
        hasPrint(columns, rows) { place, y in
            let x = column(place, at: y)
            return (0..<width).contains(x) && up[y * width + x] && !across[y * width + x]
        }
    }

    private func hasPrint(_ places: Range<Int>, _ along: Range<Int>, _ isStroke: (Int, Int) -> Bool) -> Bool {
        // More than the few pixels noise leaves.
        places.reduce(0) { sum, place in sum + along.count { isStroke(place, $0) } } > max(4, places.count * along.count / 100)
    }

    // MARK: - Fitting

    private func fit(_ dragged: CGRect, for purpose: Purpose) -> FittedArea? {
        // The drag in the picture, from its top left.
        let left = (dragged.minX - part.minX) * scale, right = (dragged.maxX - part.minX) * scale
        let top = (part.maxY - dragged.maxY) * scale, bottom = (part.maxY - dragged.minY) * scale
        /// The pixels from one place to another, less a margin at both ends.
        func pixels(_ from: CGFloat, _ to: CGFloat, margin: CGFloat = 0, within count: Int) -> Range<Int> {
            let first = Int((from + margin).rounded()), end = Int((to - margin).rounded())
            return (first..<max(first, end)).clamped(to: 0..<count)
        }
        /// The line nearest to an edge of the drag, within reach.
        func nearest(_ edge: CGFloat, in lines: [Line], length: CGFloat) -> Line? {
            let reach = min(max(length * 0.6, 7 * scale), Self.reach * scale)
            return lines.min { abs($0 - edge) < abs($1 - edge) }.flatMap { abs($0 - edge) <= reach ? $0 : nil }
        }

        // The middle of the drag tells the lines above and below, also when its ends are off.
        let columns = pixels(left, right, margin: (right - left) * 0.1, within: width)
        guard columns.count > 4 else { return nil }
        let rowLines = linesAcross(columns)
        let clear = Self.thickest * scale
        var fittedTop = nearest(top, in: rowLines, length: bottom - top)
        var fittedBottom = nearest(bottom, in: rowLines, length: bottom - top)
        // An edge does not jump over something printed, such as a small label in the frame. The
        // dividers of boxes are no print, so only strokes across count here.
        if let line = fittedTop, hasPrint(betweenRows: pixels(line + clear, top, within: height), columns) { fittedTop = nil }
        if let line = fittedBottom, hasPrint(betweenRows: pixels(bottom, line - clear, within: height), columns) { fittedBottom = nil }
        if purpose == .boxes, fittedTop == nil || fittedBottom == nil { return nil }
        let frameTop = fittedTop ?? top, frameBottom = fittedBottom ?? bottom
        guard frameBottom - frameTop > (bottom - top) / 2 else { return nil }

        let rows = pixels(frameTop, frameBottom, margin: clear / 2, within: height)
        guard rows.count > 4 else { return nil }
        let middleRows = pixels(frameTop, frameBottom, margin: (frameBottom - frameTop) * 0.2, within: height)
        let columnLines = linesUp(rows)
        var fittedLeft = nearest(left, in: columnLines, length: right - left)
        var fittedRight = nearest(right, in: columnLines, length: right - left)
        if let line = fittedLeft, hasPrint(betweenColumns: pixels(line + clear, left, within: width), middleRows) { fittedLeft = nil }
        if let line = fittedRight, hasPrint(betweenColumns: pixels(right, line - clear, within: width), middleRows) { fittedRight = nil }
        if purpose == .boxes, fittedLeft == nil || fittedRight == nil { return nil }
        guard fittedTop != nil || fittedBottom != nil || fittedLeft != nil || fittedRight != nil else { return nil }
        let frameLeft = fittedLeft ?? left, frameRight = fittedRight ?? right
        guard frameRight - frameLeft > (right - left) / 2 else { return nil }

        /// Back to the page as shown.
        func area(_ left: CGFloat, _ right: CGFloat, _ top: CGFloat, _ bottom: CGFloat) -> CGRect {
            CGRect(x: part.minX + left / scale, y: part.maxY - bottom / scale,
                   width: (right - left) / scale, height: (bottom - top) / scale)
        }
        switch purpose {
        case .oneLine:
            // The text is as high as its area, so it keeps off the lines.
            let margin = max(scale, (frameBottom - frameTop) * 0.08)
            return FittedArea(area: area(fittedLeft.map { $0 + margin } ?? left, fittedRight.map { $0 - margin } ?? right,
                                         fittedTop.map { $0 + margin } ?? top, fittedBottom.map { $0 - margin } ?? bottom))
        case .boxes:
            var fitted = FittedArea(area: area(frameLeft, frameRight, frameTop, frameBottom))
            // Another line across the middle makes two rows, and the number of boxes unclear.
            let isOneRow = !rowLines.contains { $0 > frameTop + clear * 2 && $0 < frameBottom - clear * 2 }
            let dividers = Self.dividers(columnLines.filter { $0 > frameLeft && $0 < frameRight },
                                         from: frameLeft, to: frameRight, closest: 5 * scale)
            guard isOneRow, let first = dividers.first, let last = dividers.last else { return fitted }
            let places = [frameLeft] + dividers + [frameRight]
            let widths = zip(places, places.dropFirst()).map { $1 - $0 }
            let usual = widths.sorted()[widths.count / 2]
            // Boxes for a character each are not much wider than high; wider ones are a table's
            // columns, or hold several digits between two ticks.
            guard usual < (frameBottom - frameTop) * 1.5 else { return fitted }
            // The gap between two groups of boxes can be as wide as a box, but has no lines above and below.
            let areClosed = zip(places, places.dropFirst()).allSatisfy { left, right in
                let columns = pixels(left, right, margin: (right - left) * 0.2, within: width)
                return [Int(frameTop), Int(frameBottom)].allSatisfy { line in
                    // The slope is not exact, so far from the middle a line may be a pixel off.
                    (line - 1...line + 1).contains { row in covered(columns) { isLineAcross(row, at: $0) } * 2 > columns.count }
                }
            }
            guard areClosed, widths.allSatisfy({ abs($0 - usual) <= max(usual * 0.15, 1.5 * scale) }) else {
                fitted.hasUnevenBoxes = true
                return fitted
            }
            fitted.boxCount = widths.count
            if dividers.count > 1 {
                // Boxes standing apart have half a gap more at each end, which the spacing of the
                // dividers tells.
                let spacing = (last - first) / CGFloat(dividers.count - 1)
                fitted.area = area(first - spacing, last + spacing, frameTop, frameBottom)
            }
            return fitted
        }
    }

    /// The places between boxes: the two lines on both sides of the gap between boxes that stand
    /// apart are one, and what belongs to the ends is left out.
    private static func dividers(_ lines: [Line], from left: Line, to right: Line, closest: CGFloat) -> [Line] {
        var groups: [[Line]] = []
        for line in lines where line - left > closest && right - line > closest {
            if let last = groups.last?.last, line - last <= closest {
                groups[groups.count - 1].append(line)
            } else {
                groups.append([line])
            }
        }
        return groups.map { ($0.first! + $0.last!) / 2 }
    }
}
