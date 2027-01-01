import CryptoKit
import Foundation
import PDFKit

/// The bytes of a PDF that pages in a document come from: one whose pages were inserted, or one Quartz wrote for
/// pages drawn here. What Save adds for these pages is copied out of them (AppendedPages.swift), so PDFKit, which
/// drops or changes what it does not know, has no part in it.
final class PageSourceFile {
    let contents: Data
    /// True for a PDF Quartz wrote just now. Nothing in it is another app's.
    let isDrawnHere: Bool
    /// The PDFs made by `drawnAgain`, by the places of their pages here.
    private var drawnPages: [Int: PageSourceFile] = [:]

    init(_ contents: Data, isDrawnHere: Bool) { (self.contents, self.isDrawnHere) = (contents, isDrawnHere) }

    /// Nil when the file does not hold together, which PDFKit and Quartz repair as they read it.
    private(set) lazy var structure = PDFStructure(isDrawnHere ? NewPDF.withOwnFontTags(contents) : contents)
    private(set) lazy var pages = structure?.pages() ?? []
    /// The file opened once more, for its annotations as they were before any was changed.
    private(set) lazy var document = PDFDocument(contents: contents)
    private lazy var drawings: CGPDFDocument? = {
        // Without the palettes that keep Quartz from showing a picture, as the pages were shown.
        guard let provider = CGDataProvider(data: (JPEG2000Palettes.removed(from: contents) ?? contents) as CFData),
              let document = CGPDFDocument(provider), document.isUnlocked || document.unlockWithPassword("") else { return nil }
        return document
    }()

    /// A PDF with a page of this one alone, drawn again by Quartz: only what is seen of it.
    func drawnAgain(_ place: Int) -> PageSourceFile? {
        if let known = drawnPages[place] { return known }
        let drawn = drawings?.page(at: place + 1).flatMap(Self.drawnAgain)
        drawnPages[place] = drawn
        return drawn
    }

    static func drawnAgain(_ page: CGPDFPage) -> PageSourceFile? {
        guard let pdf = NewPDF() else { return nil }
        pdf.addPage(mediaBox: page.getBoxRect(.mediaBox)) { $0.drawPDFPage(page) }
        return PageSourceFile(BlendingColorFix.corrected(pdf.finishedContents(), drawnFrom: [page]), isDrawnHere: true)
    }

    /// The place a name stands for, as a link may give it, as it is written in the file.
    func place(named name: Data) -> Data? {
        guard let structure, let catalog = structure.trailer.reference("Root").flatMap(structure.dictionary) else { return nil }
        /// A place may be alone or in a dictionary.
        func place(_ value: Data?) -> Data? {
            guard let value = structure.resolved(value) else { return nil }
            return PDFRawDictionary(value).map { structure.resolved($0["D"]) } ?? value
        }
        var scanner = PDFScanner(name, at: 0)
        // Names of this kind were in the catalog before PDF 1.2.
        if let key = scanner.name()?.key {
            return structure.resolved(catalog["Dests"]).flatMap(PDFRawDictionary.init).flatMap { place($0[key]) }
        }
        guard let text = scanner.string(), let names = structure.resolved(catalog["Names"]).flatMap(PDFRawDictionary.init),
              let first = names["Dests"] else { return nil }
        // The names are spread over a tree, which a broken file may lead around in a circle.
        var pending = [first], visited: Set<PDFStructure.Reference> = []
        while let value = pending.popLast() {
            if let reference = PDFStructure.Reference(value), !visited.insert(reference).inserted { continue }
            guard let node = structure.resolved(value).flatMap(PDFRawDictionary.init) else { continue }
            pending += structure.resolved(node["Kids"]).flatMap(PDFScanner.elements) ?? []
            let pairs = structure.resolved(node["Names"]).flatMap(PDFScanner.elements) ?? []
            for index in stride(from: 0, to: pairs.count - 1, by: 2) {
                var scanner = PDFScanner(structure.resolved(pairs[index]) ?? Data(), at: 0)
                if scanner.string() == text { return place(pairs[index + 1]) }
            }
        }
        return nil
    }
}

/// Where a page comes from.
struct PageSource {
    let file: PageSourceFile
    let place: Int
}

extension PDFPage {
    nonisolated(unsafe) private static var sourceKey: UInt8 = 0

    /// Where a page that was inserted or drawn here comes from. Nil for one of the document's own file, and for
    /// PDFKit's copies.
    var source: PageSource? {
        get { objc_getAssociatedObject(self, &Self.sourceKey) as? PageSource }
        set { objc_setAssociatedObject(self, &Self.sourceKey, newValue, .OBJC_ASSOCIATION_RETAIN) }
    }
}

extension PDFDocument {
    nonisolated(unsafe) private static var contentsKey: UInt8 = 0

    /// The bytes the document was opened from with `init(contents:)`.
    var contentsAsRead: Data? {
        get { objc_getAssociatedObject(self, &Self.contentsKey) as? Data }
        set { objc_setAssociatedObject(self, &Self.contentsKey, newValue, .OBJC_ASSOCIATION_RETAIN) }
    }
}

extension NewPDF {
    /// The PDF with other names for its embedded fonts. A font with only some of its letters has six capitals
    /// before its name, and no two in a file may have the same, but Quartz starts with the same ones in every PDF. Here
    /// they come from the font's data, so that only fonts with the same letters are named alike.
    static func withOwnFontTags(_ contents: Data) -> Data {
        guard let file = PDFStructure(contents) else { return contents }
        var result = contents
        for number in 1..<file.firstUnusedNumber {
            guard let descriptor = file.dictionary(of: .init(number: number, generation: 0)), let name = descriptor["FontName"],
                  name.count > 8, name[name.startIndex + 7] == UInt8(ascii: "+"),
                  let font = ["FontFile", "FontFile2", "FontFile3"].compactMap(descriptor.reference).first.flatMap(file.object)?.stream else { continue }
            let tag = SHA256.hash(data: font).prefix(6).map { UInt8(ascii: "A") + $0 % 26 }
            // As long as the one before, so everything stays in its place.
            let newName = Data("/".utf8) + Data(tag) + name.dropFirst(7)
            var place = result.startIndex
            while let found = result.range(of: name, in: place..<result.endIndex) {
                result.replaceSubrange(found, with: newName)
                place = found.upperBound
            }
        }
        return result
    }
}
