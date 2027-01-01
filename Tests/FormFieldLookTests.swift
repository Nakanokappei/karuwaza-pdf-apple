import PDFKit
import XCTest
@testable import KaruwazaPDF

/// What is filled into a form is saved with looks made here. They are those PDFKit draws on the page, and writes when it
/// writes the whole file, so that nothing looks otherwise after saving, but for those in which PDFKit loses some of the text.
@MainActor
final class FormFieldLookTests: XCTestCase {
    private struct Sample {
        let name: String
        /// The entries the field has besides its place and its name.
        let entries: String
        var size = CGSize(width: 120, height: 24)
        /// What is typed or chosen; buttons are turned on.
        var text = ""
    }

    /// As in the app, in which a page view may have been open before or not.
    override func setUp() async throws { FormFieldTextFix.install() }

    private static let longText = "The quick brown fox jumps over the lazy dog"

    private static let samples: [Sample] = {
        let list = "/FT /Ch /Opt [(One) (Two) <FEFF65E5672C> (Four)]"
        // In the lowest row, as PDFKit draws lists on the page also below their field.
        var samples: [Sample] = [.init(name: "low list", entries: "\(list) /DA (/F0 9 Tf 0 g)", size: CGSize(width: 90, height: 25), text: "日本")]
        for (index, font) in ["Helvetica", "Times", "Courier", "Mincho"].enumerated() {
            samples.append(.init(name: "\(font) left", entries: "/FT /Tx /DA (/F\(index) 12 Tf 0 g)", text: "Ag 山田 123"))
            samples.append(.init(name: "\(font) right", entries: "/FT /Tx /Q 2 /DA (/F\(index) 9 Tf 1 0 0 rg)", text: "Ag 山田 123"))
        }
        let (combed, menu) = ("/FT /Tx /Ff 16777216 /MaxLen 8", "/FT /Ch /Ff 131072 /Opt [(One) (Two) <FEFF65E5672C>]")
        let (colors, button) = ("/MK << /BC [0 0 1] /BG [1 1 0.5] >>", "/FT /Btn /DA (/F0 12 Tf 0.4 g)")
        samples += [
            .init(name: "middle", entries: "/FT /Tx /Q 1 /DA (/F0 12 Tf 0 g)", text: "middle"),
            .init(name: "letters with one sign for two", entries: "/FT /Tx /DA (/F1 12 Tf 0 g)", text: "fine office"),
            .init(name: "size left to the app", entries: "/FT /Tx /DA (/F0 0 Tf 0 g)", size: CGSize(width: 150, height: 40), text: "size"),
            .init(name: "size with a fraction", entries: "/FT /Tx /DA (/F0 13.6 Tf 0 g)", text: "size"),
            .init(name: "made smaller", entries: "/FT /Tx /DA (/F0 12 Tf 0 g)", text: longText),
            .init(name: "lower than its text", entries: "/FT /Tx /DA (/F1 16 Tf 0 g)", size: CGSize(width: 120, height: 11), text: "low Ag"),
            .init(name: "colors", entries: "/FT /Tx /DA (/F0 12 Tf 0.4 g) \(colors)", text: "colors"),
            .init(name: "border of another style", entries: "/FT /Tx /DA (/F0 12 Tf 0 g) /MK << /BC [1 0 0] >> /BS << /W 3 /S /D /D [2 2] >>", text: "dashes"),
            .init(name: "lines", entries: "/FT /Tx /Ff 4096 /DA (/F0 11 Tf 0 g) \(colors)", size: CGSize(width: 130, height: 60), text: "first 一\nsecond\n\(longText)"),
            .init(name: "lines at the right", entries: "/FT /Tx /Ff 4096 /Q 2 /DA (/F1 0 Tf 0 g)", size: CGSize(width: 130, height: 40), text: "first\nsecond 二"),
            .init(name: "boxes", entries: "\(combed) /DA (/F2 12 Tf 0 g)", text: "1234567"),
            .init(name: "boxes of unlike letters", entries: "\(combed) /DA (/F0 12 Tf 0 g) \(colors)", text: "iWi日本"),
            .init(name: "menu", entries: "\(menu) /DA (/F0 12 Tf 0 g)", text: "Two"),
            .init(name: "menu in Japanese", entries: "\(menu) /DA (/F0 11 Tf 0 g) \(colors) /BS << /W 2 >>", text: "日本"),
            .init(name: "menu without a border", entries: "\(menu) /DA (/F1 14 Tf 0 g) \(colors) /BS << /W 0 >>", size: CGSize(width: 80, height: 21), text: "One"),
            .init(name: "list", entries: "\(list) /DA (/F0 12 Tf 1 0 0 rg) \(colors)", size: CGSize(width: 120, height: 60), text: "Two"),
            .init(name: "check box", entries: button, size: CGSize(width: 20, height: 20)),
            .init(name: "check box with colors", entries: "\(button) \(colors) /BS << /W 2 >>", size: CGSize(width: 30, height: 18)),
            .init(name: "radio button", entries: "\(button) /Ff 49152", size: CGSize(width: 20, height: 20)),
            .init(name: "radio button with colors", entries: "\(button) /Ff 49152 \(colors) /BS << /W 2 >>", size: CGSize(width: 18, height: 30)),
        ]
        return samples
    }()

