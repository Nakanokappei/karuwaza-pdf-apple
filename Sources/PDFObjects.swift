import Foundation
import zlib

// The objects a PDF is made of, for Compress PDF: PDFKit has no way to change the picture of a page or to leave
// something out of a file. For that, only what PDFKit itself has written is read here (`dataRepresentation`), which is
// always of the plain kind: a table of all objects at the end, and no objects packed into others. Any file goes
// through PDFKit first, which also mends damaged ones and leaves out what no page uses.
//
// Save writes a file anew with the same objects (WrittenAnew.swift). Those come from any file, read by `PDFStructure`.

/// One object. Numbers, names and strings are kept as written in the file.
indirect enum PDFObject: Hashable, Sendable {
    case null
    case bool(Bool)
    case number(String)
    /// Without the slash.
    case name(String)
    /// With the brackets around it.
    case string(Data)
    case array([PDFObject])
    case dictionary([String: PDFObject])
    case reference(Int)

    var name: String? { if case let .name(name) = self { name } else { nil } }
    var int: Int? { if case let .number(number) = self { Int(number) } else { nil } }
    var array: [PDFObject]? { if case let .array(array) = self { array } else { nil } }
    var dictionary: [String: PDFObject]? { if case let .dictionary(dictionary) = self { dictionary } else { nil } }
    var reference: Int? { if case let .reference(id) = self { id } else { nil } }
    /// Not for sizes and places in a file, which are whole numbers.
    var double: Double? { if case let .number(number) = self { Double(number) } else { nil } }

    /// Every reference in it, led to another object.
    func mapReferences(_ map: (Int) -> Int) -> PDFObject {
        switch self {
        case let .reference(id): .reference(map(id))
        case let .array(items): .array(items.map { $0.mapReferences(map) })
        case let .dictionary(entries): .dictionary(entries.mapValues { $0.mapReferences(map) })
        default: self
        }
    }

    func forEachReference(_ visit: (Int) -> Void) {
        switch self {
        case let .reference(id): visit(id)
        case let .array(items): items.forEach { $0.forEachReference(visit) }
        // In a fixed order, so that the same file comes out the same.
        case let .dictionary(entries): entries.sorted { $0.key < $1.key }.forEach { $0.value.forEachReference(visit) }
        default: break
        }
    }

    func write(to out: inout Data) {
        switch self {
        case .null: out.append(contentsOf: "null".utf8)
        case let .bool(value): out.append(contentsOf: (value ? "true" : "false").utf8)
        case let .number(number): out.append(contentsOf: number.utf8)
        case let .name(name): out.append(contentsOf: "/\(name)".utf8)
        case let .string(string): out.append(string)
        case let .reference(id): out.append(contentsOf: "\(id) 0 R".utf8)
        case let .array(items):
            out.append(UInt8(ascii: "["))
            for (index, item) in items.enumerated() {
                if index > 0 { out.append(UInt8(ascii: " ")) }
                item.write(to: &out)
            }
            out.append(UInt8(ascii: "]"))
        case let .dictionary(entries):
            out.append(contentsOf: "<<".utf8)
            for (key, value) in entries.sorted(by: { $0.key < $1.key }) {
                out.append(contentsOf: "/\(key) ".utf8)
                value.write(to: &out)
            }
            out.append(contentsOf: ">>".utf8)
        }
    }
}

/// Reads objects one after another out of the bytes of a file.
struct PDFObjectReader {
    enum Failure: Error { case malformed }

    let bytes: UnsafeBufferPointer<UInt8>
    var position: Int

    static func isSpace(_ byte: UInt8) -> Bool { byte == 32 || (9...13).contains(byte) || byte == 0 }
    static func isDelimiter(_ byte: UInt8) -> Bool { "()<>[]{}/%".utf8.contains(byte) }

    mutating func skipSpace() {
        while position < bytes.count {
            if bytes[position] == UInt8(ascii: "%") {
                while position < bytes.count, bytes[position] != 10, bytes[position] != 13 { position += 1 }
            } else if Self.isSpace(bytes[position]) {
                position += 1
            } else {
                return
            }
        }
    }

