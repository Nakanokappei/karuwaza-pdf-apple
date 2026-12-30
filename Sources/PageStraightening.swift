import CoreImage
import CoreImage.CIFilterBuiltins
import Vision

/// The four corners of something on a picture, 0...1 on each axis with the origin at the bottom
/// left. The names are those of the text or paper itself, so on a page lying on its side the
/// top left corner of a line can be at the bottom of the picture.
struct Corners: Equatable, Sendable {
    var topLeft: CGPoint
    var topRight: CGPoint
    var bottomLeft: CGPoint
    var bottomRight: CGPoint

    init(topLeft: CGPoint, topRight: CGPoint, bottomLeft: CGPoint, bottomRight: CGPoint) {
        (self.topLeft, self.topRight, self.bottomLeft, self.bottomRight) = (topLeft, topRight, bottomLeft, bottomRight)
    }

    init(_ box: CGRect) {
        self.init(topLeft: CGPoint(x: box.minX, y: box.maxY), topRight: CGPoint(x: box.maxX, y: box.maxY),
                  bottomLeft: CGPoint(x: box.minX, y: box.minY), bottomRight: CGPoint(x: box.maxX, y: box.minY))
    }

    /// The upright box around the corners.
    var boundingBox: CGRect {
        CGRect(holding: [topLeft, topRight, bottomLeft, bottomRight])
    }

    func mapped(_ place: (CGPoint) -> CGPoint) -> Corners {
        Corners(topLeft: place(topLeft), topRight: place(topRight),
                bottomLeft: place(bottomLeft), bottomRight: place(bottomRight))
    }

    /// Whether the point is inside the (convex) outline of the corners.
    func contains(_ point: CGPoint) -> Bool {
        let outline = [bottomLeft, bottomRight, topRight, topLeft]
        // Inside means on the same side of every edge as one goes round.
        let sides = outline.indices.map { index in
            let from = outline[index], to = outline[(index + 1) % 4]
            return (to.x - from.x) * (point.y - from.y) - (to.y - from.y) * (point.x - from.x)
        }
        return sides.allSatisfy { $0 >= 0 } || sides.allSatisfy { $0 <= 0 }
    }

    /// The share of the picture inside the corners.
    var area: CGFloat {
        let outline = [bottomLeft, bottomRight, topRight, topLeft]
        let doubled = outline.indices.map { index in
            let from = outline[index], to = outline[(index + 1) % 4]
            return from.x * to.y - to.x * from.y
        }
        return abs(doubled.reduce(0, +)) / 2
    }
}

/// What is set right on a picture before OCR reads it.
struct Straightening: Equatable, Sendable {
    /// Turns a page lying on its side or upside down.
    var correctsDirection = true
    /// Makes a sheet photographed at an angle rectangular, and leaves out what is around it.
    var correctsPerspective = true
    /// Levels lines of text that slope.
    var correctsSkew = true
    /// Flattens lines of text that bend, as beside the spine of an open book.
    var correctsCurvature = true

    static let none = Straightening(correctsDirection: false, correctsPerspective: false, correctsSkew: false, correctsCurvature: false)
}

/// A projective map between two pictures, both measured 0...1. It covers what Core Image does to
/// a picture as a whole: turning, leveling, and taking the perspective out.
struct PictureMap: Equatable, Sendable {
    /// x' = (a x + b y + c) / (g x + h y + 1), y' = (d x + e y + f) / (g x + h y + 1)
    private let a, b, c, d, e, f, g, h: CGFloat

    init(_ transform: CGAffineTransform) {
        (a, b, c) = (transform.a, transform.c, transform.tx)
        (d, e, f) = (transform.b, transform.d, transform.ty)
        (g, h) = (0, 0)
    }

    /// Maps the whole of one picture to the corners in another.
    init(to corners: Corners) {
        let (origin, right, far, up) = (corners.bottomLeft, corners.bottomRight, corners.topRight, corners.topLeft)
        let (dx1, dy1) = (right.x - far.x, right.y - far.y)
        let (dx2, dy2) = (up.x - far.x, up.y - far.y)
        let (sx, sy) = (origin.x - right.x + far.x - up.x, origin.y - right.y + far.y - up.y)
        let determinant = dx1 * dy2 - dx2 * dy1
        g = determinant == 0 ? 0 : (sx * dy2 - dx2 * sy) / determinant
        h = determinant == 0 ? 0 : (dx1 * sy - sx * dy1) / determinant
        (a, b, c) = (right.x - origin.x + g * right.x, up.x - origin.x + h * up.x, origin.x)
        (d, e, f) = (right.y - origin.y + g * right.y, up.y - origin.y + h * up.y, origin.y)
    }