    /// The samples on a page, one beside the other. A field is called as its sample is.
    private static func form(_ samples: [Sample] = samples, box: String = "0 0 400 600", rotation: Int = 0, version: String = "1.7", further: [String] = []) -> Data {
        let corner = box.split(separator: " ").compactMap { Int($0) }, first = 8
        var (x, y, rowHeight) = (10, 10, 0), fields: [String] = []
        for sample in samples {
            let (width, height) = (Int(sample.size.width), Int(sample.size.height))
            if x + width > 390 { (x, y, rowHeight) = (10, y + rowHeight + 6, 0) }
            fields.append("""
            << /Type /Annot /Subtype /Widget /F 4 /T (\(sample.name)) /KZ (kept) \(sample.entries)
            /Rect [\(corner[0] + x) \(corner[1] + y) \(corner[0] + x + width) \(corner[1] + y + height)] >>
            """)
            x += width + 6
            rowHeight = max(rowHeight, height)
        }
        let references = fields.indices.map { "\(first + $0) 0 R" }.joined(separator: " ")
        let fonts = ["Helvetica", "Times-Roman", "Courier"].map { "<< /Type /Font /Subtype /Type1 /BaseFont /\($0) >>" } + ["""
        << /Type /Font /Subtype /Type0 /BaseFont /KozMinPr6N-Regular /Encoding /UniJIS-UTF16-H /DescendantFonts [<< /Type /Font /Subtype /CIDFontType0
        /BaseFont /KozMinPr6N-Regular /CIDSystemInfo << /Registry (Adobe) /Ordering (Japan1) /Supplement 6 >> >>] >>
        """]
        var contents = Fixtures.handWrittenPDF(objects: [
            "<< /Type /Catalog /Pages 2 0 R /AcroForm << /Fields [\(references)] /DR << /Font << /F0 4 0 R /F1 5 0 R /F2 6 0 R /F3 7 0 R >> >> >> >>",
            "<< /Type /Pages /Kids [3 0 R] /Count 1 >>",
            "<< /Type /Page /Parent 2 0 R /MediaBox [\(box)] /Rotate \(rotation) /Annots [\(references)] >>",
        ] + fonts + fields + further)
        contents.replaceSubrange(5..<8, with: Data(version.utf8))
        return contents
    }

    private func fillIn(_ samples: [Sample], on page: PDFPage) {
        for (sample, field) in zip(samples, page.annotations) {
            XCTAssertEqual(field.fieldName, sample.name)
            if field.widgetFieldType == .button { field.buttonWidgetState = .onState } else { field.widgetStringValue = sample.text }
        }
    }