    /// The characters up to the next space or bracket.
    mutating func word() -> String {
        let start = position
        while position < bytes.count, !Self.isSpace(bytes[position]), !Self.isDelimiter(bytes[position]) { position += 1 }
        return String(decoding: bytes[start..<position], as: UTF8.self)
    }

    /// Whether this word comes next, which is then passed over.
    mutating func skips(_ word: String) -> Bool {
        skipSpace()
        guard position + word.utf8.count <= bytes.count, bytes[position..<(position + word.utf8.count)].elementsEqual(word.utf8) else { return false }
        position += word.utf8.count
        return true
    }

    mutating func int() throws -> Int {
        skipSpace()
        guard let number = Int(word()) else { throw Failure.malformed }
        return number
    }

    /// - Parameter depth: How many brackets are open, limited for a crafted file.
    mutating func object(depth: Int = 0) throws -> PDFObject {
        skipSpace()
        guard position < bytes.count, depth < 200 else { throw Failure.malformed }
        switch bytes[position] {
        case UInt8(ascii: "/"):
            position += 1
            return .name(word())
        case UInt8(ascii: "("):
            let start = position
            skipString()
            return .string(Data(bytes[start..<position]))
        case UInt8(ascii: "["):
            position += 1
            var items: [PDFObject] = []
            while !skips("]") { items.append(try object(depth: depth + 1)) }
            return .array(items)
        case UInt8(ascii: "<"):
            guard position + 1 < bytes.count, bytes[position + 1] == UInt8(ascii: "<") else {
                let start = position
                while position < bytes.count, bytes[position] != UInt8(ascii: ">") { position += 1 }
                position = min(position + 1, bytes.count)
                return .string(Data(bytes[start..<position]))
            }
            position += 2
            var entries: [String: PDFObject] = [:]
            while !skips(">>") {
                guard case let .name(key) = try object(depth: depth + 1) else { throw Failure.malformed }
                // PDFKit leaves out the file of an attachment on a page, but writes the name before it.
                if skips(">>") { break }
                entries[key] = try object(depth: depth + 1)
            }
            return .dictionary(entries)
        default:
            let word = word()
            switch word {
            case "true": return .bool(true)
            case "false": return .bool(false)
            case "null": return .null
            default: break
            }
            guard Double(word) != nil else { throw Failure.malformed }
            // "12 0 R" is a reference; anything else leaves the number alone.
            let afterNumber = position
            if let id = Int(word), id > 0 {
                skipSpace()
                if self.word() == "0" {
                    skipSpace()
                    if self.word() == "R" { return .reference(id) }
                }
                position = afterNumber
            }
            return .number(word)
        }
    }

    /// Passes over a string in round brackets, which may hold others.
    mutating func skipString() {
        var open = 0
        while position < bytes.count {
            switch bytes[position] {
            case UInt8(ascii: "\\"): position += 1
            case UInt8(ascii: "("): open += 1
            case UInt8(ascii: ")"): open -= 1
            default: break
            }
            position += 1
            if open == 0 { break }
        }
        position = min(position, bytes.count)
    }
}

/// All objects of a file.
struct PDFObjects: Sendable {
    var objects: [Int: PDFObject] = [:]
    /// The bytes of those that are streams, as they are in the file.
    var streams: [Int: Data] = [:]
    var trailer: [String: PDFObject] = [:]

    init(objects: [Int: PDFObject], streams: [Int: Data], trailer: [String: PDFObject]) {
        (self.objects, self.streams, self.trailer) = (objects, streams, trailer)
    }