    func callAsFunction(_ point: CGPoint) -> CGPoint {
        let w = g * point.x + h * point.y + 1
        return CGPoint(x: (a * point.x + b * point.y + c) / w, y: (d * point.x + e * point.y + f) / w)
    }
}

/// How the lines of a page bend: how far above its level place a line runs at each place across
/// the page. The bend is a cubic curve across the page that changes evenly from the bottom of the
/// page to its top, which follows a page curling into the spine of a book, and also what slope is
/// left. Only the height is set right; letters squeezed towards the spine stay as narrow as they are.
struct PageCurve: Equatable, Sendable {
    /// The curve's factors for t, t², t³ in the middle of the page's height, t being -1...1 across.
    var middle: [CGFloat] = [0, 0, 0]
    /// How much those factors grow from the middle to the top edge.
    var growth: [CGFloat] = [0, 0, 0]
    /// Where across the page (t) text was measured. Beyond it the curve goes on level, as a cubic
    /// followed past what was measured soon goes anywhere.
    var measured: ClosedRange<CGFloat> = -1...1

    /// The bend at a place across the page (x, 0...1), as `level` + `slope` × (2y - 1).
    func bend(atX x: CGFloat) -> (level: CGFloat, slope: CGFloat) {
        let t = min(max(2 * x - 1, measured.lowerBound), measured.upperBound)
        let powers = [t, t * t, t * t * t]
        return (zip(middle, powers).map(*).reduce(0, +), zip(growth, powers).map(*).reduce(0, +))
    }

    /// Where a point of the flattened picture is on the bent one.
    func bentPlace(of point: CGPoint) -> CGPoint {
        let bend = bend(atX: point.x)
        return CGPoint(x: point.x, y: point.y + bend.level + bend.slope * (2 * point.y - 1))
    }

    /// Where the bent picture's height y at x goes on the flattened one.
    func flatHeight(ofX x: CGFloat, y: CGFloat) -> CGFloat {
        let bend = bend(atX: x)
        return (y - bend.level + bend.slope) / (1 + 2 * bend.slope)
    }

    /// The most any line is moved, as a share of the page's height.
    var size: CGFloat {
        let bends = stride(from: 0.0, through: 1, by: 0.05).map { bend(atX: $0) }
        return bends.map { max(abs($0.level + $0.slope), abs($0.level - $0.slope)) }.max() ?? 0
    }

    /// The curve that best fits lines of text, each given as the middles of its letters. Nil when
    /// there is too little text to tell, or when the lines are level already.
    init?(fitting lines: [[CGPoint]], levelsSlope: Bool) {
        let lines = lines.filter { $0.count >= 4 }
        let xs = lines.joined().map { 2 * $0.x - 1 }
        guard lines.count >= 2, xs.count >= 30, let left = xs.min(), let right = xs.max(), right - left > 0.6
        else { return nil }

        // Each letter's six factors and its height, both less the average of its line: a line's
        // own height on the page says nothing about its bend.
        typealias Sample = (factors: [CGFloat], height: CGFloat)
        func samples(of line: [CGPoint]) -> [Sample] {
            let height = line.map(\.y).reduce(0, +) / CGFloat(line.count)
            let upward = 2 * height - 1
            let raw = line.map { point -> [CGFloat] in
                let t = 2 * point.x - 1
                return [t, t * t, t * t * t, upward * t, upward * t * t, upward * t * t * t]
            }
            let averages = (0..<6).map { index in raw.map { $0[index] }.reduce(0, +) / CGFloat(raw.count) }
            return zip(raw, line).map { (zip($0, averages).map(-), $1.y - height) }
        }
        func residual(_ sample: Sample, _ solution: [CGFloat]) -> CGFloat {
            abs(sample.height - zip(sample.factors, solution).map(*).reduce(0, +))
        }
        let all = lines.flatMap(samples)
        guard let first = Self.leastSquares(all) else { return nil }
        // Marks above or below the middle of the letters (、。" and tails) are left out the second time.
        let typical = all.map { residual($0, first) }.sorted()[all.count / 2]
        let kept = all.filter { residual($0, first) <= 3 * typical }
        guard kept.count >= 30, let solution = Self.leastSquares(kept) else { return nil }

        middle = Array(solution[0..<3])
        growth = Array(solution[3..<6])
        measured = left...right
        if !levelsSlope { (middle[0], growth[0]) = (0, 0) }
        // The curve must be worth redrawing the picture for, explain most of what it is fitted
        // to, and be one that paper can have.
        func spread(_ solution: [CGFloat]) -> CGFloat {
            (kept.map { pow(residual($0, solution), 2) }.reduce(0, +) / CGFloat(kept.count)).squareRoot()
        }
        guard size > 0.002, size < 0.25, spread(solution) < 0.7 * spread(Array(repeating: 0, count: 6)),
              stride(from: 0.0, through: 1, by: 0.1).allSatisfy({ 1 + 2 * bend(atX: $0).slope > 0.5 })
        else { return nil }
    }

