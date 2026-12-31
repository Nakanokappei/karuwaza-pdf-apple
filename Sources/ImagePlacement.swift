import CoreGraphics
import Foundation

/// Finds how large each picture of a PDF is shown, by going through the drawing of its pages: the pixels of a
/// picture say nothing about its resolution by themselves.
struct ImagePlacement {
    private let file: PDFObjects
    /// The largest size each picture is drawn at, in points.
    private(set) var sizes: [Int: CGSize] = [:]
    /// How often each picture is drawn, as far as that is looked for.
    private(set) var useCounts: [Int: Int] = [:]
    /// Pictures that are also drawn where their size is not looked for, such as in a pattern.
    private(set) var unmeasured: Set<Int> = []
    /// How many drawings within drawings are gone through, at most: a crafted file could multiply them without end.
    private var formsLeft = 100_000
    /// Whether there are pictures among the resources, or in the drawings there.
    private var hasImages: [PDFObject: Bool] = [:]

    init(_ file: PDFObjects) {
        self.file = file
        for (id, object) in file.objects.sorted(by: { $0.key < $1.key }) {
            guard !Task.isCancelled else { return }
            guard let page = object.dictionary, page["Type"]?.name == "Page" else { continue }
            // A page can count in units larger than a point.
            let unit = file.resolve(page["UserUnit"])?.double ?? 1
            let space = CGAffineTransform(scaleX: unit, y: unit)
            let contents = file.resolve(page["Contents"])?.array ?? [page["Contents"] ?? .null]
            draw(contents.compactMap(\.reference), resources: inherited("Resources", ofPage: id), space: space, depth: 0)
            // Notes, stamps and fields are drawings of their own, fitted into their frames.
            for annotation in file.resolve(page["Annots"])?.array ?? [] {
                guard let annotation = file.resolve(annotation)?.dictionary, let frame = rect(annotation["Rect"]) else { continue }
                for appearance in file.resolve(annotation["AP"])?.dictionary?.values.map({ $0 }) ?? [] {
                    let states = file.streams[appearance.reference ?? 0] == nil
                        ? file.resolve(appearance)?.dictionary?.values.compactMap(\.reference) ?? [] : [appearance.reference!]
                    for state in states {
                        guard let form = file[state], let box = rect(form["BBox"])?.applying(matrix(form["Matrix"])),
                              box.width > 0, box.height > 0 else { continue }
                        drawForm(state, resources: nil, space: CGAffineTransform(scaleX: frame.width / box.width, y: frame.height / box.height)
                            .concatenating(space), depth: 0)
                    }
                }
            }
        }
    }

    private func inherited(_ key: String, ofPage id: Int) -> PDFObject? {
        var node = file[id]
        for _ in 0..<50 {
            if let value = node?[key] { return value }
            node = file.resolve(node?["Parent"])?.dictionary
        }
        return nil
    }

    private func rect(_ object: PDFObject?) -> CGRect? {
        guard let sides = file.resolve(object)?.array?.compactMap({ file.resolve($0)?.double }), sides.count == 4 else { return nil }
        return CGRect(from: CGPoint(x: sides[0], y: sides[1]), to: CGPoint(x: sides[2], y: sides[3]))
    }

    private func matrix(_ object: PDFObject?) -> CGAffineTransform {
        guard let m = file.resolve(object)?.array?.compactMap({ file.resolve($0)?.double }), m.count == 6 else { return .identity }
        return CGAffineTransform(a: m[0], b: m[1], c: m[2], d: m[3], tx: m[4], ty: m[5])
    }

    // MARK: Going through a drawing

    private mutating func drawForm(_ id: Int, resources: PDFObject?, space: CGAffineTransform, depth: Int) {
        guard depth < 12, formsLeft > 0, let form = file[id] else { return }
        formsLeft -= 1
        // One without resources of its own uses those of the page.
        draw([id], resources: form["Resources"] ?? resources, space: matrix(form["Matrix"]).concatenating(space), depth: depth + 1)
    }

    private mutating func draw(_ streams: [Int], resources: PDFObject?, space: CGAffineTransform, depth: Int) {
        guard let resources, let entries = file.resolve(resources)?.dictionary, mayDrawImages(resources) else { return }
        for pattern in file.resolve(entries["Pattern"])?.dictionary?.values.map({ $0 }) ?? [] {
            leaveUnmeasured(imagesIn: file.resolve(pattern)?.dictionary?["Resources"])
        }
        let drawings = file.resolve(entries["XObject"])?.dictionary ?? [:]
        var contents = Data()
        for stream in streams {
            guard let part = file.contents(ofStream: stream) else { return leaveUnmeasured(imagesIn: resources) }
            contents += part + [10]
        }
        for (name, place) in Self.placements(in: contents, space: space) {
            guard let id = drawings[name]?.reference else { continue }
            if file[id]?["Subtype"]?.name == "Image" {
                let width = hypot(place.a, place.b), height = hypot(place.c, place.d), size = sizes[id] ?? .zero
                sizes[id] = CGSize(width: max(size.width, width), height: max(size.height, height))
                useCounts[id, default: 0] += 1
            } else {
                drawForm(id, resources: resources, space: place, depth: depth)
            }
        }
    }

