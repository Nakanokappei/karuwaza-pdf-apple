import PDFKit
import SwiftUI

// The tools of the vertical toolbar (VerticalToolbar.swift): drawing page objects (PageObject.swift),
// selecting and changing them, taking a color from the page and measuring on it. Page objects need a document
// that can be changed, as they become part of the page.

/// A tool of the vertical toolbar. While one is picked, the Annotate menu's tool is Select Text.
enum PageObjectTool: String, CaseIterable, Identifiable {
    /// Selects page objects, to move, resize, restyle or delete them.
    case selection = "Selection Tool"
    case rectangle = "Rectangle Tool"
    case roundedRectangle = "Rounded Rectangle"
    case star = "Star Tool"
    case line = "Line Tool"
    case ellipse = "Ellipse"
    case polygon = "Polygon"
    case areaText = "Area Text"
    case verticalAreaText = "Vertical Area Text"
    case text = "Text Tool"
    case verticalText = "Vertical Text"
    /// Takes the color at a point for Fill or Stroke.
    case eyedropper = "Eyedropper"
    /// Measures between two points; it changes nothing.
    case measure = "Measure"

    /// The buttons of the toolbar, each with the tools it stands for.
    static let groups: [[PageObjectTool]] = [
        [.selection], [.rectangle, .roundedRectangle, .star, .line], [.ellipse], [.polygon],
        [.areaText, .verticalAreaText], [.text, .verticalText], [.eyedropper], [.measure],
    ]

    var id: Self { self }
    var title: LocalizedStringKey { LocalizedStringKey(rawValue) }
    var localizedName: String { String(localized: String.LocalizationValue(rawValue)) }

    var systemImage: String {
        switch self {
        case .selection: "cursorarrow"
        case .rectangle: "rectangle"
        case .roundedRectangle: "rectangle.roundedtop"
        case .star: "star"
        case .line: "line.diagonal"
        case .ellipse: "oval"
        case .polygon: "hexagon"
        case .areaText: "text.justify"
        case .verticalAreaText: "text.justify.trailing"
        case .text: "character"
        case .verticalText: "arrow.up.and.down.text.horizontal"
        case .eyedropper: "eyedropper"
        case .measure: "ruler"
        }
    }

    /// Whether it is of use only where the page can be changed.
    var needsEditing: Bool { self != .measure }

    /// The kind of object it draws; nil for a tool that draws none.
    var kind: PageObject.Kind? {
        switch self {
        case .selection, .eyedropper, .measure: nil
        case .rectangle: .rectangle
        case .roundedRectangle: .roundedRectangle
        case .star: .star
        case .line: .line
        case .ellipse: .ellipse
        case .polygon: .polygon
        case .areaText, .verticalAreaText: .areaText
        case .text, .verticalText: .text
        }
    }

    var isVertical: Bool { self == .verticalAreaText || self == .verticalText }
}

/// How the next page object is drawn, and what the eyedropper colors.
struct PageObjectStyle: Equatable {
    enum Paint { case fill, stroke }

    var fill: PageObjectColor?
    var stroke: PageObjectColor? = .black
    var strokeWidth: CGFloat = 1
    var polygonSides = 6
    var starPoints = 5
    var fontSize: CGFloat = 12
    /// The one chosen last, which the eyedropper gives its color to.
    var paint = Paint.fill

    static let strokeWidths: [CGFloat] = [0.25, 0.5, 1, 2, 3, 5, 10]
    static let sideCounts = 3...12

    subscript(paint: Paint) -> PageObjectColor? {
        get { paint == .fill ? fill : stroke }
        set { if paint == .fill { fill = newValue } else { stroke = newValue } }
    }
}

/// What the sheet of the text tools is open for: a new text at a place, or one already on the page.
struct PageObjectTextEntry: Identifiable {
    let id = UUID()
    let page: PDFPage
    /// The text without its words yet, or as it is.
    let object: PageObject
    /// The area dragged over, or a point clicked, in the page's own space.
    let area: CGRect
    var edited: PDFAnnotation?
}

/// A distance on a page being shown by Measure, in the page's own space.
struct PageMeasurement {
    let page: PDFPage
    let start: CGPoint
    let end: CGPoint

