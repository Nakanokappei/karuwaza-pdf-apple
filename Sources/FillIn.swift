import PDFKit
import SwiftUI

// Filling in a document in Viewing: marks (FillMark.swift), text on one line (OneLineText.swift)
// or in boxes (TextInBoxes.swift), and the signature (Signature.swift) and seals (Seal.swift) put on
// forms without fields and on scans. The document's
// permissions decide how they are put there; all of them
// go through here.

/// How a mark, text, a signature or a seal is put on the page.
enum FillInPlacement {
    /// As a Stamp annotation, which can be moved, resized and deleted afterwards.
    case annotation
    /// Drawn into the page itself, for a document that forbids annotations but lets its contents
    /// be changed. Undo takes it back, but it cannot be moved.
    case page
}

/// What can be drawn again in another size or color: a mark or text filled in, and a sticky note
/// (StickyNote.swift), which annotates but is drawn the same way. All it takes is written into the
/// annotation, so that this also works after the file was saved and reopened.
protocol FillInDrawing: Sendable {
    /// The private key that tells its annotation apart from other stamps, kept in the file.
    static var markerKey: PDFAnnotationKey { get }
    /// The kind of annotation it is: a Stamp, unless it says otherwise.
    static var subtype: PDFAnnotationSubtype { get }
    /// The annotation's text where that belongs to the drawing; nil leaves it to a comment.
    var contents: String? { get }
    /// What is kept under the key: all of the drawing that the annotation itself does not say.
    var markerValue: String { get }
    /// Reads it back from an annotation; nil when that is something else.
    init?(of annotation: PDFAnnotation)
    /// Draws it into `bounds`, in the page's own space.
    func draw(in bounds: CGRect, color: CGColor, context: CGContext)
    /// Adds what else the file should say of the annotation, once that has its bounds.
    @MainActor
    func addKeys(to annotation: PDFAnnotation)
}

extension FillInDrawing {
    static var subtype: PDFAnnotationSubtype { .stamp }
    var contents: String? { nil }
    @MainActor
    func addKeys(to _: PDFAnnotation) {}

    /// What an annotation has under the key, or nil when it is of another kind or not of this app.
    static func markerValue(of annotation: PDFAnnotation) -> String? {
        // PDFKit gives the type of an annotation without the slash its subtypes have.
        guard let type = annotation.type, "/" + type == subtype.rawValue else { return nil }
        return annotation.value(forAnnotationKey: markerKey) as? String
    }

    /// An annotation showing the drawing, and the PDF it comes from, which must be kept (FillInStamp.make).
    @MainActor
    func stamp(bounds: CGRect, color: PlatformColor) -> (annotation: PDFAnnotation, holder: PDFDocument)? {
        let ink = color.cgColor
        guard let made = FillInStamp.make(size: bounds.size, marker: Self.markerKey, value: markerValue, color: color,
                                          subtype: Self.subtype, contents: contents,
                                          drawing: { context, area in draw(in: area, color: ink, context: context) })
        else { return nil }
        made.annotation.bounds = bounds
        made.annotation.modificationDate = Date()
        addKeys(to: made.annotation)
        return made
    }
}

/// Draws into a PDF of its own, from which the Stamp that is placed on a page is taken with the
/// drawing already in its appearance, as every other reader shows it.
///
/// This annotation is never placed itself. On a turned page PDFKit calls `draw(with:in:)` with two
/// different spaces: for the screen and when it saves, that of the page itself; for a thumbnail, an
/// exported image and printing, that of the page as it is shown. Nothing in the call tells which,
/// so what is drawn here would lie right in one and wrong in the other.
final class FillInStamp: PDFAnnotation {
    /// Draws into the bounds; Sendable, as PDFKit may draw from any thread.
    typealias DrawingInBounds = @Sendable (CGContext, CGRect) -> Void
    private let drawing: DrawingInBounds

    private init(size: CGSize, subtype: PDFAnnotationSubtype, drawing: @escaping DrawingInBounds) {
        self.drawing = drawing
        super.init(bounds: CGRect(origin: .zero, size: size), forType: subtype, withProperties: nil)
    }

