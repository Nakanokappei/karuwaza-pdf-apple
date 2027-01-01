import ImageIO
import PDFKit
import UniformTypeIdentifiers
import XCTest
@testable import KaruwazaPDF

/// Stamps made from a picture (FacePicture.swift). The pictures are drawn here.
@MainActor
final class CustomStampTests: XCTestCase {
    /// A picture file of a shape: a frame with a bar in it, `frame` in a picture of `size`, y upward.
    private func file(size: CGSize, frame: CGRect, ink: CGColor = CGColor(srgbRed: 0.8, green: 0.1, blue: 0.15, alpha: 1),
                      paper: CGColor? = .white, shade: Bool = false, type: UTType = .png, properties: [CFString: Any] = [:]) throws -> Data {
        let space = try XCTUnwrap(CGColorSpace(name: CGColorSpace.sRGB))
        let context = try XCTUnwrap(CGContext(data: nil, width: Int(size.width), height: Int(size.height), bitsPerComponent: 8, bytesPerRow: 0,
                                              space: space, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        if let paper {
            context.setFillColor(paper)
            context.fill(CGRect(origin: .zero, size: size))
        }
        context.setStrokeColor(ink)
        context.setLineWidth(12)
        context.stroke(frame.insetBy(dx: 6, dy: 6))
        context.setFillColor(ink)
        context.fill(CGRect(x: frame.midX - 15, y: frame.minY + 30, width: 30, height: frame.height - 60))
        if shade {
            // As from a lamp at the left: the right is half as light.
            context.setBlendMode(.multiply)
            let colors = [CGColor(gray: 1, alpha: 1), CGColor(gray: 0.5, alpha: 1)] as CFArray
            let gradient = try XCTUnwrap(CGGradient(colorsSpace: CGColorSpaceCreateDeviceGray(), colors: colors, locations: nil))
            context.drawLinearGradient(gradient, start: .zero, end: CGPoint(x: size.width, y: 0), options: [])
        }
        let data = NSMutableData()
        let destination = try XCTUnwrap(CGImageDestinationCreateWithData(data, type.identifier as CFString, 1, nil))
        CGImageDestinationAddImage(destination, try XCTUnwrap(context.makeImage()), properties as CFDictionary)
        XCTAssertTrue(CGImageDestinationFinalize(destination))
        return data as Data
    }

    private func custom(_ face: FacePicture, size: Double = 21) -> Seal {
        var seal = Seal()
        seal.shape = .custom
        seal.facePicture = face
        seal.size = size
        return seal
    }

    /// How much of the face is covered at a place, from the top left, 0 to 1.
    private func covered(_ seal: Seal, _ x: Double, _ y: Double) throws -> Double {
        let face = try XCTUnwrap(seal.face())
        return Double(face.covered[Int(y * Double(face.side)) * face.side + Int(x * Double(face.side))]) / 255
    }

    /// Whatever its ink and its ground are, the margins go and the dark parts become the face.
    func testDarkPartsBecomeTheFace() throws {
        let size = CGSize(width: 600, height: 500), frame = CGRect(x: 250, y: 100, width: 300, height: 300)
        let pictures: [(String, Data)] = [
            ("red", try file(size: size, frame: frame)),
            ("blue", try file(size: size, frame: frame, ink: CGColor(srgbRed: 0.1, green: 0.25, blue: 0.6, alpha: 1))),
            ("black on nothing", try file(size: size, frame: frame, ink: .black, paper: nil)),
            ("on gray paper", try file(size: size, frame: frame, paper: CGColor(srgbRed: 0.8, green: 0.78, blue: 0.7, alpha: 1))),
            ("unevenly lit", try file(size: size, frame: frame, shade: true, type: .jpeg)),
        ]
        for (name, picture) in pictures {
            let face = try FacePicture(ofDarkPartsIn: picture)
            XCTAssertEqual(Double(face.width) / Double(face.height), 1, accuracy: 0.02, name)
            let seal = custom(face)
            for (x, y) in [(0.5, 0.5), (0.03, 0.5), (0.97, 0.5), (0.5, 0.03)] { XCTAssertGreaterThan(try covered(seal, x, y), 0.9, "\(name) \(x) \(y)") }
            for (x, y) in [(0.25, 0.5), (0.75, 0.5), (0.1, 0.1), (0.9, 0.9)] { XCTAssertLessThan(try covered(seal, x, y), 0.1, "\(name) \(x) \(y)") }
        }
    }

    /// A wide and a tall picture stay as they are in proportion, and the longer side has the chosen size.
    func testProportionsStay() throws {
        for (width, height) in [(400.0, 200.0), (150.0, 450.0)] {
            let picture = try file(size: CGSize(width: 500, height: 500), frame: CGRect(x: 20, y: 20, width: width, height: height))
            let seal = custom(try FacePicture(ofDarkPartsIn: picture), size: 30)
            let size = seal.sizeInPoints, image = try XCTUnwrap(seal.picture())
            XCTAssertEqual(max(size.width, size.height), 30 / 25.4 * 72, accuracy: 0.01)
            XCTAssertEqual(size.width / size.height, width / height, accuracy: 0.06)
            XCTAssertEqual(Double(image.width) / Double(image.height), size.width / size.height, accuracy: 0.02)
            XCTAssertEqual(max(image.width, image.height), Seal.pictureSide)
        }
    }

    /// The grain of a photo is left out, and does not count as part of the stamp when the margins go.
    func testSpecksAreLeftOut() throws {
        let size = CGSize(width: 1000, height: 1000), speck = CGRect(x: 40, y: 40, width: 2, height: 2)
        let picture = try file(size: size, frame: CGRect(x: 300, y: 300, width: 400, height: 400))
        let source = try XCTUnwrap(CGImageSourceCreateWithData(picture as CFData, nil))
        let context = try XCTUnwrap(CGContext(data: nil, width: 1000, height: 1000, bitsPerComponent: 8, bytesPerRow: 0,
                                              space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        context.draw(try XCTUnwrap(CGImageSourceCreateImageAtIndex(source, 0, nil)), in: CGRect(origin: .zero, size: size))
        context.setFillColor(.black)
        // In a row, so that they would count in the margins, and one inside the frame.
        for step in 0..<20 { context.fill(speck.offsetBy(dx: CGFloat(step) * 10, dy: 0)) }
        context.fill(CGRect(x: 400, y: 500, width: 2, height: 2))
        let data = NSMutableData()
        let destination = try XCTUnwrap(CGImageDestinationCreateWithData(data, UTType.png.identifier as CFString, 1, nil))
        CGImageDestinationAddImage(destination, try XCTUnwrap(context.makeImage()), nil)
        XCTAssertTrue(CGImageDestinationFinalize(destination))
        let clean = try FacePicture(ofDarkPartsIn: picture), grainy = try FacePicture(ofDarkPartsIn: data as Data)
        XCTAssertEqual(grainy.width, clean.width)
        XCTAssertEqual(grainy.height, clean.height)
        XCTAssertLessThan(try covered(custom(grainy), 0.25, 0.5), 0.1)
    }

    func testPicturesWithoutAFace() throws {
        let size = CGSize(width: 300, height: 300), frame = CGRect(x: 50, y: 50, width: 200, height: 200)
        let blank = try file(size: size, frame: frame, ink: .white)
        let faint = try file(size: size, frame: frame, ink: CGColor(srgbRed: 0.95, green: 0.95, blue: 0.95, alpha: 1))
        for picture in [blank, faint] {
            XCTAssertThrowsError(try FacePicture(ofDarkPartsIn: picture)) { XCTAssertEqual($0 as? FacePicture.Failure, .hasNoDarkParts) }
        }
        for data in [Data(), Data("not a picture".utf8)] {
            XCTAssertThrowsError(try FacePicture(ofDarkPartsIn: data)) { XCTAssertEqual($0 as? FacePicture.Failure, .isUnreadable) }
        }
    }

    /// What a photo says about where it was taken is not in the kept file, nor are its colors.
    func testWhereAPhotoWasTakenIsNotKept() throws {
        let photo = try file(size: CGSize(width: 300, height: 300), frame: CGRect(x: 50, y: 50, width: 200, height: 200), type: .jpeg, properties: [
            kCGImagePropertyGPSDictionary: [kCGImagePropertyGPSLatitude: 12.5, kCGImagePropertyGPSLatitudeRef: "N"],
            kCGImagePropertyExifDictionary: [kCGImagePropertyExifUserComment: "made-up comment"],
        ])
        let source = try XCTUnwrap(CGImageSourceCreateWithData(photo as CFData, nil))
        XCTAssertNotNil((CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any])?[kCGImagePropertyGPSDictionary], "the photo has it")
        let face = try FacePicture(ofDarkPartsIn: photo)
        let kept = try XCTUnwrap(CGImageSourceCreateWithData(face.png as CFData, nil))
        let said = try XCTUnwrap(CGImageSourceCopyPropertiesAtIndex(kept, 0, nil) as? [CFString: Any])
        XCTAssertNil(said[kCGImagePropertyGPSDictionary])
        XCTAssertEqual(said[kCGImagePropertyColorModel] as? String, kCGImagePropertyColorModelGray as String)
        XCTAssertNil(face.png.range(of: Data("made-up comment".utf8)))
    }

    /// A photo taken on its side is turned upright.
    func testPhotoIsTurnedUpright() throws {
        let photo = try file(size: CGSize(width: 400, height: 300), frame: CGRect(x: 50, y: 100, width: 300, height: 100), type: .jpeg,
                             properties: [kCGImagePropertyOrientation: 6])
        let face = try FacePicture(ofDarkPartsIn: photo)
        XCTAssertGreaterThan(face.height, face.width * 2)
    }

    /// It needs its picture, is kept with it, and goes on the page in the chosen ink and size.
    func testCustomStampIsKeptAndPlaced() throws {
        var seal = Seal()
        seal.shape = .custom
        seal.text = "unused"
        XCTAssertTrue(seal.isBlank)
        seal = custom(try FacePicture(ofDarkPartsIn: file(size: CGSize(width: 500, height: 300), frame: CGRect(x: 50, y: 50, width: 400, height: 200))))
        seal.ink = .indigo
        XCTAssertFalse(seal.isBlank)
        let folder = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: folder) }
        try SealStore(folder: folder).save(seal)
        XCTAssertEqual(SealStore(folder: folder).load(), [seal])

        let image = try XCTUnwrap(seal.picture()), data = try XCTUnwrap(image.dataProvider?.data as Data?)
        let middle = (image.height / 2 * image.width + image.width / 2) * 4
        XCTAssertGreaterThan(data[middle + 2], data[middle], "indigo, whatever the picture's color was")

        let (model, undoManager) = Fixtures.model(for: Fixtures.document(pages: [{ _ in }]))
        let page = try XCTUnwrap(model.document.page(at: 0)), picture = try XCTUnwrap(FillInPicture.seal(seal))
        Fixtures.asOneStep(undoManager) { model.placePicture(picture, on: page, centeredAt: CGPoint(x: 100, y: 100)) }
        let annotation = try XCTUnwrap(page.annotations.first)
        XCTAssertEqual(annotation.bounds.width, seal.sizeInPoints.width, accuracy: 0.5)
        XCTAssertEqual(annotation.bounds.width / annotation.bounds.height, 2, accuracy: 0.08)
        let written = try XCTUnwrap(model.document.dataRepresentation().flatMap { PDFDocument(data: $0) })
        XCTAssertEqual(written.page(at: 0)?.annotations.first.flatMap(FillInPicture.Kind.init(of:)), .seal)
    }
}
