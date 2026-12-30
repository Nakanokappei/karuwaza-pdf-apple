import PDFKit
import SwiftUI

// The arrow sticky note: a small arrow at a point on the page. It is a FreeText annotation that brings
// its own look, like the paper sticky note (PaperStickyNote.swift). Its words are its contents, read
// in the comment list, as the arrow has no room for them.
//
// Earlier versions put a tab for the words at the page's edge with it, in the same color and pattern,
// as one pair. Those pairs are in files, so they still work as they did: the tab moves along the edge,
// a press on it goes to the arrow, and both are recolored and deleted together. PDFKit drops the link
// PDF has for annotations that belong together (/IRT) when it saves, so each part keeps the pair's
// name under a private key instead.

/// An arrow sticky note, or the tab of an earlier version's, with all it takes to draw it again.
struct ArrowStickyNote: StickyNoteDrawing, Equatable {
    enum Part: String {
        /// The arrow, whose tip is at the point it was placed on.
        case arrow
        /// The tab at the right edge of the page, with a few words on it. It moves along that edge.
        /// Only read from files; new ones have none.
        case tab

        /// The size as the page is shown, in points: 8 × 4 mm, so the arrow is as high as a line of
        /// text, and 30 × 8 mm, so the tab stays in a usual margin and holds a few words.
        var size: CGSize {
            self == .arrow ? CGSize(widthMm: 8, heightMm: 4) : CGSize(widthMm: 30, heightMm: 8)
        }
    }

    /// What is drawn on the color, so that notes can be told apart without seeing the color.
    enum Pattern: String, CaseIterable, Identifiable {
        case plain = "Plain"
        case stripes = "Stripes"
        case dots = "Dots"
        case grid = "Grid"

        var id: Self { self }
        var title: LocalizedStringKey { LocalizedStringKey(rawValue) }

        /// Draws the pattern over the area in flat shapes: PDFKit breaks gradients when it saves
        /// them, and a PDF pattern was not tried.
        func draw(in area: CGRect, color: CGColor, context: CGContext) {
            let step: CGFloat = 5
            let columns = stride(from: area.minX, through: area.maxX + area.height, by: step)
            let rows = stride(from: area.minY + step / 2, through: area.maxY, by: step)
            context.setFillColor(color)
            switch self {
            case .plain:
                break
            case .stripes:
                // Slanting bands, each half as wide as the step.
                for x in columns {
                    context.addLines(between: [CGPoint(x: x, y: area.minY), CGPoint(x: x + step / 2, y: area.minY),
                                               CGPoint(x: x + step / 2 - area.height, y: area.maxY),
                                               CGPoint(x: x - area.height, y: area.maxY)])
                    context.closePath()
                }
                context.fillPath()
            case .dots:
                for x in columns {
                    for y in rows { context.fillEllipse(in: CGRect(x: x + 1, y: y - 1.5, width: 3, height: 3)) }
                }
            case .grid:
                for x in columns { context.fill(CGRect(x: x + step / 2, y: area.minY, width: 1, height: area.height)) }
                for y in rows { context.fill(CGRect(x: area.minX, y: y, width: area.width, height: 1)) }
            }
        }

        /// A small square of the pattern, for the menus and the panel.
        var swatch: Image {
            let side = 14, scale = 2
            guard let context = CGContext(data: nil, width: side * scale, height: side * scale, bitsPerComponent: 8,
                                          bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                          bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else {
                return Image(systemName: "square")
            }
            context.scaleBy(x: CGFloat(scale), y: CGFloat(scale))
            let area = CGRect(x: 0, y: 0, width: side, height: side)
            context.setFillColor(CGColor(gray: 0.85, alpha: 1))
            context.fill(area)
            draw(in: area, color: CGColor(gray: 0.4, alpha: 1), context: context)
            guard let image = context.makeImage() else { return Image(systemName: "square") }
            // Not `Image(decorative:)`: iOS then hides the whole item of a menu, its name too, from VoiceOver.
            #if os(macOS)
            return Image(nsImage: NSImage(cgImage: image, size: area.size))
            #else
            return Image(uiImage: UIImage(cgImage: image, scale: CGFloat(scale), orientation: .up))
            #endif
        }
    }

    /// What the two parts of a pair have in common.
    struct Look: Hashable {
        var stickyNoteColor: StickyNoteColor
        var pattern: Pattern
    }

