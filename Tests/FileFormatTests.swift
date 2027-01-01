import PDFKit
import XCTest
@testable import KaruwazaPDF

/// What docs/file-format.md says of the files the app writes. The sample PDFs are made here, with one of
/// everything that has an entry of its own, and are attached to the test results, to try other apps and other
/// versions of Karuwaza PDF on. Their values are the examples in the document.
@MainActor
final class FileFormatTests: XCTestCase {
    /// An annotation of a sample: what makes it, and what the file is to say of it.
    private struct Sample {
        let drawing: any FillInDrawing
        let bounds: CGRect
        let key: String
        let subtype: String
        let value: String
        var contents: String?

        init(_ drawing: any FillInDrawing, _ bounds: CGRect, key: String, subtype: String = "Stamp", value: String, contents: String? = nil) {
            (self.drawing, self.bounds, self.key, self.subtype, self.value, self.contents) = (drawing, bounds, key, subtype, value, contents)
        }
    }

    private static let star = #"{"kind":"star","fill":{"red":1,"green":0.5,"blue":0},"stroke":{"red":0,"green":0,"blue":0},"strokeWidth":2,"rotation":0,"sides":5,"isFalling":false,"text":"","fontSize":12,"isVertical":false}"#

    /// Given to every annotation, as PDFKit would name the person whose Mac runs the tests.
    private static let author = "Sample"

    /// An upright page, and one that is turned and whose corner is not at zero.
    private static let contents = Fixtures.handWrittenPDF(objects: [
        "<< /Type /Catalog /Pages 2 0 R >>", "<< /Type /Pages /Kids [3 0 R 4 0 R] /Count 2 >>",
        "<< /Type /Page /Parent 2 0 R /MediaBox [0 0 400 600] >>",
        "<< /Type /Page /Parent 2 0 R /MediaBox [100 200 500 800] /Rotate 90 >>",
    ])

    // MARK: Making the samples

    private func mark(_ mark: FillMark, on page: PDFPage, from start: CGPoint = .zero, to end: CGPoint = .zero) -> FillMark.Drawing {
        .init(mark: mark, on: page, from: start, to: end)
    }