    required init?(coder: NSCoder) {
        // These are never archived; PDFKit reads saved ones back as plain stamps.
        nil
    }

    override func draw(with box: PDFDisplayBox, in context: CGContext) {
        // It covers a page of its own size from the corner, so its bounds are right as they are.
        drawing(context, bounds)
    }

    /// A Stamp of the size with the drawing as its look, stretched with its bounds, and the PDF it
    /// comes from. `marker` and `value` are kept in the file and tell what the stamp is. PDFKit
    /// reads the look from that PDF whenever it draws or saves the stamp, so `holder` must be kept
    /// for as long as the stamp may be on a page (PDFDocument.keepAlive): without it, the stamp
    /// shows and saves as nothing, or crashes. Another `subtype` keeps its look the same way; its
    /// `contents` go in here, as setting them later makes PDFKit drop the look of a FreeText.
    @MainActor
    static func make(size: CGSize, marker: PDFAnnotationKey, value: String, color: PlatformColor? = nil,
                     subtype: PDFAnnotationSubtype = .stamp, contents: String? = nil,
                     drawing: @escaping DrawingInBounds) -> (annotation: PDFAnnotation, holder: PDFDocument)? {
        guard let made = NewPages.blankPages(count: 1, size: size), let page = made.pages.first else { return nil }
        let original = FillInStamp(size: size, subtype: subtype, drawing: drawing)
        original.setValue(value, forAnnotationKey: marker)
        if let color { original.color = color }
        if let contents { original.contents = contents }
        page.addAnnotation(original)
        // Writing the PDF is what turns the drawing into an appearance; reading it back gives the stamp.
        guard let holder = made.holder.dataRepresentation().flatMap(PDFDocument.init(data:)),
              let holderPage = holder.page(at: 0), let stamp = holderPage.annotations.first else { return nil }
        holderPage.removeAnnotation(stamp)
        return (stamp, holder)
    }

    /// The text an annotation shows, or nil when it is something else.
    static func text(of annotation: PDFAnnotation) -> (any FillInText)? {
        OneLineText(of: annotation) ?? TextInBoxes(of: annotation)
    }

    /// The mark or text an annotation shows, or nil when it is neither.
    static func drawing(of annotation: PDFAnnotation) -> (any FillInDrawing)? {
        FillMark.Drawing(of: annotation) ?? text(of: annotation)
    }

    /// What another size draws anew rather than stretching: the above, a sticky note and a page object.
    static func redrawable(_ annotation: PDFAnnotation) -> (any FillInDrawing)? {
        PageObject(of: annotation) ?? stickyNote(of: annotation) ?? drawing(of: annotation)
    }

    /// Whether an annotation is a mark, text, signature or seal this app placed, now or before the file
    /// was saved: the only annotations Viewing lets be changed.
    static func isFillIn(_ annotation: PDFAnnotation) -> Bool {
        FillInPicture.Kind(of: annotation) != nil || drawing(of: annotation) != nil
    }
}

extension ViewerModel {
    /// How marks and signatures are placed in this document now, or nil when they cannot be: only
    /// Viewing fills in, and only what the file's permissions allow. The permissions password,
    /// given in Password Protection, lifts those.
    var fillInPlacement: FillInPlacement? {
        guard !isLocked, pageCount > 0, documentMode.allowsFillingIn else { return nil }
        return permittedFillInPlacement
    }

    /// True in Viewing when only the file's permissions keep it from being filled in.
    var isFillingInForbidden: Bool {
        !isLocked && pageCount > 0 && documentMode.allowsFillingIn && permittedFillInPlacement == nil
    }

    private var permittedFillInPlacement: FillInPlacement? {
        // Giving the permissions password changes the document without SwiftUI seeing it.
        _ = revision
        // PDFKit silently refuses to add an annotation to a document that forbids them.
        if document.allowsCommenting { return .annotation }
        // PDFKit swaps a page only where it reports assembly as allowed, which it also does for a
        // file that lets pages be moved but not changed; the file's own bytes tell the two apart.
        let allowsContentChanges = passwordProtectionSetting.allowsContentChanges || document.permissionsStatus == .owner
        return document.allowsDocumentAssembly && allowsContentChanges ? .page : nil
    }

