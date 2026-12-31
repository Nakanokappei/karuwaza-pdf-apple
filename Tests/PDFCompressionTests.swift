import PDFKit
import XCTest
@testable import KaruwazaPDF

/// Compress PDF: pictures made coarser and turned into JPEGs, what is discarded, and that the file still
/// shows and says the same.
@MainActor
final class PDFCompressionTests: XCTestCase {
    /// Colors that run into one another, with some grain, as in a photograph.
    private func photo(side: Int = 900, space: CGColorSpace = CGColorSpaceCreateDeviceRGB()) throws -> CGImage {
        let count = space.numberOfComponents
        var state: UInt32 = 1
        let values = (0..<(side * side * count)).map { index -> UInt8 in
            let pixel = index / count, x = pixel % side, y = pixel / side
            state = state &* 1_664_525 &+ 1_013_904_223
            return UInt8([x * 200 / side, y * 200 / side, 90, 20][index % count] + Int(state >> 28))
        }
        return try XCTUnwrap(CGImage(width: side, height: side, bitsPerComponent: 8, bitsPerPixel: 8 * count, bytesPerRow: side * count, space: space,
                                     bitmapInfo: CGBitmapInfo(rawValue: 0), provider: try XCTUnwrap(CGDataProvider(data: Data(values) as CFData)),
                                     decode: nil, shouldInterpolate: false, intent: .defaultIntent))
    }

    /// The photo drawn 144 points wide: 900 pixels are 450 ppi there.
    private func document(_ image: CGImage) -> PDFDocument {
        Fixtures.document(pages: [{ $0.draw(image, in: CGRect(x: 20, y: 20, width: 144, height: 144)); Fixtures.drawText("Words", in: $0) }])
    }

    private func compress(_ document: PDFDocument, _ change: (inout CompressionSettings) -> Void = { _ in }) throws -> (data: Data, objects: PDFObjects, document: PDFDocument) {
        var settings = CompressionSettings()
        change(&settings)
        let written = try XCTUnwrap(document.dataRepresentation())
        let data = try PDFCompression.compress(written, settings) { _ in }
        let made = try XCTUnwrap(PDFDocument(data: data))
        // Written by PDFKit once more, so that it can be read with what reads PDFKit's files.
        return (data, try PDFObjects(XCTUnwrap(made.dataRepresentation())), made)
    }

    private func images(_ objects: PDFObjects) -> [(width: Int, filter: String)] {
        objects.objects.values.compactMap(\.dictionary).filter { $0["Subtype"]?.name == "Image" }
            .map { ($0["Width"]?.int ?? 0, $0["Filter"]?.name ?? "") }
    }

    /// The largest difference of a color between two pages at some places, from 0 to 1.
    private func difference(_ one: PDFDocument, _ other: PDFDocument) throws -> CGFloat {
        let (first, second) = (try XCTUnwrap(one.page(at: 0)), try XCTUnwrap(other.page(at: 0)))
        return try [CGPoint(x: 40, y: 40), CGPoint(x: 140, y: 40), CGPoint(x: 90, y: 60), CGPoint(x: 150, y: 150), CGPoint(x: 250, y: 150)].map { point in
            let a = try XCTUnwrap(Fixtures.color(of: first, at: point).usingColorSpace(.sRGB)), b = try XCTUnwrap(Fixtures.color(of: second, at: point).usingColorSpace(.sRGB))
            return max(abs(a.redComponent - b.redComponent), abs(a.greenComponent - b.greenComponent), abs(a.blueComponent - b.blueComponent))
        }.max() ?? 1
    }

    func testAPictureIsMadeCoarserAndAJPEG() throws {
        let document = document(try photo())
        let made = try compress(document)
        let image = try XCTUnwrap(images(made.objects).first)
        XCTAssertEqual(image.width, 300, "150 ppi on 144 points")
        XCTAssertEqual(image.filter, "DCTDecode")
        XCTAssertLessThan(made.data.count, try XCTUnwrap(document.dataRepresentation()).count / 10)
        XCTAssertLessThan(try difference(document, made.document), 0.08)
        XCTAssertTrue(try XCTUnwrap(made.document.string).contains("Words"))
    }