    /// The annotations of the upright page.
    private func uprightSamples(on page: PDFPage) throws -> [Sample] {
        func area(_ x: CGFloat, _ y: CGFloat, _ width: CGFloat, _ height: CGFloat) -> CGRect { CGRect(x: x, y: y, width: width, height: height) }
        let (callout, calloutBounds) = Callout.make(text: "吹き出し", stickyNoteColor: .yellow, rotation: 0, tip: CGPoint(x: 20, y: 150),
                                                    sheet: area(60, 210, 140, 56))
        let look = ArrowStickyNote.Look(stickyNoteColor: .green, pattern: .stripes)
        return [
            .init(mark(.check, on: page), area(20, 560, 16, 16), key: "KaruwazaMark", value: "Check 0 Horizontal"),
            .init(mark(.fillSquare, on: page), area(50, 560, 12, 12), key: "KaruwazaMark", value: "FillSquare 0 Horizontal"),
            .init(mark(.fillCircle, on: page), area(80, 560, 12, 12), key: "KaruwazaMark", value: "FillCircle 0 Horizontal"),
            .init(mark(.circleAround, on: page), area(110, 555, 24, 24), key: "KaruwazaMark", value: "CircleAround 0 Horizontal"),
            .init(mark(.roundedBoxAround, on: page), area(150, 555, 48, 24), key: "KaruwazaMark", value: "RoundedBoxAround 0 Horizontal"),
            .init(mark(.strikeLine, on: page, to: CGPoint(x: 50, y: -20)), area(210, 550, 60, 30), key: "KaruwazaMark", value: "StrikeLine 0 Falling"),
            .init(try XCTUnwrap(OneLineText("山田 花子", rotation: 0)), area(20, 510, 160, 24), key: "KaruwazaOneLineText", value: "0 山田 花子"),
            .init(try XCTUnwrap(TextInBoxes("123-4567", boxCount: 8, alignment: .right, leavesOutHyphens: true, rotation: 0)),
                  area(200, 510, 160, 24), key: "KaruwazaTextInBoxes", value: "0 8 right withoutHyphens 123-4567"),
            .init(PaperStickyNote(text: "付箋 note", stickyNoteColor: .yellow, rotation: 0), area(20, 380, 108, 108),
                  key: "KaruwazaPaperStickyNote", subtype: "FreeText", value: "0 Yellow", contents: "付箋 note"),
            .init(ArrowStickyNote(part: .tab, pair: "3F2504E0", rotation: 0, look: look, text: "Tab"), area(310, 440, 85, 23),
                  key: "KaruwazaArrowStickyNote", subtype: "FreeText", value: "tab 3F2504E0 0 Green Stripes", contents: "Tab"),
            .init(ArrowStickyNote(part: .arrow, pair: "3F2504E0", rotation: 0, look: look), area(200, 440, 23, 11),
                  key: "KaruwazaArrowStickyNote", subtype: "FreeText", value: "arrow 3F2504E0 0 Green Stripes", contents: ""),
            .init(callout, calloutBounds, key: "KaruwazaCallout", subtype: "FreeText", value: "0 Yellow 0.0 0.0 40.0 60.0 140.0 56.0", contents: "吹き出し"),
            .init(InsertionMark(text: "挿入", turn: 0), area(20, 340, 9, 8),
                  key: "KaruwazaProofreading", subtype: "Caret", value: "insertion 0", contents: "挿入"),
            .init(InsertionMark(text: "new", turn: 0, replacement: "9C5B94B1"), area(120, 340, 9, 8),
                  key: "KaruwazaProofreading", subtype: "Caret", value: "replacement 9C5B94B1 0", contents: "new"),
        ]
    }

    /// Those of the turned page.
    private func turnedSamples(on page: PDFPage) -> [Sample] {
        [
            .init(mark(.strikeLine, on: page, to: CGPoint(x: 50, y: 20)), CGRect(x: 120, y: 220, width: 60, height: 30),
                  key: "KaruwazaMark", value: "StrikeLine 90 Rising"),
            .init(FilmStickyNote(text: "Film", stickyNoteColor: .blue, rotation: 90), CGRect(x: 250, y: 650, width: 28, height: 125),
                  key: "KaruwazaFilmStickyNote", subtype: "FreeText", value: "90 Blue", contents: "Film"),
        ]
    }

    private func place(_ sample: Sample, on page: PDFPage, _ model: ViewerModel, _ undoManager: UndoManager) throws {
        let color = (sample.drawing as? any StickyNoteDrawing)?.annotationColor ?? .systemRed
        let (annotation, holder) = try XCTUnwrap(sample.drawing.stamp(bounds: sample.bounds, color: color), sample.value)
        model.document.keepAlive(holder)
        add(annotation, to: page, model, undoManager)
    }

    private func add(_ annotation: PDFAnnotation, to page: PDFPage, _ model: ViewerModel, _ undoManager: UndoManager) {
        annotation.userName = Self.author
        Fixtures.asOneStep(undoManager) { model.apply(.add([PlacedAnnotation(annotation: annotation, page: page)]), actionName: "Add") }
    }