    func testLooksAreThoseOnThePageAndThoseOfPDFKit() throws {
        for (name, box, rotation, version) in [("upright", "0 0 400 600", 0, "1.7"), ("version 1.3", "0 0 400 600", 0, "1.3"), ("turned", "0 0 400 600", 270, "1.7"),
                                               ("turned and shifted", "-50 20 350 620", 90, "1.7"), ("shifted", "100 200 500 800", 180, "1.7")] {
            let contents = Self.form(box: box, rotation: rotation, version: version)
            let (_, _, file) = try Fixtures.open(contents), shown = try XCTUnwrap(file.pdf.page(at: 0))
            fillIn(Self.samples, on: shown)
            let data = try file.savedData(keepingFile: false), old = try writtenByPDFKitAlone(file.pdf)
            XCTAssertTrue(data.starts(with: contents), name)
            let attachment = XCTAttachment(data: data, uniformTypeIdentifier: "com.adobe.pdf")
            (attachment.name, attachment.lifetime) = ("Form, \(name).pdf", .keepAlways)
            add(attachment)

            let reread = try page(of: data), oldPage = try page(of: old)
            // On the page PDFKit draws borders as wide as so many pixels, and lists also below their field.
            let plain = zip(Self.samples, shown.annotations).filter { !$0.0.text.isEmpty && !$0.0.entries.contains("/MK") && $0.0.name != "low list" }.map(\.1)
            XCTAssertGreaterThan(plain.count, 10)
            try assertAlike(reread, shown, plain, "\(name), as before saving")
            try assertAlike(reread, oldPage, shown.annotations, "\(name), as PDFKit writes it")
            try assertAlike(try pageWithLooksOfFields(in: data), try pageWithLooksOfFields(in: old), shown.annotations, "\(name), as other apps show it")
            XCTAssertEqual(reread.string, oldPage.string, name)
            XCTAssertEqual(reread.annotations.map(\.widgetStringValue), oldPage.annotations.map(\.widgetStringValue), name)

            let written = try savedLooks(in: data), before = try savedLooks(in: old)
            XCTAssertEqual(written.count, Self.samples.count, name)
            XCTAssertEqual(before.count, Self.samples.count, name)
            for (sample, (now, before)) in zip(Self.samples, zip(written, before)) {
                let place = "\(name), \(sample.name)"
                XCTAssertEqual(now.letters.joined(), before.letters.joined(), place)
                // PDFKit embeds a font once with the letters of all fields.
                XCTAssertEqual(now.fonts.map(\.name), before.fonts.map(\.name), place)
                XCTAssertEqual(now.fonts.map(\.encoding), before.fonts.map(\.encoding), place)
                XCTAssertEqual(now.fonts.map(\.hasToUnicode), before.fonts.map(\.hasToUnicode), place)
                XCTAssertEqual(now.fonts.isEmpty, sample.text.isEmpty, place)
                XCTAssertEqual(now.annotation.dictionary("AP")?.entries.map(\.key), ["N"], place)
                XCTAssertNil(now.form["Matrix"], place)
                XCTAssertEqual(now.form["BBox"].flatMap(PDFScanner.elements)?.compactMap { Double(String(decoding: $0, as: UTF8.self)) },
                               [0, 0, sample.size.width, sample.size.height], place)
                XCTAssertNotNil(now.annotation["KZ"], place)
            }
        }
    }

