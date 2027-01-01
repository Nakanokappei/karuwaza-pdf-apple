import CoreGraphics
import Foundation
import ImageIO
import UniformTypeIdentifiers

/// The face of a custom stamp, made from a picture of a stamp or a logo: what was dark in it, as shades of
/// how much of each pixel the face covers, without the light ground and the margins. The picture itself is
/// not kept, and so neither are its colors nor what a photo says about where and when it was taken.
///
/// The names of its properties are written into the kept files.
struct FacePicture: Codable, Equatable, Sendable {
    /// A grayscale PNG, white where the face is.
    let png: Data
    /// In pixels.
    let width: Int
    let height: Int

    /// As fine as it is drawn in a stamp's picture.
    private static let longestSide = Int(CGFloat(Seal.pictureSide) * Seal.extent)
    /// The picture is looked at in this size at most, which shows more than is kept.
    private static let largestSideRead = 1200

    /// Width and height for a longer side of 1. A kept file may say anything.
    var proportions: CGSize {
        let width = CGFloat(max(width, 1)), height = CGFloat(max(height, 1)), longest = max(width, height)
        return CGSize(width: width / longest, height: height / longest)
    }

    var image: CGImage? {
        CGImageSourceCreateWithData(png as CFData, nil).flatMap { CGImageSourceCreateImageAtIndex($0, 0, nil) }
    }

    /// Takes the dark parts out of a picture file. It takes a moment.
    init(ofDarkPartsIn file: Data) throws {
        let dark = try DarkParts(of: file, largestSide: Self.largestSideRead), area = dark.area
        let scale = CGFloat(Self.longestSide) / max(area.width, area.height)
        self.width = max(1, Int((area.width * scale).rounded()))
        self.height = max(1, Int((area.height * scale).rounded()))
        guard let whole = Self.grayImage(of: dark.covered, width: dark.width, height: dark.height)?.cropping(to: area),
              let context = CGContext(data: nil, width: self.width, height: self.height, bitsPerComponent: 8, bytesPerRow: 0,
                                      space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.none.rawValue)
        else { throw DarkParts.Failure.isUnreadable }
        context.interpolationQuality = .high
        context.draw(whole, in: CGRect(x: 0, y: 0, width: self.width, height: self.height))
        let written = NSMutableData()
        guard let image = context.makeImage(),
              let destination = CGImageDestinationCreateWithData(written, UTType.png.identifier as CFString, 1, nil)
        else { throw DarkParts.Failure.isUnreadable }
        CGImageDestinationAddImage(destination, image, nil)
        guard CGImageDestinationFinalize(destination) else { throw DarkParts.Failure.isUnreadable }
        png = written as Data
    }

    private static func grayImage(of pixels: [UInt8], width: Int, height: Int) -> CGImage? {
        CGDataProvider(data: Data(pixels) as CFData).flatMap {
            CGImage(width: width, height: height, bitsPerComponent: 8, bitsPerPixel: 8, bytesPerRow: width, space: CGColorSpaceCreateDeviceGray(),
                    bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.none.rawValue), provider: $0, decode: nil, shouldInterpolate: true,
                    intent: .defaultIntent)
        }
    }
}
