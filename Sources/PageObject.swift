import CoreText
import PDFKit
import SwiftUI

// Page objects: the shapes and texts drawn with the vertical toolbar (VerticalToolbar.swift). In a saved
// file they are part of the page's own content, as every PDF app shows it, not annotations
// (PageObjectFile.swift). While the document is open here each one is a Stamp with all it takes to draw it
// again under a key of its own, so it is selected, moved, resized, printed and undone the way a mark or a
// sticky note is (FillIn.swift).

/// A color of a page object, in sRGB.
struct PageObjectColor: Codable, Hashable, Sendable {
    var red: Double
    var green: Double
    var blue: Double

    static let black = PageObjectColor(red: 0, green: 0, blue: 0)

    init(red: Double, green: Double, blue: Double) {
        (self.red, self.green, self.blue) = (red, green, blue)
    }

    /// Nil for a color that cannot be told in sRGB, such as a pattern.
    init?(_ color: CGColor) {
        guard let space = CGColorSpace(name: CGColorSpace.sRGB),
              let converted = color.converted(to: space, intent: .defaultIntent, options: nil),
              let parts = converted.components, parts.count >= 3 else { return nil }
        self.init(red: min(max(parts[0], 0), 1), green: min(max(parts[1], 0), 1), blue: min(max(parts[2], 0), 1))
    }

    var cgColor: CGColor { CGColor(srgbRed: red, green: green, blue: blue, alpha: 1) }

    /// The color as designers write it, such as "#FF8000".
    var hexadecimal: String {
        "#" + [red, green, blue].map { PDFScanner.hexadecimal(UInt8(($0 * 255).rounded())) }.joined()
    }
}

/// A shape or a text drawn on a page, with all it takes to draw it again in another size or color.
struct PageObject: FillInDrawing, Codable, Equatable {
    enum Kind: String, Codable, Sendable {
        case rectangle, roundedRectangle, star, line, ellipse, polygon
        /// Text that is as large as its lines are.
        case text
        /// Text whose lines break to stay in the area dragged over.
        case areaText
    }

    var kind: Kind
    /// Nil for no fill. Text without one is black.
    var fill: PageObjectColor?
    /// Nil for no stroke. Text has none.
    var stroke: PageObjectColor?
    var strokeWidth: CGFloat = 1
    /// The page's rotation when it was drawn, which it is turned against to be upright.
    var rotation = 0
    /// The sides of a polygon, or the points of a star.
    var sides = 0
    /// Whether a line goes from the top left to the bottom right, as the page is shown.
    var isFalling = false
    var text = ""
    var fontSize: CGFloat = 12
    var isVertical = false
    /// What the person calls it in the Layers panel.
    var name: String?

    static let markerKey = PDFAnnotationKey(rawValue: "/KaruwazaObject")
    static let cornerRadius: CGFloat = 12

    var isText: Bool { kind == .text || kind == .areaText }

    var markerValue: String {
        // Its entries are plain values, which can always be written.
        (try? JSONEncoder().encode(self)).map { String(decoding: $0, as: UTF8.self) } ?? ""
    }

    init(kind: Kind) { self.kind = kind }

    init?(of annotation: PDFAnnotation) {
        guard let value = Self.markerValue(of: annotation),
              let object = try? JSONDecoder().decode(PageObject.self, from: Data(value.utf8)),
              // A file can say anything.
              object.strokeWidth.isFinite, (0...1000).contains(object.strokeWidth),
              object.fontSize.isFinite, (0.1...10_000).contains(object.fontSize), object.sides <= 100 else { return nil }
        self = object
    }

    // MARK: Names

    var localizedName: String { tool.localizedName }
    var systemImage: String { tool.systemImage }

    /// The tool that draws it.
    var tool: PageObjectTool {
        switch kind {
        case .rectangle: .rectangle
        case .roundedRectangle: .roundedRectangle
        case .star: .star
        case .line: .line
        case .ellipse: .ellipse
        case .polygon: .polygon
        case .text: isVertical ? .verticalText : .text
        case .areaText: isVertical ? .verticalAreaText : .areaText
        }
    }

    // MARK: Drawing

    /// How far a pointed corner of the stroke reaches past the outline, in half widths of the stroke.
    private var miter: CGFloat {
        switch kind {
        case .polygon: 1 / sin(.pi / 2 - .pi / CGFloat(max(sides, 3)))
        case .star: 1 / sin(starTipAngle / 2)
        default: 1
        }
    }

    private static let starInnerRadius: CGFloat = 0.45

    /// The angle at the tip of a star that is as wide as it is high.
    private var starTipAngle: CGFloat {
        let half = .pi / CGFloat(max(sides, 3))
        return 2 * atan2(Self.starInnerRadius * sin(half), 1 - Self.starInnerRadius * cos(half))
    }

    /// The room between the outline and the bounds, for the stroke. A line has some more, to be picked by.
    var margin: CGFloat {
        if isText { return 0 }
        let halfStroke = stroke == nil ? 0 : strokeWidth / 2
        return kind == .line ? strokeWidth / 2 + 3 : halfStroke * miter
    }

