import ImageIO
import PDFKit
import UniformTypeIdentifiers
import XCTest
@testable import KaruwazaPDF

/// Add Signature: the kept picture, and the signature placed on a page.
@MainActor
final class SignatureTests: XCTestCase {
    /// A page large enough for a signature placed anywhere in these tests.
    private static let pageBox = CGRect(x: 0, y: 0, width: 400, height: 400)

    /// A 300×100 picture: a thick blue stroke along the middle, transparent elsewhere.
    private func signatureImage() throws -> CGImage {
        let context = try XCTUnwrap(CGContext(data: nil, width: 300, height: 100, bitsPerComponent: 8, bytesPerRow: 0,
                                              space: CGColorSpaceCreateDeviceRGB(),
                                              bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        context.setFillColor(CGColor(red: 0, green: 0, blue: 1, alpha: 1))
        context.fill(CGRect(x: 0, y: 40, width: 300, height: 20))
        return try XCTUnwrap(context.makeImage())
    }

    /// The signature lands where it was put, at most 180×72 and in proportion, as one undo step;
    /// saved and reopened it is still a signature with the same bounds and its picture shows.
    func testPlacedSignatureSurvivesSavingAndUndoRemovesIt() throws {
        let document = Fixtures.document(pages: [{ _ in }], mediaBox: Self.pageBox)
        let page = try XCTUnwrap(document.page(at: 0))
        let (model, undoManager) = Fixtures.model(for: document, mode: .viewing)
        let image = try signatureImage()

        Fixtures.asOneStep(undoManager) { model.placePicture(.signature(image), on: page, centeredAt: CGPoint(x: 200, y: 300)) }
        let placed = try XCTUnwrap(page.annotations.first)
        // 300×100 fits 180×72 at 0.6: 180×60, centered on (200, 300).
        XCTAssertEqual(placed.bounds, CGRect(x: 110, y: 270, width: 180, height: 60))
        XCTAssertTrue(FillInPicture.Kind(of: placed) == .signature)
        XCTAssertTrue(model.selectedAnnotation?.annotation === placed, "the new signature is selected to move it")
        XCTAssertEqual(model.annotationTool, .selectAnnotation)
        XCTAssertEqual(undoManager.undoActionName, String(localized: "Add Signature"))

        // Read the saved file back: a Stamp at the same place, still marked, and drawn in blue.
        let saved = try XCTUnwrap(document.dataRepresentation().flatMap(PDFDocument.init(data:)))
        let savedPage = try XCTUnwrap(saved.page(at: 0))
        let savedStamp = try XCTUnwrap(savedPage.annotations.first)
        XCTAssertEqual(savedStamp.type, "Stamp")
        XCTAssertEqual(savedStamp.bounds, placed.bounds)
        XCTAssertTrue(FillInPicture.Kind(of: savedStamp) == .signature, "the file remembers it is a signature")
        XCTAssertTrue(ViewerModel.canResize(savedStamp), "a reopened signature can still be moved and resized")
        let ink = try Fixtures.color(of: savedPage, at: CGPoint(x: 200, y: 300))
        XCTAssertGreaterThan(ink.blueComponent, 0.9, "the stroke is drawn from the saved appearance")
        XCTAssertLessThan(ink.redComponent, 0.1)
        let paper = try Fixtures.color(of: savedPage, at: CGPoint(x: 200, y: 280))
        XCTAssertLessThan(paper.alphaComponent, 0.1, "around the stroke the picture is transparent")

        undoManager.undo()
        XCTAssertTrue(page.annotations.isEmpty, "Undo takes the signature off the page")
        XCTAssertNil(model.selectedAnnotation)
    }

    /// From a photo of a signature on unevenly lit paper: only its ink is left, cropped, in the color of the pen,
    /// and nothing of where the photo was taken. It is kept and placed like a drawn one.
    func testSignatureFromAPhoto() throws {
        let space = try XCTUnwrap(CGColorSpace(name: CGColorSpace.sRGB))
        let context = try XCTUnwrap(CGContext(data: nil, width: 900, height: 600, bitsPerComponent: 8, bytesPerRow: 0,
                                              space: space, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        context.setFillColor(CGColor(srgbRed: 0.95, green: 0.94, blue: 0.9, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: 900, height: 600))
        // A frame stands for the strokes: 400 by 100 pixels, 10 wide.
        context.setStrokeColor(CGColor(srgbRed: 0.1, green: 0.2, blue: 0.7, alpha: 1))
        context.setLineWidth(10)
        context.stroke(CGRect(x: 305, y: 205, width: 390, height: 90))
        context.setBlendMode(.multiply)
        let shade = try XCTUnwrap(CGGradient(colorsSpace: CGColorSpaceCreateDeviceGray(),
                                             colors: [CGColor(gray: 1, alpha: 1), CGColor(gray: 0.6, alpha: 1)] as CFArray, locations: nil))
        context.drawLinearGradient(shade, start: .zero, end: CGPoint(x: 900, y: 0), options: [])
        let photo = NSMutableData()
        let destination = try XCTUnwrap(CGImageDestinationCreateWithData(photo, UTType.jpeg.identifier as CFString, 1, nil))
        CGImageDestinationAddImage(destination, try XCTUnwrap(context.makeImage()), [
            kCGImagePropertyGPSDictionary: [kCGImagePropertyGPSLatitude: 12.5, kCGImagePropertyGPSLatitudeRef: "N"],
        ] as CFDictionary)
        XCTAssertTrue(CGImageDestinationFinalize(destination))

        let signature = try DarkParts.signature(in: photo as Data)
        XCTAssertEqual(Double(signature.width), 400, accuracy: 4)
        XCTAssertEqual(Double(signature.height), 100, accuracy: 4)

        let folder = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: folder) }
        let store = SignatureStore(fileURL: folder.appending(path: "Signature.png"))
        try store.save(signature)
        let kept = try XCTUnwrap(store.load())
        // Read from a bitmap in sRGB, as colorAt answers in the color space of its own choice.
        let bitmap = try XCTUnwrap(CGContext(data: nil, width: kept.width, height: kept.height, bitsPerComponent: 8, bytesPerRow: kept.width * 4,
                                             space: space, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        bitmap.draw(kept, in: CGRect(x: 0, y: 0, width: kept.width, height: kept.height))
        let pixels = try XCTUnwrap(bitmap.data).assumingMemoryBound(to: UInt8.self)
        func value(_ x: Int, _ channel: Int) -> Double { Double(pixels[(kept.height / 2 * kept.width + x) * 4 + channel]) / 255 }
        for x in [5, kept.width - 6] {
            XCTAssertGreaterThan(value(x, 3), 0.95)
            XCTAssertEqual(value(x, 0), 0.1, accuracy: 0.08)
            XCTAssertEqual(value(x, 1), 0.2, accuracy: 0.08)
            XCTAssertEqual(value(x, 2), 0.7, accuracy: 0.1)
        }
        XCTAssertEqual(value(kept.width / 2, 3), 0, accuracy: 0.02, "the paper is gone")
        let source = try XCTUnwrap(CGImageSourceCreateWithURL(store.fileURL as CFURL, nil))
        XCTAssertNil((CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any])?[kCGImagePropertyGPSDictionary])

        let document = Fixtures.document(pages: [{ _ in }], mediaBox: Self.pageBox), page = try XCTUnwrap(document.page(at: 0))
        let (model, undoManager) = Fixtures.model(for: document, mode: .viewing)
        Fixtures.asOneStep(undoManager) { model.placePicture(.signature(kept), on: page, centeredAt: CGPoint(x: 200, y: 200)) }
        let saved = try XCTUnwrap(document.dataRepresentation().flatMap { PDFDocument(data: $0) })
        let placed = try XCTUnwrap(saved.page(at: 0)?.annotations.first)
        XCTAssertTrue(FillInPicture.Kind(of: placed) == .signature)
        XCTAssertEqual(placed.bounds.width, 180, accuracy: 0.5)
        XCTAssertEqual(placed.bounds.height, 45, accuracy: 2)
    }

    /// A Stamp that notes each change of `shouldDisplay` and whether it was on a page then.
    private final class RecordingStamp: PDFAnnotation {
        var displayChanges: [(shown: Bool, onPage: Bool)] = []
        override var shouldDisplay: Bool {
            didSet { displayChanges.append((shouldDisplay, page != nil)) }
        }
    }

    /// iOS PDFKit leaves a removed Stamp's picture on the screen unless the stamp is hidden while
    /// still on the page (see AnnotationEdit.removeFromPage). Deleting, undoing and redoing a
    /// signature hides it on the page and shows it again off the page, so it comes back visible
    /// and is saved without the hidden flag. A stamp the file hides stays hidden.
    func testRemovedStampIsHiddenOnThePageAndComesBackVisible() throws {
        let document = Fixtures.document(pages: [{ _ in }], mediaBox: Self.pageBox)
        let page = try XCTUnwrap(document.page(at: 0))
        let (model, undoManager) = Fixtures.model(for: document, mode: .reviewing)
        let stamp = RecordingStamp(bounds: CGRect(x: 100, y: 100, width: 120, height: 40), forType: .stamp,
                                   withProperties: nil)
        page.addAnnotation(stamp)

        Fixtures.asOneStep(undoManager) { model.deleteComment(stamp) }
        XCTAssertTrue(page.annotations.isEmpty)
        XCTAssertEqual(stamp.displayChanges.map(\.shown), [false, true])
        XCTAssertEqual(stamp.displayChanges.map(\.onPage), [true, false],
                       "hidden while on the page, shown again once off it")

        undoManager.undo()
        XCTAssertTrue(page.annotations.contains { $0 === stamp })
        XCTAssertTrue(stamp.shouldDisplay, "Undo puts back a visible stamp")
        undoManager.redo()
        XCTAssertTrue(page.annotations.isEmpty)
        undoManager.undo()
        let saved = try XCTUnwrap(document.dataRepresentation().flatMap(PDFDocument.init(data:)))
        let savedStamp = try XCTUnwrap(saved.page(at: 0)?.annotations.first { $0.type == "Stamp" })
        XCTAssertTrue(savedStamp.shouldDisplay, "the saved stamp has no hidden flag")

        // A stamp hidden by the file is left alone and is still hidden when put back.
        stamp.shouldDisplay = false
        stamp.displayChanges = []
        Fixtures.asOneStep(undoManager) { model.deleteComment(stamp) }
        undoManager.undo()
        XCTAssertTrue(stamp.displayChanges.isEmpty)
        XCTAssertFalse(stamp.shouldDisplay)
    }

    /// On a page whose box does not start at (0, 0), the picture is still drawn over its
    /// bounds, before and after saving: PDFKit draws annotations measured from the box's corner.
    func testSignatureOnAPageWhoseBoxIsShifted() throws {
        let shifted = CGRect(x: -12, y: 12, width: 400, height: 400)
        let document = Fixtures.document(pages: [{ _ in }], mediaBox: shifted)
        let page = try XCTUnwrap(document.page(at: 0))
        XCTAssertEqual(page.bounds(for: .mediaBox).origin, shifted.origin)
        let (model, undoManager) = Fixtures.model(for: document, mode: .viewing)
        let image = try signatureImage()
        var placed: PDFAnnotation?
        Fixtures.asOneStep(undoManager) { placed = model.placePicture(.signature(image), on: page, centeredAt: CGPoint(x: 150, y: 200)) }
        let bounds = try XCTUnwrap(placed).bounds
        // The stroke runs along the middle of the bounds; the page is drawn from its box's corner.
        let middle = CGPoint(x: bounds.midX, y: bounds.midY)
        let live = try Fixtures.color(of: page, at: CGPoint(x: middle.x - shifted.minX, y: middle.y - shifted.minY))
        XCTAssertGreaterThan(live.blueComponent, 0.9, "the stroke is in the middle of its bounds")

        let saved = try XCTUnwrap(document.dataRepresentation().flatMap(PDFDocument.init(data:)))
        let savedPage = try XCTUnwrap(saved.page(at: 0))
        let savedBounds = try XCTUnwrap(savedPage.annotations.first).bounds
        let savedBox = savedPage.bounds(for: .mediaBox)
        let ink = try Fixtures.color(of: savedPage, at: CGPoint(x: savedBounds.midX - savedBox.minX, y: savedBounds.midY - savedBox.minY))
        XCTAssertGreaterThan(ink.blueComponent, 0.9, "the saved appearance is over the saved bounds")
    }

    /// On a page turned any way, the signature is upright and at its usual size as the page is
    /// shown, before and after saving, and Undo and Redo take it away and bring it back.
    func testSignatureIsUprightOnATurnedPage() throws {
        // Blue, with a red lower left quarter that tells every way of lying from the upright one.
        let context = try XCTUnwrap(CGContext(data: nil, width: 300, height: 100, bitsPerComponent: 8, bytesPerRow: 0,
                                              space: CGColorSpaceCreateDeviceRGB(),
                                              bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        context.setFillColor(CGColor(red: 0, green: 0, blue: 1, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: 300, height: 100))
        context.setFillColor(CGColor(red: 1, green: 0, blue: 0, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: 150, height: 50))
        let image = try XCTUnwrap(context.makeImage())

        for rotation in [0, 90, 180, 270] {
            // Taller than wide and with its box off the origin, so mixed-up sides would show.
            let document = Fixtures.document(pages: [{ _ in }], mediaBox: CGRect(x: -12, y: 12, width: 300, height: 400))
            let page = try XCTUnwrap(document.page(at: 0))
            page.rotation = rotation
            let (model, undoManager) = Fixtures.model(for: document, mode: .viewing)
            Fixtures.asOneStep(undoManager) { model.placePicture(.signature(image), on: page, centeredAt: CGPoint(x: 130, y: 220)) }
            try assertUpright(on: page, "turned \(rotation)")

            undoManager.undo()
            XCTAssertTrue(page.annotations.isEmpty)
            undoManager.redo()
            try assertUpright(on: page, "turned \(rotation), redone")

            let saved = try XCTUnwrap(document.dataRepresentation().flatMap(PDFDocument.init(data:)))
            let savedPage = try XCTUnwrap(saved.page(at: 0))
            XCTAssertEqual(savedPage.rotation, rotation)
            try assertUpright(on: savedPage, "turned \(rotation), saved")
        }
    }

    /// Looks at the page as it is shown for the picture of the test above: 180 by 60 points, red
    /// in its lower left quarter and blue in the other three.
    private func assertUpright(on page: PDFPage, _ message: String) throws {
        let bounds = try XCTUnwrap(page.annotations.first, message).bounds
        let shown = bounds.applying(PageRedraw.shownSpace(of: page).inverted())
        XCTAssertEqual(shown.width, 180, accuracy: 0.5, message)
        XCTAssertEqual(shown.height, 60, accuracy: 0.5, message)

        let size = PageRedraw.shownSize(of: page)
        let picture = page.thumbnail(of: size, for: .cropBox)
        let bitmap = try XCTUnwrap(picture.tiffRepresentation.flatMap(NSBitmapImageRep.init(data:)))
        let scale = CGFloat(bitmap.pixelsWide) / size.width
        for (x, y, isRed) in [(0.25, 0.25, true), (0.75, 0.25, false), (0.25, 0.75, false), (0.75, 0.75, false)] {
            // The bitmap is measured from its top.
            let point = CGPoint(x: shown.minX + shown.width * x, y: size.height - (shown.minY + shown.height * y))
            let color = try XCTUnwrap(bitmap.colorAt(x: Int(point.x * scale), y: Int(point.y * scale)), message)
            XCTAssertEqual(color.redComponent, isRed ? 1 : 0, accuracy: 0.2, "\(message), at \(x), \(y)")
            XCTAssertEqual(color.blueComponent, isRed ? 0 : 1, accuracy: 0.2, "\(message), at \(x), \(y)")
        }
    }

    /// Change Color shows in the signature itself, not only in the annotation's color: every stroke
    /// takes the color, stays where it was and see-through around, on a page turned any way, placed
    /// now or read from a file, and after resizing. It is one undo step, and it stays a signature.
    func testChangingTheColorRecolorsTheSignature() throws {
        // Ink only in the lower left quarter, which tells every way of lying from the upright one.
        let context = try XCTUnwrap(CGContext(data: nil, width: 300, height: 100, bitsPerComponent: 8, bytesPerRow: 0,
                                              space: CGColorSpaceCreateDeviceRGB(),
                                              bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        context.setFillColor(CGColor(gray: 0, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: 150, height: 50))
        let image = try XCTUnwrap(context.makeImage())
        // The colors marks show, looked at the same way.
        let black = try markColor(.black), redInk = try markColor(.red), blueInk = try markColor(.blue)
        XCTAssertGreaterThan(redInk.redComponent - redInk.blueComponent, 0.5)
        XCTAssertGreaterThan(blueInk.blueComponent - blueInk.redComponent, 0.5)

        for rotation in [0, 90, 180, 270] {
            let document = Fixtures.document(pages: [{ _ in }], mediaBox: CGRect(x: -12, y: 12, width: 300, height: 400))
            let page = try XCTUnwrap(document.page(at: 0))
            page.rotation = rotation
            // Cropped as well, so that a place measured from the wrong box would show.
            page.setBounds(CGRect(x: 0, y: 30, width: 280, height: 370), for: .cropBox)
            let (model, undoManager) = Fixtures.model(for: document, mode: .viewing)
            Fixtures.asOneStep(undoManager) { model.placePicture(.signature(image), on: page, centeredAt: CGPoint(x: 130, y: 220)) }
            let placed = try XCTUnwrap(page.annotations.first)
            placed.contents = "A comment"
            try assertInk(black, on: page, "turned \(rotation), placed")

            Fixtures.asOneStep(undoManager) { model.setColor(.red, of: placed) }
            XCTAssertEqual(page.annotations.count, 1)
            let red = try XCTUnwrap(page.annotations.first)
            XCTAssertEqual(red.bounds, placed.bounds)
            XCTAssertEqual(red.contents, "A comment")
            XCTAssertTrue(FillInPicture.Kind(of: red) == .signature)
            XCTAssertTrue(model.selectedAnnotation?.annotation === red, "it stays selected")
            XCTAssertEqual(undoManager.undoActionName, String(localized: "Change Color"))
            try assertInk(redInk, on: page, "turned \(rotation), red")

            undoManager.undo()
            try assertInk(black, on: page, "turned \(rotation), undone")
            undoManager.redo()
            try assertInk(redInk, on: page, "turned \(rotation), redone")

            // Read back from the file, enlarged, and recolored there.
            let saved = try XCTUnwrap(document.dataRepresentation().flatMap(PDFDocument.init(data:)))
            let savedPage = try XCTUnwrap(saved.page(at: 0))
            try assertInk(redInk, on: savedPage, "turned \(rotation), saved")
            let (savedModel, savedUndo) = Fixtures.model(for: saved, mode: .viewing)
            let savedStamp = try XCTUnwrap(savedPage.annotations.first)
            let enlarged = CGRect(x: 15, y: 40, width: savedStamp.bounds.width * 1.4, height: savedStamp.bounds.height * 1.4)
            Fixtures.asOneStep(savedUndo) { savedModel.setBounds(enlarged, of: savedStamp) }
            Fixtures.asOneStep(savedUndo) { savedModel.setColor(.blue, of: savedStamp) }
            try assertInk(blueInk, on: savedPage, "turned \(rotation), reopened")
            let again = try XCTUnwrap(saved.dataRepresentation().flatMap(PDFDocument.init(data:)))
            let againPage = try XCTUnwrap(again.page(at: 0))
            let kept = try XCTUnwrap(againPage.annotations.first).bounds
            XCTAssertEqual(kept.minX, enlarged.minX, accuracy: 0.01)
            XCTAssertEqual(kept.minY, enlarged.minY, accuracy: 0.01)
            XCTAssertEqual(kept.width, enlarged.width, accuracy: 0.01)
            XCTAssertEqual(kept.height, enlarged.height, accuracy: 0.01)
            try assertInk(blueInk, on: againPage, "turned \(rotation), saved again")
        }
    }

    /// A stamp another app placed, and a seal, keep their picture: setting a stamp's color makes
    /// PDFKit draw a crossed box instead, which Undo does not take back.
    func testStampsThatCannotBeRecoloredKeepTheirPicture() throws {
        let document = Fixtures.document(pages: [{ _ in }], mediaBox: Self.pageBox)
        let page = try XCTUnwrap(document.page(at: 0))
        let (model, undoManager) = Fixtures.model(for: document, mode: .reviewing)
        let made = try XCTUnwrap(FillInStamp.make(size: CGSize(width: 100, height: 100),
                                                  marker: PDFAnnotationKey(rawValue: "/OtherApp"), value: "Stamp") {
            $0.setFillColor(CGColor(red: 0, green: 0, blue: 1, alpha: 1))
            $0.fill($1)
        })
        document.keepAlive(made.holder)
        made.annotation.bounds = CGRect(x: 100, y: 100, width: 100, height: 100)
        page.addAnnotation(made.annotation)
        XCTAssertFalse(ViewerModel.canRecolor(made.annotation))
        model.setColor(.red, of: made.annotation)
        XCTAssertGreaterThan(try Fixtures.color(of: page, at: CGPoint(x: 150, y: 120)).blueComponent, 0.9)
        XCTAssertFalse(undoManager.canUndo)

        page.removeAnnotation(made.annotation)
        let seal = try XCTUnwrap(FillInPicture.seal(Seal(text: "見本")))
        Fixtures.asOneStep(undoManager) { model.placePicture(seal, on: page, centeredAt: CGPoint(x: 200, y: 200)) }
        XCTAssertFalse(ViewerModel.canRecolor(try XCTUnwrap(page.annotations.first)))
    }

    /// The color a page shows where a stamp is filled with the color as a vector drawing, as marks are.
    private func markColor(_ color: AnnotationColor) throws -> PlatformColor {
        let document = Fixtures.document(pages: [{ _ in }], mediaBox: Self.pageBox)
        let page = try XCTUnwrap(document.page(at: 0))
        let bounds = CGRect(x: 100, y: 100, width: 200, height: 200)
        let made = try XCTUnwrap(FillInStamp.make(size: bounds.size, marker: PDFAnnotationKey(rawValue: "/Test"), value: "") {
            $0.setFillColor(color.color(standard: .black).cgColor)
            $0.fill($1)
        })
        document.keepAlive(made.holder)
        made.annotation.bounds = bounds
        page.addAnnotation(made.annotation)
        let bitmap = try XCTUnwrap(page.thumbnail(of: Self.pageBox.size, for: .cropBox).tiffRepresentation.flatMap(NSBitmapImageRep.init(data:)))
        return try XCTUnwrap(bitmap.colorAt(x: bitmap.pixelsWide / 2, y: bitmap.pixelsHigh / 2)?.usingColorSpace(.sRGB))
    }

    /// Looks at the page as it is shown for the picture of the recoloring test: ink of the color in the
    /// lower left quarter of the signature, and white paper in the other three.
    private func assertInk(_ ink: PlatformColor, on page: PDFPage, _ message: String) throws {
        let bounds = try XCTUnwrap(page.annotations.first, message).bounds
        let shown = bounds.applying(PageRedraw.shownSpace(of: page).inverted())
        let size = PageRedraw.shownSize(of: page)
        let bitmap = try XCTUnwrap(page.thumbnail(of: size, for: .cropBox).tiffRepresentation.flatMap(NSBitmapImageRep.init(data:)))
        let scale = CGFloat(bitmap.pixelsWide) / size.width
        for (x, y, isInk) in [(0.25, 0.25, true), (0.75, 0.25, false), (0.25, 0.75, false), (0.75, 0.75, false)] {
            // The bitmap is measured from its top.
            let point = CGPoint(x: shown.minX + shown.width * x, y: size.height - (shown.minY + shown.height * y))
            let seen = try XCTUnwrap(bitmap.colorAt(x: Int(point.x * scale), y: Int(point.y * scale))?.usingColorSpace(.sRGB), message)
            let wanted = isInk ? ink : PlatformColor(srgbRed: 1, green: 1, blue: 1, alpha: 1)
            XCTAssertEqual(seen.redComponent, wanted.redComponent, accuracy: 0.05, "\(message), red at \(x), \(y)")
            XCTAssertEqual(seen.greenComponent, wanted.greenComponent, accuracy: 0.05, "\(message), green at \(x), \(y)")
            XCTAssertEqual(seen.blueComponent, wanted.blueComponent, accuracy: 0.05, "\(message), blue at \(x), \(y)")
        }
    }

    /// A signature put at the page's corner is pushed back so all of it is on the page.
    func testSignatureStaysOnThePage() throws {
        let document = Fixtures.document(pages: [{ _ in }], mediaBox: Self.pageBox)
        let page = try XCTUnwrap(document.page(at: 0))
        let (model, undoManager) = Fixtures.model(for: document, mode: .viewing)
        let image = try signatureImage()
        var placed: PDFAnnotation?
        Fixtures.asOneStep(undoManager) { placed = model.placePicture(.signature(image), on: page, centeredAt: .zero) }
        let annotation = try XCTUnwrap(placed)
        XCTAssertEqual(annotation.bounds.origin, .zero)
        XCTAssertTrue(page.bounds(for: .cropBox).contains(annotation.bounds))
    }

    /// A resized signature, saved and reopened, keeps the new bounds and the picture fills them.
    func testResizedSignatureIsSavedStretched() throws {
        let document = Fixtures.document(pages: [{ _ in }], mediaBox: Self.pageBox)
        let page = try XCTUnwrap(document.page(at: 0))
        let (model, undoManager) = Fixtures.model(for: document, mode: .viewing)
        let image = try signatureImage()
        var placed: PDFAnnotation?
        Fixtures.asOneStep(undoManager) { placed = model.placePicture(.signature(image), on: page, centeredAt: CGPoint(x: 200, y: 300)) }
        let annotation = try XCTUnwrap(placed)
        Fixtures.asOneStep(undoManager) { model.setBounds(CGRect(x: 50, y: 100, width: 300, height: 100), of: annotation) }

        let saved = try XCTUnwrap(document.dataRepresentation().flatMap(PDFDocument.init(data:)))
        let savedPage = try XCTUnwrap(saved.page(at: 0))
        XCTAssertEqual(savedPage.annotations.first?.bounds, CGRect(x: 50, y: 100, width: 300, height: 100))
        XCTAssertGreaterThan(try Fixtures.color(of: savedPage, at: CGPoint(x: 340, y: 150)).blueComponent, 0.9,
                             "the stroke reaches the new right edge")
    }

    /// A document whose permissions forbid comments cannot take a signature, as PDFKit would
    /// silently refuse to add it; one that allows them can.
    func testSignatureNeedsPermissionToComment() throws {
        let open = Fixtures.document(pages: [{ _ in }], mediaBox: Self.pageBox)
        XCTAssertNotNil(Fixtures.model(for: open, mode: .viewing).0.fillInPlacement)

        let onlyReading = PDFAccessPermissions.allowsContentAccessibility.rawValue
            | PDFAccessPermissions.allowsHighQualityPrinting.rawValue
        let data = try XCTUnwrap(open.dataRepresentation(options: [PDFDocumentWriteOption.ownerPasswordOption: "owner",
                                                                    PDFDocumentWriteOption.accessPermissionsOption: onlyReading]))
        let restricted = try XCTUnwrap(PDFDocument(data: data))
        XCTAssertFalse(restricted.allowsCommenting)
        XCTAssertNil(Fixtures.model(for: restricted, mode: .viewing).0.fillInPlacement)
    }

    /// The kept PNG reads back with its size and its transparency; deleting forgets it.
    func testStoreKeepsTheSignatureWithItsTransparency() throws {
        let folder = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: folder) }
        let store = SignatureStore(fileURL: folder.appending(path: "Signature.png"))
        XCTAssertNil(store.load())

        try store.save(try signatureImage())
        let loaded = try XCTUnwrap(store.load())
        XCTAssertEqual(loaded.width, 300)
        XCTAssertEqual(loaded.height, 100)
        XCTAssertNotEqual(loaded.alphaInfo, .none)
        XCTAssertNotEqual(loaded.alphaInfo, .noneSkipLast)

        store.delete()
        XCTAssertNil(store.load())
    }

    /// The pad's picture is cropped to the strokes and transparent around them.
    func testPadPictureIsCroppedAndTransparent() throws {
        let pad = SignaturePad()
        XCTAssertNil(pad.image())
        for x in stride(from: 100, through: 200, by: 10) { pad.addPoint(CGPoint(x: x, y: 50)) }
        pad.endStroke()
        XCTAssertFalse(pad.isEmpty)
        let image = try XCTUnwrap(pad.image())
        // 100 points of stroke plus a margin each side, at three times the resolution.
        XCTAssertEqual(image.width, Int((100 + SignaturePad.lineWidth * 4) * 3), accuracy: 3)
        XCTAssertLessThan(image.height, 60, "the empty pad above and below is cropped off")
        XCTAssertNotEqual(image.alphaInfo, .none)

        pad.clear()
        XCTAssertTrue(pad.isEmpty)
        XCTAssertNil(pad.image())
    }
}
