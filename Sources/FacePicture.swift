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

    enum Failure: Error { case isUnreadable, hasNoDarkParts }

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
        // Turned upright as the camera held it, and no larger than needed.
        guard let source = CGImageSourceCreateWithData(file as CFData, nil),
              let picture = CGImageSourceCreateThumbnailAtIndex(source, 0, [
                  kCGImageSourceCreateThumbnailFromImageAlways: true, kCGImageSourceCreateThumbnailWithTransform: true,
                  kCGImageSourceThumbnailMaxPixelSize: Self.largestSideRead,
              ] as CFDictionary),
              let light = Self.lightness(of: picture)
        else { throw Failure.isUnreadable }
        let width = picture.width, height = picture.height
        guard let covered = Self.darkParts(of: light, width: width, height: height),
              let area = Self.area(of: covered, width: width, height: height),
              let whole = Self.grayImage(of: covered, width: width, height: height)?.cropping(to: area)
        else { throw Failure.hasNoDarkParts }

        let scale = CGFloat(Self.longestSide) / max(area.width, area.height)
        self.width = max(1, Int((area.width * scale).rounded()))
        self.height = max(1, Int((area.height * scale).rounded()))
        guard let context = CGContext(data: nil, width: self.width, height: self.height, bitsPerComponent: 8, bytesPerRow: 0,
                                      space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.none.rawValue)
        else { throw Failure.isUnreadable }
        context.interpolationQuality = .high
        context.draw(whole, in: CGRect(x: 0, y: 0, width: self.width, height: self.height))
        let written = NSMutableData()
        guard let image = context.makeImage(),
              let destination = CGImageDestinationCreateWithData(written, UTType.png.identifier as CFString, 1, nil)
        else { throw Failure.isUnreadable }
        CGImageDestinationAddImage(destination, image, nil)
        guard CGImageDestinationFinalize(destination) else { throw Failure.isUnreadable }
        png = written as Data
    }

    /// How light each pixel is on white paper, 0 to 1: by the darkest of red, green and blue, so that red and
    /// blue ink are as dark as black.
    private static func lightness(of picture: CGImage) -> [Float]? {
        let width = picture.width, height = picture.height
        guard let space = CGColorSpace(name: CGColorSpace.sRGB),
              let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4,
                                      space: space, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else { return nil }
        let area = CGRect(x: 0, y: 0, width: width, height: height)
        context.setFillColor(red: 1, green: 1, blue: 1, alpha: 1)
        context.fill(area)
        context.draw(picture, in: area)
        guard let pixels = context.data?.assumingMemoryBound(to: UInt8.self) else { return nil }
        return (0..<width * height).map { Float(min(pixels[$0 * 4], pixels[$0 * 4 + 1], pixels[$0 * 4 + 2])) / 255 }
    }

    /// How much of each pixel is dark, 0 to 255; nil if nothing stands out from the ground.
    private static func darkParts(of light: [Float], width: Int, height: Int) -> [UInt8]? {
        // Paper in a photo is seldom lit evenly, so what is dark is told by comparing with the paper there.
        var even = light
        for _ in 0..<2 {
            guard let split = split(even) else { return nil }
            guard let ground = Ground(of: light, where: { even[$0] > split.border }, width: width, height: height) else { break }
            for y in 0..<height {
                for x in 0..<width { even[y * width + x] = min(1.2, light[y * width + x] / ground.lightness(x: x, y: y)) }
            }
        }
        guard let split = split(even), split.light - split.dark > 0.15 else { return nil }
        // The edges stay soft over a part of the way from dark to light.
        let soft = (split.light - split.dark) * 0.2
        let covered = even.map { value in
            let share = min(1, max(0, (split.border + soft - value) / (2 * soft)))
            return UInt8(share * share * (3 - 2 * share) * 255)
        }
        return withoutSpecks(covered, width: width, height: height)
    }

    /// Takes out what is dark all by itself and far smaller than any dot of a character: the grain of a photo
    /// or of the paper.
    private static func withoutSpecks(_ covered: [UInt8], width: Int, height: Int) -> [UInt8] {
        let side = Double(max(width, height)) * 0.004, largestSpeck = Int(side * side)
        var cleaned = covered, isSeen = covered.map { $0 == 0 }
        for start in covered.indices where !isSeen[start] {
            isSeen[start] = true
            var part = [start], next = 0
            while next < part.count {
                let place = part[next], x = place % width
                next += 1
                for (neighbor, isInside) in [(place - 1, x > 0), (place + 1, x < width - 1),
                                             (place - width, place >= width), (place + width, place + width < covered.count)]
                where isInside && !isSeen[neighbor] {
                    isSeen[neighbor] = true
                    part.append(neighbor)
                }
            }
            if part.count <= largestSpeck { for place in part { cleaned[place] = 0 } }
        }
        return cleaned
    }

    /// The border between dark and light that sets the two furthest apart (Otsu), and the mean of each.
    private static func split(_ values: [Float]) -> (border: Float, dark: Float, light: Float)? {
        var counts = [Double](repeating: 0, count: 256)
        for value in values { counts[min(255, max(0, Int(value * 255)))] += 1 }
        let all = counts.reduce(0, +), sum = counts.enumerated().reduce(0) { $0 + Double($1.offset) * $1.element }
        var below = 0.0, sumBelow = 0.0, best = (apart: 0.0, border: 0, dark: 0.0, light: 0.0)
        for (level, count) in counts.enumerated() {
            below += count
            sumBelow += Double(level) * count
            guard below > 0, below < all else { continue }
            let dark = sumBelow / below, light = (sum - sumBelow) / (all - below)
            let apart = below * (all - below) * (light - dark) * (light - dark)
            if apart > best.apart { best = (apart, level, dark, light) }
        }
        guard best.apart > 0 else { return nil }
        // Halfway between the two rather than right at the last dark level, which can be far from both.
        return (Float((best.dark + best.light) / 2 / 255), Float(best.dark / 255), Float(best.light / 255))
    }

    /// Where the dark parts are, without the margins; a speck of a pixel or two does not count.
    private static func area(of covered: [UInt8], width: Int, height: Int) -> CGRect? {
        var rows = [Int](repeating: 0, count: height), columns = [Int](repeating: 0, count: width)
        for y in 0..<height {
            for x in 0..<width where covered[y * width + x] > 127 {
                rows[y] += 1
                columns[x] += 1
            }
        }
        guard let top = rows.firstIndex(where: { $0 > 2 }), let bottom = rows.lastIndex(where: { $0 > 2 }),
              let left = columns.firstIndex(where: { $0 > 2 }), let right = columns.lastIndex(where: { $0 > 2 }) else { return nil }
        return CGRect(x: left, y: top, width: right - left + 1, height: bottom - top + 1)
    }

    private static func grayImage(of pixels: [UInt8], width: Int, height: Int) -> CGImage? {
        CGDataProvider(data: Data(pixels) as CFData).flatMap {
            CGImage(width: width, height: height, bitsPerComponent: 8, bitsPerPixel: 8, bytesPerRow: width, space: CGColorSpaceCreateDeviceGray(),
                    bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.none.rawValue), provider: $0, decode: nil, shouldInterpolate: true,
                    intent: .defaultIntent)
        }
    }

    /// How light the paper is from place to place: a surface curved as light falls, fitted to the light pixels.
    private struct Ground {
        private let shares: [Double]
        private let width: Int, height: Int

        /// Nil where too little paper is seen to tell.
        init?(of light: [Float], where isPaper: (Int) -> Bool, width: Int, height: Int) {
            (self.width, self.height) = (width, height)
            var sums = [[Double]](repeating: [Double](repeating: 0, count: 7), count: 6)
            // One pixel in each of about 150 steps along the longer side is enough.
            let step = max(1, max(width, height) / 150)
            var seen = 0, paper = 0
            for y in stride(from: 0, to: height, by: step) {
                for x in stride(from: 0, to: width, by: step) {
                    seen += 1
                    guard isPaper(y * width + x) else { continue }
                    paper += 1
                    let terms = Self.terms(x: x, y: y, width: width, height: height), value = Double(light[y * width + x])
                    for row in 0..<6 {
                        for column in 0..<6 { sums[row][column] += terms[row] * terms[column] }
                        sums[row][6] += terms[row] * value
                    }
                }
            }
            guard paper > 50, paper * 5 > seen, let shares = Self.solved(sums) else { return nil }
            self.shares = shares
        }

        func lightness(x: Int, y: Int) -> Float {
            let u = Double(x) / Double(width) * 2 - 1, v = Double(y) / Double(height) * 2 - 1
            return Float(max(0.1, shares[0] + shares[1] * u + shares[2] * v + shares[3] * u * u + shares[4] * u * v + shares[5] * v * v))
        }

        private static func terms(x: Int, y: Int, width: Int, height: Int) -> [Double] {
            let u = Double(x) / Double(width) * 2 - 1, v = Double(y) / Double(height) * 2 - 1
            return [1, u, v, u * u, u * v, v * v]
        }

        /// Solves six equations by elimination; nil if they do not say enough.
        private static func solved(_ equations: [[Double]]) -> [Double]? {
            var rows = equations
            for column in 0..<6 {
                guard let pivot = (column..<6).max(by: { abs(rows[$0][column]) < abs(rows[$1][column]) }),
                      abs(rows[pivot][column]) > 1e-6 else { return nil }
                rows.swapAt(column, pivot)
                for row in 0..<6 where row != column {
                    let share = rows[row][column] / rows[column][column]
                    for index in column..<7 { rows[row][index] -= share * rows[column][index] }
                }
            }
            return (0..<6).map { rows[$0][6] / rows[$0][$0] }
        }
    }
}