    private func picture() throws -> CGImage {
        let context = try XCTUnwrap(CGContext(data: nil, width: 60, height: 60, bitsPerComponent: 8, bytesPerRow: 0,
                                              space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        context.setFillColor(CGColor(red: 0.8, green: 0, blue: 0, alpha: 1))
        context.fillEllipse(in: CGRect(x: 0, y: 0, width: 60, height: 60))
        return try XCTUnwrap(context.makeImage())
    }

    private func attach(_ data: Data, named name: String) {
        let attachment = XCTAttachment(data: data, uniformTypeIdentifier: "com.adobe.pdf")
        attachment.name = name
        attachment.lifetime = .keepAlways
        add(attachment)
    }

    // MARK: Reading the files

    private func page(_ index: Int, of file: PDFStructure) throws -> PDFRawDictionary {
        try XCTUnwrap(file.dictionary(of: try XCTUnwrap(file.pages())[index]))
    }

    private func dictionaries(_ value: Data?, in file: PDFStructure) -> [PDFRawDictionary] {
        file.resolved(value).flatMap(PDFScanner.elements)?.compactMap { file.resolved($0).flatMap(PDFRawDictionary.init) } ?? []
    }

    private func text(_ key: String, of dictionary: PDFRawDictionary) -> String? { dictionary.string(key).map(AppendedSave.decoded) }

    /// The private entries of an annotation in a file.
    private func privateKeys(of annotation: PDFRawDictionary) -> [String] { annotation.entries.map(\.key).filter { $0.hasPrefix("Karuwaza") } }

    /// The value a drawing read from an annotation would be written with again.
    private func valueRead(from annotation: PDFAnnotation) -> String? {
        let drawing: (any FillInDrawing)? = FillInStamp.drawing(of: annotation) ?? FillInStamp.stickyNote(of: annotation) ?? InsertionMark(of: annotation)
        return drawing?.markerValue
    }

    private func document() throws -> String {
        let url = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().appendingPathComponent("docs/file-format.md")
        return try String(contentsOf: url, encoding: .utf8)
    }

    // MARK: Tests

    func testAnnotationsAreWrittenAsTheDocumentSays() throws {
        let (model, undoManager, file) = try Fixtures.open(Self.contents)
        model.documentMode = .editing
        let pages = [try XCTUnwrap(file.pdf.page(at: 0)), try XCTUnwrap(file.pdf.page(at: 1))]
        let samples = [try uprightSamples(on: pages[0]), turnedSamples(on: pages[1])]
        for (page, samples) in zip(pages, samples) {
            for sample in samples { try place(sample, on: page, model, undoManager) }
        }
        let struck = ViewerModel.markup(.replaceText, covering: CGRect(x: 60, y: 345, width: 60, height: 12), turn: 0, color: .systemRed)
        InsertionMark.setReplacement("9C5B94B1", ofStruck: struck)
        add(struck, to: pages[0], model, undoManager)
        let image = try picture()
        for (picture, x) in [(FillInPicture.signature(image), 250.0), (FillInPicture(kind: .seal, image: image, largestSize: CGSize(width: 50, height: 50)), 340.0)] {
            var placed: PDFAnnotation?
            Fixtures.asOneStep(undoManager) { placed = model.placePicture(picture, on: pages[0], centeredAt: CGPoint(x: x, y: 100)) }
            placed?.userName = Self.author
        }

        let data = try file.savedData(keepingFile: true)
        XCTAssertTrue(data.starts(with: Self.contents))
        attach(data, named: "Annotations.pdf")
        let written = try XCTUnwrap(PDFStructure(data)), reread = try XCTUnwrap(PDFDocument(data: data))
        let pictures = [(key: "KaruwazaSignature", subtype: "Stamp", value: "Handwritten"), (key: "KaruwazaSeal", subtype: "Stamp", value: "Impression")]
        let others = [[(key: "KaruwazaProofreading", subtype: "StrikeOut", value: "struck 9C5B94B1")] + pictures, []]
        let description = try document()
        for index in pages.indices {
            let annotations = dictionaries(try page(index, of: written)["Annots"], in: written)
            XCTAssertEqual(annotations.count, samples[index].count + others[index].count)
            let all = samples[index].map { (key: $0.key, subtype: $0.subtype, value: $0.value) } + others[index]
            for (expected, annotation) in zip(all, annotations) {
                XCTAssertEqual(annotation.name("Subtype"), expected.subtype, expected.value)
                XCTAssertEqual(privateKeys(of: annotation), [expected.key], expected.value)
                XCTAssertEqual(text(expected.key, of: annotation), expected.value)
                // PDFKit does not write the author of a Caret.
                XCTAssertEqual(text("T", of: annotation), expected.subtype == "Caret" ? nil : Self.author, expected.value)
                let looks = written.resolved(annotation["AP"]).flatMap(PDFRawDictionary.init)
                XCTAssertNotNil(looks?.reference("N").flatMap(written.object)?.stream, "\(expected.value) brings its look")
                XCTAssertTrue(description.contains("`\(expected.key)`"), expected.key)
            }
            let annotationsRead = try XCTUnwrap(reread.page(at: index)).annotations
            for (sample, (annotation, read)) in zip(samples[index], zip(annotations, annotationsRead)) {
                if let contents = sample.contents { XCTAssertEqual(text("Contents", of: annotation) ?? "", contents, sample.value) }
                XCTAssertEqual(valueRead(from: read), sample.value)
            }
        }
        let callout = try XCTUnwrap(dictionaries(try page(0, of: written)["Annots"], in: written).first { $0["KaruwazaCallout"] != nil })
        XCTAssertEqual(callout.name("IT"), "FreeTextCallout")
        XCTAssertNotNil(callout["CL"])
        XCTAssertNotNil(callout["RD"])
        XCTAssertEqual(reread.page(at: 0)?.annotations.compactMap(FillInPicture.Kind.init), [.signature, .seal])
    }

    /// The examples and the words in the document are the ones the app writes.
    func testTheDocumentHasEveryWord() throws {
        let description = try document()
        let page = try XCTUnwrap(Fixtures.document(pages: [{ _ in }]).page(at: 0))
        let examples = ["Check 0 Horizontal", "StrikeLine 90 Rising", "0 山田 花子", "0 8 right withoutHyphens 123-4567", "0 Yellow", "90 Blue",
                        "arrow 3F2504E0 0 Green Stripes", "tab 3F2504E0 0 Green Stripes", "0 Yellow 0.0 0.0 40.0 60.0 140.0 56.0",
                        "insertion 0", "replacement 9C5B94B1 0", "struck 9C5B94B1", "Handwritten", "Impression"]
        let marks = FillMark.allCases.map { String(mark($0, on: page).markerValue.prefix { $0 != " " }) }
        let words = marks + ["Horizontal", "Vertical", "Rising", "Falling", "left", "right", "withHyphens", "withoutHyphens"]
            + ArrowStickyNote.Pattern.allCases.map(\.rawValue)
            + ["rectangle", "roundedRectangle", "star", "line", "ellipse", "polygon", "text", "areaText"]
        for word in examples + words { XCTAssertTrue(description.contains("`\(word)`"), word) }
        for color in StickyNoteColor.allCases {
            let (red, green, blue) = color.components
            let numbers = [red, green, blue].map { $0 == 1 ? "1" : String(format: "%.2f", $0) }.joined(separator: " | ")
            XCTAssertTrue(description.contains("| `\(color.rawValue)` | \(numbers) |"), color.rawValue)
        }
        XCTAssertTrue(description.contains(Self.star))
    }

    func testPageObjectsAreWrittenAsTheDocumentSays() throws {
        let star = try JSONDecoder().decode(PageObject.self, from: Data(Self.star.utf8))
        XCTAssertEqual(star.kind, .star)
        XCTAssertEqual(star.fill, PageObjectColor(red: 1, green: 0.5, blue: 0))
        // The document has every entry.
        let again = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(star.markerValue.utf8)) as? NSDictionary)
        XCTAssertEqual(again, try XCTUnwrap(JSONSerialization.jsonObject(with: Data(Self.star.utf8)) as? NSDictionary))

        let (model, undoManager, file) = try Fixtures.open(Self.contents)
        model.documentMode = .editing
        let firstPage = try XCTUnwrap(file.pdf.page(at: 0))
        var line = PageObject(kind: .line)
        (line.stroke, line.strokeWidth, line.isFalling) = (.black, 3, true)
        var vertical = PageObject(kind: .text)
        (vertical.text, vertical.fontSize, vertical.isVertical) = ("縦書き\n二行目", 18, true)
        let objects = [(star, CGRect(x: 40, y: 400, width: 120, height: 120)), (line, CGRect(x: 40, y: 300, width: 150, height: 60)),
                       (vertical, CGRect(origin: CGPoint(x: 250, y: 400), size: vertical.textSize))]
        for (object, bounds) in objects {
            let (annotation, holder) = try XCTUnwrap(object.stamp(bounds: bounds, color: .black))
            model.document.keepAlive(holder)
            add(annotation, to: firstPage, model, undoManager)
        }
        let data = try file.savedData(keepingFile: true)
        XCTAssertTrue(data.starts(with: Self.contents))
        attach(data, named: "Page Objects.pdf")

        let written = try XCTUnwrap(PDFStructure(data)), dictionary = try page(0, of: written)
        XCTAssertTrue(dictionaries(dictionary["Annots"], in: written).isEmpty)
        let piece = try XCTUnwrap(written.resolved(dictionary["PieceInfo"]).flatMap(PDFRawDictionary.init)?.dictionary("KaruwazaPDF"))
        XCTAssertNotNil(piece["LastModified"])
        let kept = try XCTUnwrap(piece.dictionary("Private"))
        let before = try XCTUnwrap(kept.reference("Before")), after = try XCTUnwrap(kept.reference("After"))
        let content = try XCTUnwrap(dictionary["Contents"].flatMap(PDFScanner.elements)).map(PDFStructure.Reference.init)
        XCTAssertEqual(content.first, before)
        XCTAssertEqual(content.last, after)
        XCTAssertEqual(written.object(before)?.stream.map { String(decoding: $0, as: UTF8.self) }, "q\n")
        let drawing = try XCTUnwrap(written.object(after)?.stream.map { String(decoding: $0, as: UTF8.self) })
        XCTAssertTrue(drawing.hasPrefix("Q\n"))

        let stamps = dictionaries(kept["Objects"], in: written)
        let forms = try XCTUnwrap(written.resolved(dictionary["Resources"]).flatMap(PDFRawDictionary.init)?["XObject"])
        let drawn = try XCTUnwrap(written.resolved(forms).flatMap(PDFRawDictionary.init))
        XCTAssertEqual(stamps.count, objects.count)
        for (number, (stamp, (object, _))) in zip(stamps, objects).enumerated() {
            XCTAssertEqual(stamp.name("Subtype"), "Stamp")
            let value = try XCTUnwrap(text("KaruwazaObject", of: stamp))
            XCTAssertEqual(try JSONDecoder().decode(PageObject.self, from: Data(value.utf8)), object)
            let look = try XCTUnwrap(written.resolved(stamp["AP"]).flatMap(PDFRawDictionary.init)?.reference("N"))
            XCTAssertEqual(drawn.reference("KaruwazaObject\(number + 1)"), look)
            XCTAssertTrue(drawing.contains(" cm /KaruwazaObject\(number + 1) Do Q\n"))
        }
        let (_, _, reopened) = try Fixtures.open(data)
        XCTAssertEqual(reopened.pdf.page(at: 0)?.annotations.compactMap(PageObject.init), objects.map(\.0))

        // Another app adds to the page's content: the objects are part of it from then on.
        var rewritten = AppendedSave(to: written)
        let stream = rewritten.newReference()
        XCTAssertTrue(rewritten.set(stream, to: PDFRawDictionary().written, stream: Data("0 0 10 10 re f\n".utf8)))
        var changed = dictionary
        changed.set("Contents", to: Data("[".utf8) + Data(content.compactMap { $0?.written }.joined(separator: Data(" ".utf8))) + Data(" ".utf8) + stream.written + Data("]".utf8))
        XCTAssertTrue(rewritten.set(try XCTUnwrap(written.pages())[0], to: changed.written))
        let (_, _, foreign) = try Fixtures.open(try XCTUnwrap(rewritten.data()))
        XCTAssertEqual(foreign.pdf.pageCount, 2)
        XCTAssertTrue(try XCTUnwrap(foreign.pdf.page(at: 0)).annotations.isEmpty)
    }

