import PDFKit
import XCTest
@testable import KaruwazaPDF

/// The looks of what is drawn with Core Graphics are taken out of the PDF Quartz writes. In a saved file they look as
/// they do on the page before, have the text and fonts PDFKit would write, and can be drawn again from their entries.
@MainActor
final class QuartzLookTests: XCTestCase {
    private struct Sample {
        let name: String
        let bounds: CGRect
        let color: PlatformColor
        /// The annotation, as the app makes it.
        let make: @MainActor () -> (annotation: PDFAnnotation, holder: PDFDocument)?
        /// What it shows, drawn into its bounds.
        let draw: (CGContext, CGRect) -> Void
        var subtype = PDFAnnotationSubtype.stamp
        var contents: String?
    }

    /// Has PDFKit write the drawing itself, as the app did before it took the looks from Quartz.
    private final class DrawnByPDFKit: PDFAnnotation {
        var drawing: ((CGContext, CGRect) -> Void)?
        override func draw(with box: PDFDisplayBox, in context: CGContext) { drawing?(context, bounds) }
    }

    /// A page with something under the annotations, so that it shows what they let through.
    private static func page(box: String, rotation: Int, version: String = "1.7") -> Data {
        let content = "0 g 100 0 20 1000 re f 1 1 0 rg 220 0 40 1000 re f"
        var contents = Fixtures.handWrittenPDF(objects: [
            "<< /Type /Catalog /Pages 2 0 R >>", "<< /Type /Pages /Kids [3 0 R] /Count 1 >>",
            "<< /Type /Page /Parent 2 0 R /MediaBox [\(box)] /Rotate \(rotation) /Contents 4 0 R >>",
            "<< /Length \(content.utf8.count) >>\nstream\n\(content)\nendstream",
        ])
        contents.replaceSubrange(5..<8, with: Data(version.utf8))
        return contents
    }

    private static let pages = [("upright", "0 0 400 600", 0, "1.7"), ("version 1.3", "0 0 400 600", 0, "1.3"), ("turned", "0 0 400 600", 270, "1.7"),
                                ("turned over", "0 0 400 600", 180, "1.7"), ("shifted", "100 200 500 800", 0, "1.7"),
                                ("turned and shifted", "-50 20 350 620", 90, "1.7")]

