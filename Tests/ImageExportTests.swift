import ImageIO
import PDFKit
import UniformTypeIdentifiers
import XCTest
@testable import KaruwazaPDF

/// Export Page as Image: the picked format and resolution reach the written file.
@MainActor
final class ImageExportTests: XCTestCase {
    /// The written file is in the picked format, and a higher resolution gives more pixels.
    func testFormatAndResolutionReachTheFile() throws {
        let document = Fixtures.document(pages: [{ Fixtures.drawText("one", in: $0) }])
        let page = try XCTUnwrap(document.page(at: 0))

        let screen = try XCTUnwrap(imageSource(PageImageFile(page: page, format: .png, resolution: 72, name: "a")))
        let print = try XCTUnwrap(imageSource(PageImageFile(page: page, format: .jpeg, resolution: 300, name: "b")))

        XCTAssertEqual(CGImageSourceGetType(screen) as String?, UTType.png.identifier)
        XCTAssertEqual(CGImageSourceGetType(print) as String?, UTType.jpeg.identifier, "JPEG when JPEG is picked")
        XCTAssertGreaterThan(try pixelWidth(of: print), try pixelWidth(of: screen), "300 dpi is wider than 72 dpi")
    }

    /// Images carry the document's name, so pages of two documents exported into one folder
    /// keep apart.
    func testImageNamesStartWithTheDocumentName() throws {
        let document = Fixtures.document(pages: [{ _ in }, { _ in }])
        let (model, _) = Fixtures.model(for: document)
        model.fileURL = URL(fileURLWithPath: "/tmp/Contract.pdf")

        model.exportImages(with: ImageExportOptions(pickedPageIndices: [0, 1]))

        let names = model.pendingPageImages.map(\.name)
        XCTAssertEqual(names.count, 2)
        XCTAssertTrue(names.allSatisfy { $0.hasPrefix("Contract ") }, "\(names)")
        XCTAssertEqual(Set(names).count, 2, "each page gets its own name")
    }

    private func imageSource(_ file: PageImageFile) throws -> CGImageSource? {
        CGImageSourceCreateWithData(try file.encodedData() as CFData, nil)
    }

    private func pixelWidth(of source: CGImageSource) throws -> Int {
        let properties = try XCTUnwrap(CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any])
        return try XCTUnwrap(properties[kCGImagePropertyPixelWidth] as? Int)
    }
}