    /// The name of an annotation is an entry of its own, and that of an object is in its description.
    func testNamesAreWrittenAsTheDocumentSays() throws {
        let name = "Seal of the company", description = try document()
        XCTAssertTrue(description.contains("`\(name)`") && description.contains("`KaruwazaName`") && description.contains("| `name` |"))
        let (model, undoManager, file) = try Fixtures.open(Self.contents)
        model.documentMode = .editing
        let firstPage = try XCTUnwrap(file.pdf.page(at: 0))
        try place(.init(mark(.check, on: firstPage), CGRect(x: 200, y: 200, width: 16, height: 16), key: "KaruwazaMark", value: "Check 0 Horizontal"),
                  on: firstPage, model, undoManager)
        let star = try JSONDecoder().decode(PageObject.self, from: Data(Self.star.utf8))
        let (object, holder) = try XCTUnwrap(star.stamp(bounds: CGRect(x: 40, y: 40, width: 60, height: 60), color: .black))
        model.document.keepAlive(holder)
        add(object, to: firstPage, model, undoManager)
        for annotation in firstPage.annotations {
            Fixtures.asOneStep(undoManager) { model.apply(.setName(annotation, name), actionName: "Rename") }
        }
        let written = try XCTUnwrap(PDFStructure(try file.savedData(keepingFile: true))), dictionary = try page(0, of: written)
        let annotation = try XCTUnwrap(dictionaries(dictionary["Annots"], in: written).first)
        XCTAssertEqual(Set(privateKeys(of: annotation)), ["KaruwazaMark", "KaruwazaName"])
        XCTAssertEqual(text("KaruwazaName", of: annotation), name)
        let kept = written.resolved(dictionary["PieceInfo"]).flatMap(PDFRawDictionary.init)?.dictionary("KaruwazaPDF")?.dictionary("Private")
        let stamp = try XCTUnwrap(dictionaries(kept?["Objects"], in: written).first)
        XCTAssertEqual(privateKeys(of: stamp), ["KaruwazaObject"])
        let value = try XCTUnwrap(text("KaruwazaObject", of: stamp))
        XCTAssertEqual(try JSONDecoder().decode(PageObject.self, from: Data(value.utf8)).name, name)
    }