    /// Its value is the part, the pair's name, the page's rotation when it was placed, the color
    /// and the pattern, with spaces between, such as "tab 3F2504E0 90 Yellow Dots".
    static let markerKey = PDFAnnotationKey(rawValue: "/KaruwazaArrowStickyNote")
    static let tool = AnnotationTool.arrowStickyNote

    let part: Part
    /// The same for both parts of a pair, and for no other pair on the page.
    let pair: String
    /// The page's rotation, which both parts are turned against to be upright.
    let rotation: Int
    var look: Look
    /// The note's words. They are the annotation's contents, and empty for an arrow with a tab, which has them.
    var text: String

    init(part: Part, pair: String, rotation: Int, look: Look, text: String = "") {
        self.part = part
        self.pair = pair
        self.rotation = rotation
        self.look = look
        self.text = text
    }

    init?(of annotation: PDFAnnotation) {
        guard let value = Self.markerValue(of: annotation) else { return nil }
        let words = value.split(separator: " ").map(String.init)
        guard words.count == 5, let part = Part(rawValue: words[0]), let rotation = Int(words[2]),
              let stickyNoteColor = StickyNoteColor(rawValue: words[3]), let pattern = Pattern(rawValue: words[4])
        else { return nil }
        self.init(part: part, pair: words[1], rotation: rotation, look: Look(stickyNoteColor: stickyNoteColor, pattern: pattern),
                  text: annotation.contents ?? "")
    }

    var markerValue: String { "\(part.rawValue) \(pair) \(rotation) \(look.stickyNoteColor.rawValue) \(look.pattern.rawValue)" }
    var stickyNoteColor: StickyNoteColor {
        get { look.stickyNoteColor }
        set { look.stickyNoteColor = newValue }
    }

    // MARK: - The pair

    /// The other part of an annotation's pair, or nil when it is no arrow sticky note or has no
    /// other part. Looked for on the same page only: a copy of
    /// the page has a pair of the same name.
    @MainActor
    static func partner(of annotation: PDFAnnotation) -> PDFAnnotation? {
        guard let note = ArrowStickyNote(of: annotation), let page = annotation.page else { return nil }
        return page.annotations.first {
            guard let other = ArrowStickyNote(of: $0) else { return false }
            return other.pair == note.pair && other.part != note.part
        }
    }

    /// The arrow of a tab that still has one; nil for anything else.
    @MainActor
    static func arrow(ofTab annotation: PDFAnnotation) -> PDFAnnotation? {
        ArrowStickyNote(of: annotation)?.part == .tab ? partner(of: annotation) : nil
    }

    /// The tab of an arrow that still has one; nil for anything else. The tab stands for the pair
    /// in the comment list, and has its text.
    @MainActor
    static func tab(ofArrow annotation: PDFAnnotation) -> PDFAnnotation? {
        ArrowStickyNote(of: annotation)?.part == .arrow ? partner(of: annotation) : nil
    }

    // MARK: - Drawing

    /// Draws the part over the whole of the bounds, upright as the page is shown. The color is the
    /// look's own, whatever `color` is, as for the paper sticky note.
    func draw(in bounds: CGRect, color _: CGColor, context: CGContext) {
        let area = PageRedraw.shownBox(of: bounds, turnedBy: rotation)
        context.saveGState()
        context.clip(to: bounds)
        context.concatenate(PageRedraw.shownSpace(of: bounds, turnedBy: rotation))
        let outline = outline(in: area.insetBy(dx: 0.25, dy: 0.25))
        context.saveGState()
        context.addPath(outline)
        context.clip()
        context.setFillColor(look.stickyNoteColor.cgColor(brightness: 1))
        context.fill(area)
        // The tab has its pattern at the left end only, so that the words beside it can be read.
        // A plain one has the whole of it for the words.
        let patternWidth = look.pattern == .plain ? 0 : min(area.height, area.width / 3)
        let patterned = part == .arrow ? area : CGRect(x: 0, y: 0, width: patternWidth, height: area.height)
        context.saveGState()
        context.clip(to: patterned)
        look.pattern.draw(in: patterned, color: look.stickyNoteColor.cgColor(brightness: 0.55), context: context)
        context.restoreGState()
        if part == .tab {
            let words = CGRect(x: patterned.maxX, y: 0, width: area.width - patterned.width, height: area.height)
            StickyNoteText.draw(text, in: words.insetBy(dx: 3, dy: 2), isCentered: true, context: context)
        }
        context.restoreGState()
        // The colors are pale, so an edge keeps the small arrow visible on white paper.
        context.addPath(outline)
        context.setStrokeColor(look.stickyNoteColor.cgColor(brightness: 0.55))
        context.setLineWidth(0.5)
        context.strokePath()
        context.restoreGState()
    }

