import PDFKit
import SwiftUI

// The callout: a small sheet with a text and a tail whose tip stays at the point it is about, also
// when the sheet is moved. It is one FreeText annotation that brings its own look, like the other
// sticky notes (StickyNote.swift), whose colors and text it uses. Its bounds are the least that hold
// the sheet and the tip, so moving or resizing the sheet draws it anew in other bounds.

/// A callout on a page, with all it takes to draw it again with another sheet, color or wording.
struct Callout: StickyNoteDrawing, Equatable {
    /// Its value is the page's rotation when it was placed, the color, the tip (x y) and the sheet
    /// (x y width height), with spaces between, such as "0 Yellow 0.0 0.0 40.0 60.0 141.7 56.7". The
    /// places are measured from the bounds' lower left, so they still fit the look when an app that
    /// knows nothing of them moves the annotation. The text is the annotation's contents.
    static let markerKey = PDFAnnotationKey(rawValue: "/KaruwazaCallout")
    static let tool = AnnotationTool.callout
    static let canResize = true

    /// The size of a new sheet as the page is shown, in points: 50 × 20 mm, for a few short lines.
    static let sheetSize = CGSize(widthMm: 50, heightMm: 20)
    /// The least a new sheet keeps away from the tip, so that there is a tail to see.
    static let shortestTail: CGFloat = 18

    var text: String
    var stickyNoteColor: StickyNoteColor
    /// The page's rotation, which the sheet is turned against to be upright.
    let rotation: Int
    /// The point it is about, measured from the bounds' lower left.
    let tip: CGPoint
    /// The sheet with the text, measured from the bounds' lower left.
    let sheet: CGRect

    /// A callout about `tip` with its sheet at `sheet`, both in the page's space, and its bounds there.
    static func make(text: String, stickyNoteColor: StickyNoteColor, rotation: Int, tip: CGPoint,
                     sheet: CGRect) -> (callout: Callout, bounds: CGRect) {
        let bounds = sheet.union(CGRect(origin: tip, size: .zero))
        return (Callout(text: text, stickyNoteColor: stickyNoteColor, rotation: rotation,
                        tip: CGPoint(x: tip.x - bounds.minX, y: tip.y - bounds.minY),
                        sheet: sheet.offsetBy(dx: -bounds.minX, dy: -bounds.minY)), bounds)
    }

    private init(text: String, stickyNoteColor: StickyNoteColor, rotation: Int, tip: CGPoint, sheet: CGRect) {
        self.text = text
        self.stickyNoteColor = stickyNoteColor
        self.rotation = rotation
        self.tip = tip
        self.sheet = sheet
    }

    init?(of annotation: PDFAnnotation) {
        guard let value = Self.markerValue(of: annotation) else { return nil }
        let words = value.split(separator: " ")
        let places = words.dropFirst(2).compactMap { Double($0) }.filter(\.isFinite).map { CGFloat($0) }
        guard words.count == 8, places.count == 6, let rotation = Int(words[0]),
              let stickyNoteColor = StickyNoteColor(rawValue: String(words[1])) else { return nil }
        self.init(text: annotation.contents ?? "", stickyNoteColor: stickyNoteColor, rotation: rotation,
                  tip: CGPoint(x: places[0], y: places[1]),
                  sheet: CGRect(x: places[2], y: places[3], width: places[4], height: places[5]))
        // Another app that gave it another shape drew it anew itself: it is a text box from then on.
        let size = sheet.union(CGRect(origin: tip, size: .zero)).size
        guard abs(size.width - annotation.bounds.width) < 1, abs(size.height - annotation.bounds.height) < 1 else { return nil }
    }

    var markerValue: String {
        let places = [tip.x, tip.y, sheet.minX, sheet.minY, sheet.width, sheet.height]
        return "\(rotation) \(stickyNoteColor.rawValue) " + places.map { "\(Double(($0 * 1000).rounded() / 1000))" }.joined(separator: " ")
    }

    /// Where its tip and its sheet are on the page, for the annotation it was read from.
    func places(in bounds: CGRect) -> (tip: CGPoint, sheet: CGRect) {
        (CGPoint(x: bounds.minX + tip.x, y: bounds.minY + tip.y), sheet.offsetBy(dx: bounds.minX, dy: bounds.minY))
    }

