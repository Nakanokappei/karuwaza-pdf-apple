import ImageIO
import PDFKit
import UniformTypeIdentifiers

// The drawing shared by the features that turn pages into pictures (Export Page as Image,
// Recognize Text, Black Out) or make new pages (PageRedraw, NewPages). Each used to set up its
// own bitmap, encoder or PDF context; these are the one place where that is done.

extension CGContext {
    /// An sRGB bitmap of the given size in pixels, white all over as paper is, so a page that
    /// draws nothing somewhere is white there rather than transparent. Nil for an empty size.
    static func paper(width: Int, height: Int) -> CGContext? {
        guard width > 0, height > 0, let space = CGColorSpace(name: CGColorSpace.sRGB),
              let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8,
                                      bytesPerRow: 0, space: space,
                                      bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)
        else { return nil }
        context.setFillColor(CGColor(gray: 1, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: width, height: height))
        return context
    }
}

extension PDFPage {
    /// The page as it is shown (turned, cropped to its crop box), drawn on white at `resolution`
    /// pixels per inch. Export Page as Image keeps the annotations, as the person sees them;
    /// Recognize Text leaves them out, as comments drawn over a scan are not part of its text.
    func picture(resolution: CGFloat, showingAnnotations: Bool) -> CGImage? {
        let shown = PageRedraw.shownSize(of: self)
        let scale = resolution / 72
        guard let context = CGContext.paper(width: Int((shown.width * scale).rounded()),
                                            height: Int((shown.height * scale).rounded()))
        else { return nil }
        context.scaleBy(x: scale, y: scale)
        // PDFKit applies the page's rotation and crop box itself. Hiding the annotations is a
        // setting of the page, so it is put back as it was once the page is drawn.
        let displayedAnnotations = displaysAnnotations
        if !showingAnnotations { displaysAnnotations = false }
        // What is hidden on the screen only is in the picture all the same.
        LayersHiddenHere.showingAll { draw(with: .cropBox, to: context) }
        if !showingAnnotations { displaysAnnotations = displayedAnnotations }
        return context.makeImage()
    }
}

extension CGImage {
    /// The image written in a file format (PNG, JPEG), at the given quality for a lossy one.
    /// Nil when ImageIO cannot write it.
    func encoded(as type: UTType, quality: CGFloat) -> Data? {
        let data = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(data as CFMutableData,
                                                                 type.identifier as CFString, 1, nil)
        else { return nil }
        CGImageDestinationAddImage(destination, self,
                                   [kCGImageDestinationLossyCompressionQuality: quality] as CFDictionary)
        return CGImageDestinationFinalize(destination) ? data as Data : nil
    }

    /// An image backed by these JPEG bytes. A Quartz PDF keeps a JPEG's own bytes only for an
    /// image made this way; any other image it stores as raw pixels, compressed with Flate only,
    /// so a page-sized picture would take tens of megabytes. Nil when Quartz cannot read the JPEG
    /// (a CMYK one that ImageIO reads, for one).
    static func jpegBacked(_ jpegData: Data) -> CGImage? {
        guard let provider = CGDataProvider(data: jpegData as CFData) else { return nil }
        return CGImage(jpegDataProviderSource: provider, decode: nil, shouldInterpolate: true, intent: .defaultIntent)
    }
}

/// A new PDF that pages are drawn into one at a time, then opened with PDFKit. All pages go into
/// one PDF, so a font or image they share is stored once. Shared by PageRedraw (copies of
/// pages) and NewPages (pages from images, blank pages).
@MainActor
final class NewPDF {
    private let data = NSMutableData()
    private let context: CGContext
    private var drawnPages = 0

    init?() {
        guard let consumer = CGDataConsumer(data: data as CFMutableData),
              let context = CGContext(consumer: consumer, mediaBox: nil, nil) else { return nil }
        self.context = context
    }

    /// Draws one page of the given media box; `draw` gets the page's own space.
    func addPage(mediaBox: CGRect, drawing draw: (CGContext) -> Void) {
        // beginPage takes the box as it is; the page dictionary of beginPDFPage wants it as
        // CFData and, given a CGRect, silently makes a Letter page that crops larger pages.
        var mediaBox = mediaBox
        context.beginPage(mediaBox: &mediaBox)
        draw(context)
        context.endPage()
        drawnPages += 1
    }

    /// Ends the PDF: its bytes as Quartz wrote them.
    func finishedContents() -> Data {
        context.closePDF()
        return data as Data
    }

    /// Ends the PDF and opens it. The pages belong to `holder`, which must be kept while the
    /// pages may be in a document or on the undo stack (see PageRedraw.Result). Nil when
    /// nothing was drawn or PDFKit does not read back every page. `blendingInRGB`: see below.
    func finish(blendingInRGB: Bool = false) -> (pages: [PDFPage], holder: PDFDocument)? {
        let contents = blendingInRGB ? Self.blendingInRGB(finishedContents()) : finishedContents()
        guard drawnPages > 0, let holder = PDFDocument(data: contents), holder.pageCount == drawnPages
        else { return nil }
        let pages = (0..<drawnPages).compactMap { holder.page(at: $0) }
        return pages.count == drawnPages ? (pages, holder) : nil
    }

    /// The PDF with pages that say that what is see-through on them, such as a highlight, is mixed in RGB. Where
    /// a page does not say how, PDFKit chooses Generic RGB when it writes the page again, and pure red or blue
    /// comes out as another one (seen on macOS 26). The same bytes when nothing is see-through.
    private static func blendingInRGB(_ contents: Data) -> Data {
        // Quartz sets every blend mode and opacity by an entry among these.
        guard contents.range(of: Data("/ExtGState".utf8)) != nil,
              let file = PDFStructure(contents), let pages = file.pages() else { return contents }
        var save = AppendedSave(to: file)
        for reference in pages {
            guard var page = file.dictionary(of: reference) else { return contents }
            guard page["Group"] == nil else { continue }
            page.set("Group", to: Data("<< /S /Transparency /CS /DeviceRGB /I true /K false >>".utf8))
            guard save.set(reference, to: page.written) else { return contents }
        }
        return save.isEmpty ? contents : save.data() ?? contents
    }
}
