import ImageIO
import PDFKit
import SwiftUI
import UniformTypeIdentifiers

/// Makes new pages that do not come from another PDF: one page per image (a photo or a scan),
/// and blank pages. Pages made from images hold only the picture, so Recognize Text applies
/// to them as they are.
enum NewPages {
    /// The size of an A4 sheet in PDF points, used for a blank page when there is no page to match.
    static let a4 = CGSize(width: 595, height: 842)

    /// An image read from a file or the photo library, upright as it is meant to be shown.
    struct PageImage {
        let image: CGImage
        let orientation: CGImagePropertyOrientation
        /// The page size the image gets, already turned upright.
        let pageSize: CGSize
    }

    /// Reads an image and works out its page: the picture's own proportions, as large as its
    /// resolution says (a 300 dpi A4 scan becomes an A4 page). Images saved without a resolution
    /// count as 72 dpi; a page that would come out larger than A4 is scaled down to fit it, so a
    /// phone photo does not become a poster. The pixels are kept in full either way.
    /// Nil when the data is not an image ImageIO can read.
    static func pageImage(from data: Data) -> PageImage? {
        CGImageSourceCreateWithData(data as CFData, nil).flatMap { pageImage(at: 0, of: $0, from: data) }
    }

    /// Every page of a scan: a TIFF, as scanners and fax machines write it, can hold several. In
    /// the other formats further images are not pages (a thumbnail, the frames of an animation),
    /// so those give one. Empty when the data is not an image ImageIO can read.
    static func pageImages(from data: Data) -> [PageImage] {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil) else { return [] }
        let isTIFF = CGImageSourceGetType(source) as String? == UTType.tiff.identifier
        return (0..<(isTIFF ? CGImageSourceGetCount(source) : 1)).compactMap { pageImage(at: $0, of: source, from: data) }
    }

    private static func pageImage(at index: Int, of source: CGImageSource, from data: Data) -> PageImage? {
        guard let image = CGImageSourceCreateImageAtIndex(source, index, nil) else { return nil }
        let properties = CGImageSourceCopyPropertiesAtIndex(source, index, nil) as? [CFString: Any] ?? [:]
        let orientation = (properties[kCGImagePropertyOrientation] as? UInt32)
            .flatMap(CGImagePropertyOrientation.init(rawValue:)) ?? .up
        // A missing or nonsensical resolution falls back to one pixel per point.
        func resolution(_ key: CFString) -> CGFloat {
            let value = (properties[key] as? NSNumber)?.doubleValue ?? 72
            return value > 0 ? CGFloat(value) : 72
        }
        var size = CGSize(width: CGFloat(image.width) * 72 / resolution(kCGImagePropertyDPIWidth),
                          height: CGFloat(image.height) * 72 / resolution(kCGImagePropertyDPIHeight))
        // Orientations 5 to 8 turn the picture a quarter, so the page swaps width and height.
        if isTurnedAQuarter(orientation) { size = CGSize(width: size.height, height: size.width) }
        let scale = min(1, max(a4.width, a4.height) / max(size.width, size.height))
        size = CGSize(width: size.width * scale, height: size.height * scale)
        let storable = storableImage(image, from: data, type: CGImageSourceGetType(source) as String?)
        return PageImage(image: storable, orientation: orientation, pageSize: size)
    }

    /// The image as it should go into the PDF. A Quartz PDF keeps a JPEG's own bytes only for an
    /// image made from JPEG data; any other image it stores uncompressed but for Flate, so one
    /// phone photo would take tens of megabytes. So a JPEG goes in as it is, a lossless image
    /// (PNG, TIFF: often a scan, where sharp text matters) stays lossless, and any other format
    /// (HEIC from an iPhone camera, for one) is turned into a JPEG first.
    private static func storableImage(_ image: CGImage, from data: Data, type: String?) -> CGImage {
        let losslessTypes: [UTType] = [.png, .tiff, .bmp, .gif]
        let imageType = type.flatMap(UTType.init)
        // Lossless images, and types that cannot be told, are kept as decoded.
        if let imageType, losslessTypes.contains(where: imageType.conforms(to:)) { return image }
        guard let imageType else { return image }
        // A JPEG's bytes are used as they are; anything else is encoded as a JPEG.
        guard let jpegData = imageType.conforms(to: .jpeg) ? data : image.encoded(as: .jpeg, quality: 0.9)
        else { return image }
        // The decoded image stays in use if the JPEG cannot be wrapped (a JPEG ImageIO reads but
        // Quartz does not, such as a CMYK one).
        guard let jpeg = CGImage.jpegBacked(jpegData), jpeg.width == image.width, jpeg.height == image.height
        else { return image }
        return jpeg
    }

    /// One page per image, in order, each the size `pageImage(from:)` worked out.
    /// The pages come from one new PDF, which is returned with them and must be kept while the
    /// pages may be in a document or on the undo stack (see PageRedraw.Result).
    @MainActor
    static func pages(from images: [PageImage]) -> (pages: [PDFPage], holder: PDFDocument)? {
        pages(sized: images.map(\.pageSize)) { index, context in
            draw(images[index], in: context)
        }
    }

    /// `count` blank pages of the given size, with the PDF they come from (to keep, as above).
    @MainActor
    static func blankPages(count: Int, size: CGSize) -> (pages: [PDFPage], holder: PDFDocument)? {
        pages(sized: Array(repeating: size, count: count)) { _, _ in }
    }

    /// Draws one page per size into a new PDF and returns its pages.
    @MainActor
    private static func pages(sized sizes: [CGSize],
                              drawPage: (Int, CGContext) -> Void) -> (pages: [PDFPage], holder: PDFDocument)? {
        guard let pdf = NewPDF() else { return nil }
        for (index, size) in sizes.enumerated() {
            pdf.addPage(mediaBox: CGRect(origin: .zero, size: size)) { drawPage(index, $0) }
        }
        return pdf.finish()
    }

    /// Draws the image upright over the whole page. The stored pixels are drawn as they are and
    /// turned by the page's transform, so a JPEG goes into the PDF without being re-encoded.
    private static func draw(_ pageImage: PageImage, in context: CGContext) {
        let page = pageImage.pageSize
        // The stored picture's size on the page, before it is turned.
        let stored = isTurnedAQuarter(pageImage.orientation)
            ? CGSize(width: page.height, height: page.width) : page
        // Mirrored orientations flip the stored picture left to right first ...
        let mirror: CGAffineTransform = switch pageImage.orientation {
        case .upMirrored, .downMirrored, .leftMirrored, .rightMirrored:
            CGAffineTransform(a: -1, b: 0, c: 0, d: 1, tx: stored.width, ty: 0)
        default: .identity
        }
        // ... then every orientation turns it into place (page space: origin bottom left, y up).
        let turn: CGAffineTransform = switch pageImage.orientation {
        case .down, .downMirrored:
            CGAffineTransform(a: -1, b: 0, c: 0, d: -1, tx: page.width, ty: page.height)
        case .right, .rightMirrored:
            // A quarter clockwise: the stored top ends up on the right.
            CGAffineTransform(a: 0, b: -1, c: 1, d: 0, tx: 0, ty: page.height)
        case .left, .leftMirrored:
            // A quarter counterclockwise: the stored top ends up on the left.
            CGAffineTransform(a: 0, b: 1, c: -1, d: 0, tx: page.width, ty: 0)
        default: .identity
        }
        context.saveGState()
        context.concatenate(mirror.concatenating(turn))
        context.interpolationQuality = .high
        context.draw(pageImage.image, in: CGRect(origin: .zero, size: stored))
        context.restoreGState()
    }

    /// True for the orientations that show the stored picture turned a quarter (EXIF 5 to 8).
    private static func isTurnedAQuarter(_ orientation: CGImagePropertyOrientation) -> Bool {
        switch orientation {
        case .left, .leftMirrored, .right, .rightMirrored: true
        default: false
        }
    }
}

