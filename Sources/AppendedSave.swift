import Foundation
import PDFKit

/// Adds changed Document Info after the bytes of a file, the way the PDF format lets a file be
/// changed (an incremental update, ISO 32000 7.5.6): every byte that was there stays, and a new
/// version of the information dictionary comes behind with a cross-reference section of its own.
/// So everything else in the file is kept, also what neither this app nor PDFKit knows.
///
/// The version before stays readable in the file. That is why this is never used to remove
/// anything: not for Black Out, and not for a field of Document Info that was emptied.
enum AppendedSave {
    /// What belongs to one cross-reference section or stream alone and is not taken into a new one.
    private static let sectionKeys: Set<String> = ["Type", "W", "Index", "Filter", "DecodeParms", "Length", "Size",
                                                   "Prev", "XRefStm", "F", "FFilter", "FDecodeParms", "DL"]

    /// The file with these entries set in its information dictionary, or nil when it cannot be added
    /// to: it is encrypted, or its structure does not hold together.
    static func data(appending entries: [String: String], to contents: Data, at time: Date = .now) -> Data? {
        // What is added to an encrypted file has to be encrypted too, which is not written yet.
        guard let file = PDFStructure(contents), file.trailer["Encrypt"] == nil else { return nil }

        var trailer = file.trailer
        var information = PDFRawDictionary()
        var reference = PDFStructure.Reference(number: file.firstUnusedNumber, generation: 0)
        var nextNumber = file.firstUnusedNumber
        if trailer["Info"] != nil {
            // The dictionary keeps its number, and the entries nobody here knows.
            guard let existing = trailer.reference("Info"), let dictionary = file.dictionary(of: existing) else { return nil }
            (reference, information) = (existing, dictionary)
        } else {
            nextNumber += 1
            trailer.set("Info", to: Data("\(reference.number) 0 R".utf8))
        }
        for (key, text) in entries.sorted(by: { $0.key < $1.key }) { information.set(key, to: written(text)) }
        information.set("ModDate", to: Data(written(time).utf8))

        var result = file.bytes
        if result.last != 0x0A { result.append(0x0A) }
        let informationOffset = result.count
        result += Data("\(reference.number) \(reference.generation) obj\n".utf8) + information.written + Data("\nendobj\n".utf8)

        trailer.remove(sectionKeys)
        trailer.set("Prev", to: Data("\(file.newestSection)".utf8))
        if let identifier = trailer["ID"].flatMap(renewed) { trailer.set("ID", to: identifier) }

        // The new section is of the kind the file has, as old and new readers expect.
        let section = result.count
        if file.usesCrossReferenceStream {
            // The stream is an object as well, and tells of itself.
            let rows = [(informationOffset, reference.generation), (section, 0)].flatMap { offset, generation in
                [UInt8(1)] + bigEndian(offset, count: 8) + bigEndian(generation, count: 2)
            }
            trailer.set("Type", to: Data("/XRef".utf8))
            trailer.set("Size", to: Data("\(nextNumber + 1)".utf8))
            trailer.set("W", to: Data("[1 8 2]".utf8))
            trailer.set("Index", to: Data("[\(reference.number) 1 \(nextNumber) 1]".utf8))
            trailer.set("Length", to: Data("\(rows.count)".utf8))
            result += Data("\(nextNumber) 0 obj\n".utf8) + trailer.written + Data("\nstream\n".utf8)
            result += Data(rows) + Data("\nendstream\nendobj\n".utf8)
        } else {
            // A table has ten digits for a place.
            guard informationOffset < 10_000_000_000 else { return nil }
            trailer.set("Size", to: Data("\(nextNumber)".utf8))
            let entry = padded(informationOffset, to: 10) + " " + padded(reference.generation, to: 5) + " n \n"
            result += Data("xref\n\(reference.number) 1\n\(entry)trailer\n".utf8) + trailer.written + Data("\n".utf8)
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

    /// Text as a PDF string: plain where every reader takes the characters alike, otherwise UTF-16.
    private static func written(_ text: String) -> Data {
        if text.utf8.allSatisfy({ (0x20...0x7E).contains($0) }) {
            let escaped = text.replacing("\\", with: "\\\\").replacing("(", with: "\\(").replacing(")", with: "\\)")
            return Data("(\(escaped))".utf8)
        }
        let units = [0xFEFF] + Array(text.utf16)
        return Data("<\(units.flatMap { bigEndian(Int($0), count: 2) }.map(hexadecimal).joined())>".utf8)
    }

    private static func hexadecimal(_ byte: UInt8) -> String {
        (byte < 16 ? "0" : "") + String(byte, radix: 16, uppercase: true)
    }

    private static func written(_ time: Date) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone(identifier: "UTC")
        formatter.dateFormat = "'(D:'yyyyMMddHHmmss'Z)'"
        return formatter.string(from: time)
    }

    /// The file's identifier for its new version: the first half says which file it is and stays, the
    /// second is a new one for each version. Nil for one that is not two strings.
    private static func renewed(_ identifier: Data) -> Data? {
        guard identifier.first == UInt8(ascii: "[") else { return nil }
        var scanner = PDFScanner(identifier, at: 1)
        guard let first = scanner.value(), scanner.value() != nil else { return nil }
        let new = withUnsafeBytes(of: UUID().uuid) { $0.map(hexadecimal).joined() }
        return Data("[".utf8) + first + Data(" <\(new)>]".utf8)
    }
}

/// The file a document was read from, and whether Save can keep it: written again as it is, or with
/// changed Document Info added to it. Every other change is still written by PDFKit, which writes the
/// whole file anew and leaves out what it does not know.
///
/// It belongs to the `PDFDocument`, as that is what is edited: Keep My Changes puts the window's
/// document into another `PDFFileDocument`, and the bytes read for that one are not this document's.
/// Touched only on the main thread, like the document.
final class FileAsRead {
    private let contents: Data
    /// True once anything but Document Info was changed. It stays true when that is undone: PDFKit
    /// does not always put everything back as it was.
    private(set) var hasOtherChanges = false