    /// Tells other apps what it is, in the keys PDF has for a callout. Adobe Acrobat shows the look it
    /// brings and offers the tip and the sheet apart, but draws both its own way once it edits them.
    /// PDFKit keeps these keys when it saves.
    func addKeys(to annotation: PDFAnnotation) {
        let bounds = annotation.bounds
        let (tip, sheet) = places(in: bounds)
        // How far the sheet is in from the left, bottom, right and top of the bounds.
        annotation.setValue([sheet.minX - bounds.minX, sheet.minY - bounds.minY, bounds.maxX - sheet.maxX, bounds.maxY - sheet.maxY]
            .map { NSNumber(value: max(0, $0)) }, forAnnotationKey: PDFAnnotationKey(rawValue: "/RD"))
        // Without a tail to see it is a plain text box to them.
        if let edge = Self.tailEnd(from: tip, to: sheet) {
            annotation.setValue("/FreeTextCallout", forAnnotationKey: PDFAnnotationKey(rawValue: "/IT"))
            annotation.setValue([tip.x, tip.y, edge.x, edge.y].map { NSNumber(value: $0) },
                                forAnnotationKey: PDFAnnotationKey(rawValue: "/CL"))
        }
    }

    // MARK: - Drawing

    /// Where the middle of the tail meets the sheet's edge, or nil when the tip is under the sheet.
    private static func tailEnd(from tip: CGPoint, to sheet: CGRect) -> CGPoint? {
        sheet.contains(tip) ? nil : ViewerModel.segment(from: tip, to: root(of: tip, in: sheet), clippedTo: sheet)?.0
    }

    /// The point inside the sheet the tail grows from: the nearest to the tip that leaves room for
    /// the tail's width on every side.
    private static func root(of tip: CGPoint, in sheet: CGRect) -> CGPoint {
        let inset = min(12, min(sheet.width, sheet.height) / 2)
        return ViewerModel.point(tip, keptInside: sheet.insetBy(dx: inset, dy: inset))
    }

    /// The outline of the sheet and its tail as one shape. While the sheet lies over the tip there
    /// is no tail to see; it comes back when the sheet is moved away.
    static func outline(tip: CGPoint, sheet: CGRect) -> CGPath {
        let radius = min(6, min(sheet.width, sheet.height) / 2)
        let rounded = CGPath(roundedRect: sheet, cornerWidth: radius, cornerHeight: radius, transform: nil)
        guard !sheet.contains(tip) else { return rounded }
        let root = root(of: tip, in: sheet)
        let length = hypot(tip.x - root.x, tip.y - root.y)
        guard length > 0 else { return rounded }
        let halfWidth = min(7, min(sheet.width, sheet.height) / 3)
        let across = CGVector(dx: -(tip.y - root.y) / length * halfWidth, dy: (tip.x - root.x) / length * halfWidth)
        let tail = CGMutablePath()
        tail.addLines(between: [tip, CGPoint(x: root.x + across.dx, y: root.y + across.dy),
                                CGPoint(x: root.x - across.dx, y: root.y - across.dy)])
        tail.closeSubpath()
        return rounded.union(tail)
    }

    /// Draws the sheet and its tail, with the text upright as the page is shown. The color is the
    /// callout's own, whatever `color` is, as for the paper sticky note.
    func draw(in bounds: CGRect, color _: CGColor, context: CGContext) {
        let (tip, sheet) = places(in: bounds)
        let outline = Self.outline(tip: tip, sheet: sheet)
        context.saveGState()
        context.clip(to: bounds)
        context.addPath(outline)
        context.setFillColor(stickyNoteColor.cgColor(brightness: 1))
        context.fillPath()
        // The colors are pale, so an edge keeps the thin tail visible on white paper. It is drawn
        // inside the outline only, so that it is as wide along the bounds, which cut it, as elsewhere.
        context.saveGState()
        context.addPath(outline)
        context.clip()
        context.addPath(outline)
        context.setStrokeColor(stickyNoteColor.cgColor(brightness: 0.55))
        context.setLineWidth(1.5)
        context.strokePath()
        context.restoreGState()
        let shown = PageRedraw.shownBox(of: sheet, turnedBy: rotation)
        let margin = min(7, min(shown.width, shown.height) / 6)
        context.concatenate(PageRedraw.shownSpace(of: sheet, turnedBy: rotation))
        StickyNoteText.draw(text, in: shown.insetBy(dx: margin, dy: margin), context: context)
        context.restoreGState()
    }

    // MARK: - Places

