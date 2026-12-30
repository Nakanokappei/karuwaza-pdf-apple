import ImageIO
import PDFKit
import UniformTypeIdentifiers
import XCTest
@testable import KaruwazaPDF

/// Insert Pages from Images and Insert Blank Page: the new pages, their undo, and the saved file.
@MainActor
final class NewPagesTests: XCTestCase {
    /// An image file drawn here: the left half black, the right half white, saved as `type`
    /// with an EXIF orientation.
    private func imageData(width: Int, height: Int, type: UTType = .png,
                           orientation: CGImagePropertyOrientation = .up) -> Data {
        let bitmap = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                               space: CGColorSpace(name: CGColorSpace.sRGB)!,
                               bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)!
        bitmap.setFillColor(CGColor(gray: 1, alpha: 1))
        bitmap.fill(CGRect(x: 0, y: 0, width: width, height: height))
        bitmap.setFillColor(CGColor(gray: 0, alpha: 1))
        bitmap.fill(CGRect(x: 0, y: 0, width: width / 2, height: height))
        let data = NSMutableData()
        let destination = CGImageDestinationCreateWithData(data as CFMutableData, type.identifier as CFString, 1, nil)!
        CGImageDestinationAddImage(destination, bitmap.makeImage()!,
                                   [kCGImagePropertyOrientation: orientation.rawValue] as CFDictionary)
        CGImageDestinationFinalize(destination)
        return data as Data
    }

    /// Width over height of a page as it is shown.
    private func aspect(_ page: PDFPage) -> CGFloat {
        let box = page.bounds(for: .cropBox)
        return box.width / box.height
    }

    /// Images become pages in the order given, each with its image's proportions and no text,
    /// so Recognize Text takes them as they are. One Undo removes them all, and the saved file
    /// keeps them. A file that is not an image is reported and the others still go in.
    func testImagesBecomePagesThatNeedRecognition() {
        let (model, undoManager) = Fixtures.model(for: PDFDocument(), mode: .organizing)
        let wide = imageData(width: 300, height: 150)
        let tall = imageData(width: 100, height: 200, type: .jpeg)

        Fixtures.asOneStep(undoManager) {
            model.insertPages(fromImageData: [("wide.png", wide), ("notes.txt", Data("text".utf8)), ("tall.jpg", tall)])
        }
        XCTAssertEqual(model.document.pageCount, 2)
        XCTAssertNotNil(model.editFailure, "the file that is not an image is reported")
        XCTAssertEqual(aspect(model.document.page(at: 0)!), 2, accuracy: 0.01, "the first image comes first")
        XCTAssertEqual(aspect(model.document.page(at: 1)!), 0.5, accuracy: 0.01)
        XCTAssertEqual(model.pagesToRecognize(in: .allPages).count, 2, "pages made from images have no text")

        undoManager.undo()
        XCTAssertEqual(model.document.pageCount, 0, "one Undo removes every page the images made")
        undoManager.redo()

        let saved = PDFDocument(data: model.document.dataRepresentation()!)!
        XCTAssertEqual(saved.pageCount, 2)
        XCTAssertEqual(aspect(saved.page(at: 1)!), 0.5, accuracy: 0.01)
        XCTAssertTrue(TextRecognition.needsRecognition(saved.page(at: 0)!), "the saved pages still need recognition")
    }

    /// A page made from an image larger than a Letter sheet keeps its whole size when Recognize
    /// Text gives it a text layer, so nothing at its edges is cut off.
    func testRecognizedImagePageKeepsItsSize() {
        let (model, undoManager) = Fixtures.model(for: PDFDocument(), mode: .organizing)
        // An A4 scan at 150 dpi: taller than a Letter sheet.
        let scan = imageData(width: 1240, height: 1754)
        Fixtures.asOneStep(undoManager) { model.insertPages(fromImageData: [("scan.png", scan)]) }
        let before = model.document.page(at: 0)!.bounds(for: .mediaBox).size

        model.choose(.editing)
        let line = RecognizedLine(text: "Scan", normalizedBox: CGRect(x: 0.1, y: 0.4, width: 0.6, height: 0.1))
        Fixtures.asOneStep(undoManager) {
            model.finishTextRecognition(with: [(model.document.page(at: 0)!, [line])], wasCancelled: false)
        }
        let saved = PDFDocument(data: model.document.dataRepresentation()!)!
        XCTAssertFalse(TextRecognition.needsRecognition(saved.page(at: 0)!), "the page now has text")
        XCTAssertEqual(saved.page(at: 0)!.bounds(for: .mediaBox).size, before)
        XCTAssertEqual(saved.page(at: 0)!.bounds(for: .cropBox).size, before)
    }

    /// How the first image of the first page is compressed in the saved file, such as "DCTDecode"
    /// for a JPEG.
    private func savedImageFilter(_ document: PDFDocument) -> String? {
        let saved = CGPDFDocument(CGDataProvider(data: document.dataRepresentation()! as CFData)!)!
        var resources: CGPDFDictionaryRef?, xObjects: CGPDFDictionaryRef?
        guard CGPDFDictionaryGetDictionary(saved.page(at: 1)!.dictionary!, "Resources", &resources),
              CGPDFDictionaryGetDictionary(resources!, "XObject", &xObjects) else { return nil }
        var filter: String?
        CGPDFDictionaryApplyBlock(xObjects!, { _, object, _ in
            var stream: CGPDFStreamRef?
            var name: UnsafePointer<CChar>?
            if CGPDFObjectGetValue(object, .stream, &stream), let dictionary = CGPDFStreamGetDictionary(stream!),
               CGPDFDictionaryGetName(dictionary, "Filter", &name) {
                filter = String(cString: name!)
            }
            return filter == nil
        }, nil)
        return filter
    }

    /// Photos are stored as JPEG, so a page costs about what the photo does: a JPEG keeps its
    /// own bytes and a HEIC is turned into a JPEG. A PNG, as a scan often is, stays lossless.
    func testPhotosAreStoredAsJPEGAndScansStayLossless() {
        for (type, isPhoto) in [(UTType.jpeg, true), (UTType.heic, true), (UTType.png, false)] {
            let (model, undoManager) = Fixtures.model(for: PDFDocument(), mode: .organizing)
            let image = imageData(width: 400, height: 300, type: type)
            Fixtures.asOneStep(undoManager) { model.insertPages(fromImageData: [("image", image)]) }
            XCTAssertEqual(savedImageFilter(model.document) == "DCTDecode", isPhoto, "\(type.identifier)")
        }
    }

    /// A photo stored sideways with an EXIF orientation comes out upright: the page is portrait
    /// and the side that is on top in the photo is on top of the page.
    func testPhotoOrientationIsApplied() {
        let (model, undoManager) = Fixtures.model(for: PDFDocument(), mode: .organizing)
        // Stored landscape, shown turned a quarter clockwise: the stored left (black) half goes on top.
        let photo = imageData(width: 300, height: 200, type: .jpeg, orientation: .right)
        Fixtures.asOneStep(undoManager) { model.insertPages(fromImageData: [("photo.jpg", photo)]) }
        let page = model.document.page(at: 0)!
        XCTAssertLessThan(aspect(page), 1, "the page is portrait")

        let box = page.bounds(for: .mediaBox)
        let width = Int(box.width), height = Int(box.height)
        let bitmap = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width,
                               space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.none.rawValue)!
        page.draw(with: .mediaBox, to: bitmap)
        let pixels = bitmap.data!.assumingMemoryBound(to: UInt8.self)
        // Rows in memory run from the top of the page down.
        let brightness = { (row: Int) in (0..<width).reduce(0) { $0 + Int(pixels[row * bitmap.bytesPerRow + $1]) } }
        XCTAssertLessThan(brightness(height / 4), brightness(height * 3 / 4), "the top of the page is the dark side")
    }

    /// Insert Blank Page puts a page of the current page's size after it, with nothing on it;
    /// Undo takes it out again. An empty document gets a portrait A4-shaped page.
    func testBlankPage() {
        let document = Fixtures.document(pages: [{ Fixtures.drawText("one", in: $0) },
                                                 { Fixtures.drawText("two", in: $0) }])
        let (model, undoManager) = Fixtures.model(for: document, mode: .organizing)
        let original = (0..<2).map { document.page(at: $0)! }

        Fixtures.asOneStep(undoManager) { model.insertBlankPage() }
        XCTAssertEqual(document.pageCount, 3)
        XCTAssertTrue(document.page(at: 0) === original[0] && document.page(at: 2) === original[1],
                      "the blank page goes after the current page")
        XCTAssertEqual(document.page(at: 1)!.bounds(for: .cropBox).size, original[0].bounds(for: .cropBox).size)
        XCTAssertTrue(TextRecognition.needsRecognition(document.page(at: 1)!), "the new page is blank")
        undoManager.undo()
        XCTAssertEqual(document.pageCount, 2)

        let (empty, emptyUndoManager) = Fixtures.model(for: PDFDocument(), mode: .organizing)
        Fixtures.asOneStep(emptyUndoManager) { empty.insertBlankPage() }
        XCTAssertEqual(empty.document.pageCount, 1)
        XCTAssertLessThan(aspect(empty.document.page(at: 0)!), 1, "a new document's blank page is portrait")
    }
}
