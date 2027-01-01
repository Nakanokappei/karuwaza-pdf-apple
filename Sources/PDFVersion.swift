import Foundation
import PDFKit

/// The version of the PDF format a file says it is written in.
///
/// It matters for highlights, underlines and struck out text. Their looks let the page show through, which
/// PDF has known since version 1.4. In a file that says it is older, PDFKit does not show these looks, but draws
/// the annotations itself, a highlight in its full color. So a file with such looks has to say a version
/// that has transparency.
struct PDFVersion: Comparable {
    let major: Int
    let minor: Int

    /// The first version with transparency.
    static let withTransparency = PDFVersion(major: 1, minor: 4)
    /// What a file says from then on that was older: the last version before PDF 2.0.
    static let written = PDFVersion(major: 1, minor: 7)

    var text: String { "\(major).\(minor)" }

    static func < (one: PDFVersion, other: PDFVersion) -> Bool { (one.major, one.minor) < (other.major, other.minor) }

    private init(major: Int, minor: Int) { (self.major, self.minor) = (major, minor) }

    init?(_ text: some StringProtocol) {
        let numbers = text.split(separator: ".", omittingEmptySubsequences: false).map { Int($0) }
        guard numbers.count == 2, let major = numbers[0], let minor = numbers[1] else { return nil }
        self.init(major: major, minor: minor)
    }

    /// Where the header of a file says its version, in three characters. Some files have other bytes before it.
    private static func placeInHeader(of contents: Data) -> Range<Data.Index>? {
        guard let mark = contents.prefix(1024).range(of: Data("%PDF-".utf8)), contents.endIndex - mark.upperBound >= 3 else { return nil }
        return mark.upperBound..<mark.upperBound + 3
    }

    /// The version in the header of a file.
    init?(headerOf contents: Data) {
        guard let place = Self.placeInHeader(of: contents) else { return nil }
        self.init(String(decoding: contents[place], as: UTF8.self))
    }

    /// The file with a header that has transparency. As many bytes as before, so everything stays in its
    /// place. Only for a file written just now, never for one that was read.
    static func withTransparency(_ contents: Data) -> Data {
        guard let place = placeInHeader(of: contents), let version = PDFVersion(headerOf: contents), version < withTransparency else { return contents }
        var contents = contents
        contents.replaceSubrange(place, with: Data(written.text.utf8))
        return contents
    }
}

extension PDFDocument {
    /// The document as PDFKit writes the whole of it, for a file that is saved. PDFKit calls nearly every file
    /// version 1.3, whatever is in it, and would not show the highlights it has just written.
    func writtenAnew(options: [PDFDocumentWriteOption: Any] = [:]) -> Data? {
        writtenInOwnColors(options: options).map(PDFVersion.withTransparency)
    }
}

extension AppendedSave {
    private static let textMarkup: Set<String> = ["Highlight", "Underline", "StrikeOut", "Squiggly"]

    /// Has the file say a version with transparency, if it says an older one and a text markup gets a look with what
    /// is added. Otherwise the version stays, as it also decides how the text markup of others is shown.
    /// The header cannot be changed by adding to the file; the catalog can name a later version. False when
    /// the catalog cannot be read.
    mutating func raiseVersionForTextMarkup() -> Bool {
        let hasNewLook = dictionaries.contains { reference, annotation in
            guard annotation.name("Subtype").map(Self.textMarkup.contains) == true, let look = annotation["AP"] else { return false }
            return look != file.dictionary(of: reference)?["AP"]
        }
        guard hasNewLook else { return true }
        guard let root = file.trailer.reference("Root"), var catalog = dictionary(of: root) else { return false }
        // The later one of the two counts.
        let named = [PDFVersion(headerOf: file.bytes), catalog.name("Version").flatMap { PDFVersion($0) }].compactMap { $0 }.max()
        guard let named, named < .withTransparency else { return true }
        catalog.set("Version", to: Data("/\(PDFVersion.written.text)".utf8))
        return set(root, to: catalog.written)
    }
}
