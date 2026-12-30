import CoreText
import PDFKit
import SwiftUI

// What the paper, arrow and film sticky notes and the callout (PaperStickyNote.swift,
// ArrowStickyNote.swift, FilmStickyNote.swift, Callout.swift) have in common: FreeText annotations
// that bring their own look, with a text that is part of it, and one set of colors, which Note has
// too. Everything that treats them alike asks here, so that another kind of sticky note is added in
// one place.

/// A sticky note that brings its own look, with all it takes to draw it again.
protocol StickyNoteDrawing: FillInDrawing {
    /// The tool that places it, which also names it and gives its icon.
    static var tool: AnnotationTool { get }
    /// Whether it comes in more than one size.
    static var canResize: Bool { get }
    /// What is written on it. It is the annotation's contents.
    var text: String { get set }
    var stickyNoteColor: StickyNoteColor { get set }
}

extension StickyNoteDrawing {
    static var subtype: PDFAnnotationSubtype { .freeText }
    static var canResize: Bool { false }
    var contents: String? { text }
    /// The annotation's own color, for apps that list comments by it; the look has it already.
    var annotationColor: PlatformColor { stickyNoteColor.color }
}

/// A sticky note of which the file keeps its color and its turn only: the paper and the film ones.
protocol PlainStickyNote: StickyNoteDrawing {
    /// The page's rotation when it was placed, which the note is turned against to be upright.
    var rotation: Int { get }
    init(text: String, stickyNoteColor: StickyNoteColor, rotation: Int)
}

extension PlainStickyNote {
    /// The page's rotation, a space, and the color, such as "90 Yellow". The text is not repeated
    /// here: it is the annotation's contents.
    var markerValue: String { "\(rotation) \(stickyNoteColor.rawValue)" }

    init?(of annotation: PDFAnnotation) {
        guard let words = Self.markerValue(of: annotation)?.split(separator: " "), words.count == 2,
              let rotation = Int(words[0]), let stickyNoteColor = StickyNoteColor(rawValue: String(words[1]))
        else { return nil }
        self.init(text: annotation.contents ?? "", stickyNoteColor: stickyNoteColor, rotation: rotation)
    }
}

/// The colors of sticky notes, the same for every kind, so that one choice serves them all. All are
/// light enough for black text. The yellow is a deep, golden one on purpose: the pale yellow known
/// from a well-known brand's notes is claimed as its trademark. The names are written
/// into files, so they stay.
enum StickyNoteColor: String, CaseIterable, Identifiable {
    case red = "Red"
    case orange = "Orange"
    case yellow = "Yellow"
    case green = "Green"
    case blue = "Blue"
    case purple = "Purple"
    case pink = "Pink"

    var id: Self { self }
    /// Orange has a name of its own in Japanese, オレンジ; the seals' "Orange" is 橙 there.
    var title: LocalizedStringKey { LocalizedStringKey(self == .orange ? "Paper Orange" : rawValue) }

    /// In sRGB.
    var components: (red: CGFloat, green: CGFloat, blue: CGFloat) {
        switch self {
        case .red: (1, 0.52, 0.48)
        case .orange: (1, 0.72, 0.48)
        case .yellow: (1, 0.82, 0.36)
        case .green: (0.72, 0.89, 0.62)
        case .blue: (0.65, 0.83, 0.97)
        case .purple: (0.79, 0.65, 0.95)
        case .pink: (0.98, 0.70, 0.80)
        }
    }

    var color: PlatformColor { PlatformColor(red: components.red, green: components.green, blue: components.blue, alpha: 1) }

    /// The color, darkened where the brightness is under 1 and see-through where the opacity is.
    func cgColor(brightness: CGFloat, opacity: CGFloat = 1) -> CGColor {
        CGColor(srgbRed: components.red * brightness, green: components.green * brightness,
                blue: components.blue * brightness, alpha: opacity)
    }
}

/// How the text of every kind of sticky note is written on it.
enum StickyNoteText {
    /// The size text is written in where there is room, and the smallest it is made to fit in.
    static let fontSizes: ClosedRange<CGFloat> = 6...14

