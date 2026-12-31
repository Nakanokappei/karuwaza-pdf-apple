import Accelerate
import CoreGraphics
import Foundation
import ImageIO
import UniformTypeIdentifiers

/// What Compress PDF does to a file.
struct CompressionSettings: Equatable, Sendable {
    /// The resolution pictures are brought down to; nil leaves them as they are.
    var resolutionPpi: Int? = 150
    /// Pictures somewhat finer are left alone: they would lose sharpness for little.
    static let excess = 1.5
    static let resolutionsPpi = [72, 100, 150, 200, 300]

    /// Whether pictures stored without loss, as in a PNG, become JPEGs where that is smaller.
    var convertsToJPEG = true
    var jpegQuality: JPEGQuality = .medium

    enum JPEGQuality: String, CaseIterable, Identifiable, Sendable {
        case minimum = "Minimum"
        case low = "Low"
        case medium = "Medium"
        case high = "High"
        case maximum = "Maximum"
        var id: Self { self }

        var compressionQuality: Double {
            switch self {
            case .minimum: 0.15
            case .low: 0.3
            case .medium: 0.5
            case .high: 0.7
            case .maximum: 0.9
            }
        }
    }

    var discardsAnnotations = false
    var discardsBookmarks = false
    var discardsDocumentInfo = false
    /// Images chosen to be taken out.
    var discardedImages: Set<DiscardableImage.ID> = []
}

/// Makes PDFs smaller.
enum PDFCompression {
    /// - Parameters:
    ///   - data: A PDF as PDFKit writes it. That has already left out what no page uses, embedded thumbnails,
    ///     attached files, scripts, tags and the private data of other apps.
    ///   - onProgress: Told how much is done, from 0 to 1.
    static func compress(_ data: Data, _ settings: CompressionSettings, onProgress: @Sendable (Double) -> Void) throws -> Data {
        var file = try PDFObjects(data)
        discard(from: &file, settings)
        try Task.checkCancellation()

        let placement = ImagePlacement(file)
        var sizes = placement.sizes
        for id in placement.unmeasured { sizes[id] = nil }
        // The transparency of a picture is a picture itself, spread over the same place.
        var masks: Set<Int> = []
        for (id, entries) in file.objects.compactMapValues(\.dictionary) {
            guard let mask = entries["SMask"]?.reference else { continue }
            masks.insert(mask)
            if let size = sizes[id] {
                let other = sizes[mask] ?? .zero
                sizes[mask] = CGSize(width: max(size.width, other.width), height: max(size.height, other.height))
            }
        }
        for (done, id) in file.streams.keys.sorted().enumerated() {
            try Task.checkCancellation()
            // The pictures and drawings come as objects by the thousand; memory is given back in between.
            autoreleasepool {
                if file[id]?["Subtype"]?.name == "Image",
                   let made = PDFImage(id, in: file)?.compressed(settings, shownAt: sizes[id], isMask: masks.contains(id)),
                   // Losing quality for next to nothing is not worth it.
                   Double(made.data.count) < Double(file.streams[id]!.count) * 0.95 {
                    (file[id], file.streams[id]) = (made.entries, made.data)
                } else if let contents = file.contents(ofStream: id) {
                    let packed = Flate.compress(contents)
                    if packed.count < file.streams[id]!.count {
                        file[id]?["Filter"] = .name("FlateDecode")
                        file.streams[id] = packed
                    }
                }
                // Written again with the right one; without it equal streams are equal.
                file[id]?["Length"] = nil
            }
            onProgress(Double(done + 1) / Double(file.streams.count))
        }
        file.joinDuplicates()
        return file.fileData()
    }

