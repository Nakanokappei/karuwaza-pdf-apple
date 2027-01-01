import PDFKit

// The pictures filled in: the signature (Signature.swift) and a seal (Seal.swift). Both sit in a
// Stamp annotation, so Select Annotation moves and resizes them, or are drawn into the page where
// annotations are forbidden (FillInPlacement).

/// A picture to put on a page, and how large.
struct FillInPicture {
    enum Kind: CaseIterable {
        case signature, seal

        /// The private key that tells its annotation apart from other stamps, kept in the file.
        var markerKey: PDFAnnotationKey {
            PDFAnnotationKey(rawValue: self == .signature ? "/KaruwazaSignature" : "/KaruwazaSeal")
        }
        /// What is kept under the key.
        fileprivate var markerValue: String { self == .signature ? "Handwritten" : "Impression" }
        /// The tool that places it where it becomes part of the page.
        var tool: AnnotationTool { self == .signature ? .signature : .seal }
        /// Whether resizing keeps it in proportion: a round seal must not become an oval.
        var keepsProportions: Bool { self == .seal }

        /// The undo step that places it.
        fileprivate var actionName: String {
            self == .signature ? String(localized: "Add Signature") : String(localized: "Add Stamp")
        }
        fileprivate var failure: String {
            self == .signature ? String(localized: "The signature could not be placed on the page.")
                : String(localized: "The stamp could not be placed on the page.")
        }

        /// What an annotation shows, when it is one of these, placed now or before the file was saved.
        init?(of annotation: PDFAnnotation) {
            guard annotation.type == "Stamp",
                  let kind = Self.allCases.first(where: { annotation.value(forAnnotationKey: $0.markerKey) != nil })
            else { return nil }
            self = kind
        }
    }

    let kind: Kind
    let image: CGImage
    /// The size it is placed at, as the page is shown; the picture keeps its proportions inside it.
    let largestSize: CGSize
    /// Whether what is printed under it shows through, as through the ink of a seal pressed over the
    /// end of a company's name. Wax covers it.
    var showsPrint = false

    /// A signature, which has no size of its own.
    static func signature(_ image: CGImage) -> FillInPicture {
        FillInPicture(kind: .signature, image: image, largestSize: CGSize(width: 180, height: 72))
    }

    /// A seal, as large as it is on paper, a date stamp's with `date`; nil without the memory to draw it.
    /// `seed` picks what is left to chance (Seal.pressed).
    static func seal(_ seal: Seal, on date: Date = .now, seed: UInt32? = nil) -> FillInPicture? {
        seal.picture(on: date, seed: seed).map { .seal($0, of: seal) }
    }

    /// The same with the picture drawn already.
    static func seal(_ picture: CGImage, of seal: Seal) -> FillInPicture {
        FillInPicture(kind: .seal, image: picture, largestSize: seal.sizeInPoints, showsPrint: seal.shape != .waxSeal)
    }

    /// A Stamp showing a placed signature in another color, and the PDF it comes from, which must be
    /// kept (FillInStamp.make). The picture is taken from the annotation, as the page may come from a
    /// file and the kept signature may be another by now. Each point keeps how see-through it is, so
    /// the strokes keep their soft edges; a signature is one pen's, so one color is all it has.
    @MainActor
    static func recolored(_ signature: PDFAnnotation, in color: PlatformColor) -> (annotation: PDFAnnotation, holder: PDFDocument)? {
        let kind = Kind.signature
        let bounds = signature.bounds
        guard let page = signature.page, bounds.width > 0, bounds.height > 0 else { return nil }
        // Finer than the picture was drawn at the usual size, and at most 2048 pixels a side.
        let scale = min(8, 2048 / max(bounds.width, bounds.height))
        // The color space the picked colors are in, as marks and text are written with.
        guard let space = CGColorSpace(name: CGColorSpace.sRGB),
              let context = CGContext(data: nil, width: Int((bounds.width * scale).rounded(.up)),
                                      height: Int((bounds.height * scale).rounded(.up)), bitsPerComponent: 8, bytesPerRow: 0,
                                      space: space, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        let area = CGRect(x: 0, y: 0, width: context.width, height: context.height)
        context.saveGState()
        context.scaleBy(x: area.width / bounds.width, y: area.height / bounds.height)
        // Asked directly, PDFKit draws an annotation where it is on the page as the page is shown;
        // the new picture lies as the page itself does, like the one before.
        context.translateBy(x: -bounds.minX, y: -bounds.minY)
        context.concatenate(PageRedraw.shownSpace(of: page))
        signature.draw(with: .cropBox, in: context)
        context.restoreGState()
        // Only where there is ink, and as much of it.
        context.setBlendMode(.sourceIn)
        context.setFillColor(color.cgColor)
        context.fill(area)
        guard let image = context.makeImage() else { return nil }
        return stamp(image, kind: kind, showsPrint: false, size: bounds.size, color: color)
    }

    /// A Stamp showing the picture, turned for its page already, and the PDF it comes from, which must be kept.
    @MainActor
    static func stamp(_ image: CGImage, kind: Kind, showsPrint: Bool, size: CGSize,
                      color: PlatformColor? = nil) -> (annotation: PDFAnnotation, holder: PDFDocument)? {
        FillInStamp.make(size: size, marker: kind.markerKey, value: kind.markerValue, color: color, drawing: {
            draw(image, showsPrint: showsPrint, in: $1, context: $0)
        })
    }

    /// Draws the picture, turned for its page already, into the bounds.
    static func draw(_ image: CGImage, showsPrint: Bool, in bounds: CGRect, context: CGContext) {
        context.saveGState()
        if showsPrint { context.setBlendMode(.multiply) }
        context.draw(image, in: bounds)
        context.restoreGState()
    }
}

extension ViewerModel {
    /// Adds the picture to the page as one undoable step, centered on `center` (page space),
    /// upright as the page is shown and kept inside the page, then selects it so it can be moved
    /// and resized at once; `keepsTool` leaves the tool picked, to place the next.
    @discardableResult
    func placePicture(_ picture: FillInPicture, on page: PDFPage, centeredAt center: CGPoint, keepsTool: Bool = false) -> PDFAnnotation? {
        let kind = picture.kind
        let showsPrint = picture.showsPrint
        let (image, size) = Self.placed(picture, on: page, within: picture.largestSize)
        // Clamp the center so the whole picture lands on the page.
        let bounds = Self.rect(CGRect(x: center.x - size.width / 2, y: center.y - size.height / 2,
                                      width: size.width, height: size.height),
                               keptInside: page.shownArea)
        guard let (annotation, holder) = FillInPicture.stamp(image, kind: kind, showsPrint: showsPrint, size: size) else {
            editFailure = kind.failure
            return nil
        }
        document.keepAlive(holder)
        annotation.bounds = bounds
        annotation.modificationDate = Date()
        let placed = PlacedAnnotation(annotation: annotation, page: page)
        // A refused picture is not on the page, so there is nothing to select.
        guard apply(.add([placed]), actionName: kind.actionName) else { return annotation }
        if keepsTool {
            selectPlaced(placed)
            return annotation
        }
        // Select Annotation is how a picture is moved and resized, so it starts selected.
        annotationTool = .selectAnnotation
        selectedAnnotation = placed
        return annotation
    }