    /// A strip for the tab; for the arrow, one that ends in a point at the middle of its left side.
    private func outline(in area: CGRect) -> CGPath {
        guard part == .arrow else { return CGPath(rect: area, transform: nil) }
        let shoulder = area.minX + min(area.height * 0.6, area.width / 2)
        let path = CGMutablePath()
        path.addLines(between: [CGPoint(x: area.minX, y: area.midY), CGPoint(x: shoulder, y: area.maxY),
                                CGPoint(x: area.maxX, y: area.maxY), CGPoint(x: area.maxX, y: area.minY),
                                CGPoint(x: shoulder, y: area.minY)])
        path.closeSubpath()
        return path
    }

    // MARK: - Places

    /// Where an arrow goes that points at `point` (page space) of a page turned by `rotation`: with its
    /// tip there, but inside `box`, the page's crop box.
    @MainActor
    static func area(pointingAt point: CGPoint, in box: CGRect, rotation: Int) -> CGRect {
        let shownSpace = PageRedraw.shownSpace(of: box, turnedBy: rotation)
        let shownBox = PageRedraw.shownBox(of: box, turnedBy: rotation)
        let tip = point.applying(shownSpace.inverted())
        let size = CGSize(width: min(Part.arrow.size.width, shownBox.width), height: min(Part.arrow.size.height, shownBox.height))
        return ViewerModel.rect(CGRect(origin: CGPoint(x: tip.x, y: tip.y - size.height / 2), size: size),
                                keptInside: shownBox).applying(shownSpace)
    }

    /// The place nearest to `tab` along its edge that is inside the page and clear of the other
    /// tabs. On an edge that is full it stays where it is, over another.
    @MainActor
    static func clearPlace(for tab: CGRect, in box: CGRect, rotation: Int, clearOf tabs: [CGRect]) -> CGRect {
        let shownSpace = PageRedraw.shownSpace(of: box, turnedBy: rotation)
        let shownBox = PageRedraw.shownBox(of: box, turnedBy: rotation)
        let wanted = ViewerModel.rect(tab.applying(shownSpace.inverted()), keptInside: shownBox)
        let gap: CGFloat = 2
        // Two tabs with exactly the gap between them are clear of each other, rounding aside.
        let taken = tabs.map { $0.applying(shownSpace.inverted()) }.filter { $0.minX < wanted.maxX && $0.maxX > wanted.minX }
        func isClear(_ y: CGFloat) -> Bool {
            y >= shownBox.minY - 0.01 && y + wanted.height <= shownBox.maxY + 0.01
                && taken.allSatisfy { y >= $0.maxY + gap - 0.01 || y + wanted.height <= $0.minY - gap + 0.01 }
        }
        // The nearest clear place is the wanted one or one right beside a tab.
        let candidates = [wanted.minY] + taken.flatMap { [$0.maxY + gap, $0.minY - gap - wanted.height] }
        let nearest = candidates.filter(isClear).min { abs($0 - wanted.minY) < abs($1 - wanted.minY) }
        return CGRect(origin: CGPoint(x: wanted.minX, y: nearest ?? wanted.minY), size: wanted.size).applying(shownSpace)
    }
}

extension ViewerModel {
    /// Where the tabs on a page are, leaving out one that is being moved.
    private func tabs(on page: PDFPage, except moved: PDFAnnotation) -> [CGRect] {
        page.annotations.filter { $0 !== moved && ArrowStickyNote(of: $0)?.part == .tab }.map(\.bounds)
    }

    /// Where a new arrow sticky note goes when the page is pressed at a point (page space).
    func arrowStickyNoteArea(on page: PDFPage, pointingAt point: CGPoint) -> CGRect {
        ArrowStickyNote.area(pointingAt: Self.point(point, keptInside: page.shownArea), in: page.bounds(for: .cropBox),
                             rotation: page.rotation)
    }

    /// The arrow sticky note placed next, in the color and pattern picked.
    func newArrowStickyNote(on page: PDFPage) -> ArrowStickyNote {
        ArrowStickyNote(part: .arrow, pair: String(UUID().uuidString.prefix(8)), rotation: page.rotation.withinFullTurn,
                        look: .init(stickyNoteColor: stickyNoteColor, pattern: arrowStickyNotePattern))
    }

