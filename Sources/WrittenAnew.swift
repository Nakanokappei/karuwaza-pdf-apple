import Foundation
import PDFKit

// Writing the whole file anew, where something has to be gone from it or its protection changes: what was added to a
// file leaves the version before readable. The changes are added in memory as for any save (FileAsRead.swift), and then
// only the objects are written that the newest version still leads to. So everything nobody here knows stays, which PDFKit
// would drop, and what was removed is not in the file any more (ContentRemoval.swift).

/// How a file is encrypted as it is written anew.
struct FileProtection {
    let encryption: PDFEncryption
    /// What says so in the file.
    let dictionary: PDFRawDictionary

    /// The protection a file has already. Its passwords and its key stay, so those not known here open it as before.
    init?(of file: PDFStructure) {
        guard let encryption = file.encryption, let dictionary = file.encryptionDictionary else { return nil }
        (self.encryption, self.dictionary) = (encryption, dictionary)
    }

    /// A new one, with AES-256.
    init?(_ settings: PasswordSettings) {
        // With no permissions password nothing is restricted once the document is open.
        let owner = settings.permissionsPassword.isEmpty ? settings.openPassword : settings.permissionsPassword
        guard let (encryption, dictionary) = PDFEncryption.protecting(
            openPassword: settings.openPassword, permissionsPassword: owner,
            permissions: settings.permissionsPassword.isEmpty ? -4 : settings.permissionsInFile) else { return nil }
        (self.encryption, self.dictionary) = (encryption, dictionary)
    }

    /// The entries and the content of a stream as they are in the encrypted file.
    func encrypted(_ entries: [String: PDFObject], _ content: Data, of number: Int) -> ([String: PDFObject], Data)? {
        let object = PDFStructure.Reference(number: number, generation: 0)
        guard case let .dictionary(encrypted)? = PDFObject.dictionary(entries).mapStrings({ encryption.encrypted(string: $0, of: object) }) else { return nil }
        let isLeftOpen = encryption.leavesMetadataOpen && entries["Type"]?.name == "Metadata" || PDFObjects.hasOwnEncryption(entries)
        return isLeftOpen ? (encrypted, content) : encryption.encrypted(stream: content, of: object).map { (encrypted, $0) }
    }
}

extension PasswordSettings {
    /// The permissions as the /P of a file has them: bits that are set allow something, and those without a meaning
    /// are set as the format asks for.
    fileprivate var permissionsInFile: Int32 {
        let bits: [(PDFAccessPermissions, UInt32)] = [
            (.allowsLowQualityPrinting, 1 << 2), (.allowsDocumentChanges, 1 << 3), (.allowsContentCopying, 1 << 4), (.allowsCommenting, 1 << 5),
            (.allowsFormFieldEntry, 1 << 8), (.allowsContentAccessibility, 1 << 9), (.allowsDocumentAssembly, 1 << 10), (.allowsHighQualityPrinting, 1 << 11),
        ]
        return Int32(bitPattern: bits.reduce(0xFFFF_F0C0) { accessPermissions & $1.0.rawValue != 0 ? $0 | $1.1 : $0 })
    }
}

extension PDFObject {
    /// A value as `PDFStructure` gives it. What `has` does not know stands for nothing. Names and strings are spelled in
    /// one way, as those who look for something in the file must find it however it was written.
    init?(_ written: Data, has: (PDFStructure.Reference) -> Bool) {
        guard let plain = PDFScanner.rewriting(written, string: { text, _ in PDFScanner.literal(text) },
                                               reference: { reference, _ in Data((has(reference) ? "\(reference.number) 0 R" : "null").utf8) }),
              let object = [UInt8](plain).withUnsafeBufferPointer({ bytes -> PDFObject? in
                  var reader = PDFObjectReader(bytes: bytes, position: 0)
                  return try? reader.object()
              }) else { return nil }
        self = object.withPlainNames
    }

    /// The bytes a string says.
    var string: Data? {
        guard case let .string(written) = self else { return nil }
        var scanner = PDFScanner(written, at: 0)
        return scanner.string()
    }

    private var withPlainNames: PDFObject {
        switch self {
        case let .name(name): .name(Self.plainName(name))
        case let .array(items): .array(items.map(\.withPlainNames))
        case let .dictionary(entries): .dictionary(Dictionary(entries.map { (Self.plainName($0), $1.withPlainNames) }) { $1 })
        default: self
        }
    }

