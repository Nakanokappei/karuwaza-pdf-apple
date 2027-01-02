import CoreGraphics
import Foundation

/// What a field with text shows under its text, where the file has a look for it: that look without its letters.
///
/// A form can draw more into a field than its entries tell, or less, so PDFKit keeps to what is there when another text
/// is typed, and draws neither the background nor the border of `/MK`. It is kept as a Form of its own, which the new look
/// draws first. Filled in again, the field has the same one, so that they do not pile up in each other.
enum FormFieldBackground {
    /// What the resources of a look call it.
    static let name = "KaruwazaBackground"

    /// A Form in the file, and how it is fitted into a field whose corner is at zero.
    typealias Placed = (form: PDFStructure.Reference, matrix: CGAffineTransform)

    enum Found {
        /// The field has no look in the file that can be read.
        case noLook
        /// A look, of which nothing is left without its letters.
        case nothing
        case drawing(Placed)
    }

    /// Finds the background of a field, and adds it to the file when it is not in there by itself yet. Nil when it
    /// cannot be added.
    static func find(for field: PDFRawDictionary, in save: inout AppendedSave) -> Found? {
        let file = save.file
        guard let reference = file.resolved(field["AP"]).flatMap(PDFRawDictionary.init)?.reference("N"),
              let object = file.object(reference), let stream = object.stream, var form = PDFRawDictionary(object.value) else { return .noLook }
        // One with no size is not shown.
        guard let matrix = PageObjectFile.matrix(fitting: reference, into: field, in: file), let corner = PageObjectFile.rect(of: field, in: file)?.origin else { return .nothing }
        func placed(_ form: PDFStructure.Reference, _ matrix: CGAffineTransform) -> Found {
            .drawing((form, matrix.concatenating(CGAffineTransform(translationX: -corner.x, y: -corner.y))))
        }

        let drawings = file.resolved(file.resolved(form["Resources"]).flatMap(PDFRawDictionary.init)?["XObject"]).flatMap(PDFRawDictionary.init)
        if let known = drawings?.reference(name) {
            guard let matrix = PageObjectFile.matrix(fitting: known, into: field, in: file) else { return .nothing }
            return placed(known, matrix)
        }
        guard let content = decoded(stream, as: form, in: file) else { return .noLook }
        let rest = withoutLetters(content)
        guard rest.isSeen else { return .nothing }
        // The look itself is used where it has no letters.
        guard rest.content != content else { return placed(reference, matrix) }
        let new = save.newReference()
        form.remove(["DecodeParms"])
        form.set("Filter", to: Data("/FlateDecode".utf8))
        guard save.set(new, to: form.written, stream: Flate.compress(rest.content)) else { return nil }
        return placed(new, matrix)
    }

    /// The content of a stream, in the kinds of packing that are usual for a look.
    private static func decoded(_ stream: Data, as dictionary: PDFRawDictionary, in file: PDFStructure) -> Data? {
        guard file.resolved(dictionary["DecodeParms"]).map({ $0 == Data("null".utf8) }) ?? true else { return nil }
        guard let filter = file.resolved(dictionary["Filter"]) else { return stream }
        let filters = PDFScanner.elements(of: filter) ?? [filter]
        if filters.isEmpty { return stream }
        return filters == [Data("/FlateDecode".utf8)] ? Flate.decompress(stream) : nil
    }

    /// A drawing without the operators that show text or choose its font, and whether it still shows anything. All others stay, as a
    /// color that is set within a text goes on after it.
    static func withoutLetters(_ content: Data) -> (content: Data, isSeen: Bool) {
        [UInt8](content).withUnsafeBufferPointer { bytes in
            var reader = PDFObjectReader(bytes: bytes, position: 0), kept = Data(), isSeen = false
            /// Where the operator begins with what it works on.
            var start = 0
            while true {
                reader.skipSpace()
                guard reader.position < bytes.count else {
                    kept.append(contentsOf: bytes[start...])
                    return (kept, isSeen)
                }
                switch bytes[reader.position] {
                case UInt8(ascii: "("):
                    reader.skipString()
                case UInt8(ascii: "/"):
                    reader.position += 1
                    _ = reader.word()
                case UInt8(ascii: "<") where reader.position + 1 < bytes.count && bytes[reader.position + 1] != UInt8(ascii: "<"):
                    while reader.position < bytes.count, bytes[reader.position] != UInt8(ascii: ">") { reader.position += 1 }
                case let byte where PDFObjectReader.isDelimiter(byte):
                    reader.position += 1
                case UInt8(ascii: "0")...UInt8(ascii: "9"), UInt8(ascii: "-"), UInt8(ascii: "+"), UInt8(ascii: "."):
                    _ = reader.word()
                default:
                    let word = reader.word()
                    if ["true", "false", "null"].contains(word) { continue }
                    if word == "ID" { ImagePlacement.skipInlineImage(&reader) }
                    // Without letters there is no need for a font, which would tell which ones there were.
                    if !["Tj", "TJ", "'", "\"", "Tf"].contains(word) {
                        kept.append(contentsOf: bytes[start..<reader.position])
                        isSeen = isSeen || ["f", "F", "f*", "B", "B*", "b", "b*", "S", "s", "sh", "Do", "ID"].contains(word)
                    }
                    start = reader.position
                }
            }
        }
    }
}
