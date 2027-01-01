import ObjectiveC
import PDFKit

/// Has PDFKit draw the whole text of a form field where it would lose a part of it: in a field that is turned (`/R` of `/MK`),
/// through which it has the text run upright, and in one with a single line, on which a font wider than that
/// of the system breaks (seen on macOS 26, iOS 26.2 and iOS 17.5).
///
/// PDFKit draws typed text from the value of the field and not from the look in the file, so a look that is right
/// does not help here. In these fields only, the text is drawn by FormFieldLook.swift, as it is for the file. What is
/// under it is left to PDFKit, which draws it as for an empty field. All other fields are PDFKit's.
///
/// The same method draws for the page view, thumbnails, printing and `dataRepresentation`, so a file that is
/// written anew has the text too. Each passes another space, and nothing in the call tells which (see `FillInStamp`).
/// But PDFKit reads what is in the field, or its font, once it has moved the context to the page, and then the space is known.
///
/// The methods are replaced on PDFKit's classes for the same reasons as in `MarkupLineFix`.
enum FormFieldTextFix {
    /// Replaces the methods once, however many windows open.
    @MainActor
    static func install() { _ = installed }

    /// One field while PDFKit draws it. Pages are drawn on several threads, so each thread has its own.
    private final class Drawing {
        static let key = "KaruwazaPDF.FormFieldDrawing"
        static var current: Drawing? { Thread.current.threadDictionary[key] as? Drawing }

        let field: PDFAnnotation
        let context: CGContext
        /// The space the context had when PDFKit last read a property of the field.
        var space: CGAffineTransform?

        init(of field: PDFAnnotation, in context: CGContext) { (self.field, self.context) = (field, context) }

        /// The space PDFKit draws the field in.
        static func space(of field: PDFAnnotation, in context: CGContext, while draw: () -> Void) -> CGAffineTransform? {
            let drawing = Drawing(of: field, in: context)
            Thread.current.threadDictionary[key] = drawing
            defer { Thread.current.threadDictionary.removeObject(forKey: key) }
            draw()
            return drawing.space
        }
    }

    private typealias Draw = @convention(c) (PDFAnnotation, Selector, PDFDisplayBox, CGContext) -> Void

    @MainActor
    private static let installed: Void = {
        replaceGetter(#selector(getter: PDFAnnotation.widgetStringValue)) { (_: NSString?, field) in field.widgetFieldType == .text ? "" : nil }
        replaceGetter(#selector(getter: PDFAnnotation.font)) { (_: PlatformFont?, _) in nil }
        let selector = #selector(PDFAnnotation.draw(with:in:))
        for fieldClass in fieldClasses {
            guard let method = class_getInstanceMethod(fieldClass, selector) else { continue }
            let original = unsafeBitCast(method_getImplementation(method), to: Draw.self)
            let replacement: @convention(block) (PDFAnnotation, PDFDisplayBox, CGContext) -> Void = { field, box, context in
                draw(field, context) { original(field, selector, box, $0) }
            }
            method_setImplementation(method, imp_implementationWithBlock(replacement))
        }
    }()

    /// Has a property note the space while its field is drawn. `answer` is what it says then instead of its value, if anything.
    private static func replaceGetter<Value: AnyObject>(_ selector: Selector, answer: @escaping (Value?, PDFAnnotation) -> Value?) {
        guard let method = class_getInstanceMethod(PDFAnnotation.self, selector) else { return }
        typealias Getter = @convention(c) (PDFAnnotation, Selector) -> AnyObject?
        let original = unsafeBitCast(method_getImplementation(method), to: Getter.self)
        let replacement: @convention(block) (PDFAnnotation) -> AnyObject? = { field in
            let value = original(field, selector)
            guard let drawing = Drawing.current, drawing.field === field else { return value }
            drawing.space = drawing.context.ctm
            return answer(value as? Value, field) ?? value
        }
        method_setImplementation(method, imp_implementationWithBlock(replacement))
    }

    /// The classes that draw a field with text and one to choose from. On iOS that is the class of all annotations. On macOS
    /// PDFKit has one for each, which is not public, and which it gives to what it reads from a file only.
    @MainActor
    private static var fieldClasses: [AnyClass] {
        let document = PDFDocument(), page = PDFPage()
        document.insert(page, at: 0)
        for type in [PDFAnnotationWidgetSubtype.text, .choice] {
            let field = PDFAnnotation(bounds: CGRect(x: 0, y: 0, width: 10, height: 10), forType: .widget, withProperties: nil)
            (field.widgetFieldType, field.fieldName) = (type, type.rawValue)
            field.font = PlatformFont(name: "Helvetica", size: 12)
            // PDFKit leaves out a field with nothing to choose from.
            if type == .choice { field.choices = ["1"] }
            page.addAnnotation(field)
        }
        let read = document.dataRepresentation().flatMap(PDFDocument.init(data:))
        var classes: [AnyClass] = [PDFAnnotation.self]
        for field in read?.page(at: 0)?.annotations ?? [] {
            let fieldClass: AnyClass = type(of: field)
            if !classes.contains(where: { $0 == fieldClass }) { classes.append(fieldClass) }
        }
        return classes
    }

    private static func draw(_ field: PDFAnnotation, _ context: CGContext, original: (CGContext) -> Void) {
        // The method of one class may go on to that of the class above.
        guard field.type == "Widget", Drawing.current?.field !== field, let look = FormFieldLook(of: field), look.isCutOffByPDFKit,
              look.isTyped || !field.hasAppearanceStream else { return original(context) }
        let before = context.ctm, space: CGAffineTransform?
        if look.isTyped {
            space = Drawing.space(of: field, in: context) { original(context) }
        } else {
            // The choice is in its look, which PDFKit shows once it is in the file. Until then the field is drawn here as a
            // whole, and PDFKit draws where nobody sees it, to tell the space.
            guard let unseen = CGContext(data: nil, width: 1, height: 1, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(),
                                         bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return original(context) }
            unseen.concatenate(before)
            space = Drawing.space(of: field, in: unseen) { original(unseen) }
        }
        guard let space else { return }
        context.saveGState()
        context.concatenate(space.concatenating(before.inverted()))
        if look.isTyped {
            // PDFKit lays text out downwards, in a space that is upside down within the field.
            context.translateBy(x: 0, y: field.bounds.minY + field.bounds.maxY)
            context.scaleBy(x: 1, y: -1)
        }
        look.draw(onPageIn: context)
        context.restoreGState()
    }
}
