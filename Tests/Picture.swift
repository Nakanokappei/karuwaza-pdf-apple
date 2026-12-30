import PDFKit
import XCTest
@testable import KaruwazaPDF

/// A page as shown, at twice its size: its pixels as red, green, blue and alpha, read
/// from memory, as asking for one color at a time takes seconds for a page.
struct Picture {
    static let scale: CGFloat = 2
    let width: Int, height: Int
    let pixels: [UInt8]

    @MainActor
    init(of page: PDFPage) throws {
        let size = PageRedraw.shownSize(of: page)
        let thumbnail = page.thumbnail(of: CGSize(width: size.width * Self.scale, height: size.height * Self.scale),
                                       for: .cropBox)
        let image = try XCTUnwrap(thumbnail.cgImage(forProposedRect: nil, context: nil, hints: nil))
        XCTAssertEqual(image.width, Int(size.width * Self.scale))
        width = image.width
        height = image.height
        var pixels = [UInt8](repeating: 0, count: width * height * 4)
        try pixels.withUnsafeMutableBytes { memory in
            let context = try XCTUnwrap(CGContext(data: memory.baseAddress, width: image.width, height: image.height,
                                                  bitsPerComponent: 8, bytesPerRow: image.width * 4,
                                                  space: CGColorSpaceCreateDeviceRGB(),
                                                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
            let box = CGRect(x: 0, y: 0, width: image.width, height: image.height)
            // The page is transparent where nothing is drawn; paper is white.
            context.setFillColor(CGColor(gray: 1, alpha: 1))
            context.fill(box)
            context.draw(image, in: box)
        }
        self.pixels = pixels
    }

    /// Whether anything is drawn at a pixel, counted from the top left.
    func isInk(_ x: Int, _ y: Int) -> Bool {
        guard (0..<width).contains(x), (0..<height).contains(y) else { return false }
        let start = (y * width + x) * 4
        return pixels[start] < 180 || pixels[start + 1] < 180 || pixels[start + 2] < 180
    }

    /// The box around everything drawn, in points from the page's bottom left as shown.
    var inkBox: CGRect { inkBox(in: CGRect(x: 0, y: 0, width: width, height: height)) }

    /// The box around what is drawn in a part of the page as shown, in points from its bottom left.
    func inkBox(in part: CGRect) -> CGRect {
        let columns = (0..<width).clamped(to: Int((part.minX * Self.scale).rounded())..<Int((part.maxX * Self.scale).rounded()))
        let rows = (0..<height).clamped(to: height - Int((part.maxY * Self.scale).rounded())..<height - Int((part.minY * Self.scale).rounded()))
        var left = Int.max, right = -1, top = Int.max, bottom = -1
        pixels.withUnsafeBufferPointer { pixels in
            for y in rows {
                for x in columns {
                    let start = (y * width + x) * 4
                    if pixels[start] < 180 || pixels[start + 1] < 180 || pixels[start + 2] < 180 {
                        left = min(left, x); right = max(right, x); top = min(top, y); bottom = max(bottom, y)
                    }
                }
            }
        }
        guard right >= 0 else { return .null }
        return CGRect(x: left, y: height - 1 - bottom, width: right - left + 1, height: bottom - top + 1)
            .applying(CGAffineTransform(scaleX: 1 / Self.scale, y: 1 / Self.scale))
    }

    /// The box around what is dark in every channel, as text is and no paper or pattern, in a part
    /// of the page as shown; in points from its bottom left.
    func darkBox(in part: CGRect) -> CGRect {
        var box = CGRect.null
        for y in 0..<height {
            for x in 0..<width {
                let start = (y * width + x) * 4
                guard pixels[start] < 90, pixels[start + 1] < 90, pixels[start + 2] < 90 else { continue }
                let pixel = CGRect(x: CGFloat(x) / Self.scale, y: CGFloat(height - 1 - y) / Self.scale, width: 1 / Self.scale, height: 1 / Self.scale)
                if part.contains(pixel) { box = box.union(pixel) }
            }
        }
        return box
    }

    func isInk(in box: CGRect, at x: CGFloat, _ y: CGFloat) -> Bool {
        isInk(Int((box.minX + box.width * x) * Self.scale), height - 1 - Int((box.minY + box.height * y) * Self.scale))
    }

    /// Whether all ink is inside the area (page space), but for the smoothing of its edge.
    @MainActor
    static func assertInkIsInside(_ area: CGRect, on page: PDFPage, _ message: String) throws {
        let ink = try Picture(of: page).inkBox
        let shown = area.applying(PageRedraw.shownSpace(of: page).inverted())
        XCTAssertFalse(ink.isNull, "\(message): nothing is drawn")
        XCTAssertTrue(shown.insetBy(dx: -0.5, dy: -0.5).contains(ink), "\(message): \(ink) leaves \(shown)")
    }
}