extension ViewerModel {
    /// Inserts one page per image file after the current page, in the order chosen, as one
    /// undo step. Files that are not images are named in an alert; the rest still go in.
    func insertPages(fromImages urls: [URL]) {
        insertPages(fromImageData: urls.map(\.namedContents))
    }

    /// Inserts one page per image after the current page, in order, as one undo step. Shared by
    /// the file picker and the photo picker; `name` identifies an image that cannot be read.
    func insertPages(fromImageData images: [(name: String, data: Data)]) {
        var readable: [NewPages.PageImage] = []
        var unreadable: [String] = []
        // Keep the order of the images; ones ImageIO cannot read are reported by name.
        for image in images {
            if let pageImage = NewPages.pageImage(from: image.data) {
                readable.append(pageImage)
            } else {
                unreadable.append(image.name)
            }
        }
        if !unreadable.isEmpty {
            editFailure = String(localized: "These files could not be read as images: \(unreadable.joined(separator: ", "))")
        }
        guard !readable.isEmpty else { return }
        guard let made = NewPages.pages(from: readable) else {
            editFailure = String(localized: "The pages could not be made from the images.")
            return
        }
        document.keepAlive(made.holder)
        insertAfterCurrentPage(made.pages, actionName: String(localized: "Insert Pages from Images"))
    }

    /// The size a new blank page gets in a gap: that of the page before it as it is shown (so a
    /// turned landscape page gives a landscape page), of the first page when it goes before that,
    /// or A4 in an empty document.
    private func blankPageSize(inGap gap: Int) -> CGSize {
        guard pageCount > 0, let page = document.page(at: max(gap - 1, 0)) else { return NewPages.a4 }
        return PageRedraw.shownSize(of: page)
    }

    /// Inserts a blank page after the current page, as one undo step.
    func insertBlankPage() {
        insertBlankPage(inGap: pageCount == 0 ? 0 : currentPageIndex + 1)
    }

