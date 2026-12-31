import PDFKit
import XCTest
@testable import KaruwazaPDF

/// Save adds changed annotations after the bytes of the file as read, and everything else in it stays.
@MainActor
final class AppendedAnnotationsTests: XCTestCase {
    private func saved(_ file: PDFFileDocument) throws -> Data { try file.snapshot(contentType: .pdf) }

    /// A page whose corner is not at zero, which PDFKit moves there when it writes a file, with annotations
    /// that carry entries PDFKit does not know or writes differently.
    private static let shiftedPage = Fixtures.handWrittenPDF(objects: [
        "<< /Type /Catalog /Pages 2 0 R >>", "<< /Type /Pages /Kids [3 0 R] /Count 1 >>",
        "<< /Type /Page /Parent 2 0 R /MediaBox [100 200 400 500] /Annots 4 0 R /KZPage (kept) >>",
        "[5 0 R 6 0 R 7 0 R 8 0 R 9 0 R << /Type /Annot /Subtype /Square /Rect [350 450 380 480] /C [0 1 0] /KZ (direct) >>]",
        """
        << /Type /Annot /Subtype /Highlight /Rect [120 220 180 240] /QuadPoints [120 240 180 240 120 220 180 220] /C [1 1 0]
        /NM (mark) /KZ (kept) /Contents (old) /RC (<p>old</p>) >>
        """,
        "<< /Type /Annot /Subtype /Line /Rect [110 260 200 300] /L [115 265 195 295] /C [0 0 1] /KZ (kept) >>",
        "<< /Type /Annot /Subtype /Text /Rect [210 210 230 230] /Contents (note) /Popup 8 0 R /NM (note) >>",
        "<< /Type /Annot /Subtype /Popup /Rect [240 210 330 300] /Parent 7 0 R /Contents (note) >>",
        "<< /Type /Annot /Subtype /Text /Rect [210 240 230 260] /Contents (reply) /IRT 7 0 R /RT /R /KZ (kept) >>",
    ])

    private func note(_ text: String, at point: CGPoint) -> PDFAnnotation {
        let note = PDFAnnotation(bounds: CGRect(origin: point, size: CGSize(width: 24, height: 24)), forType: .text, withProperties: nil)
        note.contents = text
        return note
    }

    /// One of each kind of annotation the app adds, inside the corner of the page.
    private func added(to model: ViewerModel, page: PDFPage) throws -> [PDFAnnotation] {
        let corner = page.bounds(for: .mediaBox).origin
        func area(_ x: CGFloat, _ y: CGFloat, _ width: CGFloat, _ height: CGFloat) -> CGRect {
            CGRect(x: corner.x + x, y: corner.y + y, width: width, height: height)
        }
        let highlight = PDFAnnotation(bounds: area(20, 60, 80, 20), forType: .highlight, withProperties: nil)
        highlight.color = .systemYellow
        let square = PDFAnnotation(bounds: area(110, 60, 40, 30), forType: .square, withProperties: nil)
        square.color = .systemRed
        let line = PDFAnnotation(bounds: area(20, 10, 60, 40), forType: .line, withProperties: nil)
        (line.startPoint, line.endPoint, line.color) = (CGPoint(x: 5, y: 5), CGPoint(x: 55, y: 35), .systemBlue)
        let ink = PDFAnnotation(bounds: area(90, 10, 50, 40), forType: .ink, withProperties: nil)
        let stroke = NSBezierPath()
        stroke.move(to: CGPoint(x: 5, y: 5))
        stroke.line(to: CGPoint(x: 45, y: 35))
        ink.add(stroke)
        let text = PDFAnnotation(bounds: area(150, 10, 80, 24), forType: .freeText, withProperties: nil)
        (text.contents, text.font, text.color) = ("文字 text", .systemFont(ofSize: 14), .clear)
        // A mark is a stamp whose look comes out of another PDF.
        let mark = try XCTUnwrap(FillInStamp.make(size: CGSize(width: 20, height: 20), marker: PDFAnnotationKey(rawValue: "/KZMark"),
                                                  value: "mark") { context, area in
            context.setFillColor(CGColor(red: 1, green: 0, blue: 0, alpha: 1))
            context.fillEllipse(in: area)
        })
        model.document.keepAlive(mark.holder)
        mark.annotation.bounds = area(250, 20, 30, 30)
        return [note("Added 注釈", at: CGPoint(x: corner.x + 160, y: corner.y + 60)), highlight, square, line, ink, text, mark.annotation]
    }