    /// A name with only those characters escaped that have to be. Most have none.
    static func plainName(_ name: String) -> String {
        guard name.utf8.contains(where: { $0 == UInt8(ascii: "#") || !(0x21...0x7E).contains($0) }) else { return name }
        let written = [UInt8](name.utf8)
        var result = "", index = 0
        while index < written.count {
            var byte = written[index]
            index += 1
            if byte == UInt8(ascii: "#"), index + 1 < written.count, let value = UInt8(String(decoding: written[index...index + 1], as: UTF8.self), radix: 16) {
                byte = value
                index += 2
            }
            let isPlain = (0x21...0x7E).contains(byte) && byte != UInt8(ascii: "#") && !PDFObjectReader.isDelimiter(byte)
            result += isPlain ? String(UnicodeScalar(byte)) : "#" + PDFScanner.hexadecimal(byte)
        }
        return result
    }

    /// The value with other strings. Nil when there is none for one of them. A digital signature is never encrypted.
    fileprivate func mapStrings(_ map: (Data) -> Data?) -> PDFObject? {
        switch self {
        case .string: return string.flatMap(map).map { .string(PDFScanner.literal($0)) }
        case let .array(items):
            var result: [PDFObject] = []
            for item in items { guard let item = item.mapStrings(map) else { return nil }; result.append(item) }
            return .array(result)
        case let .dictionary(entries):
            var result = entries
            for (key, value) in entries where key != "Contents" || entries["ByteRange"] == nil {
                guard let value = value.mapStrings(map) else { return nil }
                result[key] = value
            }
            return .dictionary(result)
        default: return self
        }
    }
}

extension PDFObjects {
    /// The objects of any file that its trailer leads to, by their numbers. Nil when one of them cannot be read.
    init?(_ file: PDFStructure) {
        /// The references met, as a number alone does not tell the generation.
        var met: [PDFStructure.Reference] = [], known: Set<PDFStructure.Reference> = []
        func object(_ value: Data) -> PDFObject? {
            PDFObject(value) { reference in
                guard file.has(reference) else { return false }
                if known.insert(reference).inserted { met.append(reference) }
                return true
            }
        }
        var entries = file.trailer
        entries.remove(AppendedSave.sectionKeys.union(["Encrypt"]))
        guard let trailer = object(entries.written)?.dictionary else { return nil }
        var objects: [Int: PDFObject] = [:], streams: [Int: Data] = [:]
        while let reference = met.popLast() {
            guard let read = file.object(reference), let value = object(read.value) else { return nil }
            objects[reference.number] = value
            streams[reference.number] = read.stream
        }
        self.init(objects: objects, streams: streams, trailer: trailer)
        guard catalog != nil else { return nil }
    }

    /// Whether a stream names how it is encrypted itself.
    static func hasOwnEncryption(_ entries: [String: PDFObject]) -> Bool {
        let filter = entries["Filter"]
        return filter?.name == "Crypt" || filter?.array?.contains { $0.name == "Crypt" } ?? false
    }

    /// The pairs of a tree of names or numbers, in their order. `key` is the entry they are in: /Names or /Nums. Nil when
    /// the tree does not hold together.
    func pairs(ofTree tree: PDFObject, _ key: String) -> [(key: PDFObject, value: PDFObject)]? {
        var pairs: [(key: PDFObject, value: PDFObject)] = [], visited: Set<Int> = []
        // What is still to look at, the next one last.
        var pending = [tree]
        while let next = pending.popLast() {
            if let id = next.reference, !visited.insert(id).inserted { return nil }
            guard let node = resolve(next)?.dictionary else { return nil }
            if let kids = node["Kids"] {
                guard let kids = resolve(kids)?.array else { return nil }
                pending += kids.reversed()
            }
            guard let list = node[key] else { continue }
            guard let list = resolve(list)?.array, list.count.isMultiple(of: 2) else { return nil }
            for index in stride(from: 0, to: list.count, by: 2) { pairs.append((resolve(list[index]) ?? .null, list[index + 1])) }
        }
        return pairs
    }

    /// The objects led to from these, without going on into any that `stops` says.
    func reachable(from first: [PDFObject], stoppingAt stops: ([String: PDFObject]) -> Bool = { _ in false }) -> Set<Int> {
        var reached: Set<Int> = [], pending: [Int] = []
        func meet(_ id: Int) { if reached.insert(id).inserted { pending.append(id) } }
        first.forEach { $0.forEachReference(meet) }
        while let id = pending.popLast() {
            if let entries = self[id], stops(entries) { reached.remove(id); continue }
            objects[id]?.forEachReference(meet)
        }
        return reached
    }
}