    /// Gives a placed arrow, and its tab if it has one, another color or pattern, as one undo step.
    func setLook(_ look: ArrowStickyNote.Look, ofPairOf annotation: PDFAnnotation) {
        guard ArrowStickyNote(of: annotation).map({ $0.look != look }) == true else { return }
        let changes = [annotation, ArrowStickyNote.partner(of: annotation)].compactMap { $0 }.compactMap { part in
            ArrowStickyNote(of: part).map { note in
                var note = note
                note.look = look
                return (part, note)
            }
        }
        // The tab first, as when they were placed.
        redraw(changes.sorted { $0.1.part == .tab && $1.1.part == .arrow }, color: look.stickyNoteColor.color,
               actionName: String(localized: "Change Color"))
    }

    /// Where a move puts a tab: along its edge only, inside the page and clear of the other tabs.
    /// Anything else goes where it was moved.
    func placeAfterMove(_ bounds: CGRect, of annotation: PDFAnnotation) -> CGRect {
        guard let note = ArrowStickyNote(of: annotation), note.part == .tab, let page = annotation.page else { return bounds }
        // The edge is the one at the right when the tab was placed, whichever way the page is turned now.
        let old = annotation.bounds, isUpright = note.rotation % 180 == 0
        let along = CGRect(x: isUpright ? old.minX : bounds.minX, y: isUpright ? bounds.minY : old.minY,
                           width: old.width, height: old.height)
        return ArrowStickyNote.clearPlace(for: along, in: page.bounds(for: .cropBox), rotation: note.rotation,
                                          clearOf: tabs(on: page, except: annotation))
    }

    /// How far a drag in the page view moves an annotation: a tab only along its edge.
    func allowedMove(_ distance: CGSize, of placed: PlacedAnnotation?) -> CGSize {
        guard let placed, let note = ArrowStickyNote(of: placed.annotation), note.part == .tab else { return distance }
        // The edge stands upright in the view unless the page was turned a quarter since.
        return (placed.page.rotation - note.rotation) % 180 == 0
            ? CGSize(width: 0, height: distance.height) : CGSize(width: distance.width, height: 0)
    }

    /// The tab of an arrow sticky note at a point of the page view (its own coordinates), where a
    /// press goes to the arrow: while no tool is picked, in every mode.
    func pressableTab(at point: CGPoint, in view: PDFView) -> PDFAnnotation? {
        guard annotationTool == .selectText, let page = view.page(for: point, nearest: false),
              let annotation = page.annotation(at: view.convert(point, to: page)),
              ArrowStickyNote.arrow(ofTab: annotation) != nil else { return nil }
        return annotation
    }

    /// Goes from a tab to its arrow and shows for a moment which arrow it is. The pages stay where
    /// they are when the arrow is in sight already.
    func goToArrow(ofTab tab: PDFAnnotation) {
        guard let arrow = ArrowStickyNote.arrow(ofTab: tab), let page = arrow.page else { return }
        let placed = PlacedAnnotation(annotation: arrow, page: page)
        if let rect = viewRect(of: placed), let clear = clearViewArea(), !clear.contains(rect) {
            navigate(to: page) { go($0, toShow: arrow.bounds, on: page) }
        }
        arrowGoneTo = placed
        hidingArrowGoneTo?.cancel()
        hidingArrowGoneTo = Task { [weak self] in
            try? await Task.sleep(for: .seconds(1.5))
            if !Task.isCancelled { self?.arrowGoneTo = nil }
        }
    }
}

/// The patterns to choose from for new arrow sticky notes, or for a placed one.
struct ArrowStickyNotePatternLabel: View {
    let pattern: ArrowStickyNote.Pattern

    var body: some View {
        Label { Text(pattern.title) } icon: { pattern.swatch }
    }
}

/// A ring around the arrow a press on its tab went to, shown for a moment.
struct ArrowGoneToRing: View {
    let model: ViewerModel

    var body: some View {
        // The pages may still be scrolling to the arrow.
        let _ = model.scrollPosition
        if let arrow = model.arrowGoneTo, let rect = model.viewRect(of: arrow) {
            RoundedRectangle(cornerRadius: 6)
                .path(in: rect.insetBy(dx: -6, dy: -6))
                .stroke(Color.accentColor, lineWidth: 3)
        }
    }
}