    /// Going through a long drawing is only worth it when a picture may come up.
    private mutating func mayDrawImages(_ resources: PDFObject, depth: Int = 0) -> Bool {
        if let known = hasImages[resources] { return known }
        guard depth < 12 else { return true }
        // For one that leads back to itself.
        hasImages[resources] = false
        let entries = file.resolve(resources)?.dictionary
        var found = false
        for drawing in file.resolve(entries?["XObject"])?.dictionary?.values.map({ $0 }) ?? [] where !found {
            let drawing = file.resolve(drawing)?.dictionary
            found = drawing?["Subtype"]?.name == "Image" || drawing?["Resources"].map { mayDrawImages($0, depth: depth + 1) } == true
        }
        if !found { found = file.resolve(entries?["Pattern"])?.dictionary?.isEmpty == false }
        hasImages[resources] = found
        return found
    }

    private mutating func leaveUnmeasured(imagesIn resources: PDFObject?, depth: Int = 0) {
        guard depth < 12 else { return }
        for drawing in file.resolve(file.resolve(resources)?.dictionary?["XObject"])?.dictionary?.values.compactMap(\.reference) ?? [] {
            if file[drawing]?["Subtype"]?.name == "Image" {
                unmeasured.insert(drawing)
            } else {
                leaveUnmeasured(imagesIn: file[drawing]?["Resources"], depth: depth + 1)
            }
        }
    }

    /// The pictures and forms drawn, by name, each with the space its square of one by one is drawn in.
    static func placements(in contents: Data, space: CGAffineTransform) -> [(name: String, space: CGAffineTransform)] {
        [UInt8](contents).withUnsafeBufferPointer { bytes in
            var reader = PDFObjectReader(bytes: bytes, position: 0)
            var found: [(String, CGAffineTransform)] = [], space = space, kept: [CGAffineTransform] = []
            var name = "", numbers: [Double] = []
            while true {
                reader.skipSpace()
                guard reader.position < bytes.count else { return found }
                switch bytes[reader.position] {
                case UInt8(ascii: "("):
                    reader.skipString()
                case UInt8(ascii: "/"):
                    reader.position += 1
                    name = reader.word()
                case UInt8(ascii: "<") where reader.position + 1 < bytes.count && bytes[reader.position + 1] != UInt8(ascii: "<"):
                    while reader.position < bytes.count, bytes[reader.position] != UInt8(ascii: ">") { reader.position += 1 }
                case let byte where PDFObjectReader.isDelimiter(byte):
                    reader.position += 1
                case UInt8(ascii: "0")...UInt8(ascii: "9"), UInt8(ascii: "-"), UInt8(ascii: "+"), UInt8(ascii: "."):
                    numbers.append(number(&reader))
                default:
                    switch reader.word() {
                    case "q": kept.append(space)
                    case "Q": space = kept.popLast() ?? space
                    case "cm" where numbers.count >= 6:
                        let m = Array(numbers.suffix(6))
                        space = CGAffineTransform(a: m[0], b: m[1], c: m[2], d: m[3], tx: m[4], ty: m[5]).concatenating(space)
                    case "Do": found.append((name, space))
                    case "ID": skipInlineImage(&reader)
                    default: break
                    }
                    numbers.removeAll(keepingCapacity: true)
                }
            }
        }
    }

    /// Read here digit by digit: a page can hold millions of numbers.
    private static func number(_ reader: inout PDFObjectReader) -> Double {
        var value = 0.0, step = 0.0, isNegative = false
        while reader.position < reader.bytes.count {
            let byte = reader.bytes[reader.position]
            switch byte {
            case UInt8(ascii: "0")...UInt8(ascii: "9"):
                let digit = Double(byte - UInt8(ascii: "0"))
                if step == 0 { value = value * 10 + digit } else { value += digit * step; step /= 10 }
            case UInt8(ascii: "."): step = 0.1
            case UInt8(ascii: "-"): isNegative = true
            case UInt8(ascii: "+"): break
            default: return isNegative ? -value : value
            }
            reader.position += 1
        }
        return isNegative ? -value : value
    }

    /// Passes over a picture written into the drawing itself, up to the EI that stands alone after it.
    private static func skipInlineImage(_ reader: inout PDFObjectReader) {
        let bytes = reader.bytes
        reader.position += 1
        while reader.position + 2 < bytes.count {
            if PDFObjectReader.isSpace(bytes[reader.position]), bytes[reader.position + 1] == UInt8(ascii: "E"),
               bytes[reader.position + 2] == UInt8(ascii: "I"),
               reader.position + 3 == bytes.count || PDFObjectReader.isSpace(bytes[reader.position + 3]) {
                reader.position += 3
                return
            }
            reader.position += 1
        }
        reader.position = bytes.count
    }
}