    /// How far it goes across and up the page as that is shown, in points.
    @MainActor
    var extent: CGSize {
        let shown = PageRedraw.shownSpace(of: page).inverted()
        let from = start.applying(shown), to = end.applying(shown)
        return CGSize(width: to.x - from.x, height: to.y - from.y)
    }

    @MainActor
    var distance: CGFloat { hypot(extent.width, extent.height) }

    /// The angle from the horizontal, counterclockwise.
    @MainActor
    var degrees: Double { atan2(extent.height, extent.width) * 180 / .pi }
}

extension ViewerModel {
    // MARK: Picking

    /// Whether a tool can be picked now.
    func canUse(_ tool: PageObjectTool) -> Bool {
        !isLocked && pageCount > 0 && !isMarkingBlackOut && (!tool.needsEditing || canEditDocument)
    }

    /// Picks a tool of the vertical toolbar, in place of whatever tool was picked.
    func pick(_ tool: PageObjectTool) {
        guard canUse(tool) else { return }
        // The eyedropper also colors the object that is selected.
        let kept = tool == .eyedropper || tool == .selection ? selectedAnnotation.flatMap { $0.annotation.isPageObject ? $0 : nil } : nil
        annotationTool = .selectText
        pageObjectTool = tool
        selectedAnnotation = kept
    }

    /// The page object that is selected.
    var selectedObject: (object: PageObject, placed: PlacedAnnotation)? {
        selectedAnnotation.flatMap { placed in PageObject(of: placed.annotation).map { ($0, placed) } }
    }

    // MARK: Drawing

    /// The object a drag with the picked tool draws, and its bounds in the page's own space. Nil for a drag
    /// too small to see, or off the page.
    func drawnObject(on page: PDFPage, from start: CGPoint, to end: CGPoint) -> (object: PageObject, bounds: CGRect)? {
        guard let tool = pageObjectTool, let kind = tool.kind else { return nil }
        let style = pageObjectStyle
        var object = PageObject(kind: kind)
        object.rotation = page.rotation.withinFullTurn
        object.fill = kind == .line ? nil : style.fill
        object.stroke = object.isText ? nil : style.stroke
        object.strokeWidth = style.strokeWidth
        object.fontSize = style.fontSize
        object.isVertical = tool.isVertical
        object.sides = kind == .polygon ? style.polygonSides : kind == .star ? style.starPoints : 0
        let box = page.shownArea
        // A line is nothing but its stroke, and a shape with neither could not be seen.
        if kind == .line || (!object.isText && object.fill == nil && object.stroke == nil) { object.stroke = style.stroke ?? .black }

        if kind == .line {
            // It keeps its direction and stops at the page's edge.
            guard let (from, to) = Self.segment(from: start, to: end, clippedTo: box),
                  hypot(to.x - from.x, to.y - from.y) > 2 else { return nil }
            let shown = PageRedraw.shownSpace(of: page).inverted()
            let a = from.applying(shown), b = to.applying(shown)
            object.isFalling = (b.x - a.x) * (b.y - a.y) < 0
            return (object, CGRect(from: from, to: to).insetBy(dx: -object.margin, dy: -object.margin))
        }
        let area = CGRect(from: start, to: end).intersection(box)
        guard !area.isNull, area.width > 2, area.height > 2 else { return nil }
        return (object, area.insetBy(dx: -object.margin, dy: -object.margin))
    }

