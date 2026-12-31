import CoreGraphics
import Foundation
import XCTest
@testable import KaruwazaPDF

/// A PDF that carries many kinds of information a PDF editor may lose, written byte by byte because
/// Quartz writes none of them, and the questions that tell which of them a saved file still has.
enum InformationFixture {
    /// The document information dictionary, with an entry PDFKit does not know.
    private static let info = "<< /Title (Before) /Author (Author) /Producer (Hand) /Creator (Fixture) "
        + "/CreationDate (D:20200101000000Z) /ModDate (D:20200102000000Z) /KZInfo (kept) >>"

    /// Object n is `objects[n - 1]`; the catalog is object 1 and the information dictionary object 4.
    private static let objects: [String] = [
        """
        << /Type /Catalog /Pages 2 0 R /Outlines 9 0 R /Lang (ja-JP) /PageMode /UseOutlines /PageLayout /TwoColumnRight
        /PageLabels << /Nums [0 << /S /r >>] >> /ViewerPreferences << /Direction /R2L >> /OpenAction [3 0 R /Fit]
        /Names << /Dests << /Names [(chapter) [3 0 R /Fit]] >> /EmbeddedFiles << /Names [(note.txt) 11 0 R] >> >>
        /OCProperties << /OCGs [13 0 R] /D << /Order [13 0 R] /OFF [13 0 R] >> >>
        /OutputIntents [<< /Type /OutputIntent /S /GTS_PDFA1 /OutputConditionIdentifier (sRGB) >>]
        /AcroForm << /Fields [14 0 R] /DA (/F1 0 Tf 0 g) /DR << /Font << /F1 6 0 R >> >> >> /KZCatalog (kept) >>
        """,
        "<< /Type /Pages /Kids [3 0 R] /Count 1 >>",
        """
        << /Type /Page /Parent 2 0 R /MediaBox [0 0 300 200] /Contents 5 0 R /Annots [7 0 R 8 0 R 15 0 R] /Tabs /S
        /Resources << /Font << /F1 6 0 R >> /Properties << /Layer 13 0 R >> >>
        /PieceInfo << /KZ << /LastModified (D:20200101000000Z) /Private (kept) >> >> /KZPage (kept) >>
        """,
        info,
        stream("BT /F1 24 Tf 20 100 Td (Hello) Tj ET /OC /Layer BDC 1 0 0 rg 20 20 50 20 re f EMC"),
        "<< /Type /Font /Subtype /Type1 /BaseFont /Helvetica >>",
        "<< /Type /Annot /Subtype /Text /Rect [200 150 220 170] /Contents (Comment) /NM (first) /T (Reviewer) >>",
        "<< /Type /Annot /Subtype /Text /Rect [230 150 250 170] /Contents (Reply) /IRT 7 0 R /RT /R >>",
        "<< /Type /Outlines /First 10 0 R /Last 10 0 R /Count 1 >>",
        "<< /Title (Chapter) /Parent 9 0 R /Dest [3 0 R /Fit] /C [1 0 0] /F 2 >>",
        "<< /Type /Filespec /F (note.txt) /EF << /F 12 0 R >> >>",
        stream("attached", "/Type /EmbeddedFile"),
        "<< /Type /OCG /Name (Hidden layer) >>",
        "<< /T (Person) /Kids [15 0 R] >>",
        "<< /Type /Annot /Subtype /Widget /FT /Tx /Parent 14 0 R /T (Name) /V (typed) /Rect [20 150 150 170] /DA (/F1 12 Tf 0 g) >>",
    ]

    private static func stream(_ content: String, _ entries: String = "") -> String {
        "<< \(entries) /Length \(content.utf8.count) >>\nstream\n\(content)\nendstream"
    }

    /// The file with a cross-reference table, as PDF 1.4 and older have it.
    static var withTable: Data {
        Fixtures.handWrittenPDF(objects: objects, trailer: "/Info 4 0 R /KZTrailer (kept) "
            + "/ID [<11111111111111111111111111111111> <22222222222222222222222222222222>]")
    }

    /// The file with its form field on no page.
    static var withoutForm: Data {
        Fixtures.handWrittenPDF(objects: objects.map { $0.replacingOccurrences(of: "8 0 R 15 0 R]", with: "8 0 R]") }, trailer: "/Info 4 0 R")
    }