    private func pixels(of page: PDFPage) throws -> [UInt8] {
        let box = page.bounds(for: .mediaBox)
        let (width, height) = (Int(box.width) * 2, Int(box.height) * 2)
        var pixels = [UInt8](repeating: 255, count: width * height * 4)
        try pixels.withUnsafeMutableBytes { buffer in
            let context = try XCTUnwrap(CGContext(data: buffer.baseAddress, width: width, height: height, bitsPerComponent: 8,
                                                  bytesPerRow: width * 4, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                                  bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue))
            context.scaleBy(x: 2, y: 2)
            page.draw(with: .mediaBox, to: context)
        }
        return pixels
    }

    /// The pages look as they do when PDFKit writes the whole file. A few pixels may differ at the edges.
    private func assertLooksAsPDFKitWritesIt(_ data: Data, _ document: PDFDocument, _ name: String) throws {
        let ours = try XCTUnwrap(PDFDocument(data: data)), theirs = try XCTUnwrap(document.dataRepresentation().flatMap(PDFDocument.init))
        for index in 0..<document.pageCount {
            let (a, b) = (try pixels(of: try XCTUnwrap(ours.page(at: index))), try pixels(of: try XCTUnwrap(theirs.page(at: index))))
            XCTAssertEqual(a.count, b.count, name)
            let different = zip(a, b).count { abs(Int($0) - Int($1)) > 24 }
            XCTAssertLessThan(different, a.count / 2000, "\(name), page \(index + 1)")
            XCTAssertTrue(a.contains { $0 < 200 }, "\(name): nothing is drawn")
        }
    }

    /// The annotations of a file's first page as Core Graphics reads them, which shares nothing with the code that saves.
    private func annotations(in data: Data) throws -> [CGPDFDictionaryRef] {
        let document = try XCTUnwrap(CGPDFDocument(try XCTUnwrap(CGDataProvider(data: data as CFData))))
        addTeardownBlock { withExtendedLifetime(document) {} }
        var list: CGPDFArrayRef?
        guard CGPDFDictionaryGetArray(try XCTUnwrap(document.page(at: 1)?.dictionary), "Annots", &list), let list else { return [] }
        return try (0..<CGPDFArrayGetCount(list)).map {
            var annotation: CGPDFDictionaryRef?
            CGPDFArrayGetDictionary(list, $0, &annotation)
            return try XCTUnwrap(annotation)
        }
    }

    private func text(_ key: String, of annotation: CGPDFDictionaryRef) -> String? {
        var string: CGPDFStringRef?
        guard CGPDFDictionaryGetString(annotation, key, &string), let string else { return nil }
        return CGPDFStringCopyTextString(string) as String?
    }

    private func numbers(_ key: String, of annotation: CGPDFDictionaryRef) -> [CGFloat] {
        var array: CGPDFArrayRef?
        guard CGPDFDictionaryGetArray(annotation, key, &array), let array else { return [] }
        return (0..<CGPDFArrayGetCount(array)).map { var number: CGPDFReal = 0; CGPDFArrayGetNumber(array, $0, &number); return number }
    }

    private func linked(_ key: String, of annotation: CGPDFDictionaryRef) -> CGPDFDictionaryRef? {
        var dictionary: CGPDFDictionaryRef?
        return CGPDFDictionaryGetDictionary(annotation, key, &dictionary) ? dictionary : nil
    }

