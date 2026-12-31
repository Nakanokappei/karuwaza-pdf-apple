import Compression
import Foundation

/// Where the objects of a PDF file are, read from its bytes: what adding to a file takes and
/// PDFKit and Core Graphics do not tell (object numbers, the trailer, the cross-reference
/// sections). It reads no more than that, and nothing is repaired: whatever does not hold together
/// makes it nil, and the file is then not added to.
struct PDFStructure {
    /// Where an object is.
    enum Place: Equatable {
        case free
        case inFile(offset: Int, generation: Int)
        /// At a position among the objects packed into an object stream.
        case inStream(number: Int, index: Int)
    }

    /// A reference to an object: "4 0 R".
    struct Reference: Equatable {
        let number: Int
        let generation: Int
    }

    let bytes: Data
    /// The newest trailer, or the dictionary of the newest cross-reference stream, which stands for it.
    private(set) var trailer = PDFRawDictionary()
    /// True when the newest section is a cross-reference stream. A section added has to be of the same kind.
    private(set) var usesCrossReferenceStream = false
    /// Where the newest section starts.
    let newestSection: Int
    /// The first number no object has.
    private(set) var firstUnusedNumber = 1
    private var places: [Int: Place] = [:]

    /// The largest number a file may give an object (ISO 32000, annex C).
    private static let largestObjectNumber = 8_388_607

    init?(_ contents: Data) {
        // Positions in the file are counted from zero, which a slice's are not.
        bytes = contents.startIndex == 0 ? contents : Data(contents)
        guard let start = Self.newestSection(in: bytes) else { return nil }
        newestSection = start
        // From the newest section back to the first one. What a newer section says of an object counts.
        var next: Int? = start
        var visited: Set<Int> = []
        while let offset = next {
            guard visited.insert(offset).inserted, let section = readSection(at: offset) else { return nil }
            if offset == start {
                trailer = section.trailer
                usesCrossReferenceStream = section.isStream
            }
            // A file for old and new readers keeps some of a table's objects in a stream beside it.
            if let beside = section.trailer.integer("XRefStm") {
                guard visited.insert(beside).inserted, readSection(at: beside)?.isStream == true else { return nil }
            }
            next = section.trailer.integer("Prev")
            if next == nil, section.trailer["Prev"] != nil { return nil }
        }
        guard let size = trailer.integer("Size"), size <= Self.largestObjectNumber,
              let root = trailer.reference("Root"), dictionary(of: root) != nil else { return nil }
        // /Size is wrong in some files, so the numbers found count too.
        firstUnusedNumber = max(size, (places.keys.max() ?? 0) + 1)
    }

    /// The place the last "startxref" names. Only the end of the file may follow it: a later version
    /// that was cut off would otherwise be passed over, while PDFKit may show it.
    private static func newestSection(in bytes: Data) -> Int? {
        guard let keyword = bytes.range(of: Data("startxref".utf8), options: .backwards) else { return nil }
        var scanner = PDFScanner(bytes, at: keyword.upperBound)
        guard let offset = scanner.integer(), offset > 0, offset < keyword.lowerBound else { return nil }
        // "%%EOF" is a comment to the scanner.
        scanner.skipSpace()
        return scanner.isAtEnd ? offset : nil
    }

    // MARK: Cross-reference sections

    private mutating func readSection(at offset: Int) -> (trailer: PDFRawDictionary, isStream: Bool)? {
        guard offset >= 0, offset < bytes.count else { return nil }
        var scanner = PDFScanner(bytes, at: offset)
        if scanner.keyword("xref") { return readTable(&scanner).map { ($0, false) } }
        return readStream(at: offset).map { ($0, true) }
    }

    /// Notes an object's place, unless a newer section has told of the object.
    private mutating func note(_ place: Place, of number: Int) -> Bool {
        guard number >= 0, number <= Self.largestObjectNumber else { return false }
        if places[number] == nil { places[number] = place }
        return true
    }

