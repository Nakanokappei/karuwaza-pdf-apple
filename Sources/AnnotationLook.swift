import CoreGraphics
import Foundation

/// The look (`/AP` `/N`) of the standard annotations that have no text in them: highlights, underlines, struck
/// out text, freehand drawings, rectangles, ovals, lines, arrows, the icon of a note, check boxes and radio buttons.
///
/// A look is written from the shape alone, in the operators of PDF. Nothing here knows PDFKit or draws with
/// Core Graphics, so that a version on another system can write the same: docs/file-format.md has the
/// measures. They are those of the looks PDFKit writes, which are still the ones in a file that is written anew.
///
/// Places are measured from the lower left of the annotation's rectangle, so a look stays the same when the
/// annotation is moved. What reaches over the rectangle is cut off.
struct AnnotationLook {
    enum Shape {
        /// The places of the text, each with the annotation's way of marking it.
        case highlight([TextPlace]), underline([TextPlace]), strikeOut([TextPlace])
        case ink([CGPath])
        case square, circle
        case line(from: CGPoint, to: CGPoint, startStyle: LineEnd, endStyle: LineEnd)
        case note(Icon)
        /// The buttons of forms, with the color of their mark, or none while they are off.
        case checkBox(mark: Paint?), radioButton(mark: Paint?)
    }

    /// The corners of one line of text, as the text is read: one place of `/QuadPoints`.
    struct TextPlace {
        let topLeft, topRight, bottomLeft, bottomRight: CGPoint

        /// The places four points in turn stand for. Points left over belong to none.
        static func places(_ points: [CGPoint]) -> [TextPlace] {
            stride(from: 0, to: points.count - points.count % 4, by: 4).map {
                .init(topLeft: points[$0], topRight: points[$0 + 1], bottomLeft: points[$0 + 2], bottomRight: points[$0 + 3])
            }
        }

        /// How high the letters are, whichever way the text runs.
        var height: CGFloat { (topLeft - bottomLeft).length }
    }

    /// The ends of a line, by their names in `/LE`.
    enum LineEnd {
        case none, square, circle, diamond, openArrow, closedArrow
    }

    /// The color of a stroke or an area: one number for gray, three for red, green and blue, four for the
    /// colors of printing, as in `/C`.
    struct Paint {
        let components: [CGFloat]
        let opacity: CGFloat
    }

    let size: CGSize
    let shape: Shape
    /// The color of the lines, of a highlight, of a note's paper and of a button's outline. Without one they are not drawn.
    var color: Paint?
    /// The color inside a shape, the ends of a line and a button.
    var interiorColor: Paint?
    var lineWidth: CGFloat = 1
    /// The lengths of dashes and gaps in turn; none for a line without gaps.
    var dashes: [CGFloat] = []

    /// Whether both draw the same in a rectangle of the same size.
    func isAlike(_ other: AnnotationLook) -> Bool {
        let (form, otherForm) = (form, other.form)
        return form.dictionary.written == otherForm.dictionary.written && form.content == otherForm.content
    }

    /// The look as it is in a file: the dictionary and the content of its stream.
    var form: (dictionary: PDFRawDictionary, content: Data) {
        var drawing = Drawing()
        draw(into: &drawing)
        var dictionary = PDFRawDictionary()
        dictionary.set("Type", to: Data("/XObject".utf8))
        dictionary.set("Subtype", to: Data("/Form".utf8))
        dictionary.set("BBox", to: Data("[0 0 \(PDFScanner.number(size.width)) \(PDFScanner.number(size.height))]".utf8))
        dictionary.set("Resources", to: drawing.resources)
        let content = Data(drawing.operators.joined(separator: "\n").utf8), compressed = Flate.compress(content)
        // A long stroke is worth compressing; a few lines are not.
        guard compressed.count < content.count else { return (dictionary, content) }
        dictionary.set("Filter", to: Data("/FlateDecode".utf8))
        return (dictionary, compressed)
    }

    // MARK: - The shapes