    func testAddedAnnotationsKeepTheFile() throws {
        for (name, contents) in [("table", InformationFixture.withTable), ("streams", InformationFixture.withStreams), ("shifted", Self.shiftedPage)] {
            let (model, undoManager, file) = try Fixtures.open(contents)
            model.documentMode = .reviewing
            let page = try XCTUnwrap(file.pdf.page(at: 0))
            let count = page.annotations.count
            let new = try added(to: model, page: page)
            for annotation in new {
                Fixtures.asOneStep(undoManager) { model.apply(.add([PlacedAnnotation(annotation: annotation, page: page)]), actionName: "Add") }
            }
            XCTAssertNil(model.savingNotice, name)
            let data = try saved(file)
            XCTAssertTrue(data.starts(with: contents), name)
            if name != "shifted" {
                let missing = try InformationFixture.missing(in: data)
                XCTAssertEqual(missing, [], name)
            }
            let reread = try XCTUnwrap(PDFDocument(data: data)?.page(at: 0)?.annotations)
            XCTAssertEqual(reread.map(\.type), page.annotations.map(\.type), name)
            for (annotation, live) in zip(reread, page.annotations).dropFirst(count) {
                // A pop-up reads as its note, whether or not it has the text itself.
                if live.type != "Popup" { XCTAssertEqual(annotation.contents ?? "", live.contents ?? "", name) }
                XCTAssertEqual(annotation.bounds.minX, live.bounds.minX, accuracy: 0.01, name)
                XCTAssertEqual(annotation.bounds.minY, live.bounds.minY, accuracy: 0.01, name)
            }
            XCTAssertEqual(reread.last?.value(forAnnotationKey: PDFAnnotationKey(rawValue: "/KZMark")) as? String, "mark", name)
            try assertLooksAsPDFKitWritesIt(data, file.pdf, name)

            // The new note and its pop-up lead to each other, not to a copy on no page.
            let written = try annotations(in: data)
            let added = written[count], popup = written[count + 1]
            XCTAssertEqual(linked("Popup", of: added), popup, name)
            XCTAssertEqual(linked("Parent", of: popup), added, name)

            // Taking everything back gives the file as it was read.
            for _ in new { undoManager.undo() }
            let undone = try saved(file)
            XCTAssertEqual(undone, contents, name)
        }
    }

    func testChangedAnnotationsKeepWhatPDFKitDoesNotKnow() throws {
        let contents = Self.shiftedPage
        let (model, undoManager, file) = try Fixtures.open(contents)
        model.documentMode = .reviewing
        let page = try XCTUnwrap(file.pdf.page(at: 0))
        let read = page.annotations
        let edits: [AnnotationEdit] = [
            .setContents([(read[0], "new 文")]), .setBounds(read[0], read[0].bounds.offsetBy(dx: 10, dy: 5)),
            .setColor(read[1], .red), .setBounds(read[1], CGRect(x: 110, y: 260, width: 45, height: 20)),
            .setColor(read[5], .blue),
        ]
        for edit in edits { Fixtures.asOneStep(undoManager) { model.apply(edit, actionName: "Change") } }
        let data = try saved(file)
        XCTAssertTrue(data.starts(with: contents))
        try assertLooksAsPDFKitWritesIt(data, file.pdf, "changed")

        let written = try annotations(in: data)
        XCTAssertEqual(written.count, 6)
        XCTAssertEqual(["NM", "KZ", "Contents", "RC"].map { text($0, of: written[0]) }, ["mark", "kept", "new 文", nil])
        XCTAssertEqual(numbers("Rect", of: written[0]), [130, 225, 190, 245])
        XCTAssertEqual(numbers("QuadPoints", of: written[0]), [130, 245, 190, 245, 130, 225, 190, 225])
        XCTAssertEqual(text("KZ", of: written[1]), "kept")
        XCTAssertEqual(numbers("Rect", of: written[1]), [110, 260, 155, 280])
        XCTAssertEqual(numbers("L", of: written[1]), [112.5, 262.5, 152.5, 277.5])
        XCTAssertEqual(text("KZ", of: written[5]), "direct")
        XCTAssertEqual(numbers("Rect", of: written[5]), [350, 450, 380, 480])
        // The others are the very objects of the file.
        XCTAssertEqual(linked("IRT", of: written[4]), written[2])
        XCTAssertEqual(linked("Popup", of: written[2]), written[3])
        for object in ["\n7 0 obj", "\n8 0 obj", "\n9 0 obj"] { XCTAssertNil(data[contents.count...].range(of: Data(object.utf8)), object) }

        for _ in edits { undoManager.undo() }
        XCTAssertEqual(read[0].contents, "old")
        XCTAssertEqual(read[0].bounds, CGRect(x: 120, y: 220, width: 60, height: 20))
        let undone = try saved(file)
        XCTAssertTrue(undone.starts(with: contents))
        let kept = try annotations(in: undone)
        XCTAssertEqual(text("Contents", of: kept[0]), "old")
    }