    init(middle: [CGFloat], growth: [CGFloat] = [0, 0, 0]) {
        self.middle = middle
        self.growth = growth
    }

    /// The factors with the least squared error, or nil when they cannot be told apart.
    private static func leastSquares(_ samples: [(factors: [CGFloat], height: CGFloat)]) -> [CGFloat]? {
        let count = 6
        var rows = [[CGFloat]](repeating: Array(repeating: 0, count: count + 1), count: count)
        for sample in samples {
            for row in 0..<count {
                for column in 0..<count { rows[row][column] += sample.factors[row] * sample.factors[column] }
                rows[row][count] += sample.factors[row] * sample.height
            }
        }
        // A slight pull towards no bend, for text that covers only part of the page's height.
        for row in 0..<count { rows[row][row] += 1e-3 * CGFloat(samples.count) }
        // Gaussian elimination, with the largest pivot first.
        for pivot in 0..<count {
            guard let largest = (pivot..<count).max(by: { abs(rows[$0][pivot]) < abs(rows[$1][pivot]) }),
                  abs(rows[largest][pivot]) > 1e-12 else { return nil }
            rows.swapAt(pivot, largest)
            for row in 0..<count where row != pivot {
                let factor = rows[row][pivot] / rows[pivot][pivot]
                for column in pivot...count { rows[row][column] -= factor * rows[pivot][column] }
            }
        }
        return (0..<count).map { rows[$0][count] / rows[$0][$0] }
    }
}

/// A picture of a page set right for reading, which remembers how, so that text read on it can be
/// placed on the page as it was.
struct StraightenedPicture: Sendable {
    /// One change made to the picture, told as the way back.
    enum Step: Equatable, Sendable {
        case projected(PictureMap)
        case flattened(PageCurve)
    }

    var image: CGImage
    /// The changes, in the order they were made.
    var steps: [Step] = []

    /// Where a place on this picture is on the picture as it was before any change.
    func originalPlace(of point: CGPoint) -> CGPoint {
        steps.reversed().reduce(point) { point, step in
            switch step {
            case let .projected(map): map(point)
            case let .flattened(curve): curve.bentPlace(of: point)
            }
        }
    }
}

/// Sets pictures of pages right before OCR reads them. Vision finds the sheet and the lines of
/// text, and Core Image turns, levels and flattens the picture accordingly. A bent page is worth
/// it: Vision reads letters wrong on it, and puts the cells of a table into the wrong rows.
enum PageStraightening {
    private static let context = CIContext()

    /// The picture with what the options name set right. Takes a second or so for a page, so it is
    /// meant to be run off the main thread.
    nonisolated static func straighten(_ picture: CGImage, _ options: Straightening,
                                       languages: [String] = TextRecognition.languages) -> StraightenedPicture {
        var straightened = StraightenedPicture(image: picture)
        guard options != .none else { return straightened }
        // The sheet first, as everything after it is measured on the sheet.
        if options.correctsPerspective, let sheet = sheet(in: straightened.image, languages: languages) {
            takePerspective(outOf: &straightened, sheet: sheet)
        }
        if options.correctsDirection || options.correctsSkew {
            let slopes = lineSlopes(in: straightened.image, languages: languages)
            if options.correctsDirection { turn(&straightened, quarters: quartersTurned(slopes)) }
            if options.correctsSkew { level(&straightened, slope: slope(slopes)) }
        }
        if options.correctsCurvature,
           let curve = PageCurve(fitting: letterMiddles(in: straightened.image), levelsSlope: options.correctsSkew) {
            flatten(&straightened, curve: curve)
        }
        return straightened
    }

    // MARK: Perspective