    /// What is in a field that is turned looks as in an upright one with its sides the other way around. PDFKit would
    /// have the text run across the narrow field.
    func testFieldsAreTurned() throws {
        let list = "/FT /Ch /Opt [(One) (Two) <FEFF65E5672C>]"
        let kinds = [("/FT /Tx", "Ag 山田 123"), ("/FT /Tx /Q 2", "right"), ("/FT /Tx /Ff 4096", "first\nsecond 二"), ("/FT /Tx /Ff 16777216 /MaxLen 8", "1234"),
                     ("\(list) /Ff 131072", "Two"), (list, "Two"), ("/FT /Tx /AP << /N LOOK >>", "over")]
        // The look of the last field comes after all of them.
        func drawn(rotation: Int) throws -> (pixels: (bytes: [UInt8], width: Int, height: Int), fields: [CGRect], looks: [SavedLook]) {
            let size = rotation % 180 == 0 ? CGSize(width: 110, height: 40) : CGSize(width: 40, height: 110)
            let samples = kinds.enumerated().map { index, kind in
                Sample(name: "field \(index)", entries: kind.0.replacingOccurrences(of: "LOOK", with: "\(8 + kinds.count) 0 R") + " /DA (/F0 12 Tf 0 g) /MK << /R \(rotation) /BC [0 0 1] >>", size: size, text: kind.1)
            }
            let content = "0.8 1 0.8 rg 0 0 200 200 re f BT /F0 12 Tf 2 5 Td (old) Tj ET"
            let contents = Self.form(samples, further: ["<< /Type /XObject /Subtype /Form /BBox [0 0 \(Int(size.width)) \(Int(size.height))] /Length \(content.utf8.count) >>\nstream\n\(content)\nendstream"])
            let (_, _, file) = try Fixtures.open(contents)
            fillIn(samples, on: try XCTUnwrap(file.pdf.page(at: 0)))
            let data = try file.savedData(keepingFile: false), page = try pageWithLooksOfFields(in: data)
            XCTAssertTrue(data.starts(with: contents))
            return (try drawnPixels(of: page), page.annotations.map(\.bounds), try savedLooks(in: data))
        }
        let upright = try drawn(rotation: 0), scale = 4
        for rotation in [90, 270, -90] {
            let turned = try drawn(rotation: rotation)
            XCTAssertEqual(turned.looks.map { $0.letters.joined() }, upright.looks.map { $0.letters.joined() })
            for (index, (field, before)) in zip(turned.fields, upright.fields).enumerated() {
                let (width, height) = (Int(before.width) * scale, Int(before.height) * scale)
                // Counted from the lower left corner of each field.
                func color(_ drawing: (bytes: [UInt8], width: Int, height: Int), _ field: CGRect, _ x: Int, _ y: Int) -> [UInt8] {
                    let place = ((drawing.height - 1 - Int(field.minY) * scale - y) * drawing.width + Int(field.minX) * scale + x) * 4
                    return Array(drawing.bytes[place..<place + 3])
                }
                func turnedColor(_ x: Int, _ y: Int) -> [UInt8] {
                    rotation == 90 ? color(turned.pixels, field, height - 1 - y, x) : color(turned.pixels, field, y, width - 1 - x)
                }
                // Quartz draws the edges of upright letters otherwise than those of turned ones, so it is where the
                // letters are that has to be the same.
                func letters(_ color: (Int, Int) -> [UInt8]) -> CGRect {
                    var area = CGRect.null
                    for y in 0..<height {
                        for x in 0..<width where color(x, y).allSatisfy({ $0 < 100 }) { area = area.union(CGRect(x: x, y: y, width: 1, height: 1)) }
                    }
                    return area
                }
                let (a, b) = (letters { color(upright.pixels, before, $0, $1) }, letters(turnedColor)), place = "\(rotation), \(index)"
                XCTAssertGreaterThan(a.width, 40, place)
                for (one, other) in [(a.minX, b.minX), (a.maxX, b.maxX), (a.minY, b.minY), (a.maxY, b.maxY)] {
                    XCTAssertEqual(one, other, accuracy: 2, place)
                }
                XCTAssertEqual(color(upright.pixels, before, width - 12, 12), turnedColor(width - 12, 12), place)
            }
        }
    }

