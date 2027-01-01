import CoreText
import PDFKit

/// The look (`/AP` `/N`) of a form field that was filled in: its text, or its check box or radio button, with its
/// background and its border.
///
/// A field with text is drawn with Core Graphics and taken over as Quartz writes it (QuartzLook.swift), so the
/// letters stay text. Buttons have none and are written by AnnotationLook.swift. What a field is like is read from
/// the annotation on the page, as that is what the person sees: which font stands in for one this device does not
/// have is for PDFKit to say.
///
/// The measures are those of the looks PDFKit draws, on the page and in a file that is written anew, so that a
/// field looks the same before and after saving. docs/file-format.md has them.
struct FormFieldLook {
    /// What a field has to show.
    private enum Content {
        /// `boxes` is how many characters have places of the same width side by side; nil where the letters follow each other.
        case text(isMultiline: Bool, boxes: Int?)
        /// The one chosen from a menu.
        case menu
        /// All that can be chosen, one below the other.
        case list([String])
        case checkBox
        case radioButton
    }

    /// Where the field is in the space of its page. PDFKit puts text at whole points there.
    private let bounds: CGRect
    private let content: Content
    private let text: String
    private let font: PlatformFont
    private let textColor: PlatformColor
    private let alignment: NSTextAlignment
    private let background: PlatformColor?
    private let border: PlatformColor?
    private let borderWidth: CGFloat

    /// Nil for a field that cannot be filled in here, such as a push button or a digital signature.
    init?(of field: PDFAnnotation) {
        switch field.widgetFieldType {
        case .text:
            let hasBoxes = field.hasComb && field.maximumLength > 0
            content = .text(isMultiline: field.isMultiline, boxes: hasBoxes ? field.maximumLength : nil)
        case .choice: content = field.isListChoice ? .list(field.choices ?? []) : .menu
        case .button:
            switch field.widgetControlType {
            case .checkBoxControl: content = .checkBox
            case .radioButtonControl: content = .radioButton
            default: return nil
            }
        default: return nil
        }
        bounds = field.bounds
        text = field.widgetStringValue ?? ""
        // PDFKit has worked out the font, its size and its color from `/DA`. A size of 0, which leaves the size to
        // the app, is 12 to it.
        font = field.font ?? PlatformFont(name: "Helvetica", size: 12) ?? .systemFont(ofSize: 12)
        textColor = field.fontColor ?? .black
        alignment = field.alignment
        let characteristics = field.value(forAnnotationKey: .widgetAppearanceDictionary) as? PDFAppearanceCharacteristics
        (background, border) = (characteristics?.backgroundColor, characteristics?.borderColor)
        borderWidth = field.border?.lineWidth ?? 1
    }

    // MARK: - Buttons

    /// A check box or a radio button; nil for any other field.
    func button(isOn: Bool) -> AnnotationLook? {
        let mark = isOn ? AnnotationLook.Paint(textColor) : nil, shape: AnnotationLook.Shape
        switch content {
        case .checkBox: shape = .checkBox(mark: mark)
        case .radioButton: shape = .radioButton(mark: mark)
        default: return nil
        }
        var look = AnnotationLook(size: bounds.size, shape: shape)
        // A button has an outline also where the file asks for none.
        look.color = border.map(AnnotationLook.Paint.init) ?? .init(components: [0], opacity: 1)
        look.interiorColor = background.flatMap(AnnotationLook.Paint.init)
        // A width of 0 is drawn as 1, and so it is on the page.
        look.lineWidth = borderWidth > 0 ? borderWidth : 1
        return look
    }

    // MARK: - Fields with text

    /// Whether the text is typed. A field to choose from is drawn as a whole.
    var isTyped: Bool {
        if case .text = content { true } else { false }
    }

    /// A field with what is typed or chosen in it; nil for a button. `isOverBackground` is whether a typed text is drawn over
    /// what the look in the file has under it (FormFieldBackground.swift), which takes the place of background and border.
    func drawing(isOverBackground: Bool) -> QuartzLook? {
        switch content {
        case .checkBox, .radioButton: nil
        case let .text(isMultiline, boxes):
            QuartzLook(size: bounds.size) { context, area in
                if !isOverBackground {
                    drawBackground(in: area.insetBy(dx: 1, dy: 1), context)
                    drawBorder(width: 1, in: area, context)
                }
                drawText(isMultiline: isMultiline, boxes: boxes, context)
            }
        case .menu:
            QuartzLook(size: bounds.size) { context, area in
                drawBackground(in: area, context)
                // In the middle of the height, as high as its size, and a whole number of points below the top.
                let top = area.height - ((area.height - font.pointSize) / 2).rounded(.up)
                drawRow(text, at: CGPoint(x: 2, y: top), size: CGSize(width: area.width - 4, height: area.height), context)
                drawBorder(width: borderWidth, in: area, context)
                drawArrow(in: area, context)
            }
        case let .list(choices):
            QuartzLook(size: bounds.size) { context, area in
                drawBackground(in: area, context)
                drawList(choices, in: area, context)
                drawBorder(width: borderWidth, in: area, context)
            }
        }
    }

    private func drawBackground(in area: CGRect, _ context: CGContext) {
        guard let background else { return }
        context.setFillColor(background.cgColor)
        context.fill(area)
    }

    /// The border is inside the field as a whole. Beveled, inset, dashed and underlined ones are plain lines too.
    private func drawBorder(width: CGFloat, in area: CGRect, _ context: CGContext) {
        guard let border, width > 0 else { return }
        context.setStrokeColor(border.cgColor)
        context.stroke(area.insetBy(dx: width / 2, dy: width / 2), width: width)
    }