    private func draw(into drawing: inout Drawing) {
        switch shape {
        case let .highlight(places):
            guard let color, !places.isEmpty else { return }
            // The letters under it stay as dark as they are.
            drawing.setGraphicsState("/BM /Multiply")
            drawing.setFill(color)
            for place in places { Self.addHighlight(over: place, to: &drawing) }
            drawing.add(operator: "f")
        case let .underline(places):
            drawLines(through: places, into: &drawing) { place, width in
                // Up the page by its width, whichever way the text runs: `ViewerModel.markup` leaves room for that.
                let up = CGVector(dx: 0, dy: width)
                return (place.bottomLeft + up, place.bottomRight + up)
            }
        case let .strikeOut(places):
            drawLines(through: places, into: &drawing) { place, _ in
                (middle(place.topLeft, place.bottomLeft), middle(place.topRight, place.bottomRight))
            }
        case let .ink(strokes):
            guard let color else { return }
            drawing.setStroke(color, width: lineWidth, dashes: dashes)
            // Dashes with round ends would run together.
            drawing.add(operator: dashes.isEmpty ? "1 J 1 j" : "1 j")
            for stroke in strokes {
                drawing.add(stroke)
                drawing.add(operator: "S")
            }
        case .square:
            drawArea(into: &drawing) { CGPath(rect: $0, transform: nil) }
        case .circle:
            drawArea(into: &drawing) { CGPath(ellipseIn: $0, transform: nil) }
        case let .line(start, end, startStyle, endStyle):
            drawLine(from: start, to: end, startStyle, endStyle, into: &drawing)
        case let .note(icon):
            guard let color else { return }
            drawing.setFill(color)
            drawing.setStroke(.init(components: [0], opacity: 1), width: 1, dashes: [])
            drawing.add(operator: "1 J 1 j")
            // The outline is a point wide, and its outer half needs room.
            icon.draw(in: CGRect(origin: .zero, size: size).insetBy(dx: 0.5, dy: 0.5), into: &drawing)
        case let .checkBox(mark):
            drawCheckBox(mark: mark, into: &drawing)
        case let .radioButton(mark):
            drawRadioButton(mark: mark, into: &drawing)
        }
    }

    /// The largest square in the middle of a button.
    private var square: CGRect {
        let side = min(size.width, size.height)
        return CGRect(x: (size.width - side) / 2, y: (size.height - side) / 2, width: side, height: side)
    }

    /// A box as large as the button, with a tick in its middle. The outer half of the outline is cut off.
    private func drawCheckBox(mark: Paint?, into drawing: inout Drawing) {
        let box = CGPath(rect: CGRect(origin: .zero, size: size), transform: nil)
        if let interiorColor {
            drawing.setFill(interiorColor)
            drawing.add(box)
            drawing.add(operator: "f")
        }
        // The outline goes over the tick.
        if let mark {
            func at(_ x: CGFloat, _ y: CGFloat) -> CGPoint { CGPoint(x: square.minX + x * square.width, y: square.minY + y * square.height) }
            drawing.setStroke(mark, width: 1.5, dashes: [])
            drawing.move(to: at(0.15, 0.45))
            drawing.line(to: at(0.35, 0.25))
            drawing.line(to: at(0.85, 0.75))
            drawing.add(operator: "S")
        }
        if let color {
            drawing.setStroke(color, width: 1, dashes: [])
            drawing.add(box)
            drawing.add(operator: "S")
        }
    }

    /// A circle in the middle of the button, with a dot half as wide.
    private func drawRadioButton(mark: Paint?, into drawing: inout Drawing) {
        func circle(insetBy inset: CGFloat) -> CGPath { CGPath(ellipseIn: square.insetBy(dx: inset, dy: inset), transform: nil) }
        if let interiorColor {
            drawing.setFill(interiorColor)
            drawing.add(circle(insetBy: 0))
            drawing.add(operator: "f")
        }
        if let color, lineWidth < square.width {
            drawing.setStroke(color, width: lineWidth, dashes: [])
            drawing.add(circle(insetBy: lineWidth / 2))
            drawing.add(operator: "S")
        }
        if let mark {
            drawing.setFill(mark)
            drawing.add(circle(insetBy: square.width / 4))
            drawing.add(operator: "f")
        }
    }

    /// A strip over the letters with round ends. It leaves out a tenth of their height above and below.
    private static func addHighlight(over place: TextPlace, to drawing: inout Drawing) {
        let along = (place.topRight - place.topLeft).normalized * place.height
        let left = middle(place.topLeft, place.bottomLeft), right = middle(place.topRight, place.bottomRight)
        /// From the middle of an end to its corner.
        let up = (place.topLeft - place.bottomLeft) * 0.5
        drawing.move(to: left)
        drawing.curve(left + up * 0.4, left + up * 0.8 + along * 0.1, left + up * 0.8 + along * 0.2)
        drawing.line(to: right + up * 0.8 - along * 0.2)
        drawing.curve(right + up * 0.8 - along * 0.1, right + up * 0.4, right)
        drawing.curve(right - up * 0.4, right - up * 0.8 - along * 0.1, right - up * 0.8 - along * 0.2)
        drawing.line(to: left - up * 0.8 + along * 0.2)
        drawing.curve(left - up * 0.8 + along * 0.1, left - up * 0.4, left)
    }