    /// Writes the text in lines from the top of the area, smaller where it would not fit. What does
    /// not fit in the smallest size is left out and the last line ends in "…"; the comment list and
    /// the editor still have all of it. With `isCentered`, as on the tab of an arrow or film sticky
    /// note, the lines are in the middle between top and bottom.
    static func draw(_ text: String, in area: CGRect, isCentered: Bool = false, context: CGContext) {
        guard !text.isEmpty, area.width > 0, area.height > 0 else { return }
        var fontSize = Self.fontSizes.upperBound
        var frame = Self.frame(of: text, fontSize: fontSize, in: area)
        while CTFrameGetVisibleStringRange(frame).length < text.utf16.count, fontSize > Self.fontSizes.lowerBound {
            fontSize -= 1
            frame = Self.frame(of: text, fontSize: fontSize, in: area)
        }
        guard var lines = CTFrameGetLines(frame) as? [CTLine], let last = lines.last else { return }
        if CTFrameGetVisibleStringRange(frame).length < text.utf16.count {
            // The last line with all that comes after it, cut to the width.
            let rest = (text as NSString).substring(from: CTLineGetStringRange(last).location)
                .replacingOccurrences(of: "\n", with: " ")
            let whole = CTLineCreateWithAttributedString(Self.attributed(rest, fontSize: fontSize))
            let ellipsis = CTLineCreateWithAttributedString(Self.attributed("…", fontSize: fontSize))
            lines[lines.count - 1] = CTLineCreateTruncatedLine(whole, area.width, .end, ellipsis) ?? ellipsis
        }
        var origins = [CGPoint](repeating: .zero, count: lines.count)
        CTFrameGetLineOrigins(frame, CFRange(location: 0, length: lines.count), &origins)
        // What is left under the last line goes half above the first when centered.
        var descent: CGFloat = 0
        CTLineGetTypographicBounds(lines[lines.count - 1], nil, &descent, nil)
        let drop = isCentered ? max(0, (origins[lines.count - 1].y - descent) / 2) : 0
        context.textMatrix = .identity
        for (line, origin) in zip(lines, origins) {
            context.textPosition = CGPoint(x: area.minX + origin.x, y: area.minY + origin.y - drop)
            CTLineDraw(line, context)
        }
    }

    private static func frame(of text: String, fontSize: CGFloat, in area: CGRect) -> CTFrame {
        CTFramesetterCreateFrame(CTFramesetterCreateWithAttributedString(attributed(text, fontSize: fontSize)),
                                 CFRange(location: 0, length: 0), CGPath(rect: area, transform: nil), nil)
    }

    private static func attributed(_ text: String, fontSize: CGFloat) -> CFAttributedString {
        NSAttributedString(string: text, attributes: [
            .init(kCTFontAttributeName as String): PageFont.regular(size: fontSize),
            .init(kCTForegroundColorAttributeName as String): CGColor(gray: 0, alpha: 1),
        ])
    }
}

extension FillInStamp {
    /// The paper, arrow or film sticky note or callout an annotation is, or nil when it is something else.
    static func stickyNote(of annotation: PDFAnnotation) -> (any StickyNoteDrawing)? {
        PaperStickyNote(of: annotation) ?? ArrowStickyNote(of: annotation) ?? FilmStickyNote(of: annotation)
            ?? Callout(of: annotation)
    }
}

extension ViewerModel {
    /// Where something of a size (as the page is shown) goes at the right edge of the page as it is
    /// shown, at the height of `point` and inside `box`, the page's crop box. The point and the
    /// result are in the page's space.
    static func placeAtRightEdge(ofShownSize size: CGSize, in box: CGRect, rotation: Int, beside point: CGPoint) -> CGRect {
        let shownSpace = PageRedraw.shownSpace(of: box, turnedBy: rotation)
        let shownBox = PageRedraw.shownBox(of: box, turnedBy: rotation)
        let height = point.applying(shownSpace.inverted()).y
        let size = CGSize(width: min(size.width, shownBox.width), height: min(size.height, shownBox.height))
        return rect(CGRect(origin: CGPoint(x: shownBox.maxX - size.width, y: height - size.height / 2), size: size),
                    keptInside: shownBox).applying(shownSpace)
    }

