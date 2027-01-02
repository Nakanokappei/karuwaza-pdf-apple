import Foundation

/// What is added after the bytes of a file, the way the PDF format lets a file be changed (an
/// incremental update, ISO 32000 7.5.6): every byte that was there stays, and new objects, or new
/// versions of objects, come behind with a cross-reference section of their own. So everything else in
/// the file is kept, also what neither this app nor PDFKit knows.
///
/// In an encrypted file, what is added is encrypted as the rest is (PDFEncryption.swift).
///
/// The version before stays readable in the file. That is why a file is never saved like this where
/// something has to be gone from it: not after Black Out, and not after a field of Document Info was emptied.
/// Changes are then added in memory only, and the file is written anew from that (WrittenAnew.swift). A deleted
/// annotation is no longer in the document, but its bytes are still in the file.
struct AppendedSave {
    /// What belongs to one cross-reference section or stream alone and is not taken into a new one.
    static let sectionKeys: Set<String> = ["Type", "W", "Index", "Filter", "DecodeParms", "Length", "Size",
                                                   "Prev", "XRefStm", "F", "FFilter", "FDecodeParms", "DL"]

    /// The file that is added to.
    let file: PDFStructure
    private var trailer: PDFRawDictionary
    /// The objects as they will be in the file, encrypted where it is.
    private var objects: [PDFStructure.Reference: Data] = [:]
    /// The dictionaries added, as they are read: one object may be changed for several reasons.
    private(set) var dictionaries: [PDFStructure.Reference: PDFRawDictionary] = [:]
    private var nextNumber: Int

    init(to file: PDFStructure) {
        self.file = file
        trailer = file.trailer
        nextNumber = file.firstUnusedNumber
    }

    var isEmpty: Bool { objects.isEmpty }

    /// The file with these entries set in its information dictionary, or nil when it cannot be added
    /// to: the password does not open it, or its structure does not hold together. The password is
    /// empty for a file that opens without one.
    static func data(appending entries: [String: String], to contents: Data, password: String = "", at time: Date = .now) -> Data? {
        guard let file = PDFStructure(contents, password: password) else { return nil }
        var save = AppendedSave(to: file)
        return save.setInformation(entries, at: time) ? save.data() : nil
    }

    /// The dictionary an object is, as it will be in the file.
    func dictionary(of reference: PDFStructure.Reference) -> PDFRawDictionary? {
        dictionaries[reference] ?? file.dictionary(of: reference)
    }

    /// A value, or what it refers to, as it will be in the file. Of what was added, only dictionaries are found.
    func resolved(_ value: Data?) -> Data? {
        guard let value, let added = PDFStructure.Reference(value).flatMap({ dictionaries[$0] }) else { return file.resolved(value) }
        return added.written
    }

    /// A reference for an object the file does not have yet.
    mutating func newReference() -> PDFStructure.Reference {
        defer { nextNumber += 1 }
        return .init(number: nextNumber, generation: 0)
    }

    /// Adds an object, or a new version of one. `stream` is its content, encoded as its dictionary says.
    /// False when it cannot be encrypted.
    mutating func set(_ reference: PDFStructure.Reference, to value: Data, stream: Data? = nil) -> Bool {
        dictionaries[reference] = PDFRawDictionary(value)
        var (value, stream) = (value, stream)
        if let encryption = file.encryption {
            guard let encrypted = PDFScanner.rewriting(value, string: { text, _ in encryption.encrypted(string: text, of: reference).map(PDFScanner.literal) })
            else { return false }
            value = encrypted
            if let content = stream {
                guard let encrypted = encryption.encrypted(stream: content, of: reference) else { return false }
                stream = encrypted
            }
        }
        if let stream {
            guard var dictionary = PDFRawDictionary(value) else { return false }
            dictionary.set("Length", to: Data("\(stream.count)".utf8))
            value = dictionary.written + Data("\nstream\n".utf8) + stream + Data("\nendstream".utf8)
        }
        objects[reference] = value
        return true
    }

    /// Sets entries of the information dictionary, and the time of the change. A file without one gets one
    /// only for entries. An empty one is taken out, which only helps where the file is then written anew. False when it
    /// cannot be read.
    mutating func setInformation(_ entries: [String: String], at time: Date = .now) -> Bool {
        var information = PDFRawDictionary()
        let reference: PDFStructure.Reference
        if trailer["Info"] != nil {
            // The dictionary keeps its number, and the entries nobody here knows.
            guard let existing = trailer.reference("Info"), let dictionary = file.dictionary(of: existing) else { return false }
            (reference, information) = (existing, dictionary)
        } else {
            guard !entries.isEmpty else { return true }
            reference = newReference()
            trailer.set("Info", to: reference.written)
        }
        for (key, text) in entries.merging(["ModDate": Self.date(time)], uniquingKeysWith: { $1 }).sorted(by: { $0.key < $1.key }) {
            if text.isEmpty { information.remove([key]) } else { information.set(key, to: Self.text(text)) }
        }
        return set(reference, to: information.written)
    }