    func draw(in bounds: CGRect, color _: CGColor, context: CGContext) {
        let shown = CGRect(origin: .zero, size: PageRedraw.shownSize(of: bounds.size, turnedBy: rotation))
        context.saveGState()
        defer { context.restoreGState() }
        context.concatenate(PageRedraw.shownSpace(of: bounds, turnedBy: rotation))
        if isText { return drawText(in: shown, context: context) }

        // Bounds smaller than the stroke leave a flat outline rather than one turned inside out.
        let room = CGSize(width: min(margin, shown.width / 2), height: min(margin, shown.height / 2))
        let path = outline(in: shown.insetBy(dx: room.width, dy: room.height))
        if let fill, kind != .line {
            context.addPath(path)
            context.setFillColor(fill.cgColor)
            context.fillPath()
        }
        if let stroke, strokeWidth > 0 {
            context.addPath(path)
            context.setStrokeColor(stroke.cgColor)
            context.setLineWidth(strokeWidth)
            // A corner made sharper by stretching is cut off rather than reaching out of the bounds.
            context.setMiterLimit(max(miter, 1.42) * 1.05)
            context.strokePath()
        }
    }

    /// The shape in a box, as the page is shown.
    func outline(in box: CGRect) -> CGPath {
        let path = CGMutablePath()
        /// A point on the ellipse in the box, or part of the way there, clockwise from the top.
        func point(_ step: Int, of count: Int, radius: CGFloat = 1) -> CGPoint {
            let angle = .pi / 2 - 2 * .pi * CGFloat(step) / CGFloat(count)
            return CGPoint(x: box.midX + cos(angle) * radius * box.width / 2, y: box.midY + sin(angle) * radius * box.height / 2)
        }
        switch kind {
        case .rectangle: path.addRect(box)
        case .roundedRectangle:
            let radius = min(Self.cornerRadius, min(box.width, box.height) / 2)
            path.addRoundedRect(in: box, cornerWidth: radius, cornerHeight: radius)
        case .ellipse: path.addEllipse(in: box)
        case .line:
            path.move(to: CGPoint(x: box.minX, y: isFalling ? box.maxY : box.minY))
            path.addLine(to: CGPoint(x: box.maxX, y: isFalling ? box.minY : box.maxY))
        case .polygon:
            let count = max(sides, 3)
            path.addLines(between: (0..<count).map { point($0, of: count) })
            path.closeSubpath()
        case .star:
            let count = max(sides, 3) * 2
            path.addLines(between: (0..<count).map { point($0, of: count, radius: $0.isMultiple(of: 2) ? 1 : Self.starInnerRadius) })
            path.closeSubpath()
        case .text, .areaText: break
        }
        return path
    }

    // MARK: Text

    private var framesetter: CTFramesetter {
        var attributes: [NSAttributedString.Key: Any] = [
            .init(kCTFontAttributeName as String): PageFont.regular(size: fontSize),
            .init(kCTForegroundColorAttributeName as String): (fill ?? .black).cgColor,
        ]
        if isVertical { attributes[.init(kCTVerticalFormsAttributeName as String)] = true }
        return CTFramesetterCreateWithAttributedString(NSAttributedString(string: text, attributes: attributes))
    }

    /// Lines from the top down, or from the right to the left.
    private var frameAttributes: CFDictionary {
        let progression: CTFrameProgression = isVertical ? .rightToLeft : .topToBottom
        return [kCTFrameProgressionAttributeName: progression.rawValue] as CFDictionary
    }

    private func frame(in shown: CGRect) -> CTFrame {
        CTFramesetterCreateFrame(framesetter, CFRange(), CGPath(rect: shown, transform: nil), frameAttributes)
    }

    private func drawText(in shown: CGRect, context: CGContext) {
        var room = shown
        if kind == .text {
            // It breaks only where the person did, and starts at the top left, or for vertical text at the
            // top right. Rounding must not take its last line, so there is room at the other sides.
            room = CGRect(x: isVertical ? -fontSize : 0, y: -fontSize, width: shown.width + fontSize, height: shown.height + fontSize)
        }
        guard room.width > 0, room.height > 0 else { return }
        context.textMatrix = .identity
        CTFrameDraw(frame(in: room), context)
    }

    /// The size its lines take, as the page is shown.
    var textSize: CGSize {
        let unlimited = CGSize(width: CGFloat.greatestFiniteMagnitude, height: .greatestFiniteMagnitude)
        let size = CTFramesetterSuggestFrameSizeWithConstraints(framesetter, CFRange(), frameAttributes, unlimited, nil)
        return CGSize(width: max(size.width.rounded(.up), 1), height: max(size.height.rounded(.up), 1))
    }

    /// Whether an area of the size, as the page is shown, holds all of the text.
    func fits(in size: CGSize) -> Bool {
        guard !text.isEmpty else { return true }
        guard size.width > 0, size.height > 0 else { return false }
        return CTFrameGetVisibleStringRange(frame(in: CGRect(origin: .zero, size: size))).length >= (text as NSString).length
    }
}

extension PDFAnnotation {
    /// Whether it is a page object, which the lists and tools of annotations leave out.
    var isPageObject: Bool { PageObject.markerValue(of: self) != nil }
}
