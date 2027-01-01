import Foundation
import PDFKit

/// Pictures PDFKit leaves out without a word: JPEG 2000 pictures that carry a palette of one or four
/// colors in their own container (JP2). ImageIO and Quartz drop such a picture whole, though they read
/// what it is made of, and one with a palette of three colors. A PDF that gives the picture an indexed
/// color space brings the palette that counts, and the one in the container is not to be used, so it can go.
extension PDFDocument {
    /// The PDF in the bytes of a file, with these pictures readable. Use it for every file whose pages are
    /// shown or taken over. The bytes given are not changed, so keep those for saving: a file that is
    /// only added to keeps its pictures as they are. When PDFKit writes the whole file anew, they come
    /// out as they are read here.
    ///
    /// A file that needs an open password is read as it is, as its pictures cannot be reached before the
    /// password is known.
    convenience init?(contents: Data) {
        self.init(data: JPEG2000Palettes.removed(from: contents) ?? contents)
        contentsAsRead = contents
    }
}

enum JPEG2000Palettes {
    /// The file without the palettes in question, or nil when it has none. Every byte stays in its place, as
    /// the places of all objects are written down in the file.
    static func removed(from contents: Data) -> Data? {
        // Hardly any file has JPEG 2000 pictures, and the others need not be looked into any further. The
        // dictionary of a picture is always readable in the file, neither packed nor encrypted.
        guard contents.range(of: Data("JPXDecode".utf8)) != nil, let structure = PDFStructure(contents) else { return nil }
        var changed: Data?
        for picture in structure.encodedStreams(withFilter: "JPXDecode") {
            // Only where the PDF says itself which color each value stands for.
            guard isIndexed(picture.dictionary, in: structure), (picture.dictionary.integer("SMaskInData") ?? 0) == 0,
                  let content = structure.decrypted(picture), let plain = withoutPalette(content),
                  let written = structure.encrypted(plain, as: picture), written.count == picture.range.count else { continue }
            changed = changed ?? structure.bytes
            changed?.replaceSubrange(picture.range, with: written)
        }
        return changed
    }

    private static func isIndexed(_ picture: PDFRawDictionary, in structure: PDFStructure) -> Bool {
        guard let space = structure.resolved(picture["ColorSpace"]).flatMap(PDFScanner.elements)?.first else { return false }
        var scanner = PDFScanner(space, at: 0)
        return scanner.name()?.key == "Indexed"
    }

    /// The same picture in as many bytes, its values given as shades of gray instead of places in a palette.
    /// Nil when its container has no palette of one or four colors, or is not understood.
    static func withoutPalette(_ picture: Data) -> Data? {
        let picture = picture.startIndex == 0 ? picture : Data(picture)
        guard let header = boxes(of: picture, in: 0..<picture.count)?.first(where: { $0.type == "jp2h" }),
              let parts = boxes(of: picture, in: header.content),
              let palette = parts.first(where: { $0.type == "pclr" }), palette.content.count > 3,
              // The number of colors follows that of the entries, which takes two bytes.
              [1, 4].contains(picture[palette.content.lowerBound + 2]),
              let size = parts.first(where: { $0.type == "ihdr" }), size.content.count == 14 else { return nil }
        // Height and width, four bytes each, then the number of components and their depth, where 255
        // means that another box tells it.
        let components = size.content.lowerBound + 8
        guard picture[components] == 0, picture[components + 1] == 1, picture[components + 2] != 255 else { return nil }

        // An enumerated color space (method 1), number 17: gray.
        let gray = Data([1, 0, 0, 0, 0, 0, 17])
        let newHeader = box("jp2h", box("ihdr", picture.subdata(in: size.content)) + box("colr", gray))
        // A box named "free" fills the room; readers pass over it.
        let room = header.whole.count - newHeader.count
        guard room >= 8 else { return nil }
        var result = picture
        result.replaceSubrange(header.whole, with: newHeader + box("free", Data(count: room - 8)))
        return result
    }

    private typealias Box = (type: String, whole: Range<Int>, content: Range<Int>)

    /// The boxes a container is made of: each has its length, its type and its content.
    private static func boxes(of data: Data, in range: Range<Int>) -> [Box]? {
        var boxes: [Box] = []
        var start = range.lowerBound
        while start < range.upperBound {
            guard range.upperBound - start >= 8 else { return nil }
            func number(at offset: Int, bytes: Int) -> Int? {
                Int(exactly: data[offset..<offset + bytes].reduce(UInt64(0)) { $0 << 8 | UInt64($1) })
            }
            guard var length = number(at: start, bytes: 4) else { return nil }
            var headerLength = 8
            if length == 1 {
                // The length did not fit and comes after the type.
                guard range.upperBound - start >= 16, let long = number(at: start + 8, bytes: 8) else { return nil }
                (length, headerLength) = (long, 16)
            } else if length == 0 {
                // The last box may go on to the end.
                length = range.upperBound - start
            }
            guard length >= headerLength, length <= range.upperBound - start else { return nil }
            boxes.append((String(decoding: data[start + 4..<start + 8], as: UTF8.self), start..<start + length,
                          start + headerLength..<start + length))
            start += length
        }
        return boxes
    }

    private static func box(_ type: String, _ content: Data) -> Data {
        withUnsafeBytes(of: UInt32(content.count + 8).bigEndian) { Data($0) } + Data(type.utf8) + content
    }
}