    /// Inserts a blank page into a gap between pages (the index it will have), as one undo step.
    func insertBlankPage(inGap gap: Int) {
        guard let made = NewPages.blankPages(count: 1, size: blankPageSize(inGap: gap)) else {
            editFailure = String(localized: "The blank page could not be made.")
            return
        }
        document.keepAlive(made.holder)
        insert(made.pages, inGap: gap, actionName: String(localized: "Insert Blank Page"))
    }

    /// Opens the file picker of Insert from File for a gap between pages.
    func chooseFilesToInsert(inGap gap: Int) {
        gapForChosenFiles = gap
        isChoosingFilesToInsert = true
    }

    /// Inserts the chosen files, PDFs and images alike, into the gap their picker was opened for.
    func insertPages(fromFiles urls: [URL]) {
        insertPages(fromFileContents: urls.map(\.namedContents), inGap: gapForChosenFiles)
    }

    /// Inserts what was copied (files, PDF pages or images) into a gap between pages.
    func insertPagesFromClipboard(_ clipboard: ClipboardPages = ClipboardPages(), inGap gap: Int) {
        let contents = clipboard.contents()
        // The clipboard may have changed since the menu opened.
        guard !contents.isEmpty else {
            editFailure = String(localized: "The clipboard has no PDF or image to insert.")
            return
        }
        insertPages(fromFileContents: contents, inGap: gap)
    }

    /// Inserts every page of each PDF and one page per image, in order, as one undo step. What
    /// is neither (or a PDF that needs a password) is named in an alert; the rest still go in.
    func insertPages(fromFileContents files: [(name: String, data: Data)], inGap gap: Int) {
        var pages: [PDFPage] = []
        var unreadable: [String] = []
        for file in files {
            // PDFs first: ImageIO would also open a PDF, as a picture of its first page alone.
            if let source = PDFDocument(contents: file.data) {
                if source.isLocked { unreadable.append(file.name) } else { pages += source.pageCopies }
            } else if let image = NewPages.pageImage(from: file.data), let made = NewPages.pages(from: [image]) {
                document.keepAlive(made.holder)
                pages += made.pages
            } else {
                unreadable.append(file.name)
            }
        }
        if !unreadable.isEmpty {
            editFailure = String(localized: "These files could not be read as PDFs or images: \(unreadable.joined(separator: ", "))")
        }
        insert(pages, inGap: gap, actionName: String(localized: "Insert Pages"))
    }
}

/// What was copied that can become pages: PDF and image files, PDF data or images.
struct ClipboardPages {
    /// The kinds read, best first: an item often offers the same picture in several of them, and
    /// the compressed original keeps the document small.
    private static let types: [UTType] = [.pdf, .heic, .jpeg, .png, .tiff]

    #if os(macOS)
    var pasteboard = NSPasteboard.general

    private static var fileOptions: [NSPasteboard.ReadingOptionKey: Any] {
        [.urlReadingFileURLsOnly: true,
         .urlReadingContentsConformToTypes: [UTType.pdf.identifier, UTType.image.identifier]]
    }
    private static let pasteboardTypes = types.map { NSPasteboard.PasteboardType($0.identifier) }

    /// Whether there is anything to insert, asked without reading it.
    var hasPages: Bool {
        pasteboard.canReadObject(forClasses: [NSURL.self], options: Self.fileOptions)
            || pasteboard.availableType(from: Self.pasteboardTypes) != nil
    }

    /// The files copied, in order.
    var fileURLs: [URL] {
        pasteboard.readObjects(forClasses: [NSURL.self], options: Self.fileOptions) as? [URL] ?? []
    }

    /// The name and bytes of each thing copied, in order.
    func contents() -> [(name: String, data: Data)] {
        // Files first: the Finder also puts a file's icon on the clipboard, as an image.
        let files = fileURLs
        guard files.isEmpty else {
            return files.map { ($0.lastPathComponent, (try? Data(contentsOf: $0)) ?? Data()) }
        }
        return (pasteboard.pasteboardItems ?? []).compactMap { item in
            item.availableType(from: Self.pasteboardTypes).flatMap(item.data(forType:))
        }.map { (String(localized: "Clipboard"), $0) }
    }
    #else
    var pasteboard = UIPasteboard.general

    /// Whether there is anything to insert, asked without reading it, so iOS does not ask the
    /// person to allow pasting yet.
    var hasPages: Bool { pasteboard.contains(pasteboardTypes: Self.types.map(\.identifier)) }

    /// The name and bytes of each thing copied, in order.
    func contents() -> [(name: String, data: Data)] {
        (0..<pasteboard.numberOfItems).compactMap { index in
            Self.types.lazy.compactMap {
                pasteboard.data(forPasteboardType: $0.identifier, inItemSet: IndexSet(integer: index))?.first
            }.first
        }.map { (String(localized: "Clipboard"), $0) }
    }
    #endif
}