    /// In a font that is wider than that of the system, PDFKit breaks a text it takes to fit on one line, and only the
    /// first line is seen.
    func testATextOnOneLineIsSeenAsAWhole() throws {
        let samples = [
            Sample(name: "wide", entries: "/FT /Tx /DA (/F2 16 Tf 0 g)", size: CGSize(width: 92, height: 24), text: "0123 4567"),
            Sample(name: "without the margin", entries: "/FT /Tx /Q 2 /DA (/F2 12 Tf 0 g)", size: CGSize(width: 60, height: 20), text: "12 34 56"),
            // Two lines are seen here, as PDFKit has them, and stay so.
            Sample(name: "room for two", entries: "/FT /Tx /DA (/F2 16 Tf 0 g)", size: CGSize(width: 72, height: 60), text: "01234 5678"),
        ]
        let (_, _, file) = try Fixtures.open(Self.form(samples)), shown = try XCTUnwrap(file.pdf.page(at: 0))
        fillIn(samples, on: shown)
        let data = try file.savedData(keepingFile: false), old = try writtenByPDFKitAlone(file.pdf)
        func letters(_ data: Data) throws -> [Int] { try savedLooks(in: data).map { look in
            // Courier is a font with Latin letters only, and its letters are written as they are.
            look.operators.matches(of: /\(([^)]*)\)/).flatMap(\.output.1).filter { $0 != " " }.count
        } }
        XCTAssertEqual(try letters(data), [8, 6, 9])
        // PDFKit is helped to do so too (FormFieldTextFix.swift).
        XCTAssertEqual(try letters(old), [8, 6, 9])
        try assertAlike(try pageWithLooksOfFields(in: data), try pageWithLooksOfFields(in: old), [shown.annotations[2]], "room for two")
    }

    /// The page view, thumbnails and a file PDFKit writes anew show the whole text where PDFKit by itself would not, as the
    /// saved look has it (FormFieldTextFix.swift).
    func testPDFKitDrawsTheWholeTextToo() throws {
        let list = "/FT /Ch /Opt [(One) (Two) <FEFF65E5672C>]", font = "/DA (/F0 12 Tf 0 g)"
        var samples = [
            Sample(name: "wide", entries: "/FT /Tx /DA (/F2 16 Tf 0 g)", size: CGSize(width: 92, height: 24), text: "0123 4567"),
            Sample(name: "upright", entries: "/FT /Tx \(font)", size: CGSize(width: 92, height: 24), text: "upright"),
        ]
        for turn in [90, 270] {
            let tall = CGSize(width: 40, height: 110)
            for (entries, text) in [("/FT /Tx", "Ag 山田 123"), ("/FT /Tx /Ff 4096", "first\nsecond 二"), ("\(list) /Ff 131072", "Two"), (list, "Two"),
                                    ("/FT /Tx /AP << /N LOOK >>", "over")] {
                samples.append(.init(name: "\(turn) \(samples.count)", entries: "\(entries) \(font) /MK << /R \(turn) >>", size: tall, text: text))
            }
        }
        // The look comes after the fields.
        samples = samples.map { .init(name: $0.name, entries: $0.entries.replacingOccurrences(of: "LOOK", with: "\(8 + samples.count) 0 R"), size: $0.size, text: $0.text) }
        let content = "0.8 1 0.8 rg 0 0 200 200 re f BT /F0 12 Tf 2 5 Td (old) Tj ET"
        let look = "<< /Type /XObject /Subtype /Form /BBox [0 0 40 110] /Length \(content.utf8.count) >>\nstream\n\(content)\nendstream"
        for (box, rotation) in [("0 0 400 600", 0), ("100 200 500 800", 90), ("-50 20 350 620", 180), ("0 0 400 600", 270)] {
            let (_, _, file) = try Fixtures.open(Self.form(samples, box: box, rotation: rotation, further: [look])), shown = try XCTUnwrap(file.pdf.page(at: 0)), name = "\(rotation)"
            fillIn(samples, on: shown)
            let data = try file.savedData(keepingFile: false), looks = try pageWithLooksOfFields(in: data), reread = try page(of: data)
            try assertAlike(shown, looks, shown.annotations, "\(name), before saving")
            try assertAlike(reread, looks, shown.annotations, "\(name), opened again")
            let anew = try writtenByPDFKitAlone(file.pdf)
            try assertAlike(try pageWithLooksOfFields(in: anew), looks, shown.annotations, "\(name), written anew")
            XCTAssertEqual(try savedLooks(in: anew).map { $0.letters.joined() }, try savedLooks(in: data).map { $0.letters.joined() }, name)
            // Turned as the page is shown, which is another space than that of the page.
            func thumbnail(_ page: PDFPage) throws -> [UInt8] {
                XCTAssertEqual(page.rotation, rotation)
                var image: NSImage?
                try inLightMode { image = page.thumbnail(of: CGSize(width: 800, height: 800), for: .mediaBox) }
                let bitmap = try XCTUnwrap(image?.tiffRepresentation.flatMap(NSBitmapImageRep.init(data:)))
                return Array(UnsafeBufferPointer(start: try XCTUnwrap(bitmap.bitmapData), count: bitmap.bytesPerRow * bitmap.pixelsHigh))
            }
            let (a, b) = (try thumbnail(shown), try thumbnail(looks))
            XCTAssertEqual(a.count, b.count, name)
            XCTAssertLessThan(zip(a, b).filter { abs(Int($0) - Int($1)) > 60 }.count, a.count / 2000, "\(name), thumbnail")
            XCTAssertGreaterThan(a.filter { $0 < 100 }.count, a.count / 500, name)
        }
    }

    /// A button whose look is in the file keeps it, and a field that is as it was keeps all.
    func testOnlyWhatChangedGetsALook() throws {
        let contents = Self.form()
        let (_, _, file) = try Fixtures.open(contents), fields = try XCTUnwrap(file.pdf.page(at: 0)).annotations
        fields[1].widgetStringValue = "one"
        let first = try file.savedData(keepingFile: false), one = try savedLooks(in: first)
        XCTAssertEqual(one.map { $0.annotation["T"] }, [Data("(Helvetica left)".utf8)])

        let (_, _, again) = try Fixtures.open(first), page = try XCTUnwrap(again.pdf.page(at: 0))
        page.annotations[2].widgetStringValue = "two"
        let box = try XCTUnwrap(page.annotations.first { $0.fieldName == "check box" })
        box.buttonWidgetState = .onState
        let second = try again.savedData(keepingFile: false), three = try savedLooks(in: second)
        XCTAssertTrue(second.starts(with: first))
        XCTAssertEqual(three.count, 3)
        XCTAssertEqual(three.first?.reference, one.first?.reference)
        XCTAssertEqual(three.last?.annotation.name("AS"), "Yes")

        // Turned off, the button is shown with the other look it has by now.
        let (_, _, last) = try Fixtures.open(second)
        try XCTUnwrap(last.pdf.page(at: 0)?.annotations.first { $0.fieldName == "check box" }).buttonWidgetState = .offState
        let third = try last.savedData(keepingFile: false), off = try XCTUnwrap(try savedLooks(in: third).last)
        XCTAssertTrue(third.starts(with: second))
        XCTAssertEqual(off.annotation.name("AS"), "Off")
        XCTAssertEqual(off.annotation["AP"], three.last?.annotation["AP"])
        XCTAssertNotEqual(off.operators, three.last?.operators)
        XCTAssertEqual(try self.page(of: third).annotations.first { $0.fieldName == "check box" }?.buttonWidgetState, .offState)
    }

    /// Many forms draw more into a field than its entries tell, such as lines between boxes, or less. That stays, without the
    /// text before.
    func testATypedTextIsDrawnOverTheLookInTheFile() throws {
        let old = "BT /F0 12 Tf 0 0.5 0 rg 2 5 Td (old) Tj [(ab) 20 <4344>] TJ T* (c\\)d) ' ET"
        let backgrounds: [(name: String, entries: String, content: String, isKept: Bool)] = [
            ("lines between boxes", "", "0.8 1 0.8 rg 0 0 120 24 re f 0 G 40 0 m 40 24 l 80 0 m 80 24 l S /Tx BMC q \(old) Q EMC", true),
            ("text only", "", "/Tx BMC q \(old) Q EMC", false),
            ("empty", "", "", false),
            ("color set within the text", "", "\(old) 0 0 10 10 re f", true),
            ("other box", "/BBox [10 10 250 58]", "1 0.8 0.8 rg 0 0 130 34 re f \(old)", true),
            ("turned", "/BBox [0 0 24 120] /Matrix [0 1 -1 0 24 0]", "0.8 0.8 1 rg 0 0 24 60 re f", true),
            ("picture", "", "q 60 0 0 20 2 2 cm BI /W 2 /H 1 /CS /G /BPC 8 ID 0\u{7f} EI Q \(old)", true),
        ]
        // The looks come after the fields, which the form numbers from 8 on.
        let firstLook = 8 + backgrounds.count
        let samples = backgrounds.enumerated().map { index, background in
            Sample(name: background.name, entries: "/FT /Tx /V (old) /DA (/F0 12 Tf 0 g) /MK << /BC [1 0 0] /BG [1 1 0] >> /AP << /N \(firstLook + index) 0 R >>", text: "新 new")
        }
        let contents = Self.form(samples, box: "100 200 500 800", rotation: 90, further: backgrounds.map { background in
            """
            << /Type /XObject /Subtype /Form \(background.entries.isEmpty ? "/BBox [0 0 120 24]" : background.entries) /Resources << /Font << /F0 4 0 R >> >>
            /Length \(background.content.utf8.count) >>\nstream\n\(background.content)\nendstream
            """
        })
        let (_, _, file) = try Fixtures.open(contents), shown = try XCTUnwrap(file.pdf.page(at: 0))
        fillIn(samples, on: shown)
        let data = try file.savedData(keepingFile: false)
        XCTAssertTrue(data.starts(with: contents))
        try assertAlike(try page(of: data), shown, shown.annotations, "as before saving")
        let writtenAnew = try writtenByPDFKitAlone(file.pdf)
        try assertAlike(try page(of: data), try page(of: writtenAnew), shown.annotations, "as PDFKit writes it")
        try assertAlike(try pageWithLooksOfFields(in: data), try pageWithLooksOfFields(in: writtenAnew), shown.annotations, "as other apps show it")
        func backgroundsKept(in data: Data) throws -> [PDFStructure.Reference?] {
            let structure = try XCTUnwrap(PDFStructure(data))
            return try savedLooks(in: data).map { look in
                structure.resolved(look.form["Resources"]).flatMap(PDFRawDictionary.init)?.dictionary("XObject")?.reference(FormFieldBackground.name)
            }
        }
        let kept = try backgroundsKept(in: data), structure = try XCTUnwrap(PDFStructure(data))
        XCTAssertEqual(kept.map { $0 != nil }, backgrounds.map(\.isKept))
        for (background, reference) in zip(backgrounds, kept) {
            guard let object = reference.flatMap(structure.object), let stream = object.stream else { continue }
            let content = PDFRawDictionary(object.value)?["Filter"] == nil ? stream : try XCTUnwrap(Flate.decompress(stream))
            XCTAssertNil(content.range(of: Data("old".utf8)), background.name)
        }

        // Another text goes over the same background, not over the text before.
        let (_, _, again) = try Fixtures.open(data), shownAgain = try XCTUnwrap(again.pdf.page(at: 0))
        for field in shownAgain.annotations { field.widgetStringValue = "third" }
        let second = try again.savedData(keepingFile: false)
        XCTAssertTrue(second.starts(with: data))
        XCTAssertEqual(try backgroundsKept(in: second), kept)
        try assertAlike(try page(of: second), shownAgain, shownAgain.annotations, "filled in again")
        try assertAlike(try pageWithLooksOfFields(in: second), try pageWithLooksOfFields(in: try writtenByPDFKitAlone(again.pdf)), shownAgain.annotations, "filled in again, as other apps show it")
        XCTAssertFalse(try XCTUnwrap(try page(of: second).string).contains("new"))
    }

    func testOnlyLettersAreTakenOutOfADrawing() {
        for (drawing, rest, isSeen) in [
            ("q (a) Tj Q", "q Q", false), ("0 g BT [(Tj) -3 <54>] TJ 1 g ET 1 2 3 4 re f", "0 g BT 1 g ET 1 2 3 4 re f", true),
            ("1 2 (f) \" 3 Tw", " 3 Tw", false), ("/Tj gs (S) ' /X Do", "/Tj gs /X Do", true), ("/Tx << /A (f) /B <66> >> BDC EMC", "/Tx << /A (f) /B <66> >> BDC EMC", false),
            ("BI /W 1 ID (Tj EI (x) Tj n", "BI /W 1 ID (Tj EI n", true), ("(unfinished", "(unfinished", false), ("", "", false),
        ] {
            let result = FormFieldBackground.withoutLetters(Data(drawing.utf8))
            XCTAssertEqual(String(decoding: result.content, as: UTF8.self), rest, drawing)
            XCTAssertEqual(result.isSeen, isSeen, drawing)
        }
    }

    /// Scripts may fill in fields nobody sees, and some have no size.
    func testAFieldWithoutASizeIsFilledIn() throws {
        for size in [CGSize.zero, CGSize(width: 1, height: 1), CGSize(width: 0, height: 20)] {
            let samples = ["/FT /Tx", "/FT /Tx /Ff 4096", "/FT /Tx /Ff 16777216 /MaxLen 4", "/FT /Ch /Ff 131072 /Opt [(ab)]", "/FT /Ch /Opt [(ab)]", "/FT /Btn", "/FT /Btn /Ff 49152"]
                .enumerated().map { Sample(name: "field \($0)", entries: "\($1) /DA (/F0 12 Tf 0 g) /MK << /BC [0] /BG [1] >>", size: size, text: "ab") }
            let contents = Self.form(samples)
            let (_, _, file) = try Fixtures.open(contents)
            fillIn(samples, on: try XCTUnwrap(file.pdf.page(at: 0)))
            XCTAssertFalse(file.isOnlyWrittenAnew)
            let data = try file.savedData(keepingFile: false), fields = try page(of: data).annotations
            XCTAssertTrue(data.starts(with: contents), "\(size)")
            XCTAssertEqual(fields.prefix(5).map(\.widgetStringValue), Array(repeating: "ab", count: 5), "\(size)")
            XCTAssertEqual(fields.suffix(2).map(\.buttonWidgetState), [.onState, .onState], "\(size)")
        }
    }

    /// Many fields need the same color space and the same letters, which are in the file once.
    func testLooksShareWhatTheyHaveInCommon() throws {
        func saved(_ count: Int) throws -> Data {
            let samples = (0..<count).map { Sample(name: "field \($0)", entries: "/FT /Tx /DA (/F0 9 Tf 1 0 0 rg)", size: CGSize(width: 50, height: 14), text: "同じ same") }
            let (_, _, file) = try Fixtures.open(Self.form(samples))
            fillIn(samples, on: try XCTUnwrap(file.pdf.page(at: 0)))
            return try file.savedData(keepingFile: false)
        }
        func count(_ word: String, in data: Data) -> Int { String(decoding: data, as: UTF8.self).components(separatedBy: word).count - 1 }
        let one = try saved(1), many = try saved(40)
        XCTAssertEqual(try savedLooks(in: many).count, 40)
        for word in ["/Alternate", "/CIDFontType0C", "/FontDescriptor "] {
            XCTAssertGreaterThan(count(word, in: one), 0, word)
            XCTAssertEqual(count(word, in: many), count(word, in: one), word)
        }
    }

    func testLooksAreEncryptedWithTheFile() throws {
        let form = EncryptedFixture.form
        let (model, _, file) = try Fixtures.open(form.contents)
        XCTAssertTrue(model.unlock(password: form.openPassword))
        let shown = try XCTUnwrap(file.pdf.page(at: 0))
        shown.annotations[0].widgetStringValue = "山田 Ag"
        shown.annotations[1].buttonWidgetState = .onState
        let data = try file.savedData(keepingFile: false)
        XCTAssertTrue(data.starts(with: form.contents))
        let written = try savedLooks(in: data, password: form.openPassword)
        XCTAssertEqual(written.map(\.fonts.isEmpty), [false, true])
        XCTAssertFalse(written.contains { data.range(of: Data($0.operators.prefix(20).utf8)) != nil })
        let document = try XCTUnwrap(PDFDocument(data: data))
        XCTAssertTrue(document.unlock(withPassword: form.openPassword))
        let reread = try XCTUnwrap(document.page(at: 0))
        XCTAssertEqual(reread.annotations[0].widgetStringValue, "山田 Ag")
        XCTAssertEqual(reread.annotations[1].buttonWidgetState, .onState)
        try assertAlike(reread, shown, [shown.annotations[0]], "encrypted")
    }
}