    /// One line for each place, 0.08 times as thick as its letters are high.
    private func drawLines(through places: [TextPlace], into drawing: inout Drawing,
                           ends: (TextPlace, _ width: CGFloat) -> (CGPoint, CGPoint)) {
        guard let color else { return }
        for place in places {
            let width = place.height * 0.08, (start, end) = ends(place, width)
            drawing.setStroke(color, width: width, dashes: [])
            drawing.move(to: start)
            drawing.line(to: end)
            drawing.add(operator: "S")
        }
    }

    /// A rectangle or an oval. Its line is inside the annotation's rectangle as a whole.
    private func drawArea(into drawing: inout Drawing, path: (CGRect) -> CGPath) {
        let area = CGRect(origin: .zero, size: size).insetBy(dx: lineWidth / 2, dy: lineWidth / 2)
        // The line is wider than the rectangle.
        guard !area.isNull else { return }
        if let interiorColor {
            drawing.setFill(interiorColor)
            drawing.add(path(area))
            drawing.add(operator: "f")
        }
        if let color {
            drawing.setStroke(color, width: lineWidth, dashes: dashes)
            drawing.add(path(area))
            drawing.add(operator: "S")
        }
    }

    private func drawLine(from start: CGPoint, to end: CGPoint, _ startStyle: LineEnd, _ endStyle: LineEnd, into drawing: inout Drawing) {
        guard let color else { return }
        drawing.setStroke(color, width: lineWidth, dashes: dashes)
        let ends = [(startStyle, start, start - end), (endStyle, end, end - start)]
        drawing.move(to: start)
        drawing.line(to: end)
        for (style, tip, direction) in ends where style == .openArrow {
            let (left, right) = arrowhead(at: tip, pointing: direction)
            drawing.move(to: left)
            drawing.line(to: tip)
            drawing.line(to: right)
        }
        drawing.add(operator: "S")

        let closed = ends.filter { ![.none, .openArrow].contains($0.0) }
        guard !closed.isEmpty else { return }
        if let interiorColor { drawing.setFill(interiorColor) }
        /// How far the others reach from the end of the line.
        let reach = lineWidth * 1.5
        for (style, tip, direction) in closed {
            let around = CGRect(x: tip.x - reach, y: tip.y - reach, width: reach * 2, height: reach * 2)
            switch style {
            case .closedArrow:
                let (left, right) = arrowhead(at: tip, pointing: direction)
                drawing.addPolygon([left, tip, right])
            case .diamond:
                drawing.addPolygon([CGPoint(x: around.maxX, y: tip.y), CGPoint(x: tip.x, y: around.minY),
                                    CGPoint(x: around.minX, y: tip.y), CGPoint(x: tip.x, y: around.maxY)])
            case .circle: drawing.add(CGPath(ellipseIn: around, transform: nil))
            case .square: drawing.add(CGPath(rect: around, transform: nil))
            case .none, .openArrow: break
            }
        }
        drawing.add(operator: interiorColor == nil ? "S" : "B")
    }

    /// The two corners behind the tip of an arrow, three widths of the line long and as wide.
    private func arrowhead(at tip: CGPoint, pointing direction: CGVector) -> (left: CGPoint, right: CGPoint) {
        let ahead = direction.normalized * lineWidth, left = CGVector(dx: -ahead.dy, dy: ahead.dx) * 1.5
        return (tip - ahead * 3 + left, tip - ahead * 3 - left)
    }

    // MARK: - The icons of notes

    /// The icon of a note, by its name in `/Name`. Each is drawn in a box whose sides count as 1.
    enum Icon {
        case comment, key, note, help, newParagraph, paragraph, insert

