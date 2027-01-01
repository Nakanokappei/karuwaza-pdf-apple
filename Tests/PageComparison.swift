import PDFKit
import XCTest

/// Compares pages by what they show, one annotation after another.
@MainActor
extension XCTestCase {
    private static var scale: CGFloat { 4 }

    /// Has PDFKit draw for the light mode. In Dark Mode it draws the choice made in a list on dark gray, and writes that
    /// into a file too.
    func inLightMode(_ draw: () -> Void) throws {
        try XCTUnwrap(NSAppearance(named: .aqua)).performAsCurrentDrawingAppearance(draw)
    }

    /// The page as it is drawn in its own space, one row after another from the top.
    func drawnPixels(of page: PDFPage) throws -> (bytes: [UInt8], width: Int, height: Int) {
        // Not turned, to find each annotation again by its bounds.
        let box = page.bounds(for: .mediaBox)
        let (width, height) = (Int(box.width * Self.scale), Int(box.height * Self.scale))
        var bytes = [UInt8](repeating: 255, count: width * height * 4)
        let rotation = page.rotation
        page.rotation = 0
        defer { page.rotation = rotation }
        try bytes.withUnsafeMutableBytes { buffer in
            let context = try XCTUnwrap(CGContext(data: buffer.baseAddress, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4,
                                                  space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue))
            context.scaleBy(x: Self.scale, y: Self.scale)
            try inLightMode { page.draw(with: .mediaBox, to: context) }
        }
        return (bytes, width, height)
    }

    /// Checks each annotation by itself, as a small one that is wrong is lost in a whole page.
    func assertAlike(_ page: PDFPage, _ other: PDFPage, _ annotations: [PDFAnnotation], _ name: String, line: UInt = #line) throws {
        let (a, b) = (try drawnPixels(of: page), try drawnPixels(of: other)), corner = annotations.first?.page?.bounds(for: .mediaBox).origin ?? .zero
        XCTAssertEqual(a.bytes.count, b.bytes.count, name, line: line)
        for (index, annotation) in annotations.enumerated() where annotation.type != "Popup" {
            let area = annotation.bounds.offsetBy(dx: -corner.x, dy: -corner.y).insetBy(dx: -2, dy: -2)
            let (left, right) = (max(0, Int(area.minX * Self.scale)), min(a.width, Int(area.maxX * Self.scale)))
            let (top, bottom) = (max(0, a.height - Int(area.maxY * Self.scale)), min(a.height, a.height - Int(area.minY * Self.scale)))
            var different = 0
            for y in top..<bottom {
                for x in left..<right {
                    let place = (y * a.width + x) * 4
                    if (0..<3).contains(where: { abs(Int(a.bytes[place + $0]) - Int(b.bytes[place + $0])) > 40 }) { different += 1 }
                }
            }
            XCTAssertLessThanOrEqual(different, (right - left) * (bottom - top) / 1000, "\(name), \(index) \(annotation.type ?? "")", line: line)
        }
    }
}