    private static func discard(from file: inout PDFObjects, _ settings: CompressionSettings) {
        DiscardableImage.discard(settings.discardedImages, from: &file)
        if settings.discardsBookmarks {
            file.catalog?["Outlines"] = nil
            if file.resolve(file.catalog?["PageMode"])?.name == "UseOutlines" { file.catalog?["PageMode"] = nil }
        }
        if settings.discardsDocumentInfo {
            file.trailer["Info"] = nil
            file.mapDictionaries { $0["Metadata"] = nil }
        }
        if settings.discardsAnnotations {
            for (id, object) in file.objects {
                guard let page = object.dictionary, page["Type"]?.name == "Page",
                      let annotations = file.resolve(page["Annots"])?.array else { continue }
                // Links and form fields are parts of the document, not remarks about it.
                let kept = annotations.filter { ["Link", "Widget"].contains(file.resolve(file.resolve($0)?.dictionary?["Subtype"])?.name) }
                file[id]?["Annots"] = kept.isEmpty ? nil : .array(kept)
            }
        }
    }
}

/// A picture of a PDF, as its values from 0 to 255: one, three or four for each pixel. What colors they stand
/// for is said by the PDF and does not matter here, so colors come out as they went in.
struct PDFImage {
    private var entries: [String: PDFObject]
    private var width: Int, height: Int
    private let componentCount: Int
    private var values: [UInt8]
    private let isJPEG: Bool
    /// How coarsely a JPEG was made; nil for others.
    private var coarseness: Int?

    /// Nil for the kinds that are left as they are: of two colors, in JPEG 2000, and others that are rare.
    init?(_ id: Int, in file: PDFObjects) {
        guard let entries = file[id], let stream = file.streams[id],
              let width = file.resolve(entries["Width"])?.int, let height = file.resolve(entries["Height"])?.int,
              width > 0, height > 0, width.multipliedReportingOverflow(by: height).partialValue < 1 << 28, width < 1 << 20, height < 1 << 20,
              // A color that is seen through would not be hit any more.
              file.resolve(entries["ImageMask"]) != .bool(true), file.resolve(entries["Mask"])?.array == nil,
              // Mixed with a background, which has to match its transparency pixel for pixel.
              file.resolve(entries["SMask"])?.dictionary?["Matte"] == nil, entries["Matte"] == nil,
              entries["DecodeParms"] == nil else { return nil }
        (self.entries, self.width, self.height) = (entries, width, height)
        let bits = file.resolve(entries["BitsPerComponent"])?.int ?? 8
        var filter = file.resolve(entries["Filter"])
        if let filters = filter?.array, filters.count == 1 { filter = file.resolve(filters[0]) }

        let space = file.resolve(entries["ColorSpace"])
        if filter?.name == "DCTDecode" {
            guard let count = Self.componentCount(of: space, in: file), let values = Self.jpegValues(stream, width, height, count) else { return nil }
            (componentCount, self.values, isJPEG) = (count, values, true)
            coarseness = Self.coarseness(ofJPEG: stream)
            return
        }
        isJPEG = false
        guard let contents = file.contents(ofStream: id).map([UInt8].init) else { return nil }
        if let parts = space?.array, file.resolve(parts.first)?.name == "Indexed", parts.count == 4 {
            // Numbers of colors in a list; the colors take their place.
            let base = file.resolve(parts[1])
            guard entries["Decode"] == nil, [1, 2, 4, 8].contains(bits), let count = Self.componentCount(of: base, in: file),
                  let colors = Self.bytes(of: parts[3], in: file) else { return nil }
            let rowBytes = (width * bits + 7) / 8
            guard contents.count >= rowBytes * height else { return nil }
            var values = [UInt8](repeating: 0, count: width * height * count)
            for y in 0..<height {
                for x in 0..<width {
                    let shift = 8 - bits - (x * bits) % 8
                    let color = Int(contents[y * rowBytes + x * bits / 8] >> shift) & ((1 << bits) - 1)
                    for component in 0..<count where color * count + component < colors.count {
                        values[(y * width + x) * count + component] = colors[color * count + component]
                    }
                }
            }
            (componentCount, self.values) = (count, values)
            self.entries["ColorSpace"] = parts[1]
        } else {
            guard bits == 8 || bits == 16, let count = Self.componentCount(of: space, in: file),
                  contents.count >= width * height * count * bits / 8 else { return nil }
            componentCount = count
            // Of 16 bits the first eight are all that is seen.
            values = bits == 8 ? Array(contents.prefix(width * height * count))
                : (0..<(width * height * count)).map { contents[$0 * 2] }
        }
        self.entries["BitsPerComponent"] = .number("8")
    }