        fileprivate func draw(in box: CGRect, into drawing: inout Drawing) {
            func at(_ x: CGFloat, _ y: CGFloat) -> CGPoint { CGPoint(x: box.minX + x * box.width, y: box.minY + y * box.height) }
            func circle(_ x: CGFloat, _ y: CGFloat, _ radius: CGFloat) -> CGPath {
                CGPath(ellipseIn: CGRect(from: at(x - radius, y - radius), to: at(x + radius, y + radius)), transform: nil)
            }
            switch self {
            case .comment:
                // A speech balloon with its tail at the left.
                drawing.move(to: at(0.25, 0))
                drawing.line(to: at(0.33, 0.25))
                drawing.line(to: at(0.1, 0.25))
                drawing.curve(at(0.03, 0.25), at(0, 0.28), at(0, 0.35))
                drawing.line(to: at(0, 0.9))
                drawing.curve(at(0, 0.97), at(0.03, 1), at(0.1, 1))
                drawing.line(to: at(0.9, 1))
                drawing.curve(at(0.97, 1), at(1, 0.97), at(1, 0.9))
                drawing.line(to: at(1, 0.35))
                drawing.curve(at(1, 0.28), at(0.97, 0.25), at(0.9, 0.25))
                drawing.line(to: at(0.5, 0.25))
                drawing.add(operator: "b")
            case .key:
                drawing.move(to: at(0, 0.61))
                drawing.line(to: at(0, 0.75))
                drawing.curve(at(0, 0.9), at(0.1, 1), at(0.25, 1))
                drawing.line(to: at(0.38, 1))
                drawing.curve(at(0.48, 1), at(0.55, 0.95), at(0.55, 0.85))
                for (x, y) in [(0.55, 0.61), (1, 0.15), (1, 0), (0.7, 0), (0.7, 0.15), (0.55, 0.15), (0.55, 0.3), (0.4, 0.3), (0.4, 0.45),
                               (0.15, 0.45)] { drawing.line(to: at(x, y)) }
                drawing.curve(at(0.05, 0.45), at(0, 0.51), at(0, 0.61))
                // The hole in its head.
                drawing.add(circle(0.2, 0.8, 0.08))
                drawing.add(operator: "B*")
            case .note:
                // A sheet with a corner folded up. PDFKit of iOS 17 writes three lines on it, that of iOS 26 and macOS 26 none.
                drawing.addPolygon([at(0.08, 0), at(0.08, 1), at(0.92, 1), at(0.92, 0.25), at(0.71, 0)])
                drawing.add(operator: "B")
                drawing.move(to: at(0.92, 0.25))
                drawing.line(to: at(0.71, 0.25))
                drawing.line(to: at(0.71, 0))
                drawing.add(operator: "S")
            case .help:
                // A question mark in a circle.
                drawing.move(to: at(0.3, 0.65))
                drawing.curve(at(0.3, 0.78), at(0.37, 0.85), at(0.5, 0.85))
                drawing.curve(at(0.63, 0.85), at(0.7, 0.78), at(0.7, 0.65))
                drawing.curve(at(0.68, 0.45), at(0.55, 0.5), at(0.55, 0.35))
                drawing.line(to: at(0.45, 0.35))
                drawing.curve(at(0.44, 0.55), at(0.6, 0.52), at(0.6, 0.65))
                drawing.curve(at(0.6, 0.71), at(0.56, 0.75), at(0.5, 0.75))
                drawing.curve(at(0.44, 0.75), at(0.4, 0.71), at(0.4, 0.65))
                drawing.line(to: at(0.3, 0.65))
                drawing.add(circle(0.5, 0.19, 0.08))
                drawing.add(circle(0.5, 0.5, 0.5))
                drawing.add(operator: "B*")
            case .newParagraph:
                // A triangle over the letters NP.
                drawing.addPolygon([at(0.1, 0.5), at(0.5, 1), at(0.9, 0.5)])
                drawing.add(operator: "B")
                drawing.move(to: at(0.1, 0))
                for (x, y) in [(0.1, 0.4), (0.42, 0), (0.42, 0.4)] { drawing.line(to: at(x, y)) }
                drawing.move(to: at(0.58, 0))
                drawing.line(to: at(0.58, 0.4))
                drawing.line(to: at(0.82, 0.4))
                drawing.curve(at(0.98, 0.4), at(0.98, 0.2), at(0.82, 0.2))
                drawing.line(to: at(0.58, 0.2))
                drawing.add(operator: "S")
            case .paragraph:
                drawing.move(to: at(0.5, 0))
                drawing.line(to: at(0.5, 0.5))
                drawing.curve(at(0.22, 0.5), at(0.1, 0.55), at(0.1, 0.7))
                drawing.curve(at(0.1, 0.95), at(0.22, 1), at(0.5, 1))
                for (x, y) in [(0.9, 1), (0.9, 0), (0.74, 0), (0.74, 0.8), (0.62, 0.8), (0.62, 0)] { drawing.line(to: at(x, y)) }
                drawing.add(operator: "b")
            case .insert:
                drawing.addPolygon([at(0, 0), at(0.5, 1), at(1, 0)])
                drawing.add(operator: "B")
            }
        }
    }
}