    /// Values of a later version: nothing is guessed from them, and they stay when something else is changed.
    func testValuesThatCannotBeReadAreKept() throws {
        let values = [("Stamp", "KaruwazaMark", "Heart 0 Horizontal"), ("Stamp", "KaruwazaMark", "Check 0 Horizontal Thick"),
                      ("FreeText", "KaruwazaPaperStickyNote", "0 Teal"), ("FreeText", "KaruwazaArrowStickyNote", "arrow 3F2504E0 0 Green"),
                      ("FreeText", "KaruwazaCallout", "0 Yellow 1 2 3"), ("Caret", "KaruwazaProofreading", "move 0")]
        let annotations = values.enumerated().map { index, value in
            "<< /Type /Annot /Subtype /\(value.0) /Rect [20 \(20 + index * 30) 60 \(40 + index * 30)] /\(value.1) (\(value.2)) >>"
        }
        let contents = Fixtures.handWrittenPDF(objects: [
            "<< /Type /Catalog /Pages 2 0 R >>", "<< /Type /Pages /Kids [3 0 R] /Count 1 >>",
            "<< /Type /Page /Parent 2 0 R /MediaBox [0 0 400 600] /Annots [\(values.indices.map { "\($0 + 4) 0 R" }.joined(separator: " "))] >>",
        ] + annotations)
        let (model, undoManager, file) = try Fixtures.open(contents)
        model.documentMode = .editing
        let firstPage = try XCTUnwrap(file.pdf.page(at: 0))
        XCTAssertEqual(firstPage.annotations.count, values.count)
        for annotation in firstPage.annotations { XCTAssertNil(valueRead(from: annotation)) }

        try place(.init(mark(.check, on: firstPage), CGRect(x: 200, y: 200, width: 16, height: 16), key: "KaruwazaMark", value: "Check 0 Horizontal"),
                  on: firstPage, model, undoManager)
        let data = try file.savedData(keepingFile: true)
        XCTAssertTrue(data.starts(with: contents))
        let written = try XCTUnwrap(PDFStructure(data)), kept = dictionaries(try page(0, of: written)["Annots"], in: written)
        XCTAssertEqual(kept.count, values.count + 1)
        for (value, annotation) in zip(values, kept) { XCTAssertEqual(text(value.1, of: annotation), value.2) }
    }