    init(contents: Data) { self.contents = contents }

    func otherChangeWasMade() { hasOtherChanges = true }

    /// The file read once more, to compare with. Nil when it cannot be read without a password.
    private func readAgain() -> PDFDocument? {
        guard let document = PDFFileDocument.parsedPDF(from: contents), !document.isLocked else { return nil }
        return document
    }

    private lazy var info: DocumentInfo? = readAgain().map { DocumentInfo(attributes: $0.documentAttributes ?? [:]) }

    /// Whether the file can be added to, found out by doing it once.
    private lazy var canBeAddedTo = info.map { added($0) != nil } ?? false

    /// True when a document whose Document Info becomes `new` is saved with the file kept.
    func isKept(with new: DocumentInfo) -> Bool {
        guard !hasOtherChanges, let info else { return false }
        // As it will be stored: without spaces around it, and so on.
        let stored = DocumentInfo(attributes: new.applied(to: [:]))
        return stored == info || !stored.empties(info) && canBeAddedTo
    }

    /// What Save writes for the document with the file kept, or nil when PDFKit has to write it.
    func savedData(of document: PDFDocument) -> Data? {
        guard !hasOtherChanges, let info, let original = readAgain(), Self.formAndPagesAreAlike(document, original) else { return nil }
        let new = DocumentInfo(attributes: document.documentAttributes ?? [:])
        if new == info { return contents }
        return new.empties(info) ? nil : added(new)
    }

    /// The file with the Document Info added, once it was found to read back as it should.
    private func added(_ new: DocumentInfo) -> Data? {
        guard let info, let data = AppendedSave.data(appending: new.entries(changedFrom: info), to: contents),
              let written = PDFDocument(data: data), written.pageCount == readAgain()?.pageCount,
              DocumentInfo(attributes: written.documentAttributes ?? [:]) == new else { return nil }
        return data
    }

    /// Whether the forms are filled in alike. PDFKit puts what is typed into a field into the document
    /// by itself, and `ViewerModel.registerUndo` does not hear of it. The pages are compared as well, so
    /// that a change to them that was not registered is not left out of the file.
    private static func formAndPagesAreAlike(_ document: PDFDocument, _ original: PDFDocument) -> Bool {
        guard document.pageCount == original.pageCount else { return false }
        return (0..<document.pageCount).allSatisfy { index in
            guard let page = document.page(at: index), let originalPage = original.page(at: index),
                  page.rotation == originalPage.rotation else { return false }
            let fields = page.annotations.filter { $0.type == "Widget" }
            let originalFields = originalPage.annotations.filter { $0.type == "Widget" }
            return fields.count == originalFields.count && zip(fields, originalFields).allSatisfy {
                $0.widgetStringValue == $1.widgetStringValue && $0.buttonWidgetState == $1.buttonWidgetState
            }
        }
    }
}

extension DocumentInfo {
    /// True when a field that `old` has is empty here. What was removed must be gone from the file, and
    /// adding to the file would leave it there.
    fileprivate func empties(_ old: DocumentInfo) -> Bool {
        Self.fields.contains { self[keyPath: $0.value].isEmpty && !old[keyPath: $0.value].isEmpty }
    }

    /// The entries of the information dictionary that differ from `old`, by their names in the file.
    fileprivate func entries(changedFrom old: DocumentInfo) -> [String: String] {
        Self.fields.mapValues { self[keyPath: $0] }.filter { key, text in text != old[keyPath: Self.fields[key]!] }
    }

    private static var fields: [String: KeyPath<DocumentInfo, String>] {
        ["Title": \.title, "Author": \.author, "Subject": \.subject, "Keywords": \.keywords]
    }
}

extension PDFDocument {
    nonisolated(unsafe) private static var fileAsReadKey: UInt8 = 0

    /// The file this document was read from; nil for a new one.
    var fileAsRead: FileAsRead? {
        get { objc_getAssociatedObject(self, &Self.fileAsReadKey) as? FileAsRead }
        set { objc_setAssociatedObject(self, &Self.fileAsReadKey, newValue, .OBJC_ASSOCIATION_RETAIN_NONATOMIC) }
    }
}