    /// The same file with a compressed cross-reference stream, and the information dictionary inside
    /// an object stream, as most apps write files today.
    static var withStreams: Data {
        var file = Data("%PDF-1.7\n".utf8)
        // For each object: its kind (1 in the file, 2 in an object stream), and its place.
        var places: [Int: (kind: Int, place: Int)] = [:]
        for (index, object) in objects.enumerated() where index != 3 {
            places[index + 1] = (1, file.count)
            file += Data("\(index + 1) 0 obj\n\(object)\nendobj\n".utf8)
        }
        let (container, table) = (objects.count + 1, objects.count + 2)
        func add(_ number: Int, _ entries: String, _ content: Data) {
            places[number] = (1, file.count)
            file += Data("\(number) 0 obj\n<< \(entries) /Filter /FlateDecode /Length \(content.count) >>\nstream\n".utf8)
            file += content + Data("\nendstream\nendobj\n".utf8)
        }
        add(container, "/Type /ObjStm /N 1 /First 4", deflated(Data(("4 0 " + info).utf8)))
        places[4] = (2, container)
        let start = file.count
        places[table] = (1, start)
        // One row for each object: kind, four bytes of place, index; each byte less the one above it.
        var rows = Data(), above = [UInt8](repeating: 0, count: 6)
        for number in 0...table {
            let (kind, place) = places[number] ?? (0, 0)
            let row = [kind, place >> 24, place >> 16, place >> 8, place, 0].map { UInt8($0 & 0xFF) }
            rows.append(2)
            rows.append(contentsOf: zip(row, above).map { $0 &- $1 })
            above = row
        }
        add(table, "/Type /XRef /Size \(table + 1) /W [1 4 1] /Root 1 0 R /Info 4 0 R /KZTrailer (kept) "
            + "/DecodeParms << /Predictor 12 /Columns 6 >>", deflated(rows))
        return file + Data("startxref\n\(start)\n%%EOF\n".utf8)
    }

    /// The bytes as a zlib stream: the two bytes of its header, the compressed bytes and their checksum.
    private static func deflated(_ data: Data) -> Data {
        var (a, b): (UInt32, UInt32) = (1, 0)
        for byte in data { a = (a + UInt32(byte)) % 65521; b = (b + a) % 65521 }
        let checksum = [b >> 8, b, a >> 8, a].map { UInt8($0 & 0xFF) }
        return Data([0x78, 0x9C]) + (try! (data as NSData).compressed(using: .zlib) as Data) + Data(checksum)
    }

    /// What of the fixture's information a file no longer has, by name. Core Graphics reads it, which
    /// shares nothing with the code that saves.
    static func missing(in file: Data) throws -> [String] {
        let provider = try XCTUnwrap(CGDataProvider(data: file as CFData))
        let document = try XCTUnwrap(CGPDFDocument(provider))
        let catalog = try XCTUnwrap(document.catalog), page = try XCTUnwrap(document.page(at: 1)?.dictionary)
        let places: [(CGPDFDictionaryRef?, [String])] = [
            (catalog, ["Lang", "PageMode", "PageLayout", "PageLabels", "ViewerPreferences", "OpenAction", "Names/Dests",
                       "Names/EmbeddedFiles", "OCProperties", "OutputIntents", "AcroForm/DA", "AcroForm/DR",
                       "Outlines/First/C", "KZCatalog"]),
            (page, ["Tabs", "PieceInfo/KZ/Private", "KZPage", "Resources/Properties/Layer", "Annots/0/NM", "Annots/1/IRT",
                    "Annots/2/Parent"]),
            (document.info, ["KZInfo", "CreationDate", "Producer"]),
        ]
        return places.flatMap { root, paths in paths.filter { !has($0, in: root) } }
    }

    /// Whether a path of keys, and of places in arrays, leads to something.
    private static func has(_ path: String, in root: CGPDFDictionaryRef?) -> Bool {
        guard let root else { return false }
        var dictionary: CGPDFDictionaryRef? = root, array: CGPDFArrayRef?
        for step in path.split(separator: "/").map(String.init) {
            var object: CGPDFObjectRef?
            if let index = Int(step), let list = array {
                guard CGPDFArrayGetObject(list, index, &object) else { return false }
            } else {
                guard let holder = dictionary, CGPDFDictionaryGetObject(holder, step, &object) else { return false }
            }
            guard let object else { return false }
            (dictionary, array) = (nil, nil)
            _ = CGPDFObjectGetValue(object, .dictionary, &dictionary)
            _ = CGPDFObjectGetValue(object, .array, &array)
        }
        return true
    }
}