    private static func componentCount(of space: PDFObject?, in file: PDFObjects) -> Int? {
        let parts = space?.array
        switch space?.name ?? file.resolve(parts?.first)?.name {
        case "DeviceGray", "CalGray", "Separation": return 1
        case "DeviceRGB", "CalRGB": return 3
        case "DeviceCMYK": return 4
        case "ICCBased":
            guard let parts, parts.count == 2, let count = file.resolve(file.resolve(parts[1])?.dictionary?["N"])?.int else { return nil }
            return [1, 3, 4].contains(count) ? count : nil
        default: return nil
        }
    }

    /// The bytes of a string or a stream.
    private static func bytes(of object: PDFObject, in file: PDFObjects) -> [UInt8]? {
        if let id = object.reference, file.streams[id] != nil { return file.contents(ofStream: id).map([UInt8].init) }
        guard case let .string(written) = file.resolve(object) else { return nil }
        let inside = [UInt8](written.dropFirst().dropLast())
        if written.first == UInt8(ascii: "<") {
            var digits = inside.compactMap { Character(UnicodeScalar($0)).hexDigitValue }
            if digits.count % 2 == 1 { digits.append(0) }
            return stride(from: 0, to: digits.count, by: 2).map { UInt8(digits[$0] * 16 + digits[$0 + 1]) }
        }
        var bytes: [UInt8] = [], index = 0
        while index < inside.count {
            var byte = inside[index]
            index += 1
            if byte == UInt8(ascii: "\\"), index < inside.count {
                byte = inside[index]
                index += 1
                switch byte {
                case UInt8(ascii: "n"): byte = 10
                case UInt8(ascii: "r"): byte = 13
                case UInt8(ascii: "t"): byte = 9
                case UInt8(ascii: "b"): byte = 8
                case UInt8(ascii: "f"): byte = 12
                case UInt8(ascii: "0")...UInt8(ascii: "7"):
                    var code = Int(byte - UInt8(ascii: "0"))
                    for _ in 0..<2 where index < inside.count && (UInt8(ascii: "0")...UInt8(ascii: "7")).contains(inside[index]) {
                        code = code * 8 + Int(inside[index] - UInt8(ascii: "0"))
                        index += 1
                    }
                    byte = UInt8(truncatingIfNeeded: code)
                case 10: continue
                case 13:
                    if index < inside.count, inside[index] == 10 { index += 1 }
                    continue
                default: break
                }
            } else if byte == 13 {
                // A line end of any kind counts as this one.
                if index < inside.count, inside[index] == 10 { index += 1 }
                byte = 10
            }
            bytes.append(byte)
        }
        return bytes
    }

    // MARK: JPEG