    /// - Throws: When it is not written the way PDFKit does.
    init(_ data: Data) throws {
        let contents = [UInt8](data)
        guard let end = data.range(of: Data("startxref".utf8), options: .backwards) else { throw PDFObjectReader.Failure.malformed }
        try contents.withUnsafeBufferPointer { bytes in
            var reader = PDFObjectReader(bytes: bytes, position: end.upperBound - data.startIndex)
            reader.position = try reader.int()
            guard (0..<bytes.count).contains(reader.position), reader.skips("xref") else { throw PDFObjectReader.Failure.malformed }
            var places: [Int: Int] = [:]
            while !reader.skips("trailer") {
                let first = try reader.int(), count = try reader.int()
                guard first >= 0, count >= 0, count < bytes.count else { throw PDFObjectReader.Failure.malformed }
                for id in first..<(first + count) {
                    let place = try reader.int()
                    _ = try reader.int()
                    if reader.skips("n") {
                        // PDFKit lists objects it did not write as if they were at the beginning.
                        if place > 0 { places[id] = place }
                    } else if !reader.skips("f") {
                        throw PDFObjectReader.Failure.malformed
                    }
                }
            }
            guard let trailer = try reader.object().dictionary, trailer["Prev"] == nil, trailer["Encrypt"] == nil else {
                throw PDFObjectReader.Failure.malformed
            }
            self.trailer = trailer
            var streamPlaces: [Int: Int] = [:]
            for (id, place) in places {
                guard (0..<bytes.count).contains(place) else { throw PDFObjectReader.Failure.malformed }
                reader.position = place
                guard try reader.int() == id, try reader.int() == 0, reader.skips("obj") else { throw PDFObjectReader.Failure.malformed }
                objects[id] = try reader.object()
                if reader.skips("stream") {
                    // The line ends before the bytes begin.
                    if reader.position < bytes.count, bytes[reader.position] == 13 { reader.position += 1 }
                    if reader.position < bytes.count, bytes[reader.position] == 10 { reader.position += 1 }
                    streamPlaces[id] = reader.position
                }
            }
            for (id, place) in streamPlaces {
                guard let length = resolve(objects[id]?.dictionary?["Length"])?.int, length >= 0, length <= bytes.count - place else {
                    throw PDFObjectReader.Failure.malformed
                }
                streams[id] = Data(bytes[place..<(place + length)])
            }
        }
        guard catalog != nil else { throw PDFObjectReader.Failure.malformed }
    }

    /// The object itself, where there may be a reference to it.
    func resolve(_ object: PDFObject?) -> PDFObject? {
        guard case let .reference(id) = object else { return object }
        return objects[id]
    }

    subscript(id: Int) -> [String: PDFObject]? {
        get { objects[id]?.dictionary }
        set { objects[id] = newValue.map(PDFObject.dictionary) }
    }

    var catalog: [String: PDFObject]? {
        get { resolve(trailer["Root"])?.dictionary }
        set { if let id = trailer["Root"]?.reference { self[id] = newValue } }
    }

    /// The bytes of a stream as they are meant. Nil when they are coded in a way not known here.
    func contents(ofStream id: Int) -> Data? {
        guard let entries = self[id], let stream = streams[id], entries["DecodeParms"] == nil else { return nil }
        var filter = resolve(entries["Filter"])
        if let filters = filter?.array, filters.count <= 1 { filter = resolve(filters.first) }
        if filter == nil { return stream }
        return filter?.name == "FlateDecode" ? Flate.decompress(stream) : nil
    }

    // MARK: Leaving out and joining

    mutating func mapDictionaries(_ change: (inout [String: PDFObject]) -> Void) {
        for id in Array(objects.keys) {
            guard var entries = self[id] else { continue }
            change(&entries)
            self[id] = entries
        }
    }

    /// Joins objects that say the same, such as the font that each of several files put together
    /// brought along. Only kinds that nothing tells apart by which one it is: not pages or fields.
    mutating func joinDuplicates() {
        struct Contents: Hashable { let object: PDFObject, stream: Data? }
        let kinds: Set = ["Font", "FontDescriptor", "ExtGState"]
        // Fonts can be seen to be the same once what they are made of has been joined, and so on.
        for _ in 0..<8 {
            var firstOnes: [Contents: Int] = [:], stands: [Int: Int] = [:]
            for id in objects.keys.sorted() {
                guard let object = objects[id], streams[id] != nil || kinds.contains(object.dictionary?["Type"]?.name ?? "") else { continue }
                let contents = Contents(object: object, stream: streams[id])
                if let first = firstOnes[contents] { stands[id] = first } else { firstOnes[contents] = id }
            }
            guard !stands.isEmpty else { return }
            for id in stands.keys { (objects[id], streams[id]) = (nil, nil) }
            objects = objects.mapValues { $0.mapReferences { stands[$0] ?? $0 } }
        }
    }