    /// An object of an unknown kind is part of the page again in the saved file, with its entry as it was.
    func testAnObjectThatCannotBeReadIsKept() throws {
        let value = Self.star.replacingOccurrences(of: #""star""#, with: #""spiral""#)
        let contents = Fixtures.handWrittenPDF(objects: [
            "<< /Type /Catalog /Pages 2 0 R >>", "<< /Type /Pages /Kids [3 0 R] /Count 1 >>",
            """
            << /Type /Page /Parent 2 0 R /MediaBox [0 0 400 600] /Contents [4 0 R 5 0 R] /Resources << /XObject << /KaruwazaObject1 7 0 R >> >>
            /PieceInfo << /KaruwazaPDF << /LastModified (D:20270101000000Z) /Private << /Before 4 0 R /After 5 0 R /Objects [6 0 R] >> >> >> >>
            """,
            "<< /Length 2 >>\nstream\nq\n\nendstream",
            "<< /Length 44 >>\nstream\nQ\nq 1 0 0 1 100 100 cm /KaruwazaObject1 Do Q\n\nendstream",
            "<< /Type /Annot /Subtype /Stamp /Rect [100 100 140 140] /AP << /N 7 0 R >> /KaruwazaObject (\(value)) >>",
            "<< /Type /XObject /Subtype /Form /BBox [0 0 40 40] /Length 24 >>\nstream\n1 0 0 rg 0 0 40 40 re f \nendstream",
        ])
        let (model, undoManager, file) = try Fixtures.open(contents)
        model.documentMode = .editing
        let firstPage = try XCTUnwrap(file.pdf.page(at: 0))
        let object = try XCTUnwrap(firstPage.annotations.first)
        XCTAssertTrue(object.isPageObject)
        XCTAssertNil(PageObject(of: object))
        try place(.init(mark(.check, on: firstPage), CGRect(x: 200, y: 200, width: 16, height: 16), key: "KaruwazaMark", value: "Check 0 Horizontal"),
                  on: firstPage, model, undoManager)
        let data = try file.savedData(keepingFile: true)
        let written = try XCTUnwrap(PDFStructure(data)), dictionary = try page(0, of: written)
        XCTAssertEqual(dictionaries(dictionary["Annots"], in: written).count, 1)
        let kept = written.resolved(dictionary["PieceInfo"]).flatMap(PDFRawDictionary.init)?.dictionary("KaruwazaPDF")?.dictionary("Private")
        XCTAssertEqual(dictionaries(kept?["Objects"], in: written).compactMap { text("KaruwazaObject", of: $0) }, [value])
        let color = try XCTUnwrap(try Fixtures.color(of: try XCTUnwrap(PDFDocument(data: data)?.page(at: 0)), at: CGPoint(x: 120, y: 120)).usingColorSpace(.sRGB))
        XCTAssertGreaterThan(color.redComponent, 0.8)
        XCTAssertLessThan(color.greenComponent, 0.3)
    }
}