    /// A table: runs of "offset generation n", and the trailer after them.
    private mutating func readTable(_ scanner: inout PDFScanner) -> PDFRawDictionary? {
        while !scanner.keyword("trailer") {
            guard let first = scanner.integer(), let count = scanner.integer(), count >= 0 else { return nil }
            for index in 0..<count {
                guard let offset = scanner.integer(), let generation = scanner.integer() else { return nil }
                let isInUse = scanner.keyword("n")
                guard isInUse || scanner.keyword("f"),
                      note(isInUse ? .inFile(offset: offset, generation: generation) : .free, of: first + index)
                else { return nil }
            }
        }
        return scanner.dictionary()
    }

    /// A stream: rows of numbers of fixed widths, for the runs of objects in /Index.
    private mutating func readStream(at offset: Int) -> PDFRawDictionary? {
        guard let stream = stream(at: offset, numbered: nil), stream.dictionary.name("Type") == "XRef",
              let widths = stream.dictionary.integers("W"), widths.count == 3, widths.allSatisfy({ (0...8).contains($0) }),
              let size = stream.dictionary.integer("Size"), let rows = decoded(stream) else { return nil }
        let runs = stream.dictionary["Index"] == nil ? [0, size] : stream.dictionary.integers("Index") ?? []
        let rowWidth = widths.reduce(0, +)
        guard rowWidth > 0, !runs.isEmpty, runs.count.isMultiple(of: 2) else { return nil }

        var position = 0
        /// The number in the next column; nil when it is larger than any place in a file.
        func column(_ width: Int) -> Int? {
            defer { position += width }
            return Int(exactly: rows[position..<position + width].reduce(UInt64(0)) { $0 << 8 | UInt64($1) })
        }
        for run in stride(from: 0, to: runs.count, by: 2) {
            guard runs[run + 1] >= 0, runs[run + 1] <= (rows.count - position) / rowWidth else { return nil }
            for index in 0..<runs[run + 1] {
                guard let kind = column(widths[0]), let second = column(widths[1]), let third = column(widths[2]) else { return nil }
                let place: Place
                // A column of no width stands for kind 1, an object in the file.
                switch widths[0] == 0 ? 1 : kind {
                case 0: place = .free
                case 1: place = .inFile(offset: second, generation: third)
                case 2: place = .inStream(number: second, index: third)
                default: return nil
                }
                guard note(place, of: runs[run] + index) else { return nil }
            }
        }
        return stream.dictionary
    }

    // MARK: Objects

    /// The dictionary an object is, or nil when it is missing or something else.
    func dictionary(of reference: Reference) -> PDFRawDictionary? {
        guard var scanner = scanner(at: reference) else { return nil }
        return scanner.dictionary()
    }

    /// A scanner at the object's value.
    private func scanner(at reference: Reference) -> PDFScanner? {
        switch places[reference.number] {
        case let .inFile(offset, generation):
            // A wrong place is noticed here: another object's number, or none, is found there.
            guard generation == reference.generation, offset > 0, offset < bytes.count else { return nil }
            var scanner = PDFScanner(bytes, at: offset)
            return scanner.objectNumber() == reference ? scanner : nil
        case let .inStream(container, index):
            guard reference.generation == 0, case let .inFile(offset, _) = places[container],
                  let stream = stream(at: offset, numbered: container), stream.dictionary.name("Type") == "ObjStm",
                  let first = stream.dictionary.integer("First"), let count = stream.dictionary.integer("N"),
                  index < count, let content = decoded(stream) else { return nil }
            // Pairs of number and position come before the objects.
            var pairs = PDFScanner(content, at: 0)
            for _ in 0..<index { guard pairs.integer() != nil, pairs.integer() != nil else { return nil } }
            guard pairs.integer() == reference.number, let position = pairs.integer(),
                  first >= 0, position >= 0, first <= content.count, position < content.count - first else { return nil }
            return PDFScanner(content, at: first + position)
        case .free, nil:
            return nil
        }
    }

    private typealias Stream = (dictionary: PDFRawDictionary, content: Data)

    /// The stream object at a place, its content still encoded.
    private func stream(at offset: Int, numbered number: Int?) -> Stream? {
        guard offset > 0, offset < bytes.count else { return nil }
        var scanner = PDFScanner(bytes, at: offset)
        guard let found = scanner.objectNumber(), number == nil || found.number == number,
              let dictionary = scanner.dictionary(), scanner.keyword("stream") else { return nil }
        // The keyword ends with a line feed, alone or after a carriage return.
        if scanner.byte == 0x0D { scanner.position += 1 }
        guard scanner.byte == 0x0A else { return nil }
        let start = scanner.position + 1
        guard let length = length(of: dictionary), length >= 0, length <= bytes.count - start else { return nil }
        var end = PDFScanner(bytes, at: start + length)
        return end.keyword("endstream") ? (dictionary, bytes.subdata(in: start..<start + length)) : nil
    }

