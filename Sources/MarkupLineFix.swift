import ObjectiveC
import PDFKit

/// Makes the page view draw struck out and underlined text along its letters on turned pages and in
/// vertical text.
///
/// `PDFView` does not draw these lines as the file has them. For each four quad points it lays one
/// bar over the page, always along the page's own x axis: as long as the points are wide, 0.08 times
/// as thick as they are high, in their middle (Strikethrough) or at their bottom (Underline). Their
/// order, which tells how the text runs, and the annotation's appearance count for nothing. So text
/// that runs up or down the page got a short thick bar across it, and text that is upside down in
/// the page's own space was underlined above its letters (seen on macOS 26, iOS 26.2 and iOS 17.5).
///
/// The view is the only one that reads the points through `quadrilateralPoints`. Saving, copying,
/// printing and thumbnails read them through `value(forAnnotationKey:)`, as does the property itself.
/// So the property answers with points whose bar is the line that belongs there, and all else goes on
/// getting the real ones. Code of this app that needs the real points must read the key too.
///
/// The property is replaced on PDFKit's class, not overridden in a class of our own: annotations come
/// from files, from pages of other files, from copies and from Undo, and one that missed being given
/// that class would still show the bar.
enum MarkupLineFix {
    /// How thick PDFKit's bar is, as a part of the height of its points.
    private static let thickness: CGFloat = 0.08

    /// Replaces the property once, however many windows open.
    @MainActor
    static func install() { _ = installed }

    @MainActor
    private static let installed: Void = {
        let selector = #selector(getter: PDFAnnotation.quadrilateralPoints)
        guard let method = class_getInstanceMethod(PDFAnnotation.self, selector) else { return }
        typealias QuadPoints = @convention(c) (PDFAnnotation, Selector) -> [NSValue]?
        let original = unsafeBitCast(method_getImplementation(method), to: QuadPoints.self)
        let replacement: @convention(block) (PDFAnnotation) -> [NSValue]? = { annotation in
            let points = original(annotation, selector)
            guard let points, annotation.type == "StrikeOut" || annotation.type == "Underline" else { return points }
            return shownPoints(for: points.map(\.quadPoint), isUnderline: annotation.type == "Underline")
                .map(NSValue.init(quadPoint:))
        }
        method_setImplementation(method, imp_implementationWithBlock(replacement))
    }()

    /// The points that make the page view draw the lines the real points stand for. Text that runs
    /// from left to right in the page's own space keeps its points.
    static func shownPoints(for points: [CGPoint], isUnderline: Bool) -> [CGPoint] {
        // Four points for each line of text; points left over belong to none.
        stride(from: 0, to: points.count - points.count % 4, by: 4).flatMap { start -> [CGPoint] in
            let corners = Array(points[start..<start + 4])
            // The first two lie along the top or the bottom of the letters, as the text is read.
            let turn = CGVector(dx: corners[1].x - corners[0].x, dy: corners[1].y - corners[0].y).turnOfText
            guard turn != 0 else { return corners }

            let area = CGRect(holding: corners)
            // The line where upright text would have it, then turned as the text is.
            let size = PageRedraw.shownSize(of: area.size, turnedBy: turn), lineWidth = size.height * thickness
            let line = CGRect(x: 0, y: isUnderline ? 0 : (size.height - lineWidth) / 2, width: size.width, height: lineWidth)
                .applying(PageRedraw.shownSpace(of: area, turnedBy: turn))
            // As high as it takes for the bar to be as thick as this line is high.
            let height = line.height / thickness
            return ViewerModel.quadPoints(of: CGRect(x: line.minX, y: isUnderline ? line.minY : line.midY - height / 2,
                                                     width: line.width, height: height))
        }
    }
}

extension NSValue {
    /// A quad point, which the two systems wrap by different names.
    convenience init(quadPoint: CGPoint) {
        #if os(macOS)
        self.init(point: quadPoint)
        #else
        self.init(cgPoint: quadPoint)
        #endif
    }

    var quadPoint: CGPoint {
        #if os(macOS)
        pointValue
        #else
        cgPointValue
        #endif
    }
}