    /// The sticky note a tool makes of a drag from `start` to `end` (page space), still without a
    /// text, in the colors and size picked, and where it goes; nil for a tool that makes none, as
    /// Note does. The preview shows it and `placeStickyNote` places it, so both are the same.
    func newStickyNote(_ tool: AnnotationTool, on page: PDFPage, from start: CGPoint, to end: CGPoint)
        -> (note: any StickyNoteDrawing, bounds: CGRect)? {
        let rotation = page.rotation.withinFullTurn
        switch tool {
        case .paperStickyNote:
            return (PaperStickyNote(text: "", stickyNoteColor: stickyNoteColor, rotation: rotation), paperStickyNoteArea(on: page, around: end))
        case .arrowStickyNote:
            return (newArrowStickyNote(on: page), arrowStickyNoteArea(on: page, pointingAt: end))
        case .filmStickyNote:
            return (FilmStickyNote(text: "", stickyNoteColor: stickyNoteColor, rotation: rotation), filmStickyNoteArea(on: page, beside: end))
        case .callout:
            let (callout, bounds) = newCallout(on: page, from: start, to: end)
            return (callout, bounds)
        default:
            return nil
        }
    }

    /// Puts the sticky note a tool makes of a drag from `start` to `end` (page space) on the page.
    func placeStickyNote(_ tool: AnnotationTool, on page: PDFPage, from start: CGPoint, to end: CGPoint) {
        guard let (note, bounds) = newStickyNote(tool, on: page, from: start, to: end) else { return }
        placeStickyNote(note, in: bounds, on: page)
    }

    /// Puts a sticky note that is one annotation on the page as one undo step and asks for its text,
    /// which may be left out, as Note does. It stays selected, so it can be moved once the text is written.
    func placeStickyNote(_ note: some StickyNoteDrawing, in bounds: CGRect, on page: PDFPage) {
        guard let (annotation, holder) = note.stamp(bounds: bounds, color: note.annotationColor) else {
            editFailure = String(localized: "The sticky note could not be added to the page.")
            return
        }
        document.keepAlive(holder)
        let placed = PlacedAnnotation(annotation: annotation, page: page)
        guard apply(.add([placed]), actionName: type(of: note).tool.localizedName) else { return }
        annotationTool = .selectAnnotation
        selectedAnnotation = placed
        editingComment = CommentEditing(annotation: annotation)
    }

    /// Whether an annotation has the colors of sticky notes: every kind of them, and Note.
    static func hasStickyNoteColor(_ annotation: PDFAnnotation) -> Bool {
        annotation.type == "Text" || FillInStamp.stickyNote(of: annotation) != nil
    }

    /// Gives a placed sticky note of any kind another color, as one undo step.
    func setStickyNoteColor(_ color: StickyNoteColor, of annotation: PDFAnnotation) {
        let actionName = String(localized: "Change Color")
        guard var note = FillInStamp.stickyNote(of: annotation) else {
            // Note is an icon each app draws itself, in the annotation's own color.
            if annotation.type == "Text" { apply(.setColor(annotation, color.color), actionName: actionName) }
            return
        }
        guard note.stickyNoteColor != color else { return }
        note.stickyNoteColor = color
        // One from an earlier version may have a tab, which changes with it.
        if let arrow = note as? ArrowStickyNote {
            setLook(arrow.look, ofPairOf: annotation)
        } else {
            redraw(annotation, as: note, actionName: actionName)
        }
    }

    /// Draws a placed sticky note anew where it is, with another text or color, as one undo step.
    func redraw(_ annotation: PDFAnnotation, as note: any StickyNoteDrawing, actionName: String) {
        redraw(annotation, as: note, bounds: annotation.bounds, color: note.annotationColor, actionName: actionName)
    }
}

/// The sticky note under the finger or pointer, where it will be placed.
struct StickyNotePreview: View {
    let model: ViewerModel
    /// Where the drag began and is now, in the page view's coordinates.
    let start: CGPoint
    let end: CGPoint

    var body: some View {
        if let (page, from) = model.pagePoint(fromView: start), let to = model.pagePoint(fromView: end, on: page),
           let (note, bounds) = model.newStickyNote(model.annotationTool, on: page, from: from, to: to) {
            if note is PaperStickyNote {
                // A sheet of paper covers much of the page, which shows through until it is placed.
                if let rect = model.viewRect(of: bounds, on: page) {
                    Rectangle()
                        .path(in: rect)
                        .fill(Color(note.annotationColor).opacity(0.8))
                }
            } else {
                DrawingPreview(model: model, drawing: note, area: bounds, page: page, color: note.annotationColor)
            }
        }
    }
}
