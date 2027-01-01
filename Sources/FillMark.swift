import PDFKit
import SwiftUI

/// The marks a person makes on a form they were given, picked in the Annotate menu under Fill In.
/// A drag draws the mark over the area; a tap puts one of the usual size there, or with ■ and ● one
/// of the size last dragged in the document.
enum FillMark: String, CaseIterable {
    case check = "Check"
    /// Fills in an answer, as on an optical mark sheet.
    case fillSquare = "Fill with ■"
    case fillCircle = "Fill with ●"
    case circleAround = "Circle Around"
    case roundedBoxAround = "Rounded Box Around"
    /// A line drawn by dragging, also on a scan. Delete Text (TextMarkup) strikes out selected text.
    case strikeLine = "Draw Strike Line"

    /// How thick the lines around and through are, in points.
    static let lineWidth: CGFloat = 1.5
    /// The room between a strike line and the edges of its annotation, to pick it by.
    static let strikeLineMargin: CGFloat = 5

    /// The size a tap makes, as the page is shown, unless the mark keeps the size of a drag.
    var tappedSize: CGSize {
        switch self {
        case .check: CGSize(width: 16, height: 16)
        case .fillSquare, .fillCircle: CGSize(width: 12, height: 12)
        case .circleAround: CGSize(width: 24, height: 24)
        case .roundedBoxAround, .strikeLine: CGSize(width: 48, height: 24)
        }
    }

    /// Whether taps go on with the size last dragged: the answers of a mark sheet are all of one
    /// size, which the first one filled in finds out.
    var keepsDraggedSize: Bool { self == .fillSquare || self == .fillCircle }

    /// The name kept in the file. Not the menu's words, which may change.
    fileprivate var fileName: String {
        switch self {
        case .check: "Check"
        case .fillSquare: "FillSquare"
        case .fillCircle: "FillCircle"
        case .circleAround: "CircleAround"
        case .roundedBoxAround: "RoundedBoxAround"
        case .strikeLine: "StrikeLine"
        }
    }

    /// Which way a strike line runs through its box, in the page's own space.
    enum Direction: String {
        case horizontal = "Horizontal"
        case vertical = "Vertical"
        case rising = "Rising"
        case falling = "Falling"
    }

    /// A mark with all it takes to draw it again in another size or color. It is written into the
    /// annotation, so that this also works after the file was saved and opened again.
    struct Drawing: FillInDrawing, Equatable {
        /// The private key that tells a mark apart from other stamps, kept in the file. Its value
        /// is the mark, the page's rotation when it was placed and the line's direction, in words
        /// such as "Check 90 Horizontal".
        static let markerKey = PDFAnnotationKey(rawValue: "/KaruwazaMark")

        let mark: FillMark
        /// The page's rotation, which the check mark is turned against to be upright.
        let rotation: Int
        let direction: Direction

        /// The mark made by a tap or drag on a page, in the page's space.
        @MainActor
        init(mark: FillMark, on page: PDFPage, from start: CGPoint, to end: CGPoint) {
            self.mark = mark
            rotation = page.rotation.withinFullTurn
            let dx = end.x - start.x, dy = end.y - start.y
            // A hand does not draw exactly level, so a line off by a point or two is meant to be.
            if abs(dy) <= 2 {
                direction = .horizontal
            } else if abs(dx) <= 2 {
                direction = .vertical
            } else {
                direction = dx * dy > 0 ? .rising : .falling
            }
        }

        /// The mark an annotation is, or nil when it is none of this app's marks.
        init?(of annotation: PDFAnnotation) {
            guard let words = Self.markerValue(of: annotation)?.split(separator: " "),
                  words.count == 3,
                  let mark = FillMark.allCases.first(where: { $0.fileName == words[0] }),
                  let rotation = Int(words[1]), let direction = Direction(rawValue: String(words[2])) else { return nil }
            self.mark = mark
            self.rotation = rotation
            self.direction = direction
        }

        var markerValue: String { "\(mark.fileName) \(rotation) \(direction.rawValue)" }

        /// Draws the mark to fill `bounds`, lines included, in the page's own space.
        func draw(in bounds: CGRect, color: CGColor, context: CGContext) {
            context.setStrokeColor(color)
            context.setFillColor(color)
            context.setLineCap(.round)
            context.setLineJoin(.round)
            // Lines are centered on their path, so the path stays half their width inside; a
            // mark no larger than its line gets a thinner one.
            let shorter = min(bounds.width, bounds.height)
            let lineWidth = min(FillMark.lineWidth, shorter / 4)
            let outline = bounds.insetBy(dx: lineWidth / 2, dy: lineWidth / 2)
            context.setLineWidth(lineWidth)
            switch mark {
            case .check:
                // A check is a pen stroke, thicker the larger it is.
                let stroke = max(shorter * 0.12, lineWidth)
                context.setLineWidth(stroke)
                let area = bounds.insetBy(dx: stroke / 2, dy: stroke / 2)
                context.addLines(between: Self.checkPoints.map { upright($0, in: area) })
                context.strokePath()
            case .fillSquare:
                context.fill(bounds)
            case .fillCircle:
                context.fillEllipse(in: bounds)
            case .circleAround:
                context.strokeEllipse(in: outline)
            case .roundedBoxAround:
                let radius = min(outline.width, outline.height) * 0.3
                context.addPath(CGPath(roundedRect: outline, cornerWidth: radius, cornerHeight: radius, transform: nil))
                context.strokePath()
            case .strikeLine:
                context.setLineWidth(FillMark.lineWidth)
                // Never more than half the box, which a resize may make smaller than the room.
                let line = bounds.insetBy(dx: min(FillMark.strikeLineMargin, bounds.width / 2),
                                          dy: min(FillMark.strikeLineMargin, bounds.height / 2))
                let ends = switch direction {
                case .horizontal: [CGPoint(x: line.minX, y: line.midY), CGPoint(x: line.maxX, y: line.midY)]
                case .vertical: [CGPoint(x: line.midX, y: line.minY), CGPoint(x: line.midX, y: line.maxY)]
                case .rising: [CGPoint(x: line.minX, y: line.minY), CGPoint(x: line.maxX, y: line.maxY)]
                case .falling: [CGPoint(x: line.minX, y: line.maxY), CGPoint(x: line.maxX, y: line.minY)]
                }
                context.addLines(between: ends)
                context.strokePath()
            }
        }

        /// The check mark's corners in a square of side 1, upright, from its bottom left.
        private static let checkPoints = [CGPoint(x: 0, y: 0.45), CGPoint(x: 0.36, y: 0.05), CGPoint(x: 1, y: 0.95)]

        /// A point of an upright square of side 1, turned against the page's rotation and put
        /// into the area.
        private func upright(_ point: CGPoint, in area: CGRect) -> CGPoint {
            let turned = switch rotation {
            case 90: CGPoint(x: 1 - point.y, y: point.x)
            case 180: CGPoint(x: 1 - point.x, y: 1 - point.y)
            case 270: CGPoint(x: point.y, y: 1 - point.x)
            default: point
            }
            return CGPoint(x: area.minX + area.width * turned.x, y: area.minY + area.height * turned.y)
        }
    }
}

extension ViewerModel {
    /// Puts a mark on the page as one undo step. The tool stays picked, as several answers are
    /// marked in a row.
    func placeMark(_ drawing: FillMark.Drawing, in bounds: CGRect, on page: PDFPage) {
        place(drawing, in: bounds, on: page, actionName: String(localized: String.LocalizationValue(drawing.mark.rawValue)),
              failure: String(localized: "The mark could not be placed on the page."))
    }
}