    /// The text of a note is in its pop-up as well. A reply to a deleted note stays, as a comment of its own.
    func testNotesAreChangedAndDeletedWithTheirPopUps() throws {
        let contents = Self.shiftedPage
        let (model, undoManager, file) = try Fixtures.open(contents)
        model.documentMode = .reviewing
        let page = try XCTUnwrap(file.pdf.page(at: 0))
        let note = page.annotations[2]
        Fixtures.asOneStep(undoManager) { model.setContents("changed", of: note) }
        let changed = try saved(file)
        XCTAssertTrue(changed.starts(with: contents))
        var written = try annotations(in: changed)
        XCTAssertEqual([2, 3].map { text("Contents", of: written[$0]) }, ["changed", "changed"])
        XCTAssertEqual(linked("Popup", of: written[2]), written[3])

        Fixtures.asOneStep(undoManager) { model.deleteComment(note) }
        let deleted = try saved(file)
        XCTAssertTrue(deleted.starts(with: contents))
        written = try annotations(in: deleted)
        XCTAssertEqual(written.map { text("Contents", of: $0) }, ["old", nil, "reply", nil])
        XCTAssertNil(linked("IRT", of: written[2]))
        XCTAssertEqual(text("KZ", of: written[2]), "kept")
        // A text that never was in a saved file leaves nothing behind.
        XCTAssertNil(deleted.range(of: Data("changed".utf8)))

        undoManager.undo()
        undoManager.undo()
        let undone = try saved(file)
        XCTAssertEqual(undone, contents)
    }

    func testAnnotationsAndDocumentInfoAreAddedTogetherAndAgain() throws {
        var data = InformationFixture.withStreams
        for round in 1...3 {
            let (model, undoManager, file) = try Fixtures.open(data)
            model.documentMode = .editing
            var info = model.documentInfo
            info.title = "Round \(round)"
            Fixtures.asOneStep(undoManager) { model.setDocumentInfo(info) }
            let page = try XCTUnwrap(file.pdf.page(at: 0))
            let new = note("Round \(round)", at: CGPoint(x: 20 * round, y: 20))
            Fixtures.asOneStep(undoManager) { model.apply(.add([PlacedAnnotation(annotation: new, page: page)]), actionName: "Add") }
            let next = try saved(file)
            XCTAssertTrue(next.starts(with: data), "\(round)")
            data = next
        }
        let missing = try InformationFixture.missing(in: data)
        XCTAssertEqual(missing, [])
        let reread = try XCTUnwrap(PDFDocument(data: data))
        XCTAssertEqual(DocumentInfo(attributes: reread.documentAttributes ?? [:]).title, "Round 3")
        XCTAssertEqual(reread.page(at: 0)?.annotations.filter { $0.type == "Text" }.compactMap(\.contents),
                       ["Comment", "Reply", "Round 1", "Round 2", "Round 3"])
    }

    /// What is added to an encrypted file, texts and looks alike, is encrypted with the file's own key.
    func testAnnotationsAreAddedToEncryptedFiles() throws {
        for fixture in EncryptedFixture.files {
            for password in Set([fixture.openPassword, EncryptedFixture.permissionsPassword]) {
                let name = "\(fixture.kind), \(password)"
                let (model, undoManager, file) = try Fixtures.open(fixture.contents)
                if model.isLocked { XCTAssertTrue(model.unlock(password: password), name) }
                model.documentMode = .reviewing
                let page = try XCTUnwrap(file.pdf.page(at: 0))
                for annotation in try added(to: model, page: page) {
                    Fixtures.asOneStep(undoManager) { model.apply(.add([PlacedAnnotation(annotation: annotation, page: page)]), actionName: "Add") }
                }
                XCTAssertNil(model.savingNotice, name)
                let data = try saved(file)
                XCTAssertTrue(data.starts(with: fixture.contents), name)
                for text in ["Added", "/KZMark (mark)"] { XCTAssertNil(data[fixture.contents.count...].range(of: Data(text.utf8)), "\(name): \(text)") }

                let reread = try XCTUnwrap(PDFDocument(data: data))
                XCTAssertEqual(reread.isLocked, !fixture.openPassword.isEmpty, name)
                XCTAssertTrue(!reread.isLocked || reread.unlock(withPassword: fixture.openPassword), name)
                let rereadPage = try XCTUnwrap(reread.page(at: 0))
                XCTAssertEqual(rereadPage.annotations.map(\.type), page.annotations.map(\.type), name)
                XCTAssertEqual(rereadPage.annotations.first?.contents, "Added 注釈", name)
                let red = try Fixtures.color(of: rereadPage, at: CGPoint(x: 265, y: 35))
                XCTAssertGreaterThan(red.redComponent, 0.8, name)
                XCTAssertLessThan(red.greenComponent, 0.3, name)
            }
        }
    }