    /// The file with everything added.
    func data() -> Data? {
        var result = file.bytes
        if result.last != 0x0A { result.append(0x0A) }
        var places: [(reference: PDFStructure.Reference, offset: Int)] = []
        for (reference, value) in objects.sorted(by: { $0.key.number < $1.key.number }) {
            places.append((reference, result.count))
            result += Data("\(reference.number) \(reference.generation) obj\n".utf8) + value + Data("\nendobj\n".utf8)
        }

        var trailer = trailer
        trailer.remove(Self.sectionKeys)
        trailer.set("Prev", to: Data("\(file.newestSection)".utf8))
        if let identifier = trailer["ID"].flatMap(Self.renewed) { trailer.set("ID", to: identifier) }

        // The new section is of the kind the file has, as old and new readers expect.
        let section = result.count
        if file.usesCrossReferenceStream {
            // The stream is an object as well, and tells of itself.
            places.append((.init(number: nextNumber, generation: 0), section))
            let rows = places.flatMap { reference, offset in
                [UInt8(1)] + Self.bigEndian(offset, count: 8) + Self.bigEndian(reference.generation, count: 2)
            }
            trailer.set("Type", to: Data("/XRef".utf8))
            trailer.set("Size", to: Data("\(nextNumber + 1)".utf8))
            trailer.set("W", to: Data("[1 8 2]".utf8))
            trailer.set("Index", to: Data("[\(places.map { "\($0.reference.number) 1" }.joined(separator: " "))]".utf8))
            trailer.set("Length", to: Data("\(rows.count)".utf8))
            result += Data("\(nextNumber) 0 obj\n".utf8) + trailer.written + Data("\nstream\n".utf8)
            result += Data(rows) + Data("\nendstream\nendobj\n".utf8)
        } else {
            // A table has ten digits for a place.
            guard section < 10_000_000_000 else { return nil }
            trailer.set("Size", to: Data("\(nextNumber)".utf8))
            let entries = places.map { reference, offset in
                "\(reference.number) 1\n" + Self.padded(offset, to: 10) + " " + Self.padded(reference.generation, to: 5) + " n \n"
            }
            result += Data("xref\n\(entries.joined())trailer\n".utf8) + trailer.written + Data("\n".utf8)
        }
        return result + Data("startxref\n\(section)\n%%EOF\n".utf8)
    }

    private static func bigEndian(_ value: Int, count: Int) -> [UInt8] {
        (0..<count).reversed().map { UInt8(truncatingIfNeeded: value >> ($0 * 8)) }
    }

    private static func padded(_ value: Int, to width: Int) -> String {
        let digits = String(value)
        return String(repeating: "0", count: max(0, width - digits.count)) + digits
    }

    /// A text as it is written in a file.
    static func text(_ text: String) -> Data { PDFScanner.literal(encoded(text)) }

    /// The bytes of a text: plain where every reader takes the characters alike, otherwise UTF-16.
    private static func encoded(_ text: String) -> Data {
        if text.utf8.allSatisfy({ (0x20...0x7E).contains($0) }) { return Data(text.utf8) }
        return Data(([0xFEFF] + Array(text.utf16)).flatMap { bigEndian(Int($0), count: 2) })
    }

    /// The text of a string in a file: UTF-16 or UTF-8 where it says so, and otherwise read as PDFKit and most
    /// files have it, one byte for a character.
    static func decoded(_ bytes: Data) -> String {
        if bytes.starts(with: [0xFE, 0xFF]) || bytes.starts(with: [0xFF, 0xFE]) { return String(data: bytes, encoding: .utf16) ?? "" }
        if bytes.starts(with: [0xEF, 0xBB, 0xBF]) { return String(decoding: bytes.dropFirst(3), as: UTF8.self) }
        return String(data: bytes, encoding: .windowsCP1252) ?? String(data: bytes, encoding: .isoLatin1) ?? ""
    }

    /// The text a value in a file says when it is a string; nil for any other value.
    static func decodedString(_ value: Data) -> String? { PDFScanner.string(of: value).map(decoded) }

    /// A time as it is written in a file.
    static func date(_ time: Date) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone(identifier: "UTC")
        formatter.dateFormat = "'D:'yyyyMMddHHmmss'Z'"
        return formatter.string(from: time)
    }

    /// The file's identifier for its new version: the first half says which file it is and stays, the
    /// second is a new one for each version. Nil for one that is not two strings.
    static func renewed(_ identifier: Data) -> Data? {
        guard let halves = PDFScanner.elements(of: identifier), halves.count == 2 else { return nil }
        return PDFScanner.array([halves[0], newIdentifier()])
    }

    /// One half of a file's identifier, as no other file has it.
    static func newIdentifier() -> Data {
        withUnsafeBytes(of: UUID().uuid) { PDFScanner.hexadecimalString($0) }
    }
}