    /// A text that is typed.
    private func drawText(isMultiline: Bool, boxes: Int?, _ context: CGContext) {
        let paragraph = NSMutableParagraphStyle()
        paragraph.alignment = alignment
        let font = isMultiline ? font : fittingFont
        var attributes: [NSAttributedString.Key: Any] = [.font: font, .foregroundColor: textColor, .paragraphStyle: paragraph]
        if let boxes {
            // Each character as far from the one before as a box is wide, if all are as wide as they are on average.
            let width = NSAttributedString(string: text, attributes: [.font: font]).size().width
            attributes[.kern] = bounds.width / CGFloat(boxes) - width / CGFloat((text as NSString).length)
            paragraph.lineBreakMode = .byClipping
        }
        let string = NSAttributedString(string: text, attributes: attributes)
        // Measured downwards, as text is laid out, from where the page's own numbers begin.
        var area = bounds.insetBy(dx: Self.margin, dy: Self.margin)
        if isMultiline {
            area.origin.y = (bounds.maxY + Self.margin).rounded(.down) - bounds.height
        } else {
            area.size.height = string.boundingRect(with: bounds.size, options: .usesLineFragmentOrigin, context: nil).height
            // In the middle. Text that is higher than the field begins at its top.
            let height = min(area.height, bounds.height)
            #if os(macOS)
            area.origin.y = (bounds.minY + (bounds.height - height) / 2).rounded(.down)
            #else
            // On iOS PDFKit puts the lower edge at a whole point, not the upper one.
            area.origin.y = (bounds.minY + (bounds.height + height) / 2).rounded(.down) - height
            #endif
        }
        context.saveGState()
        context.translateBy(x: -bounds.minX, y: bounds.maxY)
        context.scaleBy(x: 1, y: -1)
        #if os(macOS)
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(cgContext: context, flipped: true)
        string.draw(in: area)
        NSGraphicsContext.restoreGraphicsState()
        #else
        UIGraphicsPushContext(context)
        string.draw(in: area)
        UIGraphicsPopContext()
        #endif
        context.restoreGState()
    }

    /// The room between the edge of a field and its text.
    private static let margin: CGFloat = 3

    /// The font in the size a text that is not to be broken into lines fits with: a point smaller each time, but not
    /// smaller than 4. Whether it fits is measured with the font of the system, whichever one the field has.
    private var fittingFont: PlatformFont {
        var size = font.pointSize
        while size > 4 {
            let needed = NSAttributedString(string: text, attributes: [.font: PlatformFont.systemFont(ofSize: size)]).size()
            if needed.width <= bounds.width, needed.height <= bounds.height { break }
            size = max(4, size - 1)
        }
        return font.withSize(size)
    }

    /// One choice on a line of its own, below `corner`. What does not fit is cut off.
    private func drawRow(_ choice: String, at corner: CGPoint, size: CGSize, _ context: CGContext) {
        let line = CTLineCreateWithAttributedString(NSAttributedString(string: choice, attributes: [
            .font: font, .init(kCTForegroundColorAttributeName as String): textColor.cgColor,
        ]))
        // How high the letters go is that of all fonts in the line, such as one standing in for Japanese letters.
        var ascent: CGFloat = 0
        CTLineGetTypographicBounds(line, &ascent, nil, nil)
        context.saveGState()
        context.clip(to: CGRect(x: corner.x, y: corner.y - size.height, width: size.width, height: size.height))
        context.textPosition = CGPoint(x: corner.x, y: corner.y - ascent.rounded(.up) - 1)
        CTLineDraw(line, context)
        context.restoreGState()
    }

    /// The color behind the choice that is made. PDFKit takes the one of the system, which is a dark gray while the device
    /// is in Dark Mode. A file is the same for everyone, so here it is always the light one.
    #if os(macOS)
    private static var chosen: CGColor { CGColor(srgbRed: 220 / 255, green: 220 / 255, blue: 220 / 255, alpha: 1) }
    #else
    private static var chosen: CGColor { CGColor(srgbRed: 242 / 255, green: 242 / 255, blue: 247 / 255, alpha: 1) }
    #endif

    /// The choices from the first one on, as many as the field has room for, with a line below each.
    private func drawList(_ choices: [String], in area: CGRect, _ context: CGContext) {
        let height = font.pointSize + 2
        var top = area.maxY
        for choice in choices where top > 0 {
            if choice == text {
                context.setFillColor(Self.chosen)
                context.fill(CGRect(x: 1, y: top - height, width: area.width - 1, height: height - 0.1))
            }
            drawRow(choice, at: CGPoint(x: 1, y: top), size: CGSize(width: area.width - 1, height: height), context)
            top -= height
            context.setStrokeColor(CGColor(gray: 0.5, alpha: 1))
            context.setLineWidth(0.2)
            context.strokeLineSegments(between: [CGPoint(x: 1, y: top), CGPoint(x: area.maxX, y: top)])
        }
    }

    /// The sign at the right end that says there is a menu.
    private func drawArrow(in area: CGRect, _ context: CGContext) {
        let middle = CGPoint(x: area.maxX - 8, y: area.midY)
        context.setFillColor(CGColor(gray: 0.5, alpha: 1))
        context.fillEllipse(in: CGRect(x: middle.x - 4.5, y: middle.y - 4.5, width: 9, height: 9))
        context.setFillColor(CGColor(gray: 1, alpha: 1))
        context.addLines(between: [CGPoint(x: middle.x, y: middle.y - 2.5), CGPoint(x: middle.x - 3, y: middle.y + 1.5),
                                   CGPoint(x: middle.x + 3, y: middle.y + 1.5)])
        context.fillPath()
    }
}

#if os(macOS)
private typealias PlatformFont = NSFont
#else
private typealias PlatformFont = UIFont
#endif