    /// Says why the marks and Add Signature are dimmed, and what lifts it.
    func explainForbiddenFillingIn() {
        editFailure = String(localized: "This document's permissions allow neither annotations nor changes to its contents, so marks, text, signatures and stamps cannot be placed. To place them, enter the permissions password in Password Protection.")
    }

    /// Fills in what the current tool makes, from a tap or drag on the page (page space).
    func fillIn(on page: PDFPage, from start: CGPoint, to end: CGPoint) {
        guard let area = fillInArea(on: page, from: start, to: end) else { return }
        if let mark = annotationTool.mark {
            if mark.keepsDraggedSize, !Self.isTap(from: start, to: end) {
                draggedMarkSizes[mark] = PageRedraw.shownSize(of: area.size, turnedBy: page.rotation)
            }
            placeMark(FillMark.Drawing(mark: mark, on: page, from: start, to: end), in: area, on: page)
        } else if annotationTool.asksForText {
            // The text is asked for first; the area waits for it.
            askForFillInText(in: area, on: page)
        } else if stampInHand != nil {
            pressStamp(on: page, in: area)
        } else if let pictureToPlace {
            drawPicture(pictureToPlace, on: page, in: area)
            // One picture is placed at a time, as when it is an annotation.
            annotationTool = .selectText
        }
    }

    /// A finger or pointer hardly ever stays on one point, so a tiny drag is a tap.
    private static func isTap(from start: CGPoint, to end: CGPoint) -> Bool {
        max(abs(end.x - start.x), abs(end.y - start.y)) < 4
    }

    /// The part of the page a tap or drag with the current tool fills in, inside what is shown of the page: the
    /// area dragged over, or around a tap the size last dragged (■ and ●) or the tool's usual one. Nil when there is nothing to
    /// place: a drag off the page, or a tap with Draw Strike Line, which needs a direction, or with
    /// a text tool, whose area sets the size of the text.
    func fillInArea(on page: PDFPage, from start: CGPoint, to end: CGPoint) -> CGRect? {
        let box = page.shownArea
        // A seal has a size of its own. It goes under the finger or pointer, where a drag takes it.
        if annotationTool == .seal {
            guard let size = stampInHand?.seal.sizeInPoints ?? pictureToPlace?.largestSize, box.contains(end) else { return nil }
            return self.area(ofShownSize: size, on: page, around: end)
        }
        // A strike line is only as thick as its stroke, so its box has room to be picked in; like a
        // drawn Line's, that room may reach past the page's edge, the line itself does not.
        if annotationTool == .strikeLine {
            guard let (lineStart, lineEnd) = Self.segment(from: start, to: end, clippedTo: box),
                  hypot(lineEnd.x - lineStart.x, lineEnd.y - lineStart.y) > 2 else { return nil }
            return CGRect(from: lineStart, to: lineEnd).insetBy(dx: -FillMark.strikeLineMargin, dy: -FillMark.strikeLineMargin)
        }
        if Self.isTap(from: start, to: end) {
            guard !annotationTool.asksForText, box.contains(start) else { return nil }
            // These sizes are meant as the page is shown.
            let markSize = annotationTool.mark.map { draggedMarkSizes[$0] ?? $0.tappedSize }
            guard let shown = markSize ?? pictureToPlace?.largestSize else { return nil }
            return self.area(ofShownSize: shown, on: page, around: start)
        }
        let area = CGRect(from: start, to: end).intersection(box)
        guard !area.isNull, area.width > 2, area.height > 2 else { return nil }
        return area
    }

    /// The area of a size (as the page is shown) around a point of the page, inside what is shown of
    /// the page and no larger than that.
    func area(ofShownSize shown: CGSize, on page: PDFPage, around point: CGPoint) -> CGRect {
        let box = page.shownArea
        let size = PageRedraw.shownSize(of: shown, turnedBy: page.rotation)
        return Self.rect(CGRect(x: point.x - size.width / 2, y: point.y - size.height / 2,
                                width: min(size.width, box.width), height: min(size.height, box.height)),
                         keptInside: box)
    }