    /// The sheet of paper in a photo, or nil when the picture is the page itself, as a scan is.
    private static func sheet(in picture: CGImage, languages: [String]) -> Corners? {
        let request = VNDetectDocumentSegmentationRequest()
        try? VNImageRequestHandler(cgImage: picture).perform([request])
        guard let found = request.results?.first, found.confidence > 0.8 else { return nil }
        let corners = Corners(topLeft: found.topLeft, topRight: found.topRight,
                              bottomLeft: found.bottomLeft, bottomRight: found.bottomRight)
        // A small one is a picture on the page, and one as large as the picture needs nothing.
        guard corners.area > 0.25, corners.area < 0.98 else { return nil }
        // Nor may text be cut off: a frame drawn on a page is found as a sheet too.
        let lines = (try? TextRecognition.recognizeLines(in: smaller(picture), languages: languages)) ?? []
        let isTextOutside = lines.contains { line in
            !corners.contains(CGPoint(x: line.normalizedBox.midX, y: line.normalizedBox.midY))
        }
        return isTextOutside ? nil : corners
    }

    private static func takePerspective(outOf picture: inout StraightenedPicture, sheet: Corners) {
        let size = CGSize(width: picture.image.width, height: picture.image.height)
        func pixels(_ point: CGPoint) -> CGPoint { CGPoint(x: point.x * size.width, y: point.y * size.height) }
        let filter = CIFilter.perspectiveCorrection()
        filter.inputImage = CIImage(cgImage: picture.image)
        filter.topLeft = pixels(sheet.topLeft)
        filter.topRight = pixels(sheet.topRight)
        filter.bottomLeft = pixels(sheet.bottomLeft)
        filter.bottomRight = pixels(sheet.bottomRight)
        guard let output = filter.outputImage else { return }
        replace(&picture, with: output, step: .projected(PictureMap(to: sheet)))
    }

    // MARK: Direction and skew

    /// The way a line of text runs, in degrees counterclockwise from level, and how much it counts.
    typealias LineSlope = (degrees: CGFloat, weight: CGFloat)

    private static func lineSlopes(in picture: CGImage, languages: [String]) -> [LineSlope] {
        let lines = (try? TextRecognition.recognizeLines(in: smaller(picture), languages: languages)) ?? []
        let (width, height) = (CGFloat(picture.width), CGFloat(picture.height))
        return lines.compactMap { line in
            let corners = line.corners
            let (dx, dy) = ((corners.bottomRight.x - corners.bottomLeft.x) * width,
                            (corners.bottomRight.y - corners.bottomLeft.y) * height)
            let thickness = hypot((corners.topLeft.x - corners.bottomLeft.x) * width,
                                  (corners.topLeft.y - corners.bottomLeft.y) * height)
            let length = hypot(dx, dy)
            // Vision gives a short word a box without a slope, so only lines of some length tell.
            guard length > 3 * thickness else { return nil }
            return (atan2(dy, dx) * 180 / .pi, length * length)
        }
    }

    /// How many quarter turns counterclockwise most of the text is turned by: 0 to 3.
    static func quartersTurned(_ slopes: [LineSlope]) -> Int {
        var weights: [CGFloat] = [0, 0, 0, 0]
        for slope in slopes { weights[(Int((slope.degrees / 90).rounded()) + 4) % 4] += slope.weight }
        return weights.indices.max { weights[$0] < weights[$1] } ?? 0
    }

    /// The slope of most of the text within its quarter turn: the middle one by weight.
    static func slope(_ slopes: [LineSlope]) -> CGFloat {
        let slopes = slopes.map { (degrees: $0.degrees - 90 * ($0.degrees / 90).rounded(), weight: $0.weight) }
            .sorted { $0.degrees < $1.degrees }
        let half = slopes.map(\.weight).reduce(0, +) / 2
        var passed: CGFloat = 0
        for slope in slopes {
            passed += slope.weight
            if passed >= half { return slope.degrees }
        }
        return 0
    }

    /// Turns the picture back by the quarter turns its text has.
    private static func turn(_ picture: inout StraightenedPicture, quarters: Int) {
        // The way back is written out: where a point of the turned picture was before.
        let (orientation, back): (CGImagePropertyOrientation, CGAffineTransform) = switch quarters {
        case 1: (.right, CGAffineTransform(a: 0, b: 1, c: -1, d: 0, tx: 1, ty: 0))
        case 2: (.down, CGAffineTransform(a: -1, b: 0, c: 0, d: -1, tx: 1, ty: 1))
        case 3: (.left, CGAffineTransform(a: 0, b: -1, c: 1, d: 0, tx: 0, ty: 1))
        default: (.up, .identity)
        }
        guard orientation != .up else { return }
        replace(&picture, with: CIImage(cgImage: picture.image).oriented(orientation), step: .projected(PictureMap(back)))
    }