    /// A picture that lets the page show through at its edge, and is not the same whichever way it is turned.
    private func picture() throws -> CGImage {
        let context = try XCTUnwrap(CGContext(data: nil, width: 90, height: 60, bitsPerComponent: 8, bytesPerRow: 0,
                                              space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        context.setFillColor(CGColor(srgbRed: 0.8, green: 0, blue: 0, alpha: 0.5))
        context.fillEllipse(in: CGRect(x: 0, y: 0, width: 90, height: 60))
        context.setFillColor(CGColor(srgbRed: 0, green: 0, blue: 0.8, alpha: 1))
        context.fill(CGRect(x: 20, y: 10, width: 20, height: 15))
        return try XCTUnwrap(context.makeImage())
    }

    /// One of everything that is drawn with Core Graphics, page objects first as they lie under the others.
    private func samples(on page: PDFPage) throws -> [Sample] {
        let corner = page.bounds(for: .mediaBox).origin, turn = page.rotation.withinFullTurn, isOnItsSide = turn % 180 != 0
        var result: [Sample] = []
        var place = CGPoint(x: 10, y: 10), rowHeight: CGFloat = 0
        /// The next free place for a size as it is shown.
        func area(_ width: CGFloat, _ height: CGFloat) -> CGRect {
            let size = isOnItsSide ? CGSize(width: height, height: width) : CGSize(width: width, height: height)
            if place.x + size.width > 390 { place = CGPoint(x: 10, y: place.y + rowHeight + 6); rowHeight = 0 }
            defer { place.x += size.width + 6; rowHeight = max(rowHeight, size.height) }
            return CGRect(origin: CGPoint(x: corner.x + place.x, y: corner.y + place.y), size: size)
        }
        func add(_ name: String, _ drawing: any FillInDrawing, _ bounds: CGRect, _ color: PlatformColor = .systemRed) {
            let color = (drawing as? any StickyNoteDrawing)?.annotationColor ?? color
            result.append(.init(name: name, bounds: bounds, color: color, make: { drawing.stamp(bounds: bounds, color: color) },
                                draw: { drawing.draw(in: $1, color: color.cgColor, context: $0) },
                                subtype: type(of: drawing).subtype, contents: drawing.contents))
        }
        func object(_ kind: PageObject.Kind, _ width: CGFloat, _ height: CGFloat, _ set: (inout PageObject) -> Void) {
            var object = PageObject(kind: kind)
            (object.fill, object.stroke, object.strokeWidth, object.rotation) = (.init(red: 1, green: 0.5, blue: 0), .black, 2, turn)
            if kind == .text || kind == .areaText { object.stroke = nil }
            set(&object)
            add(object.isVertical ? "vertical text" : "\(kind)", object, area(width, height), .black)
        }
        object(.rectangle, 40, 30) { _ in }
        object(.roundedRectangle, 40, 30) { $0.fill = nil }
        object(.star, 40, 40) { $0.sides = 5 }
        object(.line, 40, 30) { $0.isFalling = true }
        object(.ellipse, 40, 30) { $0.stroke = nil }
        object(.polygon, 40, 40) { $0.sides = 6 }
        object(.text, 90, 24) { ($0.text, $0.fontSize) = ("Object 図形", 14) }
        object(.text, 40, 70) { ($0.text, $0.fontSize, $0.isVertical) = ("縦書き\n二行", 16, true) }
        object(.areaText, 80, 50) { ($0.text, $0.fontSize) = ("Area text 折り返す文", 12) }

        for mark in FillMark.allCases {
            add("\(mark)", FillMark.Drawing(mark: mark, on: page, from: .zero, to: CGPoint(x: 50, y: 20)), area(30, 30), .systemBlue)
        }
        add("one line", try XCTUnwrap(OneLineText("山田 Hanako", rotation: turn)), area(120, 24), .black)
        add("boxes", try XCTUnwrap(TextInBoxes("123-4567", boxCount: 8, alignment: .right, leavesOutHyphens: true, rotation: turn)), area(120, 24))
        add("paper", PaperStickyNote(text: "付箋 note", stickyNoteColor: .yellow, rotation: turn), area(90, 90))
        add("film", FilmStickyNote(text: "Film フィルム", stickyNoteColor: .blue, rotation: turn), area(125, 28))
        for pattern in ArrowStickyNote.Pattern.allCases {
            let look = ArrowStickyNote.Look(stickyNoteColor: .green, pattern: pattern)
            add("arrow \(pattern)", ArrowStickyNote(part: .arrow, pair: "3F2504E0", rotation: turn, look: look), area(23, 11))
        }
        let calloutArea = area(140, 110), sheet = CGRect(origin: calloutArea.origin, size: CGSize(width: calloutArea.width * 0.8, height: calloutArea.height * 0.6))
        let (callout, calloutBounds) = Callout.make(text: "吹き出し callout", stickyNoteColor: .pink, rotation: turn,
                                                    tip: CGPoint(x: calloutArea.maxX, y: calloutArea.maxY), sheet: sheet)
        add("callout", callout, calloutBounds)
        add("insertion", InsertionMark(text: "挿入", turn: turn), area(9, 8))

        let image = try picture()
        for (name, kind, showsPrint) in [("signature", FillInPicture.Kind.signature, false), ("seal", .seal, true)] {
            let bounds = area(60, 40)
            result.append(.init(name: name, bounds: bounds, color: .black, make: {
                FillInPicture.stamp(image, kind: kind, showsPrint: showsPrint, size: bounds.size).map {
                    $0.annotation.bounds = bounds
                    return $0
                }
            }, draw: { FillInPicture.draw(image, showsPrint: showsPrint, in: $1, context: $0) }))
        }
        return result
    }

    private func place(_ samples: [Sample], on page: PDFPage, _ model: ViewerModel, _ undoManager: UndoManager) throws -> [PDFAnnotation] {
        try samples.map { sample in
            let (annotation, holder) = try XCTUnwrap(sample.make(), sample.name)
            model.document.keepAlive(holder)
            annotation.userName = "Sample"
            Fixtures.asOneStep(undoManager) { model.apply(.add([PlacedAnnotation(annotation: annotation, page: page)]), actionName: "Add") }
            return annotation
        }
    }

    /// The file with the samples drawn and written by PDFKit alone.
    private func writtenByPDFKit(_ samples: [Sample], on contents: Data) throws -> Data {
        let document = try XCTUnwrap(PDFDocument(data: contents)), page = try XCTUnwrap(document.page(at: 0))
        for sample in samples {
            // On a turned page PDFKit asks for the drawing in another space, so each is written on a page of its own.
            let blank = Fixtures.document(pages: [{ _ in }], mediaBox: CGRect(origin: .zero, size: sample.bounds.size))
            let original = DrawnByPDFKit(bounds: CGRect(origin: .zero, size: sample.bounds.size), forType: sample.subtype, withProperties: nil)
            original.drawing = sample.draw
            original.contents = sample.contents
            try XCTUnwrap(blank.page(at: 0)).addAnnotation(original)
            let holder = try XCTUnwrap(PDFDocument(data: try XCTUnwrap(blank.dataRepresentation())))
            let annotation = try XCTUnwrap(holder.page(at: 0)?.annotations.first)
            holder.page(at: 0)?.removeAnnotation(annotation)
            document.keepAlive(holder)
            annotation.bounds = sample.bounds
            page.addAnnotation(annotation)
        }
        return try XCTUnwrap(document.writtenAnew())
    }

    private func page(of data: Data) throws -> PDFPage {
        let document = try XCTUnwrap(PDFDocument(data: data))
        addTeardownBlock { withExtendedLifetime(document) {} }
        return try XCTUnwrap(document.page(at: 0))
    }

    /// A font embedded with the letters it is used for.
    private struct Font {
        let tag: String
        let name: String
        let encoding: String?
        let hasToUnicode: Bool
        let program: Data

        /// Whether both show the same and let the same be copied.
        func isAlike(_ other: Font) -> Bool {
            (name, encoding, hasToUnicode) == (other.name, other.encoding, other.hasToUnicode) && program == other.program
        }
    }

    /// A look in a file: what it draws, and the fonts it does that with.
    private struct Look {
        let annotation: PDFRawDictionary
        let form: PDFRawDictionary
        let operators: String
        let fonts: [Font]
        let reference: PDFStructure.Reference

        /// What is written, by the numbers of the letters in their fonts.
        var letters: [Substring] { operators.matches(of: /<([0-9a-f]+)>/).map(\.output.1) }
    }

    private func dictionary(_ value: Data?, in file: PDFStructure) -> PDFRawDictionary? { file.resolved(value).flatMap(PDFRawDictionary.init) }

    private func look(of annotation: PDFRawDictionary, in file: PDFStructure) throws -> Look {
        let reference = try XCTUnwrap(dictionary(annotation["AP"], in: file)?.reference("N"))
        let object = try XCTUnwrap(file.object(reference)), form = try XCTUnwrap(PDFRawDictionary(object.value))
        let content = try XCTUnwrap(object.stream), decoded = form["Filter"] == nil ? content : try XCTUnwrap(Flate.decompress(content))
        let resources = dictionary(form["Resources"], in: file)
        let fonts = try (dictionary(resources?["Font"], in: file)?.entries ?? []).map { _, _, value in
            let font = try XCTUnwrap(dictionary(value, in: file))
            let descendant = try XCTUnwrap(file.resolved(font["DescendantFonts"]).flatMap(PDFScanner.elements)?.first)
            let descriptor = try XCTUnwrap(dictionary(dictionary(descendant, in: file)?["FontDescriptor"], in: file))
            let program = try XCTUnwrap((descriptor.reference("FontFile3") ?? descriptor.reference("FontFile2")).flatMap(file.object)?.stream)
            let name = try XCTUnwrap(font.name("BaseFont"))
            XCTAssertEqual(descriptor.name("FontName"), name)
            XCTAssertEqual(dictionary(descendant, in: file)?.name("BaseFont"), name)
            let parts = name.split(separator: "+")
            XCTAssertEqual(parts.first?.count, 6, name)
            return Font(tag: String(parts[0]), name: String(parts[1]), encoding: font.name("Encoding"), hasToUnicode: font["ToUnicode"] != nil, program: program)
        }
        // Lines are broken anywhere. PDFKit cuts each part off at the bounds, which the box of the look does by itself.
        let words = String(decoding: decoded, as: UTF8.self).split(whereSeparator: \.isWhitespace).joined(separator: " ")
        let cut = try NSRegularExpression(pattern: #"(?<= )0 0 [0-9.]+ [0-9.]+ re W n "#)
        var operators = cut.stringByReplacingMatches(in: words, range: NSRange(words.startIndex..., in: words), withTemplate: "")
        // PDFKit counts the resources of all looks together.
        for kind in ["Cs", "C", "Gs", "Im"] {
            let names = operators.split(separator: " ").filter { $0.hasPrefix("/\(kind)") && Int($0.dropFirst(kind.count + 1)) != nil }.map(String.init)
            var known: [String: String] = [:]
            for name in names where known[name] == nil { known[name] = "/\(kind)#\(known.count + 1)" }
            operators = operators.split(separator: " ").map { known[String($0)] ?? String($0) }.joined(separator: " ")
        }
        return Look(annotation: annotation, form: form, operators: operators, fonts: fonts, reference: reference)
    }

    /// The looks on the first page of a file, those of page objects first.
    private func looks(in data: Data, password: String = "") throws -> [Look] {
        let file = try XCTUnwrap(PDFStructure(data, password: password)), page = try XCTUnwrap(file.pages()?.first.flatMap(file.dictionary))
        let kept = dictionary(dictionary(dictionary(page["PieceInfo"], in: file)?["KaruwazaPDF"], in: file)?["Private"], in: file)
        return try [kept?["Objects"], page["Annots"]].flatMap { file.resolved($0).flatMap(PDFScanner.elements) ?? [] }
            .compactMap { dictionary($0, in: file) }.filter { $0["AP"] != nil }.map { try look(of: $0, in: file) }
    }

    private func attach(_ data: Data, named name: String) {
        let attachment = XCTAttachment(data: data, uniformTypeIdentifier: "com.adobe.pdf")
        (attachment.name, attachment.lifetime) = (name, .keepAlways)
        add(attachment)
    }

    func testLooksAreThoseOnThePageAndThoseOfPDFKit() throws {
        for (name, box, rotation, version) in Self.pages {
            let contents = Self.page(box: box, rotation: rotation, version: version)
            let (model, undoManager, file) = try Fixtures.open(contents)
            model.documentMode = .editing
            let firstPage = try XCTUnwrap(file.pdf.page(at: 0)), samples = try samples(on: firstPage)
            let annotations = try place(samples, on: firstPage, model, undoManager)
            let data = try file.savedData(keepingFile: false)
            XCTAssertTrue(data.starts(with: contents), name)
            attach(data, named: "Drawings, \(name).pdf")

            let old = try writtenByPDFKit(samples, on: contents), reread = try page(of: data), oldPage = try page(of: old)
            try assertAlike(reread, firstPage, annotations, "\(name), as before saving")
            try assertAlike(reread, oldPage, annotations, "\(name), as PDFKit writes it")

            let written = try looks(in: data), before = try looks(in: old)
            XCTAssertEqual(written.count, samples.count, name)
            XCTAssertEqual(before.count, samples.count, name)
            for (sample, (now, before)) in zip(samples, zip(written, before)) {
                XCTAssertEqual(now.letters, before.letters, "\(name), \(sample.name)")
                // PDFKit wrote vertical letters one by one, and left out what of a pattern is cut off.
                if !["vertical text", "arrow dots", "arrow grid", "arrow stripes"].contains(sample.name) {
                    XCTAssertEqual(now.operators, before.operators, "\(name), \(sample.name)")
                }
                XCTAssertTrue(now.fonts.count == before.fonts.count && zip(now.fonts, before.fonts).allSatisfy { $0.isAlike($1) }, "\(name), \(sample.name)")
                XCTAssertEqual(now.annotation.dictionary("AP")?.entries.map(\.key), ["N"], "\(name), \(sample.name)")
                XCTAssertNil(now.form["Matrix"], "\(name), \(sample.name)")
            }
            XCTAssertEqual(written.count { !$0.fonts.isEmpty }, 8, name)
            // Fonts with other letters are not taken for the same one.
            let programs = Dictionary(grouping: written.flatMap(\.fonts), by: \.tag)
            XCTAssertGreaterThan(programs.count, 5, name)
            XCTAssertTrue(programs.values.allSatisfy { Set($0.map(\.program)).count == 1 }, name)

            // Looks with transparency are shown in a file of any version, so they leave it as it is (PDFVersion.swift).
            let structure = try XCTUnwrap(PDFStructure(data)), root = try XCTUnwrap(structure.trailer.reference("Root"))
            XCTAssertNil(structure.dictionary(of: root)?["Version"], name)
        }
    }

    /// What a page object says is part of the page's text, to be found and copied.
    func testTheTextOfPageObjectsCanBeFound() throws {
        let contents = Self.page(box: "0 0 400 600", rotation: 0)
        let (model, undoManager, file) = try Fixtures.open(contents)
        model.documentMode = .editing
        let firstPage = try XCTUnwrap(file.pdf.page(at: 0)), objects = Array(try samples(on: firstPage).prefix(9))
        _ = try place(objects, on: firstPage, model, undoManager)
        // As the file was written before: the looks PDFKit writes, drawn into the page.
        let old = try XCTUnwrap(PDFStructure(try writtenByPDFKit(objects, on: contents)))
        var save = AppendedSave(to: old)
        for reference in try XCTUnwrap(old.resolved(old.dictionary(of: try XCTUnwrap(old.pages()?.first))?["Annots"]).flatMap(PDFScanner.elements)).compactMap(PDFStructure.Reference.init) {
            var annotation = try XCTUnwrap(old.dictionary(of: reference))
            annotation.set("KaruwazaObject", to: Data("({})".utf8))
            XCTAssertTrue(save.set(reference, to: annotation.written))
        }
        let drawnBefore = PageObjectFile.drawnIntoPages(try XCTUnwrap(save.data()))
        let text = try XCTUnwrap(try page(of: try file.savedData(keepingFile: false)).string)
        for words in ["Object 図形", "Area text"] { XCTAssertTrue(text.contains(words), text) }
        for letter in "縦書き二行" { XCTAssertTrue(text.contains(letter), text) }
        XCTAssertEqual(text, try page(of: drawnBefore).string)
    }

    /// Many marks need the same color space and the same letters, which are in the file once.
    func testLooksShareWhatTheyHaveInCommon() throws {
        let contents = Self.page(box: "0 0 400 600", rotation: 0)
        func saved(_ count: Int) throws -> Data {
            let (model, undoManager, file) = try Fixtures.open(contents)
            model.documentMode = .reviewing
            let firstPage = try XCTUnwrap(file.pdf.page(at: 0))
            for index in 0..<count {
                let note = PaperStickyNote(text: "同じ文", stickyNoteColor: .yellow, rotation: 0)
                let (annotation, holder) = try XCTUnwrap(note.stamp(bounds: CGRect(x: 10 + index * 15, y: 10, width: 90, height: 90), color: note.annotationColor))
                model.document.keepAlive(holder)
                Fixtures.asOneStep(undoManager) { model.apply(.add([PlacedAnnotation(annotation: annotation, page: firstPage)]), actionName: "Add") }
            }
            return try file.savedData(keepingFile: false)
        }
        func count(_ word: String, in data: Data) -> Int { String(decoding: data, as: UTF8.self).components(separatedBy: word).count - 1 }
        let one = try saved(1), many = try saved(20)
        XCTAssertEqual(try looks(in: many).count, 20)
        for word in ["/Alternate", "/CIDFontType0C", "/FontDescriptor "] {
            XCTAssertGreaterThan(count(word, in: one), 0, word)
            XCTAssertEqual(count(word, in: many), count(word, in: one), word)
        }
        XCTAssertLessThan(many.count - one.count, 20 * 1500)
    }

    /// Read from the file again, each is drawn anew from its own entry, and the others keep their looks.
    func testLooksAreDrawnAnewFromTheFile() throws {
        for (name, box, rotation, _) in Self.pages.suffix(1) {
            let (model, undoManager, file) = try Fixtures.open(Self.page(box: box, rotation: rotation))
            model.documentMode = .editing
            let samples = try samples(on: try XCTUnwrap(file.pdf.page(at: 0)))
            _ = try place(samples, on: try XCTUnwrap(file.pdf.page(at: 0)), model, undoManager)
            let contents = try file.savedData(keepingFile: false), before = try looks(in: contents)

            let (model2, undoManager2, file2) = try Fixtures.open(contents)
            model2.documentMode = .editing
            let firstPage = try XCTUnwrap(file2.pdf.page(at: 0)), read = firstPage.annotations
            XCTAssertEqual(read.count, samples.count)
            var redrawn: Set<Int> = []
            for (index, annotation) in read.enumerated() {
                XCTAssertNil(annotation.quartzLook)
                // Every second one is made larger; the pictures cannot be drawn anew.
                guard index.isMultiple(of: 2), FillInStamp.redrawable(annotation) != nil, ViewerModel.canResize(annotation) else { continue }
                redrawn.insert(index)
                Fixtures.asOneStep(undoManager2) { model2.setBounds(ViewerModel.rect(annotation.bounds.insetBy(dx: -4, dy: -4), keptInside: firstPage.shownArea), of: annotation) }
            }
            XCTAssertGreaterThan(redrawn.count, 5)
            let changed = try file2.savedData(keepingFile: false), after = try looks(in: changed)
            XCTAssertTrue(changed.starts(with: contents), name)
            XCTAssertEqual(after.count, before.count)
            for index in after.indices {
                XCTAssertEqual(after[index].reference != before[index].reference, redrawn.contains(index), "\(name), \(samples[index].name)")
                XCTAssertEqual(after[index].operators == before[index].operators, !redrawn.contains(index), "\(name), \(samples[index].name)")
            }
            try assertAlike(try page(of: changed), firstPage, firstPage.annotations, "\(name), drawn anew")

            // All taken back, nothing is left to add.
            while undoManager2.canUndo { undoManager2.undo() }
            XCTAssertEqual(try file2.savedData(keepingFile: false), contents)
        }
    }

    /// An added one stays what it is on a page that is drawn again, whose annotations are copies.
    func testLooksStayOnAPageDrawnAgain() throws {
        let contents = Self.page(box: "100 200 500 800", rotation: 90)
        let (model, undoManager, file) = try Fixtures.open(contents)
        model.documentMode = .editing
        let firstPage = try XCTUnwrap(file.pdf.page(at: 0)), samples = try samples(on: firstPage)
        _ = try place(samples, on: firstPage, model, undoManager)
        let before = try looks(in: try file.savedData(keepingFile: false))
        let redrawn = try XCTUnwrap(PageRedraw.redraw(PageRedraw.sources(for: [firstPage], in: file.pdf)) { $0.draw(in: $1) })
        Fixtures.asOneStep(undoManager) { model.replacePages(redrawn, for: [firstPage], actionName: "Redraw") }
        let newPage = try XCTUnwrap(file.pdf.page(at: 0)), data = try file.savedData(keepingFile: false)
        XCTAssertFalse(newPage === firstPage)
        XCTAssertTrue(data.starts(with: contents))
        let after = try looks(in: data)
        XCTAssertEqual(after.map(\.operators), before.map(\.operators))
        XCTAssertEqual(after.map { $0.fonts.map(\.tag) }, before.map { $0.fonts.map(\.tag) })
        try assertAlike(try page(of: data), firstPage, firstPage.annotations, "drawn again")
    }

    func testLooksAreEncryptedWithTheFile() throws {
        for fixture in EncryptedFixture.files {
            let (model, undoManager, file) = try Fixtures.open(fixture.contents)
            if model.isLocked { XCTAssertTrue(model.unlock(password: fixture.openPassword), fixture.kind) }
            model.documentMode = .reviewing
            let firstPage = try XCTUnwrap(file.pdf.page(at: 0)), corner = firstPage.bounds(for: .mediaBox).origin
            let note = PaperStickyNote(text: "付箋 note", stickyNoteColor: .yellow, rotation: 0)
            let (annotation, holder) = try XCTUnwrap(note.stamp(bounds: CGRect(x: corner.x + 20, y: corner.y + 20, width: 90, height: 90), color: note.annotationColor))
            model.document.keepAlive(holder)
            Fixtures.asOneStep(undoManager) { XCTAssertTrue(model.apply(.add([PlacedAnnotation(annotation: annotation, page: firstPage)]), actionName: "Add"), fixture.kind) }
            let data = try file.savedData(keepingFile: false)
            XCTAssertTrue(data.starts(with: fixture.contents), fixture.kind)
            let written = try XCTUnwrap(try looks(in: data, password: fixture.openPassword).first { $0.annotation["KaruwazaPaperStickyNote"] != nil })
            XCTAssertEqual(written.fonts.count, 1, fixture.kind)
            XCTAssertTrue(written.operators.contains(" Tj "), fixture.kind)
            let document = try XCTUnwrap(PDFDocument(data: data))
            if document.isLocked { XCTAssertTrue(document.unlock(withPassword: fixture.openPassword), fixture.kind) }
            try assertAlike(try XCTUnwrap(document.page(at: 0)), firstPage, [annotation], fixture.kind)
        }
    }
}
