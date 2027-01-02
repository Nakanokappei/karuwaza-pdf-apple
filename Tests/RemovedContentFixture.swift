import Foundation
@testable import KaruwazaPDF

/// A PDF of two pages with a mark of its own ("KZ-…") in every place that may tell of the first page, to find out which
/// are left once that page is deleted or blacked out. What belongs to the second page says "Public".
enum RemovedContentFixture {
    static let contents: Data = {
        func stream(_ content: String, _ entries: String = "") -> String {
            "<< \(entries) /Length \(content.utf8.count) >>\nstream\n\(content)\nendstream"
        }
        let image = "/Type /XObject /Subtype /Image /Width 4 /Height 3 /ColorSpace /DeviceGray /BitsPerComponent 8"
        let form = "/Type /XObject /Subtype /Form /BBox [0 0 100 100]"
        let piece = { (mark: String) in "/PieceInfo << /App << /LastModified (D:2020) /Private (\(mark)) >> >>" }
        let metadata = "<x:xmpmeta xmlns:x=\"adobe:ns:meta/\"><rdf:RDF><xmp:Title>KZ-xmptitle</xmp:Title>"
            + "<xmp:Thumbnails><rdf:Alt><rdf:li><xmpGImg:image>KZ-xmppicture</xmpGImg:image></rdf:li></rdf:Alt></xmp:Thumbnails></rdf:RDF></x:xmpmeta>"
        let objects: [Int: String] = [
            1: """
            << /Type /Catalog /Pages 2 0 R /Lang (ja) /MarkInfo << /Marked true >> /Outlines 20 0 R
            /PageLabels << /Nums [0 << /S /D /P (KZ-pagelabel) >> 1 << /S /r >>] >>
            /Names << /Dests << /Kids [12 0 R] >> /EmbeddedFiles << /Names [(KZ-attachname) 30 0 R] >>
            /JavaScript << /Names [(KZ-jsname) << /S /JavaScript /JS (var x="KZ-jscode") >>] >> /Templates << /Names [(KZ-template) 3 0 R] >> >>
            /Dests << /KZ-olddest [3 0 R /Fit] >> /OpenAction [3 0 R /Fit] /Metadata 31 0 R \(piece("KZ-docpiece"))
            /OCProperties << /OCGs [33 0 R] /D << /Order [33 0 R] >> >> /StructTreeRoot 40 0 R
            /AcroForm << /Fields [50 0 R 51 0 R] /CO [50 0 R] /DA (/F1 0 Tf 0 g) /DR << /Font << /F1 8 0 R >> /XObject << /Im1 9 0 R >> >> >>
            /Threads [60 0 R] /KZUnknown (KZ-catalogunknown) >>
            """,
            2: "<< /Type /Pages /Kids [3 0 R 4 0 R] /Count 2 /MediaBox [0 0 300 200] /Resources 7 0 R >>",
            3: "<< /Type /Page /Parent 2 0 R /Contents 5 0 R /Annots [50 0 R 52 0 R] /Thumb 34 0 R /Metadata 35 0 R /StructParents 0 /B [61 0 R] \(piece("KZ-pagepiece")) >>",
            4: "<< /Type /Page /Parent 2 0 R /Contents 6 0 R /Annots [51 0 R 53 0 R 55 0 R] /StructParents 1 /B [62 0 R] \(piece("KZ-otherpagepiece")) /KZPage (KZ-pageunknown) >>",
            5: stream("/P << /MCID 0 >> BDC BT /F1 24 Tf 20 100 Td (KZ-pagetext) Tj ET EMC q 9 0 0 9 9 99 cm /Im1 Do Q /Fm1 Do"),
            6: stream("/P << /MCID 0 >> BDC BT /F1 24 Tf 20 100 Td (Public) Tj ET EMC q 9 0 0 9 9 99 cm /Im2 Do Q /Fm2 Do /Art << /MCID 1 >> BDC EMC"),
            7: "<< /Font << /F1 8 0 R >> /XObject << /Im1 9 0 R /Im2 10 0 R /Fm1 11 0 R /Fm2 13 0 R /Fm#33 14 0 R >> /Properties << /MC0 33 0 R >> >>",
            8: "<< /Type /Font /Subtype /Type1 /BaseFont /Helvetica >>",
            9: stream("KZ-sharedimg", image), 10: stream("PublicImage!", image),
            11: stream("BT /F1 9 Tf (KZ-sharedform) Tj ET", form),
            12: "<< /Limits [(KZ-destname) (two)] /Names [(KZ-destname) [3 0 R /Fit] (two) [4 0 R /Fit]] >>",
            // Without resources of its own it draws with those of the page.
            13: stream("/Fm#33 Do", form), 14: stream("BT /F1 9 Tf 5 5 Td (PublicForm) Tj ET", form + " /Resources 7 0 R"),
            20: "<< /Type /Outlines /First 21 0 R /Last 22 0 R /Count 2 >>",
            21: "<< /Title (KZ-bookmark) /Parent 20 0 R /Next 22 0 R /Dest (KZ-destname) >>",
            22: "<< /Title (Two) /Parent 20 0 R /Prev 21 0 R /Dest (two) >>",
            30: "<< /Type /Filespec /F (a.txt) /EF << /F 32 0 R >> >>", 32: stream("KZ-attachment", "/Type /EmbeddedFile"),
            31: stream(metadata, "/Type /Metadata /Subtype /XML"),
            33: "<< /Type /OCG /Name (KZ-layername) >>", 34: stream("KZ-thumbnail", image),
            35: stream("<x>KZ-pagexmp</x>", "/Type /Metadata /Subtype /XML"),
            40: "<< /Type /StructTreeRoot /K 41 0 R /ParentTree << /Nums [0 [42 0 R] 1 [43 0 R 44 0 R]] >> /IDTree << /Names [(KZ-structid) 42 0 R (PublicID) 43 0 R] >> >>",
            41: "<< /Type /StructElem /S /Document /P 40 0 R /K [42 0 R 43 0 R 44 0 R] /ActualText (KZ-parentactual) /A << /O /Table /Summary (KZ-summary) >> >>",
            42: "<< /Type /StructElem /S /P /P 41 0 R /Pg 3 0 R /K 0 /ActualText (KZ-structactual) /Alt (KZ-structalt) /ID (KZ-structid) >>",
            43: "<< /Type /StructElem /S /P /P 41 0 R /Pg 4 0 R /K 0 /ID (PublicID) /Alt (PublicAlt) >>",
            44: "<< /Type /StructElem /S /Figure /P 41 0 R /Pg 4 0 R /K << /Type /MCR /Pg 4 0 R /MCID 1 >> >>",
            50: """
            << /Type /Annot /Subtype /Widget /FT /Tx /T (KZ-fieldname) /V (KZ-fieldvalue) /P 3 0 R /Rect [10 10 100 30] /DA (/F1 9 Tf 0 g)
            /AA << /K << /S /JavaScript /JS (KZ-fieldjs) >> >> >>
            """,
            51: """
            << /Type /Annot /Subtype /Widget /FT /Tx /T (PublicField) /V (Held) /DV (Held) /RV (<p>Held</p>) /P 4 0 R /Rect [10 10 100 30] /DA (/F1 9 Tf 0 g)
            /AP << /N 56 0 R >> /AA << /F << /S /JavaScript /JS (KZ-otherjs) >> >> >>
            """,
            52: "<< /Type /Annot /Subtype /Text /Contents (KZ-note) /Rect [200 100 220 120] /P 3 0 R >>",
            53: "<< /Type /Annot /Subtype /Link /Rect [200 100 220 120] /P 4 0 R /A << /S /GoTo /D (KZ-destname) >> >>",
            55: "<< /Type /Annot /Subtype /Text /Contents (PublicNote) /Rect [230 100 250 120] /P 4 0 R /KZNote (PublicUnknown) >>",
            56: stream("1 1 0 rg 0 0 90 20 re f /Tx BMC BT /F2 9 Tf 2 6 Td (Held) Tj ET EMC", "/Type /XObject /Subtype /Form /BBox [0 0 90 20] /Resources << /Font << /F2 57 0 R >> >>"),
            57: "<< /Type /Font /Subtype /Type1 /BaseFont /HeldLetters+Helvetica >>",
            60: "<< /Type /Thread /F 61 0 R /I << /Title (KZ-thread) >> >>",
            61: "<< /T 60 0 R /N 62 0 R /V 62 0 R /P 3 0 R /R [0 0 9 9] >>", 62: "<< /T 60 0 R /N 61 0 R /V 61 0 R /P 4 0 R /R [0 0 9 9] >>",
            70: "<< /Title (Doc) /Author (KZ-author) /Custom (KZ-infocustom) >>",
        ]
        // Object 71 is led to by nothing.
        return Fixtures.handWrittenPDF(objects: (1...71).map { objects[$0] ?? ($0 == 71 ? "(KZ-orphan)" : "null") }, trailer: "/Info 70 0 R /KZTrailer (KZ-trailer)")
    }()

    /// The marks in a file, however they are written: in any object, used or not, packed or compressed.
    static func marks(in data: Data, _ prefix: String = "KZ-") -> Set<String> {
        var all = data, place = data.startIndex
        while let keyword = data.range(of: Data("stream".utf8), in: place..<data.endIndex) {
            place = keyword.upperBound
            let content = data[place...].drop { $0 == 0x0D || $0 == 0x0A }
            if content.first == 0x78, let inflated = Flate.decompress(Data(content)) { all += Data("\n".utf8) + inflated }
        }
        var texts = [String(decoding: all, as: UTF8.self)]
        // Strings in hexadecimal digits, of one or two bytes for each letter.
        for match in texts[0].matches(of: /<([0-9A-Fa-f\s]{4,})>/) {
            var scanner = PDFScanner(Data(match.0.utf8), at: 0)
            if let bytes = scanner.string() { texts.append(String(decoding: bytes.filter { $0 != 0 }, as: UTF8.self)) }
        }
        return Set(texts.flatMap { $0.matches(of: /[A-Za-z]+(-[a-z]+)?/).map { String($0.0) } }.filter { $0.hasPrefix(prefix) })
    }
}