    /// Turns the picture back by the slope of its text; it grows so that no corner is cut off.
    private static func level(_ picture: inout StraightenedPicture, slope degrees: CGFloat) {
        // Less than this is not seen by Vision either, and the redrawing would only blur.
        guard abs(degrees) > 0.2 else { return }
        let source = CIImage(cgImage: picture.image)
        let turn = CGAffineTransform(rotationAngle: -degrees * .pi / 180)
        let size = source.extent.size
        let turned = source.transformed(by: turn)
        let extent = source.extent.applying(turn).integral
        // Share of the new picture → its pixels → pixels before the turn → share of the old picture.
        let back = CGAffineTransform(scaleX: extent.width, y: extent.height)
            .concatenating(CGAffineTransform(translationX: extent.minX, y: extent.minY))
            .concatenating(turn.inverted())
            .concatenating(CGAffineTransform(scaleX: 1 / size.width, y: 1 / size.height))
        replace(&picture, with: turned.composited(over: .white).cropped(to: extent), step: .projected(PictureMap(back)))
    }

    // MARK: Curvature

    /// The middles of the letters of each piece of a line of text Vision sees. Reading is no help
    /// here: it gives every letter the height of the whole line.
    private static func letterMiddles(in picture: CGImage) -> [[CGPoint]] {
        let request = VNDetectTextRectanglesRequest()
        request.reportCharacterBoxes = true
        try? VNImageRequestHandler(cgImage: picture).perform([request])
        return (request.results ?? []).map { piece in
            (piece.characterBoxes ?? []).map { CGPoint(x: $0.boundingBox.midX, y: $0.boundingBox.midY) }
        }
    }

    /// Redraws the picture in narrow upright strips, each moved and stretched to take the bend out.
    /// Core Image has no filter for a free curve without a kernel of our own, and on strips this
    /// narrow the difference is less than a pixel.
    private static func flatten(_ picture: inout StraightenedPicture, curve: PageCurve) {
        let source = CIImage(cgImage: picture.image)
        let (width, height) = (source.extent.width, source.extent.height)
        let stripWidth = max((width / 64).rounded(.up), 8)
        var flat = CIImage.white.cropped(to: source.extent)
        for left in stride(from: 0, to: width, by: stripWidth) {
            let strip = CGRect(x: left, y: 0, width: min(stripWidth, width - left), height: height)
            // A little of the neighbors comes along, so that no seam shows between two strips.
            let taken = strip.insetBy(dx: -2, dy: 0).intersection(source.extent)
            func place(_ x: CGFloat, _ y: CGFloat) -> CGPoint {
                CGPoint(x: x, y: curve.flatHeight(ofX: x / width, y: y) * height)
            }
            let filter = CIFilter.perspectiveTransform()
            filter.inputImage = source.cropped(to: taken)
            filter.topLeft = place(taken.minX, 1)
            filter.topRight = place(taken.maxX, 1)
            filter.bottomLeft = place(taken.minX, 0)
            filter.bottomRight = place(taken.maxX, 0)
            guard let moved = filter.outputImage else { return }
            flat = moved.cropped(to: strip).composited(over: flat)
        }
        replace(&picture, with: flat, step: .flattened(curve))
    }

    // MARK: Drawing

    /// Draws a change and notes the way back; the picture stays as it was when it cannot be drawn.
    private static func replace(_ picture: inout StraightenedPicture, with output: CIImage, step: StraightenedPicture.Step) {
        guard let image = context.createCGImage(output, from: output.extent.integral) else { return }
        picture.image = image
        picture.steps.append(step)
    }

    /// The picture at the size that is enough to find its lines, which takes less time.
    private static func smaller(_ picture: CGImage) -> CGImage {
        let scale = 2000 / CGFloat(max(picture.width, picture.height))
        guard scale < 1 else { return picture }
        let output = CIImage(cgImage: picture).transformed(by: CGAffineTransform(scaleX: scale, y: scale))
        return context.createCGImage(output, from: output.extent.integral) ?? picture
    }
}