    /// A file that cannot be added to is still saved with the change, and the person is told once.
    func testTheLossIsSaidWhenAFileCannotBeAddedTo() throws {
        var contents = InformationFixture.withTable
        let start = try XCTUnwrap(contents.range(of: Data("startxref\n".utf8), options: .backwards)).upperBound
        contents.replaceSubrange(start..., with: Data("7\n%%EOF\n".utf8))
        let (model, undoManager, file) = try Fixtures.open(contents)
        model.documentMode = .reviewing
        let page = try XCTUnwrap(file.pdf.page(at: 0))
        Fixtures.asOneStep(undoManager) {
            model.apply(.add([PlacedAnnotation(annotation: note("Added", at: CGPoint(x: 20, y: 20)), page: page)]), actionName: "Add")
        }
        XCTAssertNotNil(model.savingNotice)
        model.savingNotice = nil
        Fixtures.asOneStep(undoManager) { model.apply(.setColor(page.annotations[0], .red), actionName: "Color") }
        XCTAssertNil(model.savingNotice)
        let data = try saved(file)
        XCTAssertTrue(PDFDocument(data: data)?.page(at: 0)?.annotations.contains { $0.contents == "Added" } ?? false)
    }

    /// A page edit still makes PDFKit write the file, and the annotations are in it.
    func testAnnotationsAreNotLeftOutWithOtherEdits() throws {
        let (model, undoManager, file) = try Fixtures.open(InformationFixture.withTable)
        model.documentMode = .editing
        let page = try XCTUnwrap(file.pdf.page(at: 0))
        Fixtures.asOneStep(undoManager) {
            model.apply(.add([PlacedAnnotation(annotation: note("Added", at: CGPoint(x: 20, y: 20)), page: page)]), actionName: "Add")
        }
        Fixtures.asOneStep(undoManager) { model.apply(.rotate(pageIndices: [0], degrees: 90), actionName: "Rotate") }
        let data = try saved(file)
        let reread = try XCTUnwrap(PDFDocument(data: data)?.page(at: 0))
        XCTAssertEqual(reread.rotation, 90)
        XCTAssertTrue(reread.annotations.contains { $0.contents == "Added" })
    }

    /// Looks that refer to each other in a chain, each twice to the next, must not be followed 2^40 times.
    func testAFileMadeToGrowEndlesslyIsSaved() throws {
        let first = 6, last = 46
        var objects = [
            "<< /Type /Catalog /Pages 2 0 R >>", "<< /Type /Pages /Kids [3 0 R] /Count 1 >>",
            "<< /Type /Page /Parent 2 0 R /MediaBox [0 0 300 200] /Annots [4 0 R] >>",
            "<< /Type /Annot /Subtype /Stamp /Rect [20 20 60 60] /Contents (old) /AP << /N 5 0 R >> /KZ 6 0 R >>",
            "<< /Type /XObject /Subtype /Form /BBox [0 0 40 40] /Resources << /ExtGState << /A 6 0 R >> >> /Length 0 >>\nstream\n\nendstream",
        ]
        for number in first..<last { objects.append("<< /A \(number + 1) 0 R /B \(number + 1) 0 R >>") }
        objects.append("<< /CA 1 >>")
        let contents = Fixtures.handWrittenPDF(objects: objects)
        let (model, undoManager, file) = try Fixtures.open(contents)
        model.documentMode = .reviewing
        let stamp = try XCTUnwrap(file.pdf.page(at: 0)?.annotations.first)
        Fixtures.asOneStep(undoManager) { model.apply(.setContents([(stamp, "new")]), actionName: "Change") }
        let data = try saved(file)
        XCTAssertEqual(PDFDocument(data: data)?.page(at: 0)?.annotations.first?.contents, "new")
    }
}