    /// A stream's /Length, which may be an object of its own.
    private func length(of dictionary: PDFRawDictionary) -> Int? {
        if let length = dictionary.integer("Length") { return length }
        // Only an object in the file itself: one in a stream would need that stream's length first.
        guard let reference = dictionary.reference("Length"), case .inFile = places[reference.number],
              var scanner = scanner(at: reference) else { return nil }
        return scanner.integer()
    }

    /// A stream's content, for the encodings these streams have: none, or Flate with or without a predictor.
    private func decoded(_ stream: Stream) -> Data? {
        guard stream.dictionary["Filter"] != nil else { return stream.content }
        guard stream.dictionary.name("Filter") == "FlateDecode", let inflated = Self.inflated(stream.content) else { return nil }
        guard let raw = stream.dictionary["DecodeParms"] else { return inflated }
        var scanner = PDFScanner(raw, at: 0)
        // The parameters may stand alone in an array, as the filter may.
        if scanner.byte == UInt8(ascii: "[") { scanner.position += 1 }
        guard let parameters = scanner.dictionary() else { return nil }
        let predictor = parameters.integer("Predictor") ?? 1
        if predictor == 1 { return inflated }
        guard (10...15).contains(predictor), (parameters.integer("Colors") ?? 1) == 1,
              (parameters.integer("BitsPerComponent") ?? 8) == 8 else { return nil }
        return Self.unpredicted(inflated, columns: parameters.integer("Columns") ?? 1)
    }

    /// The most these streams may hold; a small file can claim to hold far more than there is memory for.
    private static let largestInflatedSize = 1 << 28

    /// The bytes of a zlib stream; nil when they are damaged or more than the limit.
    private static func inflated(_ data: Data) -> Data? {
        // The two bytes of its header are not for the decoder.
        let deflated = Data(data.dropFirst(2))
        guard !deflated.isEmpty else { return nil }
        // The size is not told, so the room is made larger until something of it stays free.
        var capacity = max(1 << 16, min(deflated.count, largestInflatedSize / 8) * 8)
        while capacity <= largestInflatedSize {
            var result = Data(count: capacity)
            let count = result.withUnsafeMutableBytes { target in
                deflated.withUnsafeBytes { source in
                    compression_decode_buffer(target.bindMemory(to: UInt8.self).baseAddress!, capacity,
                                              source.bindMemory(to: UInt8.self).baseAddress!, deflated.count,
                                              nil, COMPRESSION_ZLIB)
                }
            }
            if count == 0 { return nil }
            if count < capacity { return result.prefix(count) }
            capacity *= 2
        }
        return nil
    }

    /// Takes back a PNG predictor: each row starts with how it was made from its neighbours.
    private static func unpredicted(_ data: Data, columns: Int) -> Data? {
        guard columns > 0, columns < 1 << 16, data.count.isMultiple(of: columns + 1) else { return nil }
        let source = [UInt8](data)
        var result: [UInt8] = []
        result.reserveCapacity(source.count)
        var above = [UInt8](repeating: 0, count: columns)
        for start in stride(from: 0, to: source.count, by: columns + 1) {
            var row = [UInt8](repeating: 0, count: columns)
            for column in 0..<columns {
                let left = column > 0 ? Int(row[column - 1]) : 0
                let up = Int(above[column])
                let upLeft = column > 0 ? Int(above[column - 1]) : 0
                let predicted: Int
                switch source[start] {
                case 0: predicted = 0
                case 1: predicted = left
                case 2: predicted = up
                case 3: predicted = (left + up) / 2
                case 4:
                    // Paeth: whichever neighbour is nearest to left + up - upLeft.
                    let (a, b, c) = (abs(up - upLeft), abs(left - upLeft), abs(left + up - 2 * upLeft))
                    predicted = a <= b && a <= c ? left : b <= c ? up : upLeft
                default: return nil
                }
                row[column] = source[start + 1 + column] &+ UInt8(predicted)
            }
            result += row
            above = row
        }
        return Data(result)
    }
}