    /// Puts a mark or text on the page as one undo step, the way the document's permissions allow
    /// (`fillInPlacement`), in the color picked for it. `failure` is said when it cannot be made.
    func place(_ drawing: some FillInDrawing, in bounds: CGRect, on page: PDFPage, actionName: String, failure: String) {
        switch fillInPlacement {
        case .annotation:
            guard let (annotation, holder) = drawing.stamp(bounds: bounds, color: markColor) else {
                editFailure = failure
                return
            }
            document.keepAlive(holder)
            let placed = PlacedAnnotation(annotation: annotation, page: page)
            if apply(.add([placed]), actionName: actionName) { selectPlaced(placed) }
        case .page:
            let ink = markColor.cgColor
            drawIntoPage(page, actionName: actionName, failure: failure) { drawing.draw(in: bounds, color: ink, context: $0) }
        case nil:
            return
        }
    }

    /// The color of new marks and text: the one picked in the Annotate menu, black like a pen's
    /// for Standard.
    var markColor: PlatformColor { annotationColor.color(standard: .black) }

    /// Draws a placed mark or text anew, with other bounds, another color or other text, as one
    /// undo step.
    func redraw(_ annotation: PDFAnnotation, as drawing: any FillInDrawing, bounds: CGRect, color: PlatformColor,
                actionName: String) {
        guard let made = drawing.stamp(bounds: bounds, color: color) else { return }
        swap(annotation, for: made, bounds: bounds, actionName: actionName)
    }

    /// Draws several annotations anew where they are, in another color, as one undo step.
    func redraw(_ drawings: [(annotation: PDFAnnotation, drawing: any FillInDrawing)], color: PlatformColor, actionName: String) {
        let changes = drawings.compactMap { annotation, drawing in
            drawing.stamp(bounds: annotation.bounds, color: color)
                .flatMap { replacement(of: annotation, by: $0, bounds: annotation.bounds) }
        }
        // All of them or none: half a pair in another color would no longer look like one.
        guard changes.count == drawings.count else { return }
        apply(.swap(changes), actionName: actionName)
    }

    /// Puts a stamp drawn anew, with the PDF it comes from, in the place of the one before, as one
    /// undo step.
    func swap(_ annotation: PDFAnnotation, for made: (annotation: PDFAnnotation, holder: PDFDocument), bounds: CGRect,
              actionName: String) {
        guard let change = replacement(of: annotation, by: made, bounds: bounds) else { return }
        apply(.swap([change]), actionName: actionName)
    }

    /// A stamp drawn anew made ready to take the place of the one before, with what stays the same.
    func replacement(of annotation: PDFAnnotation, by made: (annotation: PDFAnnotation, holder: PDFDocument),
                     bounds: CGRect) -> (old: PlacedAnnotation, new: PlacedAnnotation)? {
        guard let page = annotation.page else { return nil }
        let redrawn = made.annotation
        document.keepAlive(made.holder)
        redrawn.bounds = bounds
        redrawn.modificationDate = Date()
        // A comment written on it stays with it. A sticky note's text is part of its look instead.
        if FillInStamp.stickyNote(of: redrawn) == nil { redrawn.contents = annotation.contents }
        redrawn.userName = annotation.userName
        // An object has its name in its description, which it was drawn from.
        if !redrawn.isPageObject { redrawn.layerName = annotation.layerName }
        return (old: PlacedAnnotation(annotation: annotation, page: page),
                new: PlacedAnnotation(annotation: redrawn, page: page))
    }

    /// Draws into the page itself (page space), as one undo step.
    func drawIntoPage(_ page: PDFPage, actionName: String,
                      failure: String = String(localized: "The mark could not be placed on the page."),
                      drawing: @escaping (CGContext) -> Void) {
        guard fillInPlacement == .page else { return }
        // Quartz writes the page's drawing out flat, so many marks on one page, each drawing it
        // again, do not end up inside one another.
        guard let source = PageRedraw.source(of: page), let redrawn = PageRedraw.redraw([source], drawing: { source, context in
            source.draw(in: context)
            drawing(context)
        }) else {
            editFailure = failure
            return
        }
        replaceFilledInPage(redrawn, for: page, actionName: actionName)
    }
}