    // MARK: Writing

    /// A file of its own with one page, which an image of this one fills. The page is one by one point.
    func fileShowing(_ image: Int) -> Data {
        var file = self
        let first = (objects.keys.max() ?? 0) + 1, catalog = first, pages = first + 1, page = first + 2, contents = first + 3
        file.trailer = ["Root": .reference(catalog)]
        file[catalog] = ["Type": .name("Catalog"), "Pages": .reference(pages)]
        file[pages] = ["Type": .name("Pages"), "Kids": .array([.reference(page)]), "Count": .number("1")]
        file[page] = ["Type": .name("Page"), "Parent": .reference(pages), "Contents": .reference(contents),
                      "MediaBox": .array(["0", "0", "1", "1"].map(PDFObject.number)),
                      "Resources": .dictionary(["XObject": .dictionary(["Image": .reference(image)])])]
        file[contents] = [:]
        file.streams[contents] = Data("/Image Do".utf8)
        return file.fileData()
    }

    /// The file with the objects that are led to from its beginning, the small ones packed together.
    func fileData() -> Data {
        // Only encryption can fail.
        fileData(version: "1.5", protection: nil) ?? Data()
    }

    /// The same, encrypted when there is a protection. Nil when that fails.
    func fileData(version: String, protection: FileProtection?) -> Data? {
        // Numbered anew in the order they are met.
        var order: [Int] = [], numbers: [Int: Int] = [:]
        func meet(_ id: Int) {
            guard numbers[id] == nil, objects[id] != nil else { return }
            order.append(id)
            numbers[id] = order.count
        }
        for key in ["Root", "Info"] { trailer[key]?.forEachReference(meet) }
        // What belongs to the table the objects were read from is not said of the new one.
        let trailer = trailer.filter { !AppendedSave.sectionKeys.contains($0.key) && $0.key != "Encrypt" }
        for (key, value) in trailer.sorted(by: { $0.key < $1.key }) where !["Root", "Info"].contains(key) { value.forEachReference(meet) }
        var next = 0
        while next < order.count {
            objects[order[next]]?.forEachReference(meet)
            next += 1
        }
        // One that leads nowhere is the same as null, which 0 stands for here.
        func renumbered(_ object: PDFObject) -> PDFObject { object.mapReferences { numbers[$0] ?? 0 } }

        var out = Data("%PDF-\(version)\n%".utf8) + Data([0xE2, 0xE3, 0xCF, 0xD3, 10])
        /// Where each object is: its place in the file, or the pack it is in and its place there.
        var places: [(kind: UInt8, UInt32, UInt16)] = [(0, 0, 65535)]
        func writeStream(_ id: Int, _ entries: [String: PDFObject], _ data: Data, isLeftOpen: Bool = false) -> Bool {
            var entries = entries, data = data
            if let protection, !isLeftOpen {
                guard let encrypted = protection.encrypted(entries, data, of: id) else { return false }
                (entries, data) = encrypted
            }
            entries["Length"] = .number("\(data.count)")
            out.append(contentsOf: "\(id) 0 obj\n".utf8)
            PDFObject.dictionary(entries).write(to: &out)
            out.append(contentsOf: "\nstream\n".utf8)
            out.append(data)
            out.append(contentsOf: "\nendstream\nendobj\n".utf8)
            return true
        }
        places += Array(repeating: (0, 0, 0), count: order.count)
        var small: [Int] = []
        for id in order {
            guard let stream = streams[id], let entries = self[id], case let .dictionary(renumbered) = renumbered(.dictionary(entries)) else {
                small.append(id)
                continue
            }
            places[numbers[id]!] = (1, UInt32(out.count), 0)
            guard writeStream(numbers[id]!, renumbered, stream) else { return nil }
        }
        for start in stride(from: 0, to: small.count, by: 200) {
            let pack = small[start..<min(start + 200, small.count)], packNumber = places.count
            var index = "", bodies = Data()
            for (place, id) in pack.enumerated() {
                index += "\(numbers[id]!) \(bodies.count) "
                renumbered(objects[id]!).write(to: &bodies)
                bodies.append(10)
                places[numbers[id]!] = (2, UInt32(packNumber), UInt16(place))
            }
            places.append((1, UInt32(out.count), 0))
            guard writeStream(packNumber, ["Type": .name("ObjStm"), "N": .number("\(pack.count)"), "First": .number("\(index.utf8.count)"),
                                           "Filter": .name("FlateDecode")], Flate.compress(Data(index.utf8) + bodies)) else { return nil }
        }
        // What tells of the encryption is not encrypted, and so is not packed either.
        var encryption: PDFObject?
        if let protection {
            let number = places.count
            encryption = .reference(number)
            places.append((1, UInt32(out.count), 0))
            out.append(Data("\(number) 0 obj\n".utf8) + protection.dictionary.written + Data("\nendobj\n".utf8))
        }
        // The table of all these, itself an object.
        let tableNumber = places.count, tablePlace = out.count
        places.append((1, UInt32(tablePlace), 0))
        var table = Data(capacity: places.count * 7)
        for (kind, place, detail) in places {
            table.append(kind)
            withUnsafeBytes(of: place.bigEndian) { table.append(contentsOf: $0) }
            withUnsafeBytes(of: detail.bigEndian) { table.append(contentsOf: $0) }
        }
        var entries: [String: PDFObject] = ["Type": .name("XRef"), "Size": .number("\(places.count)"), "Filter": .name("FlateDecode"),
                                            "W": .array(["1", "4", "2"].map(PDFObject.number))]
        for (key, value) in trailer { entries[key] = renumbered(value) }
        entries["Encrypt"] = encryption
        _ = writeStream(tableNumber, entries, Flate.compress(table), isLeftOpen: true)
        out.append(contentsOf: "startxref\n\(tablePlace)\n%%EOF\n".utf8)
        return out
    }
}