    func testEachSettingDoesOnlyItsOwn() throws {
        let document = document(try photo())
        let lossless = try XCTUnwrap(images(try compress(document) { $0.convertsToJPEG = false }.objects).first)
        XCTAssertEqual(lossless.width, 300)
        XCTAssertEqual(lossless.filter, "FlateDecode")
        let unscaled = try compress(document) { $0.resolutionPpi = nil }
        XCTAssertEqual(images(unscaled.objects).first?.width, 900)
        XCTAssertEqual(images(unscaled.objects).first?.filter, "DCTDecode")
        // 450 ppi is not above one and a half times 300.
        XCTAssertEqual(images(try compress(document) { $0.resolutionPpi = 300 }.objects).first?.width, 900)
        let untouched = try compress(document) { ($0.resolutionPpi, $0.convertsToJPEG) = (nil, false) }
        XCTAssertLessThan(try difference(document, untouched.document), 0.005, "packed without loss")
        let coarse = try compress(document) { $0.jpegQuality = .minimum }, fine = try compress(document) { $0.jpegQuality = .maximum }
        XCTAssertLessThan(coarse.data.count, fine.data.count)
    }

    func testGrayAndPrintColorsStayTheirOwn() throws {
        for space in [CGColorSpaceCreateDeviceGray(), CGColorSpaceCreateDeviceCMYK()] {
            let document = document(try photo(space: space))
            let made = try compress(document)
            XCTAssertEqual(images(made.objects).first?.width, 300)
            XCTAssertLessThan(try difference(document, made.document), 0.08, "\(space)")
            // A JPEG in it can be compressed once more.
            let again = try compress(made.document) { ($0.resolutionPpi, $0.jpegQuality) = (72, .low) }
            XCTAssertEqual(images(again.objects).first?.width, 144)
            XCTAssertLessThan(try difference(document, again.document), 0.1, "\(space)")
        }
    }

    /// A JPEG that was made as coarse as asked for, or coarser, is not made once more: it would only lose.
    func testACoarseJPEGIsLeftAsItIs() throws {
        let medium = try compress(document(try photo())) { ($0.resolutionPpi, $0.jpegQuality) = (nil, .medium) }
        func stream(_ file: PDFObjects) throws -> Data {
            let id = try XCTUnwrap(file.streams.keys.first { file[$0]?["Subtype"]?.name == "Image" })
            return try XCTUnwrap(file.streams[id])
        }
        let before = try stream(medium.objects)
        XCTAssertNotNil(PDFImage.coarseness(ofJPEG: before))
        for quality in [CompressionSettings.JPEGQuality.medium, .high] {
            let again = try compress(medium.document) { ($0.resolutionPpi, $0.jpegQuality) = (nil, quality) }
            XCTAssertEqual(try stream(again.objects), before, "\(quality)")
        }
        let coarser = try compress(medium.document) { ($0.resolutionPpi, $0.jpegQuality) = (nil, .low) }
        XCTAssertLessThan(try stream(coarser.objects).count, before.count)
    }

    /// An image drawn on several pages and in several files is one in the list, with all its uses.
    func testTheSameImageIsListedOnce() throws {
        let logo = try photo(side: 60), other = try photo(side: 90)
        let first = Fixtures.document(pages: [
            { $0.draw(logo, in: CGRect(x: 20, y: 20, width: 60, height: 60)); $0.draw(logo, in: CGRect(x: 120, y: 20, width: 30, height: 30)) },
            { $0.draw(logo, in: CGRect(x: 20, y: 20, width: 60, height: 60)); $0.draw(other, in: CGRect(x: 100, y: 20, width: 60, height: 60)) },
        ])
        let second = Fixtures.document(pages: [{ $0.draw(logo, in: CGRect(x: 20, y: 20, width: 60, height: 60)) }])
        let written = try [first, second].map { try XCTUnwrap($0.dataRepresentation()) }
        let found = ImagesOfFiles(written)
        XCTAssertEqual(found.images.count, 2)
        let listed = try XCTUnwrap(found.images.first { $0.widthPx == 60 })
        XCTAssertEqual(listed.useCount, 4)
        XCTAssertGreaterThan(listed.byteCount, 0)
        XCTAssertEqual(found.images.first { $0.widthPx == 90 }?.useCount, 1)
        XCTAssertEqual(found.thumbnail(of: listed, sidePx: 30)?.width, 30)
    }

    /// Images of the same bytes in other colors are not the same.
    func testImagesOfOtherColorsAreToldApart() throws {
        func image(_ color: String) -> String {
            "<< /Type /XObject /Subtype /Image /Width 1 /Height 1 /BitsPerComponent 8 /ColorSpace [/Indexed /DeviceRGB 0 <\(color)>] /Length 1 >>\nstream\n0\nendstream"
        }
        let contents = "q 50 0 0 50 0 0 cm /A Do Q q 50 0 0 50 60 0 cm /B Do Q"
        let file = try PDFObjects(Fixtures.handWrittenPDF(objects: [
            "<< /Type /Catalog /Pages 2 0 R >>", "<< /Type /Pages /Kids [3 0 R] /Count 1 >>",
            "<< /Type /Page /Parent 2 0 R /MediaBox [0 0 200 200] /Contents 4 0 R /Resources << /XObject << /A 5 0 R /B 6 0 R >> >> >>",
            "<< /Length \(contents.utf8.count) >>\nstream\n\(contents)\nendstream", image("FF0000"), image("0000FF"),
        ]))
        XCTAssertEqual(Set(DiscardableImage.ids(in: file).values).count, 2)
    }