    /// Does what the picked tool does with a drag or a click in the page view (its coordinates).
    func usePageObjectTool(from viewStart: CGPoint, to viewEnd: CGPoint) {
        returnKeysToPages()
        guard let tool = pageObjectTool, let (page, start) = pagePoint(fromView: viewStart),
              let end = pagePoint(fromView: viewEnd, on: page) else { return }
        switch tool {
        case .selection: return
        case .eyedropper: takeColor(at: end, on: page)
        case .measure:
            measurement = hypot(viewEnd.x - viewStart.x, viewEnd.y - viewStart.y) < 3 ? nil
                : PageMeasurement(page: page, start: start, end: end)
        case .text, .verticalText:
            guard page.shownArea.contains(end) else { return }
            var object = PageObject(kind: .text)
            object.rotation = page.rotation.withinFullTurn
            object.fill = pageObjectStyle.fill
            object.fontSize = pageObjectStyle.fontSize
            object.isVertical = tool.isVertical
            pageObjectTextEntry = PageObjectTextEntry(page: page, object: object, area: CGRect(origin: end, size: .zero))
        case .areaText, .verticalAreaText:
            guard let (object, bounds) = drawnObject(on: page, from: start, to: end) else { return }
            pageObjectTextEntry = PageObjectTextEntry(page: page, object: object, area: bounds)
        case .rectangle, .roundedRectangle, .star, .line, .ellipse, .polygon:
            guard let (object, bounds) = drawnObject(on: page, from: start, to: end) else { return }
            place(object, in: bounds, on: page)
        }
    }

    /// Puts a new object on the page as one undo step, and selects it.
    private func place(_ object: PageObject, in bounds: CGRect, on page: PDFPage) {
        guard canEditDocument, let (annotation, holder) = object.stamp(bounds: bounds, color: .black) else {
            if canEditDocument { editFailure = String(localized: "The object could not be added to the page.") }
            return
        }
        document.keepAlive(holder)
        let placed = PlacedAnnotation(annotation: annotation, page: page)
        if apply(.add([placed]), actionName: object.localizedName) { selectedAnnotation = placed }
    }

    // MARK: Text

    /// Opens the sheet with the text of an object, to type it again.
    func editText(of annotation: PDFAnnotation) {
        guard let page = annotation.page, let object = PageObject(of: annotation), object.isText, canChange(annotation) else { return }
        pageObjectTextEntry = PageObjectTextEntry(page: page, object: object, area: annotation.bounds, edited: annotation)
    }

    /// Puts the text typed in the sheet on the page, or in the place of the one edited.
    func finishText(_ object: PageObject, of entry: PageObjectTextEntry) {
        pageObjectTextEntry = nil
        guard !object.text.isEmpty else { return }
        pageObjectStyle.fontSize = object.fontSize
        if let annotation = entry.edited {
            guard object != entry.object else { return }
            replace(annotation, with: object, actionName: String(localized: "Edit Text"))
        } else {
            place(object, in: object.kind == .areaText ? entry.area : bounds(ofText: object, at: entry.area.origin, on: entry.page), on: entry.page)
        }
    }

    /// Where a text begins at a clicked point: the first line on it, or for vertical text under it.
    private func bounds(ofText object: PageObject, at point: CGPoint, on page: PDFPage) -> CGRect {
        let space = PageRedraw.shownSpace(of: page), size = object.textSize
        let clicked = point.applying(space.inverted())
        let origin = object.isVertical ? CGPoint(x: clicked.x + object.fontSize / 2 - size.width, y: clicked.y - size.height)
            : CGPoint(x: clicked.x, y: clicked.y + object.fontSize - size.height)
        return CGRect(origin: origin, size: size).applying(space)
    }

    // MARK: Changing

    /// Draws an object anew with other properties, where it is: a shape keeps its outline, whatever its
    /// stroke, and a text the corner it begins at.
    private func replace(_ annotation: PDFAnnotation, with object: PageObject, actionName: String) {
        guard canChange(annotation), let old = PageObject(of: annotation), old != object else { return }
        var bounds = annotation.bounds
        if object.kind == .text {
            let shown = PageRedraw.shownBox(of: bounds, turnedBy: object.rotation), size = object.textSize
            let box = CGRect(x: object.isVertical ? shown.maxX - size.width : 0, y: shown.maxY - size.height, width: size.width, height: size.height)
            bounds = box.applying(PageRedraw.shownSpace(of: bounds, turnedBy: object.rotation))
        } else if !object.isText {
            let change = object.margin - old.margin
            bounds = bounds.insetBy(dx: max(-change, -bounds.width / 2), dy: max(-change, -bounds.height / 2))
        }
        redraw(annotation, as: object, bounds: bounds, color: .black, actionName: actionName)
    }

    /// Sets the color of Fill or Stroke, or none, for the next object and for the selected one.
    func setColor(_ color: PageObjectColor?, for paint: PageObjectStyle.Paint) {
        pageObjectStyle.paint = paint
        pageObjectStyle[paint] = color
        restyleSelectedObject()
    }