/// Pages of a document as PDFs of their own, for Extract Page and Split File. What is on them comes along with their form
/// fields, tags and layers, and what belongs to the document as a whole stays behind (`ContentRemoval.isOnlyPages`).
struct ExtractedPages {
    private let objects: PDFObjects
    private let pages: [Int]

    /// Nil when the document cannot be read to the end here.
    init?(of document: PDFDocument) {
        guard let (objects, pages) = document.fileAsRead?.objects(of: document), pages.count == document.pageCount else { return nil }
        (self.objects, self.pages) = (objects, pages)
    }

    func data(ofPagesAt indices: [Int]) -> Data? {
        var file = objects
        guard let root = file.catalog?["Pages"]?.reference else { return nil }
        let chosen = indices.map { pages[$0] }
        for page in chosen {
            // What the page tree says for all of them, each says itself.
            var node = file[page]?["Parent"]?.reference, visited: Set<Int> = []
            while let id = node, visited.insert(id).inserted {
                for key in ["Resources", "MediaBox", "CropBox", "Rotate"] where file[page]?[key] == nil { file[page]?[key] = objects[id]?[key] }
                node = objects[id]?["Parent"]?.reference
            }
            file[page]?["Parent"] = .reference(root)
        }
        file[root] = ["Type": .name("Pages"), "Kids": .array(chosen.map { .reference($0) }), "Count": .number("\(chosen.count)")]
        var removal = ContentRemoval(before: objects, pagesBefore: pages, pages: chosen, blackedOutPages: [], emptiedFields: [], isOnlyPages: true)
        guard removal.apply(to: &file), !file.streams.keys.contains(where: { PDFObjects.hasOwnEncryption(file[$0] ?? [:]) }) else { return nil }
        file.trailer["ID"] = nil
        let data = file.fileData(version: PDFVersion.written.text, protection: nil)
        return data.flatMap(PDFDocument.init(data:))?.pageCount == chosen.count ? data : nil
    }
}

extension AppendedSave {
    /// The file with what was added, with everything gone from it that the newest version does not lead to. `removal`
    /// takes out the rest of what has to be gone; it gets the file as it is to be written. Nil when the file cannot be
    /// read to the end, or something in it cannot be taken out.
    static func writtenAnew(_ contents: Data, password: String, protection: PasswordProtection,
                            removal: (inout PDFObjects) -> Bool) -> Data? {
        guard let file = PDFStructure(contents, password: password), var objects = PDFObjects(file), removal(&objects) else { return nil }
        var fileProtection: FileProtection?
        switch protection {
        case .unchanged:
            if file.encryption != nil {
                guard let kept = FileProtection(of: file) else { return nil }
                fileProtection = kept
            }
        case .removed: break
        case let .protected(settings):
            guard let new = FileProtection(settings) else { return nil }
            fileProtection = new
        }
        // Such a stream would stay open in a file protected now, and have an encryption named in one without any.
        guard protection == .unchanged || !objects.streams.keys.contains(where: { PDFObjects.hasOwnEncryption(objects[$0] ?? [:]) }) else { return nil }

        // The later of header and catalog counts. Packed objects are known from 1.5 on, AES-256 with this extension.
        var version = [PDFVersion(headerOf: contents), objects.catalog?["Version"]?.name.flatMap { PDFVersion($0) }, PDFVersion("1.5")].compactMap { $0 }.max()
        if case .protected = protection {
            version = [version, .written].compactMap { $0 }.max()
            var extensions = objects.resolve(objects.catalog?["Extensions"])?.dictionary ?? [:]
            extensions["ADBE"] = .dictionary(["BaseVersion": .name("1.7"), "ExtensionLevel": .number("8")])
            objects.catalog?["Extensions"] = .dictionary(extensions)
        }
        // The first half of the identifier says which file it is, and older kinds of encryption depend on it.
        func identifier() -> PDFObject { .string(Data("<\(withUnsafeBytes(of: UUID().uuid) { $0.map(PDFScanner.hexadecimal).joined() })>".utf8)) }
        let first = objects.resolve(objects.trailer["ID"])?.array?.first
        objects.trailer["ID"] = .array([first ?? identifier(), identifier()])
        return objects.fileData(version: version?.text ?? PDFVersion.written.text, protection: fileProtection)
    }
}