/// Shown over the pages while a tool is picked whose drawing becomes part of the page: that it
/// cannot be moved afterwards. With a stamp in hand it says what to do in any document. OK puts it away and keeps the tool, as it covers the top of the page.
struct FillInNotice: View {
    let model: ViewerModel
    @Binding var isRead: Bool

    var body: some View {
        HStack(spacing: 12) {
            Text(words)
                .font(.callout)
                .fixedSize(horizontal: false, vertical: true)
            Button("OK") { isRead = true }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 8)
        .frame(maxWidth: 480)
        .background(.regularMaterial, in: .rect(cornerRadius: 16))
        .padding(.horizontal, 12)
    }

    private var words: LocalizedStringKey {
        switch model.annotationTool {
        case .signature: "Drag where the signature goes. It becomes part of the page: Undo takes it back, but it cannot be moved."
        case .seal where model.fillInPlacement == .annotation: "Press where the stamp goes, or drag it there."
        case .seal: "Press where the stamp goes, or drag it there. It becomes part of the page: Undo takes it back, but it cannot be moved."
        case .oneLineText, .textInBoxes: "Text becomes part of the page: Undo takes it back, but it cannot be moved or edited."
        default: "Marks become part of the page: Undo takes them back, but they cannot be moved."
        }
    }
}

/// The area the text being typed will go in, shown over the page while its sheet is open: fitted
/// to the printed lines, or as it was dragged.
struct FillInTextArea: View {
    let model: ViewerModel

    var body: some View {
        if let entry = model.fillInTextEntry, entry.edited == nil, let rect = model.viewRect(of: entry.area, on: entry.page) {
            Rectangle()
                .path(in: rect)
                .stroke(Color.accentColor, lineWidth: 2)
        }
    }
}

/// The mark, signature or seal under the finger or pointer, drawn where it will be placed, or the area
/// the text will fit in.
struct FillInPreview: View {
    let model: ViewerModel
    /// Where the drag began and is now, in the page view's coordinates.
    let start: CGPoint
    let end: CGPoint

    var body: some View {
        if let (page, from) = model.pagePoint(fromView: start), let to = model.pagePoint(fromView: end, on: page),
           let area = model.fillInArea(on: page, from: from, to: to), let rect = model.viewRect(of: area, on: page) {
            if let mark = model.annotationTool.mark {
                DrawingPreview(model: model, drawing: FillMark.Drawing(mark: mark, on: page, from: from, to: to),
                               area: area, page: page, color: model.markColor)
            } else if model.annotationTool.asksForText {
                Rectangle()
                    .path(in: rect)
                    .stroke(Color.accentColor, lineWidth: 1)
            } else if let picture = model.pictureToPlace {
                Image(decorative: picture.image, scale: 1)
                    .resizable()
                    .scaledToFit()
                    .frame(width: rect.width, height: rect.height)
                    .border(Color.accentColor)
                    .position(x: rect.midX, y: rect.midY)
            } else if model.stampInHand != nil {
                Rectangle()
                    .path(in: rect)
                    .stroke(Color.accentColor, lineWidth: 1)
            }
        }
    }
}

/// A drawing shown over the page view, as it will look in an area of a page (page space).
struct DrawingPreview: View {
    let model: ViewerModel
    let drawing: any FillInDrawing
    let area: CGRect
    let page: PDFPage
    let color: PlatformColor

    var body: some View {
        if let rect = model.viewRect(of: area, on: page) {
            Canvas { context, _ in
                context.withCGContext { context in
                    // The page is shown at some zoom and measured from its bottom; the view
                    // from its top. The drawing is made in the page's own size and turn.
                    let scale = rect.width / PageRedraw.shownSize(of: area.size, turnedBy: page.rotation).width
                    context.translateBy(x: rect.minX, y: rect.maxY)
                    context.scaleBy(x: scale, y: -scale)
                    var turn = PageRedraw.shownSpace(of: page).inverted()
                    let shown = area.applying(turn)
                    turn = turn.concatenating(CGAffineTransform(translationX: -shown.minX, y: -shown.minY))
                    context.concatenate(turn)
                    drawing.draw(in: area, color: color.cgColor, context: context)
                }
            }
        }
    }
}