/// The content of a look as it is put together, with the graphics states it needs.
private struct Drawing {
    private(set) var operators: [String] = []
    private var states: [String] = []

    /// The dictionary of what the operators refer to by name.
    var resources: Data {
        if states.isEmpty { return Data("<< >>".utf8) }
        return Data("<< /ExtGState << \(states.enumerated().map { "/G\($0) << \($1) >>" }.joined(separator: " ")) >> >>".utf8)
    }

    /// Sets what has no operator of its own, such as the opacity.
    mutating func setGraphicsState(_ entries: String) {
        let index = states.firstIndex(of: entries) ?? states.count
        if index == states.count { states.append(entries) }
        operators.append("/G\(index) gs")
    }

    mutating func setFill(_ paint: AnnotationLook.Paint) {
        set(paint, operators: [1: "g", 3: "rg", 4: "k"], opacity: "ca")
    }

    mutating func setStroke(_ paint: AnnotationLook.Paint, width: CGFloat, dashes: [CGFloat]) {
        set(paint, operators: [1: "G", 3: "RG", 4: "K"], opacity: "CA")
        operators.append("\(PDFScanner.number(width)) w")
        if !dashes.isEmpty { operators.append("[\(dashes.map(PDFScanner.number).joined(separator: " "))] 0 d") }
    }

    private mutating func set(_ paint: AnnotationLook.Paint, operators names: [Int: String], opacity: String) {
        if let name = names[paint.components.count] {
            operators.append("\(paint.components.map(PDFScanner.number).joined(separator: " ")) \(name)")
        }
        if paint.opacity < 1 { setGraphicsState("/\(opacity) \(PDFScanner.number(paint.opacity))") }
    }

    /// Adds an operator that brings its numbers or needs none, such as the one that paints the path.
    mutating func add(operator written: String) { operators.append(written) }

    mutating func move(to point: CGPoint) { add("m", point) }
    mutating func line(to point: CGPoint) { add("l", point) }
    mutating func curve(_ control1: CGPoint, _ control2: CGPoint, _ end: CGPoint) { add("c", control1, control2, end) }

    mutating func addPolygon(_ corners: [CGPoint]) {
        for (index, corner) in corners.enumerated() { add(index == 0 ? "m" : "l", corner) }
        operators.append("h")
    }

    mutating func add(_ path: CGPath) {
        var last = CGPoint.zero
        path.applyWithBlock { element in
            let (type, points) = (element.pointee.type, element.pointee.points)
            switch type {
            case .moveToPoint: move(to: points[0])
            case .addLineToPoint: line(to: points[0])
            case .addQuadCurveToPoint:
                // PDF has only the curves with two control points.
                curve(last + (points[0] - last) * (2 / 3), points[1] + (points[0] - points[1]) * (2 / 3), points[1])
            case .addCurveToPoint: curve(points[0], points[1], points[2])
            case .closeSubpath: operators.append("h")
            @unknown default: break
            }
            switch type {
            case .moveToPoint, .addLineToPoint: last = points[0]
            case .addQuadCurveToPoint: last = points[1]
            case .addCurveToPoint: last = points[2]
            default: break
            }
        }
    }

    private mutating func add(_ name: String, _ points: CGPoint...) {
        operators.append("\(points.flatMap { [PDFScanner.number($0.x), PDFScanner.number($0.y)] }.joined(separator: " ")) \(name)")
    }
}

// MARK: - Calculating with points

private func middle(_ a: CGPoint, _ b: CGPoint) -> CGPoint { CGPoint(x: (a.x + b.x) / 2, y: (a.y + b.y) / 2) }

private extension CGPoint {
    static func - (end: CGPoint, start: CGPoint) -> CGVector { CGVector(dx: end.x - start.x, dy: end.y - start.y) }
    static func + (point: CGPoint, way: CGVector) -> CGPoint { CGPoint(x: point.x + way.dx, y: point.y + way.dy) }
    static func - (point: CGPoint, way: CGVector) -> CGPoint { CGPoint(x: point.x - way.dx, y: point.y - way.dy) }
}

private extension CGVector {
    static func * (way: CGVector, factor: CGFloat) -> CGVector { CGVector(dx: way.dx * factor, dy: way.dy * factor) }
    var length: CGFloat { hypot(dx, dy) }
    /// The same way one point long; none stays none.
    var normalized: CGVector { length > 0 ? self * (1 / length) : self }
}
