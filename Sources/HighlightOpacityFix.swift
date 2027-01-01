import ObjectiveC
import PDFKit

/// Makes the page view show a highlight read from a file as see-through as the file has it.
///
/// `PDFView` does not draw the look a highlight has in the file. It lays a bar of the annotation's `color` over
/// the words. How much shows through is said in the look only, so a color read from a file is opaque: a highlight
/// placed here in half a yellow came back in full yellow once its file was opened again (seen on macOS 26).
/// Thumbnails and printing draw the look and were right.
///
/// So `color` answers with the opacity the look has. Only the page view and Change Color, whose Undo gives the
/// color back, read a highlight's color that way; saving reads it through `value(forAnnotationKey:)`, as does the
/// property itself, and goes on getting what is in the file. Setting the color instead would make PDFKit drop the look.
///
/// The property is replaced on PDFKit's class for the same reasons as in `MarkupLineFix`.
enum HighlightOpacityFix {
    /// Replaces the property once, however many windows open.
    @MainActor
    static func install() { _ = installed }

    @MainActor
    private static let installed: Void = {
        let selector = #selector(getter: PDFAnnotation.color)
        guard let method = class_getInstanceMethod(PDFAnnotation.self, selector) else { return }
        // Nil without /C, although PDFKit does not declare it so.
        typealias Color = @convention(c) (PDFAnnotation, Selector) -> PlatformColor?
        let original = unsafeBitCast(method_getImplementation(method), to: Color.self)
        let replacement: @convention(block) (PDFAnnotation) -> PlatformColor? = { annotation in
            let color = original(annotation, selector)
            // Once it is given another color or size here, PDFKit drops the look, and its color says all.
            guard let color, annotation.type == "Highlight", annotation.hasAppearanceStream, color.cgColor.alpha == 1,
                  let opacity = annotation.opacityInFile, opacity < 1 else { return color }
            return color.withAlphaComponent(opacity)
        }
        method_setImplementation(method, imp_implementationWithBlock(replacement))
    }()

    /// The opacity of each highlight's look on a page, by the place of the highlight. PDFKit tells nothing of looks,
    /// so they are read from the page's dictionary.
    fileprivate static func opacities(on page: PDFPage) -> [[Int]: CGFloat] {
        var list: CGPDFArrayRef?
        guard let dictionary = page.pageRef?.dictionary, CGPDFDictionaryGetArray(dictionary, "Annots", &list), let list else { return [:] }
        var found: [[Int]: CGFloat] = [:]
        for index in 0..<CGPDFArrayGetCount(list) {
            var annotation: CGPDFDictionaryRef?, type: UnsafePointer<CChar>?, looks: CGPDFDictionaryRef?, look: CGPDFStreamRef?
            var corners = CGPDFArrayRef?.none
            guard CGPDFArrayGetDictionary(list, index, &annotation), let annotation,
                  CGPDFDictionaryGetName(annotation, "Subtype", &type), let type, String(cString: type) == "Highlight",
                  CGPDFDictionaryGetArray(annotation, "Rect", &corners), let corners,
                  CGPDFDictionaryGetDictionary(annotation, "AP", &looks), let looks,
                  CGPDFDictionaryGetStream(looks, "N", &look), let look else { continue }
            var numbers: [CGFloat] = [0, 0, 0, 0]
            guard numbers.indices.allSatisfy({ CGPDFArrayGetNumber(corners, $0, &numbers[$0]) }) else { continue }
            let rect = CGRect(x: numbers[0], y: numbers[1], width: numbers[2] - numbers[0], height: numbers[3] - numbers[1])
            found[place(of: rect)] = opacity(of: look, depth: 0)
        }
        return found
    }

    /// A place to look up, in hundredths of a point.
    fileprivate static func place(of rect: CGRect) -> [Int] {
        // A file can have any number there, also one no Int holds.
        [rect.minX, rect.minY, rect.width, rect.height].map { Int(exactly: ($0 * 100).rounded()) ?? 0 }
    }

    /// The lowest opacity for filling among the graphics states a look has; its drawing is not read. Other apps often put the drawing into a form within the look, and a
    /// file may have forms that contain each other, so only a few are followed.
    private static func opacity(of look: CGPDFStreamRef, depth: Int) -> CGFloat {
        var resources: CGPDFDictionaryRef?, states: CGPDFDictionaryRef?, forms: CGPDFDictionaryRef?
        guard depth < 3, let dictionary = CGPDFStreamGetDictionary(look),
              CGPDFDictionaryGetDictionary(dictionary, "Resources", &resources), let resources else { return 1 }
        var lowest: CGFloat = 1
        if CGPDFDictionaryGetDictionary(resources, "ExtGState", &states), let states {
            CGPDFDictionaryApplyBlock(states, { _, object, _ in
                var state: CGPDFDictionaryRef?, opacity: CGFloat = 1
                if CGPDFObjectGetValue(object, .dictionary, &state), let state, CGPDFDictionaryGetNumber(state, "ca", &opacity), opacity > 0 {
                    lowest = min(lowest, opacity)
                }
                return true
            }, nil)
        }
        if CGPDFDictionaryGetDictionary(resources, "XObject", &forms), let forms {
            CGPDFDictionaryApplyBlock(forms, { _, object, _ in
                var form: CGPDFStreamRef?
                if CGPDFObjectGetValue(object, .stream, &form), let form { lowest = min(lowest, opacity(of: form, depth: depth + 1)) }
                return true
            }, nil)
        }
        return lowest
    }
}

private extension PDFAnnotation {
    nonisolated(unsafe) static var opacityKey: UInt8 = 0

    /// The opacity of the highlight's look in the file, or nil while it is on no page. Read once for all
    /// highlights of the page, as there can be many, and kept with them, as one may be moved later.
    var opacityInFile: CGFloat? {
        if let known = objc_getAssociatedObject(self, &Self.opacityKey) as? CGFloat { return known }
        guard let page else { return nil }
        let opacities = HighlightOpacityFix.opacities(on: page)
        for highlight in page.annotations where highlight.type == "Highlight" {
            guard objc_getAssociatedObject(highlight, &Self.opacityKey) == nil else { continue }
            objc_setAssociatedObject(highlight, &Self.opacityKey, opacities[HighlightOpacityFix.place(of: highlight.bounds)] ?? 1, .OBJC_ASSOCIATION_RETAIN)
        }
        return objc_getAssociatedObject(self, &Self.opacityKey) as? CGFloat
    }
}