/// A PDF dictionary with its values as the bytes they are written in, so that entries nobody here
/// knows are written again exactly as they were.
struct PDFRawDictionary {
    /// The key without its slash and with its #xx read, the key as written, and the value as written.
    private(set) var entries: [(key: String, writtenKey: Data, value: Data)] = []

    subscript(key: String) -> Data? { entries.last { $0.key == key }?.value }

    /// Sets an entry, in the place it had. The key is one that needs no escaping.
    mutating func set(_ key: String, to value: Data) {
        let entry = (key, Data("/\(key)".utf8), value)
        let place = entries.firstIndex { $0.key == key }
        entries.removeAll { $0.key == key }
        entries.insert(entry, at: min(place ?? entries.count, entries.count))
    }

    mutating func append(key: String, writtenKey: Data, value: Data) {
        entries.append((key, writtenKey, value))
    }

    mutating func remove(_ keys: Set<String>) {
        entries.removeAll { keys.contains($0.key) }
    }

    /// The dictionary as it is written in a file.
    var written: Data {
        entries.reduce(Data("<<".utf8)) { $0 + Data(" ".utf8) + $1.writtenKey + Data(" ".utf8) + $1.value } + Data(" >>".utf8)
    }

    func integer(_ key: String) -> Int? {
        guard let value = self[key] else { return nil }
        var scanner = PDFScanner(value, at: 0)
        guard let number = scanner.integer() else { return nil }
        return scanner.isAtEnd ? number : nil
    }

    func integers(_ key: String) -> [Int]? {
        guard let value = self[key], value.first == UInt8(ascii: "["), value.last == UInt8(ascii: "]") else { return nil }
        var scanner = PDFScanner(Data(value.dropFirst().dropLast()), at: 0)
        var numbers: [Int] = []
        while !scanner.isAtEnd {
            guard let number = scanner.integer() else { return nil }
            numbers.append(number)
            scanner.skipSpace()
        }
        return numbers
    }

    func reference(_ key: String) -> PDFStructure.Reference? {
        guard let value = self[key] else { return nil }
        var scanner = PDFScanner(value, at: 0)
        guard let number = scanner.integer(), let generation = scanner.integer(), scanner.keyword("R") else { return nil }
        return .init(number: number, generation: generation)
    }

    /// A name, also one that is alone in an array, as a single filter may be written.
    func name(_ key: String) -> String? {
        guard let value = self[key] else { return nil }
        var scanner = PDFScanner(value, at: 0)
        let isInArray = scanner.byte == UInt8(ascii: "[")
        if isInArray { scanner.position += 1 }
        guard let name = scanner.name()?.key else { return nil }
        scanner.skipSpace()
        return !isInArray || scanner.byte == UInt8(ascii: "]") ? name : nil
    }
}

/// Reads the pieces PDF files are written in, one after another. A piece that is not there leaves nil.
struct PDFScanner {
    private let bytes: Data
    var position: Int

    /// `bytes` count from zero.
    init(_ bytes: Data, at position: Int) {
        self.bytes = bytes.startIndex == 0 ? bytes : Data(bytes)
        self.position = position
    }

    var isAtEnd: Bool { position >= bytes.count }
    var byte: UInt8? { position < bytes.count ? bytes[position] : nil }

    private static let space: Set<UInt8> = [0x00, 0x09, 0x0A, 0x0C, 0x0D, 0x20]
    private static let delimiters = Set("()<>[]{}/%".utf8)
    /// How deep arrays and dictionaries may lie in each other, against a file made to exhaust the stack.
    private static let deepestNesting = 64

    private var isAtBoundary: Bool { byte.map { Self.space.contains($0) || Self.delimiters.contains($0) } ?? true }

    /// Passes over white space and comments.
    mutating func skipSpace() {
        while let byte {
            if byte == UInt8(ascii: "%") {
                while let byte = self.byte, byte != 0x0A, byte != 0x0D { position += 1 }
            } else if Self.space.contains(byte) {
                position += 1
            } else {
                return
            }
        }
    }