    /// The values as they are written, also of four colors, of which ImageIO says apart whether they are upside down.
    private static func jpegValues(_ data: Data, _ width: Int, _ height: Int, _ count: Int) -> [UInt8]? {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil),
              let image = CGImageSourceCreateImageAtIndex(source, 0, [kCGImageSourceShouldCache: false] as CFDictionary),
              image.width == width, image.height == height, image.bitsPerComponent == 8,
              image.colorSpace?.numberOfComponents == count,
              image.byteOrderInfo == .orderDefault || image.byteOrderInfo == .order32Big,
              image.bitsPerPixel == count * 8 || (count == 3 && image.bitsPerPixel == 32),
              let pixels = (image.dataProvider?.data).map({ $0 as Data }), pixels.count >= image.bytesPerRow * (height - 1) + width * image.bitsPerPixel / 8
        else { return nil }
        let step = image.bitsPerPixel / 8
        let first = step > count && [.noneSkipFirst, .first, .premultipliedFirst].contains(image.alphaInfo) ? 1 : 0
        var values = [UInt8](repeating: 0, count: width * height * count)
        pixels.withUnsafeBytes { (pixels: UnsafeRawBufferPointer) in
            for y in 0..<height {
                for x in 0..<width {
                    let from = y * image.bytesPerRow + x * step + first, to = (y * width + x) * count
                    for component in 0..<count { values[to + component] = pixels[from + component] }
                }
            }
        }
        return values
    }

    /// The sum of the steps the brightness of a JPEG is rounded to: the larger, the lower its quality. It is how
    /// the quality a JPEG was made with can be told from the file. Nil when there is no such table.
    static func coarseness(ofJPEG data: Data) -> Int? {
        let bytes = [UInt8](data.prefix(1 << 18))
        var position = 2
        while position + 4 < bytes.count, bytes[position] == 0xFF {
            let kind = bytes[position + 1], length = Int(bytes[position + 2]) << 8 | Int(bytes[position + 3])
            // The picture itself begins: no tables follow.
            guard kind != 0xDA, length >= 2 else { return nil }
            if kind == 0xDB, position + 4 + 65 <= bytes.count {
                let isWide = bytes[position + 4] >> 4 == 1, start = position + 5
                guard isWide else { return bytes[start..<(start + 64)].reduce(0) { $0 + Int($1) } }
                guard start + 128 <= bytes.count else { return nil }
                return (0..<64).reduce(0) { $0 + (Int(bytes[start + $1 * 2]) << 8 | Int(bytes[start + $1 * 2 + 1])) }
            }
            position += 2 + length
        }
        return nil
    }

    private func jpeg(quality: Double) -> Data? {
        // Named only so that it can be written: the values are not changed, and the PDF says what they are.
        let space = switch componentCount {
        case 1: CGColorSpaceCreateDeviceGray()
        case 3: CGColorSpaceCreateDeviceRGB()
        default: CGColorSpaceCreateDeviceCMYK()
        }
        // ImageIO writes four colors upside down, with Adobe's mark, while the PDF takes the values as they are
        // written. So they are turned beforehand.
        let written = componentCount == 4 ? values.map { 255 - $0 } : values
        let data = NSMutableData()
        guard let provider = CGDataProvider(data: Data(written) as CFData),
              let image = CGImage(width: width, height: height, bitsPerComponent: 8, bitsPerPixel: componentCount * 8,
                                  bytesPerRow: width * componentCount, space: space, bitmapInfo: CGBitmapInfo(rawValue: 0),
                                  provider: provider, decode: nil, shouldInterpolate: false, intent: .defaultIntent),
              let destination = CGImageDestinationCreateWithData(data, UTType.jpeg.identifier as CFString, 1, nil) else { return nil }
        CGImageDestinationAddImage(destination, image, [kCGImageDestinationLossyCompressionQuality: quality] as CFDictionary)
        return CGImageDestinationFinalize(destination) ? data as Data : nil
    }

    // MARK: Making it smaller

    /// - Parameters:
    ///   - shownAt: Its size on the page in points, when that is known.
    ///   - isMask: Whether it is the transparency of another, which a JPEG would leave stained.
    func compressed(_ settings: CompressionSettings, shownAt size: CGSize?, isMask: Bool) -> (entries: [String: PDFObject], data: Data)? {
        var image = self
        if let target = settings.resolutionPpi, let size, size.width > 0, size.height > 0 {
            // The coarser of the two directions, so that neither gets less than asked for.
            let resolutionPpi = min(Double(width) / size.width, Double(height) / size.height) * 72
            if resolutionPpi > Double(target) * CompressionSettings.excess { image.scale(by: Double(target) / resolutionPpi) }
        }
        var entries = image.entries
        entries["Width"] = .number("\(image.width)")
        entries["Height"] = .number("\(image.height)")
        let lossless = isJPEG && !isMask ? nil : image.lossless()
        if !isMask, isJPEG || settings.convertsToJPEG, let jpeg = image.jpeg(quality: settings.jpegQuality.compressionQuality),
           jpeg.count < lossless?.data.count ?? .max {
            // One already as coarse as asked for would only lose more, for bytes that are hardly fewer.
            if image.width == width, image.height == height, let coarseness, let asked = Self.coarseness(ofJPEG: jpeg),
               coarseness >= asked { return nil }
            entries["Filter"] = .name("DCTDecode")
            return (entries, jpeg)
        }
        guard let lossless else { return nil }
        // A list of colors is smaller than the colors themselves; then the image stays as it was, packed anew.
        entries["Filter"] = .name("FlateDecode")
        entries["DecodeParms"] = lossless.parameters
        return (entries, lossless.data)
    }

    private mutating func scale(by factor: Double) {
        let newWidth = max(1, Int((Double(width) * factor).rounded())), newHeight = max(1, Int((Double(height) * factor).rounded()))
        guard newWidth < width || newHeight < height else { return }
        var scaled = [UInt8](repeating: 0, count: newWidth * newHeight * componentCount)
        // One kind of value at a time, whatever it stands for.
        for component in 0..<componentCount {
            var plane = [UInt8](repeating: 0, count: width * height), small = [UInt8](repeating: 0, count: newWidth * newHeight)
            for index in plane.indices { plane[index] = values[index * componentCount + component] }
            let error = plane.withUnsafeMutableBytes { plane in
                small.withUnsafeMutableBytes { small in
                    var from = vImage_Buffer(data: plane.baseAddress, height: vImagePixelCount(height), width: vImagePixelCount(width), rowBytes: width)
                    var to = vImage_Buffer(data: small.baseAddress, height: vImagePixelCount(newHeight), width: vImagePixelCount(newWidth), rowBytes: newWidth)
                    return vImageScale_Planar8(&from, &to, nil, vImage_Flags(kvImageHighQualityResampling))
                }
            }
            guard error == kvImageNoError else { return }
            for index in small.indices { scaled[index * componentCount + component] = small[index] }
        }
        (width, height, values) = (newWidth, newHeight, scaled)
    }

    /// Packed without loss the way a PNG is: each value as its difference from those beside and above it, where
    /// that is smaller.
    private func lossless() -> (data: Data, parameters: PDFObject?) {
        let plain = Flate.compress(Data(values))
        let rowBytes = width * componentCount
        var rows = [UInt8]()
        rows.reserveCapacity((rowBytes + 1) * height)
        values.withUnsafeBufferPointer { values in
            var row = [UInt8](repeating: 0, count: rowBytes)
            for y in 0..<height {
                let start = y * rowBytes
                for x in 0..<rowBytes {
                    let left = x >= componentCount ? Int(values[start + x - componentCount]) : 0
                    let above = y > 0 ? Int(values[start + x - rowBytes]) : 0
                    let corner = x >= componentCount && y > 0 ? Int(values[start + x - rowBytes - componentCount]) : 0
                    // The nearest of the three to where they point.
                    let point = left + above - corner
                    let (toLeft, toAbove, toCorner) = (abs(point - left), abs(point - above), abs(point - corner))
                    let nearest = toLeft <= toAbove && toLeft <= toCorner ? left : toAbove <= toCorner ? above : corner
                    row[x] = values[start + x] &- UInt8(nearest)
                }
                // 4: the kind of difference made above.
                rows.append(4)
                rows.append(contentsOf: row)
            }
        }
        let differences = Flate.compress(Data(rows))
        guard differences.count < plain.count else { return (plain, nil) }
        return (differences, .dictionary(["Predictor": .number("15"), "Colors": .number("\(componentCount)"),
                                          "BitsPerComponent": .number("8"), "Columns": .number("\(width)")]))
    }
}
