import CoreText
import PDFKit

// Fit Text on One Line: a drag marks an area of the page, the person types, and the text goes there
// on one line, as large as the area allows. Asking for the text and typing it again are shared with
// Fit Text in Boxes (FillInText.swift).

/// Text filled in on one line, with all it takes to draw it again in another size, color or wording.
struct OneLineText: FillInText, Equatable {
    /// Its value is the page's rotation when the text was placed, a space, and the text, such as
    /// "90 Hanako Yamada".
    static let markerKey = PDFAnnotationKey(rawValue: "/KaruwazaOneLineText")
    static let tool = AnnotationTool.oneLineText

    let text: String
    /// The page's rotation, which the text is turned against to be upright.
    let rotation: Int

    /// The text as typed or pasted, made one line. Nil when there is nothing but spaces.
    init?(_ typed: String, rotation: Int) {
        let text = typed.components(separatedBy: .newlines).joined(separator: " ")
            .trimmingCharacters(in: .whitespaces)
        guard !text.isEmpty else { return nil }
        self.text = text
        self.rotation = rotation
    }

    init?(of annotation: PDFAnnotation) {
        guard let value = Self.markerValue(of: annotation),
              let space = value.firstIndex(of: " "), let rotation = Int(value[..<space]) else { return nil }
        self.init(String(value[value.index(after: space)...]), rotation: rotation)
    }

    var markerValue: String { "\(rotation) \(text)" }

    /// How much the line is scaled to be as large as fits in an area of the size as shown.
    private static func scale(of box: CGRect, toFit size: CGSize) -> CGFloat {
        min(size.width / box.width, size.height / box.height)
    }

    /// The font size, in points, the text gets in an area of the size as shown: the largest at
    /// which neither its height nor its width leaves the area.
    func fontSize(fitting size: CGSize) -> CGFloat {
        FillInTextLine.fontSize * Self.scale(of: FillInTextLine(text).box, toFit: size)
    }

    /// Draws the text upright as the page is shown, from the area's left edge and in the middle
    /// of its height.
    func draw(in bounds: CGRect, color: CGColor, context: CGContext) {
        let shown = PageRedraw.shownSize(of: bounds.size, turnedBy: rotation)
        let line = FillInTextLine(text, color: color)
        let box = line.box
        guard box.width > 0, box.height > 0 else { return }
        let scale = Self.scale(of: box, toFit: shown)
        context.saveGState()
        context.concatenate(PageRedraw.shownSpace(of: bounds, turnedBy: rotation))
        context.translateBy(x: 0, y: (shown.height - box.height * scale) / 2)
        context.scaleBy(x: scale, y: scale)
        context.textMatrix = .identity
        context.textPosition = CGPoint(x: -box.minX, y: -box.minY)
        CTLineDraw(line.line, context)
        context.restoreGState()
    }
}