    /// A chosen image is gone from the file itself, and everything else on the page stays.
    func testAChosenImageIsTakenOut() throws {
        let logo = try photo(side: 60), other = try photo(side: 90)
        let document = Fixtures.document(pages: [{
            $0.draw(logo, in: CGRect(x: 20, y: 20, width: 60, height: 60)); $0.draw(other, in: CGRect(x: 120, y: 20, width: 60, height: 60))
            Fixtures.drawText("Words", in: $0)
        }])
        let written = try XCTUnwrap(document.dataRepresentation())
        let chosen = try XCTUnwrap(ImagesOfFiles([written]).images.first { $0.widthPx == 60 }).id
        XCTAssertTrue(DiscardableImage.has([chosen], written))
        let made = try compress(document) { $0.discardedImages = [chosen] }
        XCTAssertFalse(DiscardableImage.has([chosen], try XCTUnwrap(made.document.dataRepresentation())))
        XCTAssertEqual(images(made.objects).map(\.width), [90])
        XCTAssertTrue(made.document.string?.contains("Words") == true)
        let page = try XCTUnwrap(made.document.page(at: 0))
        let gone = try Fixtures.color(of: page, at: CGPoint(x: 50, y: 50))
        XCTAssertEqual(gone.alphaComponent, 0, "nothing is drawn there")
        let kept = try XCTUnwrap(Fixtures.color(of: page, at: CGPoint(x: 150, y: 50)).usingColorSpace(.sRGB))
        XCTAssertLessThan(kept.blueComponent, 0.6)
    }