    /// Passes over the word if it comes next.
    mutating func keyword(_ word: String) -> Bool {
        let start = position
        skipSpace()
        for expected in word.utf8 {
            guard byte == expected else { position = start; return false }
            position += 1
        }
        guard isAtBoundary else { position = start; return false }
        return true
    }

    /// A whole number of zero or more; those are all the numbers a file's structure has.
    mutating func integer() -> Int? {
        let start = position
        skipSpace()
        let digits = position
        var value = 0
        while let byte, (0x30...0x39).contains(byte) {
            // Longer than any place in a file.
            guard position - digits < 18 else { position = start; return nil }
            value = value * 10 + Int(byte - 0x30)
            position += 1
        }
        guard position > digits, isAtBoundary else { position = start; return nil }
        return value
    }

    /// What an object starts with: "4 0 obj".
    mutating func objectNumber() -> PDFStructure.Reference? {
        guard let number = integer(), let generation = integer(), keyword("obj") else { return nil }
        return .init(number: number, generation: generation)
    }

    /// A name: with its #xx read, and as written.
    mutating func name() -> (key: String, written: Data)? {
        skipSpace()
        guard byte == UInt8(ascii: "/") else { return nil }
        let start = position
        position += 1
        var characters: [UInt8] = []
        while let byte, !isAtBoundary {
            position += 1
            if byte == UInt8(ascii: "#"), position + 1 < bytes.count,
               let high = Self.hexDigit(bytes[position]), let low = Self.hexDigit(bytes[position + 1]) {
                characters.append(high << 4 | low)
                position += 2
            } else {
                characters.append(byte)
            }
        }
        return (String(decoding: characters, as: UTF8.self), bytes.subdata(in: start..<position))
    }

    private static func hexDigit(_ byte: UInt8) -> UInt8? {
        Character(UnicodeScalar(byte)).hexDigitValue.map(UInt8.init)
    }

    mutating func dictionary() -> PDFRawDictionary? { dictionary(depth: 0) }

    private mutating func dictionary(depth: Int) -> PDFRawDictionary? {
        skipSpace()
        guard isNext("<<") else { return nil }
        position += 2
        var result = PDFRawDictionary()
        while true {
            skipSpace()
            if isNext(">>") {
                position += 2
                return result
            }
            guard let name = name(), let value = value(depth: depth + 1) else { return nil }
            result.append(key: name.key, writtenKey: name.written, value: value)
        }
    }

    private func isNext(_ text: String) -> Bool { bytes[min(position, bytes.count)...].starts(with: text.utf8) }

    /// Any value, as it is written.
    mutating func value() -> Data? { value(depth: 0) }

    private mutating func value(depth: Int) -> Data? {
        guard depth < Self.deepestNesting else { return nil }
        skipSpace()
        let start = position
        guard let byte else { return nil }
        switch byte {
        case UInt8(ascii: "/"):
            guard name() != nil else { return nil }
        case UInt8(ascii: "("):
            guard skipString() else { return nil }
        case UInt8(ascii: "["):
            position += 1
            while true {
                skipSpace()
                if self.byte == UInt8(ascii: "]") { break }
                guard value(depth: depth + 1) != nil else { return nil }
            }
            position += 1
        case UInt8(ascii: "<"):
            if isNext("<<") {
                guard dictionary(depth: depth) != nil else { return nil }
            } else {
                guard let end = bytes[position...].firstIndex(of: UInt8(ascii: ">")) else { return nil }
                position = end + 1
            }
        default:
            // Two whole numbers and an R are one value, a reference.
            if integer() != nil {
                let afterNumber = position
                if integer() == nil || !keyword("R") { position = afterNumber }
            } else {
                while !isAtBoundary { position += 1 }
                guard position > start else { return nil }
            }
        }
        return bytes.subdata(in: start..<position)
    }

    /// Passes over a string in parentheses, which may hold others in pairs, and any after a backslash.
    private mutating func skipString() -> Bool {
        var open = 0
        while let byte {
            position += 1
            switch byte {
            case UInt8(ascii: "\\"): position += 1
            case UInt8(ascii: "("): open += 1
            case UInt8(ascii: ")"):
                open -= 1
                if open == 0 { return position <= bytes.count }
            default: break
            }
        }
        return false
    }
}