/// The compression of almost everything in a PDF, and of a PNG.
enum Flate {
    /// As small as it gets.
    static func compress(_ data: Data) -> Data {
        var size = compressBound(uLong(data.count))
        var out = Data(count: Int(size))
        let status = out.withUnsafeMutableBytes { out in
            data.withUnsafeBytes { data in
                compress2(out.bindMemory(to: Bytef.self).baseAddress, &size, data.bindMemory(to: Bytef.self).baseAddress,
                          uLong(data.count), Z_BEST_COMPRESSION)
            }
        }
        // Only for want of memory, as the room is measured above.
        precondition(status == Z_OK)
        return out.prefix(Int(size))
    }

    /// Nil when it is damaged.
    /// - Parameter mostBytes: A small file can be made to grow without end.
    static func decompress(_ data: Data, mostBytes: Int = 1 << 30) -> Data? {
        var stream = z_stream()
        guard inflateInit_(&stream, ZLIB_VERSION, Int32(MemoryLayout<z_stream>.size)) == Z_OK else { return nil }
        defer { inflateEnd(&stream) }
        var out = Data(), piece = [UInt8](repeating: 0, count: 1 << 16), status = Z_OK
        data.withUnsafeBytes { bytes in
            stream.next_in = UnsafeMutablePointer(mutating: bytes.bindMemory(to: Bytef.self).baseAddress)
            stream.avail_in = uInt(bytes.count)
            while status == Z_OK, out.count <= mostBytes {
                piece.withUnsafeMutableBufferPointer { piece in
                    stream.next_out = piece.baseAddress
                    stream.avail_out = uInt(piece.count)
                    status = inflate(&stream, Z_NO_FLUSH)
                    out.append(piece.baseAddress!, count: piece.count - Int(stream.avail_out))
                }
            }
        }
        return status == Z_STREAM_END ? out : nil
    }
}