    func setStrokeWidth(_ width: CGFloat) {
        pageObjectStyle.paint = .stroke
        pageObjectStyle.strokeWidth = width
        restyleSelectedObject()
    }

    /// Gives the selected object the colors and the width chosen. It waits for a moment without another
    /// choice, as dragging in the color panel makes many, which are to be one undo step.
    private func restyleSelectedObject() {
        restylingObject?.cancel()
        guard let (_, placed) = selectedObject else { return }
        let style = pageObjectStyle
        restylingObject = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(250))
            guard !Task.isCancelled, let self else { return }
            restylingObject = nil
            give(style, to: placed.annotation)
        }
    }

    /// Gives an object the colors and the stroke width of a style, as far as it has them.
    func give(_ style: PageObjectStyle, to annotation: PDFAnnotation) {
        // Deleted, or undone, meanwhile.
        guard annotation.page != nil, var object = PageObject(of: annotation) else { return }
        if object.kind != .line { object.fill = style.fill }
        if !object.isText {
            object.stroke = style.stroke
            object.strokeWidth = style.strokeWidth
            // It must not vanish from the page and still be there.
            if object.stroke == nil, object.fill == nil { return }
        }
        replace(annotation, with: object, actionName: String(localized: "Change Style"))
    }

    /// Fill and Stroke show those of the object that is selected.
    func takeStyleOfSelectedObject() {
        // A color chosen a moment ago is on its way to it.
        guard restylingObject == nil, let (object, _) = selectedObject else { return }
        var style = pageObjectStyle
        if object.kind != .line { style.fill = object.fill }
        if !object.isText { (style.stroke, style.strokeWidth) = (object.stroke, object.strokeWidth) }
        if style != pageObjectStyle { pageObjectStyle = style }
    }

    // MARK: Eyedropper

    /// Takes the color shown at a point of the page (page space) for Fill or Stroke, whichever was used last.
    func takeColor(at point: CGPoint, on page: PDFPage) {
        guard page.shownArea.contains(point), let color = page.shownColor(at: point) else { return }
        setColor(color, for: pageObjectStyle.paint)
    }
}

extension PDFPage {
    /// The color shown at a point of the page's own space, with its annotations. Paper is white.
    @MainActor
    func shownColor(at point: CGPoint) -> PageObjectColor? {
        guard let context = CGContext.paper(width: 1, height: 1) else { return nil }
        let shown = point.applying(PageRedraw.shownSpace(of: self).inverted())
        // One pixel for a quarter of a point around it, so that thin lines keep their color.
        context.scaleBy(x: 4, y: 4)
        context.translateBy(x: 0.125 - shown.x, y: 0.125 - shown.y)
        #if os(macOS)
        PDFLayers.drawingAnnotations { draw(with: .cropBox, to: context) }
        #else
        draw(with: .cropBox, to: context)
        #endif
        guard let data = context.data else { return nil }
        let pixel = data.assumingMemoryBound(to: UInt8.self)
        return PageObjectColor(red: Double(pixel[0]) / 255, green: Double(pixel[1]) / 255, blue: Double(pixel[2]) / 255)
    }
}

extension PageObject {
    /// Whether a click at a point of the page is on it: inside what is filled, or on the line of the rest, so
    /// that what lies within an empty frame can be reached.
    func isHit(at point: CGPoint, in bounds: CGRect) -> Bool {
        guard bounds.insetBy(dx: -3, dy: -3).contains(point) else { return false }
        if isText { return true }
        let shown = PageRedraw.shownBox(of: bounds, turnedBy: rotation)
        let path = outline(in: shown.insetBy(dx: min(margin, shown.width / 2), dy: min(margin, shown.height / 2)))
        let place = point.applying(PageRedraw.shownSpace(of: bounds, turnedBy: rotation).inverted())
        if fill != nil, kind != .line, path.contains(place) { return true }
        return path.copy(strokingWithWidth: max(strokeWidth, 1) + 8, lineCap: .round, lineJoin: .round, miterLimit: 2).contains(place)
    }
}