    /// Whether a point of the page is on the sheet or the tail, and not only inside the bounds, most
    /// of which can be empty.
    func isHit(at point: CGPoint, in bounds: CGRect) -> Bool {
        let (tip, sheet) = places(in: bounds)
        // The tail is thin, so a finger beside it still counts.
        return sheet.contains(point) || Self.outline(tip: tip, sheet: sheet)
            .copy(strokingWithWidth: 12, lineCap: .round, lineJoin: .round, miterLimit: 1)
            .union(Self.outline(tip: tip, sheet: sheet)).contains(point)
    }

    /// Where the tip and the sheet of a new callout go for a drag from `start` to `end` (page space)
    /// on a page turned by `rotation`: the tip where it began, the sheet around where it ended, but
    /// always clear of the tip. A press without a drag puts the sheet above the tip, to its right.
    /// Both stay inside `box`. Only where the page is too small for it does the sheet cover the tip.
    @MainActor
    static func places(from start: CGPoint, to end: CGPoint, in box: CGRect, rotation: Int) -> (tip: CGPoint, sheet: CGRect) {
        let shownSpace = PageRedraw.shownSpace(of: box, turnedBy: rotation)
        let shownBox = PageRedraw.shownBox(of: box, turnedBy: rotation)
        let toShown = shownSpace.inverted()
        let tip = ViewerModel.point(start.applying(toShown), keptInside: shownBox), end = end.applying(toShown)
        let size = CGSize(width: min(sheetSize.width, shownBox.width), height: min(sheetSize.height, shownBox.height))
        /// The sheet that way from the tip, `length` away or as far as it takes to be clear of it.
        func sheet(towards way: CGVector, length: CGFloat) -> CGRect {
            let sideways = way.dx == 0 ? .infinity : (size.width / 2 + shortestTail) / abs(way.dx)
            let upright = way.dy == 0 ? .infinity : (size.height / 2 + shortestTail) / abs(way.dy)
            let distance = max(length, min(sideways, upright))
            return ViewerModel.rect(CGRect(x: tip.x + way.dx * distance - size.width / 2, y: tip.y + way.dy * distance - size.height / 2,
                                           width: size.width, height: size.height), keptInside: shownBox)
        }
        let length = hypot(end.x - tip.x, end.y - tip.y)
        // A finger or pointer hardly ever stays on one point, so a tiny drag is a press.
        let isPress = length < 4
        let way = isPress ? CGVector(dx: 0.5.squareRoot(), dy: 0.5.squareRoot())
            : CGVector(dx: (end.x - tip.x) / length, dy: (end.y - tip.y) / length)
        let wanted = sheet(towards: way, length: isPress ? 0 : length)
        // The page's edge may have pushed it back over the tip; then it goes to a side with room.
        let sides = [CGVector(dx: 0, dy: 1), CGVector(dx: 0, dy: -1), CGVector(dx: 1, dy: 0), CGVector(dx: -1, dy: 0)]
        let clear = ([wanted] + sides.map { sheet(towards: $0, length: 0) })
            .first { !$0.insetBy(dx: 1 - shortestTail, dy: 1 - shortestTail).contains(tip) }
        return (tip.applying(shownSpace), (clear ?? wanted).applying(shownSpace))
    }

    /// What Select Annotation outlines, moves and resizes, in the page's space: a callout's sheet,
    /// as its tip stays, and the whole of anything else.
    static func movablePart(of annotation: PDFAnnotation) -> CGRect {
        Callout(of: annotation)?.places(in: annotation.bounds).sheet ?? annotation.bounds
    }
}

extension ViewerModel {
    /// The callout a drag from `start` to `end` (page space) makes, still without a text, and its bounds.
    func newCallout(on page: PDFPage, from start: CGPoint, to end: CGPoint) -> (callout: Callout, bounds: CGRect) {
        let places = Callout.places(from: start, to: end, in: page.shownArea, rotation: page.rotation)
        return Callout.make(text: "", stickyNoteColor: stickyNoteColor, rotation: page.rotation.withinFullTurn,
                            tip: places.tip, sheet: places.sheet)
    }

    /// Moves or resizes the sheet of a placed callout to `sheet` (page space), as one undo step. The
    /// tip stays at its point.
    func setSheet(_ sheet: CGRect, of callout: Callout, _ annotation: PDFAnnotation, actionName: String) {
        let (changed, bounds) = Callout.make(text: callout.text, stickyNoteColor: callout.stickyNoteColor, rotation: callout.rotation,
                                             tip: callout.places(in: annotation.bounds).tip, sheet: sheet)
        redraw(annotation, as: changed, bounds: bounds, color: changed.annotationColor, actionName: actionName)
    }
}