    /// The transparency of a picture is made coarser with it, and stays free of the stains of a JPEG.
    func testTransparencyIsKept() throws {
        let side = 900
        let context = try XCTUnwrap(CGContext(data: nil, width: side, height: side, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(),
                                              bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        context.addEllipse(in: CGRect(x: 0, y: 0, width: side, height: side))
        context.clip()
        context.draw(try photo(), in: CGRect(x: 0, y: 0, width: side, height: side))
        let document = document(try XCTUnwrap(context.makeImage()))
        let made = try compress(document)
        XCTAssertEqual(images(made.objects).map(\.width), [300, 300])
        // Looked for in the file itself: PDFKit unpacks a JPEG with transparency when it writes it again.
        XCTAssertNotNil(made.data.range(of: Data("/DCTDecode".utf8)))
        XCTAssertLessThan(try difference(document, made.document), 0.08)
    }

    /// The largest size a picture is drawn at counts, through turns, forms and saved states.
    func testTheSizeOnThePageIsFound() {
        let contents = "q 2 0 0 2 0 0 cm (a \\) Q) Tj /Not gs q 0 50 -40 0 0 0 cm /A Do Q /B Do Q\nBI /W 1 ID xx EI .5 0 0 -.5 0 0 cm /A Do"
        let places = ImagePlacement.placements(in: Data(contents.utf8), space: .identity)
        XCTAssertEqual(places.map(\.name), ["A", "B", "A"])
        XCTAssertEqual(places.map { hypot($0.space.a, $0.space.b) }, [100, 2, 0.5])
    }

    func testWhatIsDiscarded() throws {
        let document = document(try photo(side: 100))
        let page = try XCTUnwrap(document.page(at: 0))
        page.addAnnotation(PDFAnnotation(bounds: CGRect(x: 10, y: 10, width: 50, height: 50), forType: .square, withProperties: nil))
        let link = PDFAnnotation(bounds: CGRect(x: 10, y: 80, width: 50, height: 20), forType: .link, withProperties: nil)
        link.url = URL(string: "https://example.com")
        page.addAnnotation(link)
        let root = PDFOutline(), bookmark = PDFOutline()
        (bookmark.label, bookmark.destination) = ("One", PDFDestination(page: page, at: .zero))
        root.insertChild(bookmark, at: 0)
        document.outlineRoot = root
        document.documentAttributes = [PDFDocumentAttribute.titleAttribute: "Secret"]

        let kept = try compress(document).document
        XCTAssertEqual(kept.page(at: 0)?.annotations.count, 2)
        XCTAssertEqual(kept.outlineRoot?.child(at: 0)?.label, "One")
        XCTAssertEqual(kept.documentAttributes?[PDFDocumentAttribute.titleAttribute] as? String, "Secret")

        let made = try compress(document) { ($0.discardsAnnotations, $0.discardsBookmarks, $0.discardsDocumentInfo) = (true, true, true) }.document
        XCTAssertEqual(made.page(at: 0)?.annotations.map(\.type), ["Link"])
        XCTAssertNil(made.outlineRoot?.child(at: 0))
        XCTAssertNil(made.documentAttributes?[PDFDocumentAttribute.titleAttribute])
    }

    /// What several files put together brought along alike is kept once.
    func testDuplicatesAreJoined() throws {
        func font(_ descriptor: Int) -> String { "<< /Type /Font /Subtype /TrueType /BaseFont /Helvetica /FontDescriptor \(descriptor) 0 R >>" }
        func descriptor(_ file: Int) -> String { "<< /Type /FontDescriptor /FontName /Helvetica /FontFile2 \(file) 0 R >>" }
        let stream = "<< /Length 5 >>\nstream\nhello\nendstream"
        func page(_ font: Int) -> String { "<< /Type /Page /Parent 2 0 R /MediaBox [0 0 300 200] /Resources << /Font << /F \(font) 0 R >> >> >>" }
        var objects = try PDFObjects(Fixtures.handWrittenPDF(objects: [
            "<< /Type /Catalog /Pages 2 0 R >>", "<< /Type /Pages /Kids [3 0 R 4 0 R] /Count 2 >>", page(5), page(6),
            font(7), font(8), descriptor(9), descriptor(10), stream, stream]))
        objects.joinDuplicates()
        XCTAssertEqual(objects.objects.count, 7, "the pages stay two, the font with all it is made of is one")
        XCTAssertEqual(objects[4]?["Resources"], objects[3]?["Resources"])
        XCTAssertEqual(PDFDocument(data: objects.fileData())?.pageCount, 2)
    }

    func testABrokenFileIsRefused() {
        for text in ["", "%PDF-1.3", "startxref\n99999\n%%EOF", "xref\n0 9999999999\nstartxref\n0"] {
            XCTAssertThrowsError(try PDFObjects(Data(text.utf8)))
        }
    }

    // MARK: The window's session

    func testFilesAreCompressedAndReplaced() async throws {
        let folder = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let photoURL = folder.appending(path: "photo.pdf"), smallURL = folder.appending(path: "small.pdf")
        try XCTUnwrap(document(try photo()).dataRepresentation()).write(to: photoURL)
        // As small as it gets already.
        try PDFCompression.compress(XCTUnwrap(Fixtures.document(pages: [{ Fixtures.drawText("a", in: $0) }]).dataRepresentation()), CompressionSettings()) { _ in }
            .write(to: smallURL)

        let session = CompressPDFSession()
        session.add(files: [AddedFile(at: photoURL), AddedFile(at: smallURL)])
        let locked = try XCTUnwrap(Fixtures.document(pages: [{ _ in }]).dataRepresentation(options: [PDFDocumentWriteOption.ownerPasswordOption: "x"]))
        session.add(files: [AddedFile(name: "protected.pdf", data: locked)])
        XCTAssertTrue(try XCTUnwrap(session.notice).contains("protected"))
        XCTAssertEqual(session.sources.map(\.name), ["photo", "small"])
        session.notice = nil

        session.compress()
        await session.compressing?.value
        XCTAssertNil(session.notice)
        let (photoID, smallID) = (session.sources[0].id, session.sources[1].id)
        XCTAssertNotNil(session.outcomes[photoID]?.compressed)
        XCTAssertNotNil(session.sizes(of: photoID))
        XCTAssertNotNil(session.outcomes[smallID])
        XCTAssertFalse(session.canCompress, "all is done with these settings")
        XCTAssertEqual(session.replaceableFiles.first?.url, photoURL)

        let sizeBefore = try XCTUnwrap(photoURL.fileSizeBytes)
        let isSaved = await session.save(session.replaceableFiles)
        XCTAssertTrue(isSaved)
        XCTAssertLessThan(try XCTUnwrap(photoURL.fileSizeBytes), sizeBefore / 10)
        XCTAssertEqual(PDFDocument(url: photoURL)?.pageCount, 1)

        session.settings.jpegQuality = .high
        XCTAssertTrue(session.outcomes.isEmpty && session.canCompress)
    }
}