    /// The picture as it goes on the page: turned to be upright there, and its size in the page's
    /// own space, in proportion and at most `largest` (as it is seen) and the page itself.
    private static func placed(_ picture: FillInPicture, on page: PDFPage,
                               within largest: CGSize) -> (image: CGImage, size: CGSize) {
        // An annotation is turned together with its page, so on a turned page the picture is
        // turned the other way first. From here on everything is in the page's own space.
        let image = turned(picture.image, toBeUprightOn: page)
        let pageBox = page.bounds(for: .cropBox)
        // The largest size is meant as it is seen: on a page shown on its side, 180 points wide
        // is 180 points along the page's own height.
        let largest = PageRedraw.shownSize(of: largest, turnedBy: page.rotation)
        // Fit the picture into the placing size (and the page), keeping its proportions.
        let scale = min(largest.width / CGFloat(image.width), largest.height / CGFloat(image.height),
                        pageBox.width / CGFloat(image.width), pageBox.height / CGFloat(image.height))
        return (image, CGSize(width: CGFloat(image.width) * scale, height: CGFloat(image.height) * scale))
    }

    /// Draws the picture into the page itself, as large as fits in `area` (page space) and in
    /// the middle of it. For a document that forbids annotations: see FillInPlacement.page.
    func drawPicture(_ picture: FillInPicture, on page: PDFPage, in area: CGRect) {
        let kind = picture.kind
        let shownArea = PageRedraw.shownSize(of: area.size, turnedBy: page.rotation)
        let (image, size) = Self.placed(picture, on: page, within: shownArea)
        let bounds = Self.rect(CGRect(x: area.midX - size.width / 2, y: area.midY - size.height / 2,
                                      width: size.width, height: size.height),
                               keptInside: page.shownArea)
        drawIntoPage(page, actionName: kind.actionName, failure: kind.failure) {
            FillInPicture.draw(image, showsPrint: picture.showsPrint, in: bounds, context: $0)
        }
    }

    /// The picture turned so that it is upright on the page as the page is shown. The turned
    /// picture itself goes into the file, so it needs nothing more to be drawn right
    /// after saving, and one placed before, or a page turned later, keeps the way it lies.
    private static func turned(_ image: CGImage, toBeUprightOn page: PDFPage) -> CGImage {
        // Only the turn from the shown page to the page's own space; where it lands is for the bounds.
        var turn = PageRedraw.shownSpace(of: page)
        turn.tx = 0
        turn.ty = 0
        guard !turn.isIdentity else { return image }
        let upright = CGRect(x: 0, y: 0, width: image.width, height: image.height)
        let extent = upright.applying(turn)
        // Without memory for the copy, a picture on its side is still better than none.
        guard let context = CGContext(data: nil, width: Int(extent.width), height: Int(extent.height),
                                      bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(),
                                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return image }
        // The turn swings the picture around the corner of the bitmap; bring it back inside.
        context.translateBy(x: -extent.minX, y: -extent.minY)
        context.concatenate(turn)
        context.draw(image, in: upright)
        return context.makeImage() ?? image
    }

    /// Places the picture in the middle of the part of the current page that is in sight, to be
    /// moved from there. One that becomes part of the page cannot be moved afterwards, so there
    /// the person says where it goes first (`pictureToPlace`).
    func placePictureOnCurrentPage(_ picture: FillInPicture) {
        if fillInPlacement == .page {
            annotationTool = picture.kind.tool
            pictureToPlace = picture
            return
        }
        guard let page = document.page(at: currentPageIndex) else { return }
        placePicture(picture, on: page, centeredAt: middleInSight(of: page))
    }

    /// The middle of the part of a page that is in sight, or else of the page.
    func middleInSight(of page: PDFPage) -> CGPoint {
        let pageBox = page.shownArea
        if let view = pdfView {
            let visible = view.convert(view.bounds, to: page).standardized.intersection(pageBox)
            if !visible.isNull, !visible.isEmpty { return CGPoint(x: visible.midX, y: visible.midY) }
        }
        return CGPoint(x: pageBox.midX, y: pageBox.midY)
    }
}
