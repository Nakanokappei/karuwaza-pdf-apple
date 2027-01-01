import PDFKit
import XCTest
@testable import KaruwazaPDF

/// Inserted pages are copied out of the file they come from (InsertedPage.swift): with its fonts, its text and its
/// annotations, and without what belongs to that document as a whole.
@MainActor
final class InsertedPagesTests: XCTestCase {
    /// A page that is turned, with its corner elsewhere, with a picture that is mixed with what lies below; and one
    /// that says nothing itself. Annotations of several apps are on the first.
    static let source: Data = {
        func stream(_ content: String, _ entries: String = "") -> String { "<< \(entries) /Length \(content.utf8.count) >>\nstream\n\(content)\nendstream" }
        return Fixtures.handWrittenPDF(objects: [
            """
            << /Type /Catalog /Pages 2 0 R /Names << /Dests << /Names [(second) [4 0 R /XYZ 110 300 null]] >> /EmbeddedFiles << /Names [(a) 12 0 R] >> >>
            /StructTreeRoot << /Type /StructTreeRoot >> /OpenAction << /S /JavaScript /JS (opened) >> /KZCatalog (catalog) >>
            """,
            "<< /Type /Pages /Kids [3 0 R 4 0 R 30 0 R] /Count 3 /MediaBox [100 200 400 400] /Rotate 90 /Resources 5 0 R >>",
            """
            << /Type /Page /Parent 2 0 R /Contents [6 0 R 7 0 R] /CropBox [110 210 390 390] /StructParents 0 /UserUnit 1 /Tabs /S
            /AA << /O << /S /JavaScript /JS (page) >> >> /Metadata 13 0 R /PieceInfo << /KZ << /Private (private) >> >> /KZPage (page)
            /Annots [8 0 R 9 0 R 10 0 R 11 0 R 14 0 R 15 0 R 16 0 R 17 0 R 18 0 R 19 0 R 20 0 R] >>
            """,
            "<< /Type /Page /Parent 2 0 R /Rotate 0 /Contents 21 0 R >>",
            "<< /Font << /F1 22 0 R >> /ExtGState << /G << /BM /Multiply >> >> /XObject << /X 23 0 R >> >>",
            stream("BT /F1 24 Tf 130 260 Td (First) Tj ET 1 0 0 rg 130 300 40 40 re f"),
            stream("q /G gs 1 1 0 rg 150 310 40 40 re f Q q 40 0 0 40 220 300 cm /X Do Q"),
            "<< /Type /Annot /Subtype /Link /Rect [120 215 160 235] /A << /S /JavaScript /JS (link) >> /Border [0 0 2] >>",
            "<< /Type /Annot /Subtype /Link /Rect [170 215 210 235] /A << /S /URI /URI (https://example.com/) /Next << /S /JavaScript /JS (next) >> >> /Border [0 0 0] >>",
            "<< /Type /Annot /Subtype /Link /Rect [220 215 260 235] /Dest (second) /Border [0 0 0] >>",
            "<< /Type /Annot /Subtype /Link /Rect [270 215 310 235] /A << /S /GoTo /D [4 0 R /Fit] >> /Border [0 0 0] /StructParent 3 /AA << /E << /S /JavaScript /JS (over) >> >> >>",
            "<< /Type /Filespec /F (a) /EF << /F 24 0 R >> >>", stream("about the page", "/Type /Metadata /Subtype /XML"),
            "<< /Type /Annot /Subtype /Highlight /Rect [130 255 200 285] /QuadPoints [130 285 200 285 130 255 200 255] /C [0 1 0] /AP << /N 25 0 R >> /NM (mark) /KZ (kept) /P 3 0 R >>",
            "<< /Type /Annot /Subtype /Text /Rect [330 330 350 350] /Contents (Comment) /NM (first) /T (Reviewer) /C [1 1 0] /Popup 16 0 R /RC (rich) >>",
            "<< /Type /Annot /Subtype /Popup /Rect [200 220 300 260] /Parent 15 0 R >>",
            "<< /Type /Annot /Subtype /Text /Rect [360 330 380 350] /Contents (Reply) /IRT 15 0 R /RT /R /C [1 1 0] >>",
            "<< /Type /Annot /Subtype /FreeText /Rect [300 250 380 280] /Contents (Written) /DA (/Helv 12 Tf 0 0 1 rg) /AP << /N 26 0 R >> >>",
            "<< /Type /Annot /Subtype /FileAttachment /Rect [330 300 350 320] /Contents (Attached) /FS 12 0 R /AP << /N 25 0 R >> >>",
            "<< /Type /Annot /Subtype /Square /Rect [330 215 380 240] /C [0 0 1] /BS << /W 2 /S /D /D [4 2] >> >>",
            stream("BT /F1 24 Tf 130 260 Td (Second) Tj ET"),
            "<< /Type /Font /Subtype /Type1 /BaseFont /Courier-Bold /Encoding /WinAnsiEncoding >>",
            stream(String(repeating: "\u{7F}", count: 12), "/Type /XObject /Subtype /Image /Width 2 /Height 2 /BitsPerComponent 8 /ColorSpace /DeviceRGB /Metadata 13 0 R /StructParent 1"),
            stream("the attached file", "/Type /EmbeddedFile"),
            stream("0 1 0 rg 0 0 20 20 re f", "/Type /XObject /Subtype /Form /BBox [0 0 20 20]"),
            stream("BT /F1 12 Tf 0 0 1 rg 4 10 Td (Written) Tj ET", "/Type /XObject /Subtype /Form /BBox [0 0 80 30] /Resources 5 0 R"),
            stream("BT /F1 24 Tf 30 60 Td (Third) Tj ET"), "<< >>", "<< >>",
            "<< /Type /Page /Parent 2 0 R /MediaBox [0 0 300 200] /Rotate 0 /Contents 27 0 R /Annots [31 0 R] >>",
            "<< /Type /Annot /Subtype /Link /Rect [20 20 60 40] /Dest [3 0 R /XYZ 130 290 null] /Border [0 0 0] >>",
        ])
    }()

    static let target = Fixtures.handWrittenPDF(objects: [
        "<< /Type /Catalog /Pages 2 0 R >>", "<< /Type /Pages /Kids [3 0 R] /Count 1 /Rotate 270 /MediaBox [5 5 105 205] >>",
        "<< /Type /Page /Parent 2 0 R >>",
    ])

    func insert(_ source: Data, into target: Data = InsertedPagesTests.target, password: String = "") throws -> (ViewerModel, UndoManager, PDFFileDocument, [PDFPage]) {
        let (model, undoManager, file) = try Fixtures.open(target)
        if model.isLocked { XCTAssertTrue(model.unlock(password: password)) }
        model.documentMode = .editing
        let other = try XCTUnwrap(PDFDocument(contents: source)), pages = other.pageCopies
        Fixtures.asOneStep(undoManager) { model.apply(.insert(pages: pages, at: Array(1...pages.count)), actionName: "Insert") }
        return (model, undoManager, file, pages)
    }

    func saved(_ file: PDFFileDocument, onto target: Data = InsertedPagesTests.target, line: UInt = #line) throws -> Data {
        XCTAssertFalse(file.isOnlyWrittenAnew, line: line)
        let data = try file.savedData(keepingFile: false)
        XCTAssertTrue(data.starts(with: target), line: line)
        return data
    }

    func reopened(_ data: Data, password: String = "") throws -> PDFDocument {
        let document = try XCTUnwrap(PDFDocument(data: data))
        if document.isLocked { XCTAssertTrue(document.unlock(withPassword: password)) }
        return document
    }

    /// The annotations of a page as they are written.
    func annotations(onPage index: Int, in data: Data) throws -> [PDFRawDictionary] {
        let file = try XCTUnwrap(PDFStructure(data)), page = try XCTUnwrap(file.dictionary(of: try XCTUnwrap(file.pages())[index]))
        let list = try XCTUnwrap(file.resolved(page["Annots"]).flatMap(PDFScanner.elements))
        return try list.map { try XCTUnwrap(file.resolved($0).flatMap(PDFRawDictionary.init)) }
    }

    /// Everything that was added, unpacked, to find what should not be in it.
    func addedText(_ data: Data, after target: Data = InsertedPagesTests.target) throws -> String {
        let file = try XCTUnwrap(PDFStructure(data)), old = try XCTUnwrap(PDFStructure(target))
        return (old.firstUnusedNumber..<file.firstUnusedNumber).compactMap { file.object(.init(number: $0, generation: 0)) }.map { object in
            let stream = object.stream.map { Flate.decompress($0) ?? $0 } ?? Data()
            return String(decoding: object.value + Data(" ".utf8) + stream, as: UTF8.self)
        }.joined(separator: "\n")
    }

    /// Every pixel the same, but for the few that the edges of a line may shift by.
    func assertSameLook(_ page: PDFPage?, _ other: PDFPage?, _ name: String, line: UInt = #line) throws {
        let (page, other) = (try XCTUnwrap(page), try XCTUnwrap(other)), (a, b) = (try drawnPixels(of: page), try drawnPixels(of: other))
        XCTAssertEqual([a.width, a.height, page.rotation], [b.width, b.height, other.rotation], name, line: line)
        guard a.bytes.count == b.bytes.count else { return }
        XCTAssertTrue(a.bytes.contains { $0 < 200 }, "\(name): nothing is drawn", line: line)
        if a.bytes == b.bytes { return }
        XCTAssertLessThanOrEqual(zip(a.bytes, b.bytes).count { abs(Int($0) - Int($1)) > 8 }, a.bytes.count / 2000, name, line: line)
    }

    func testPagesLookAsInTheirFile() throws {
        let (_, _, file, _) = try insert(Self.source)
        let data = try saved(file), read = try reopened(data), original = try reopened(Self.source)
        let anew = try reopened(try XCTUnwrap(file.pdf.writtenAnew()))
        // PDFKit makes the lines around links and dashed ones thicker when it writes the whole document.
        XCTAssertEqual(read.pageCount, 4)
        for index in 0..<3 {
            let page = read.page(at: index + 1)
            try assertSameLook(page, original.page(at: index), "page \(index)")
            let (plain, other) = (try reopened(data).page(at: index + 1), anew.page(at: index + 1))
            for page in [plain, other] { page?.displaysAnnotations = false }
            try assertSameLook(plain, other, "page \(index), written anew")
            XCTAssertEqual(page?.string, original.page(at: index)?.string)
            for box in [PDFDisplayBox.mediaBox, .cropBox] { XCTAssertEqual(page?.bounds(for: box), original.page(at: index)?.bounds(for: box)) }
        }
        // The page's own font, and not letters taken out of it.
        XCTAssertEqual(read.page(at: 1).map(Fixtures.fontNames), ["Courier-Bold"])
        XCTAssertEqual(read.findString("Second", withOptions: []).count, 1)
    }

    func testLinksLeadToTheInsertedPages() throws {
        let (model, undoManager, file, _) = try insert(Self.source)
        Fixtures.asOneStep(undoManager) { model.addBookmarks(forPagesAt: [1, 2]) }
        let read = try reopened(try saved(file)), links = try XCTUnwrap(read.page(at: 1)).annotations.filter { $0.type == "Link" }
        XCTAssertEqual(links.count, 4)
        // The script is gone, and the link is still there.
        XCTAssertNil(links[0].action)
        XCTAssertEqual((links[1].action as? PDFActionURL)?.url, URL(string: "https://example.com/"))
        for link in links[2...] { XCTAssertEqual(link.destination?.page.map(read.index), 2) }
        XCTAssertEqual(links[2].destination?.point, CGPoint(x: 110, y: 300))
        let back = try XCTUnwrap(read.page(at: 3)?.annotations.first?.destination)
        XCTAssertEqual(back.page.map(read.index), 1)
        XCTAssertEqual(back.point, CGPoint(x: 130, y: 290))
        XCTAssertEqual((0..<2).map { read.bookmarksHeading?.child(at: $0)?.destination?.page.map(read.index) }, [1, 2])
    }

    func testAnnotationsKeepTheirEntries() throws {
        let (_, _, file, _) = try insert(Self.source)
        let data = try saved(file), written = try annotations(onPage: 1, in: data), structure = try XCTUnwrap(PDFStructure(data))
        XCTAssertEqual(written.count, 11)
        let list = try XCTUnwrap(structure.resolved(structure.dictionary(of: try XCTUnwrap(structure.pages())[1])?["Annots"]).flatMap(PDFScanner.elements))
        XCTAssertEqual(written[4].string("KZ"), Data("kept".utf8))
        XCTAssertEqual(written[4].string("NM"), Data("mark".utf8))
        XCTAssertEqual(written[5]["Popup"], list[6])
        XCTAssertEqual(written[6]["Parent"], list[5])
        XCTAssertEqual(written[7]["IRT"], list[5])
        XCTAssertEqual(written.map { $0.reference("P") }, Array(repeating: try XCTUnwrap(structure.pages())[1], count: 11))
    }

    func testWhatBelongsToTheOtherDocumentStaysBehind() throws {
        let (_, _, file, _) = try insert(Self.source)
        let text = try addedText(try saved(file))
        XCTAssertTrue(text.contains("(First)"))
        for word in ["JavaScript", "opened", "attached file", "EmbeddedFile", "about the page", "StructParent", "StructTreeRoot", "private", "KZPage", "KZCatalog", "/AA", "/FS", "/Tabs", "/Metadata"] {
            XCTAssertFalse(text.contains(word), word)
        }
    }

    /// Changed, deleted and added annotations on an inserted page; and the page drawn again, and everything taken back.
    func testAnnotationsOfInsertedPagesAreChanged() throws {
        let (model, undoManager, file, pages) = try insert(Self.source)
        let marks = pages[0].annotations
        Fixtures.asOneStep(undoManager) { model.apply(.setColor(marks[4], NSColor(srgbRed: 1, green: 0, blue: 0, alpha: 1)), actionName: "Color") }
        Fixtures.asOneStep(undoManager) { model.apply(.setBounds(marks[10], marks[10].bounds.offsetBy(dx: -5, dy: 10)), actionName: "Move") }
        Fixtures.asOneStep(undoManager) { model.deleteComment(marks[5]) }
        func check(_ data: Data, _ name: String) throws {
            let written = try annotations(onPage: 1, in: data), read = try XCTUnwrap(try reopened(data).page(at: 1))
            XCTAssertEqual(written.count, file.pdf.page(at: 1)?.annotations.count, name)
            XCTAssertNotEqual(written[4]["C"], Data("[0 1 0]".utf8), name)
            XCTAssertEqual(written[4].string("KZ"), Data("kept".utf8), name)
            let reply = try XCTUnwrap(written.first { $0.string("Contents") == Data("Reply".utf8) })
            XCTAssertNil(reply["IRT"], name)
            XCTAssertFalse(written.contains { $0.string("Contents") == Data("Comment".utf8) }, name)
            XCTAssertEqual(read.annotations.first { $0.type == "Square" }?.bounds, CGRect(x: 325, y: 225, width: 50, height: 25), name)
            try assertSameLook(read, file.pdf.page(at: 1), name)
        }
        try check(try saved(file), "changed")

        let page = try XCTUnwrap(file.pdf.page(at: 1))
        let redrawn = try XCTUnwrap(PageRedraw.redraw(PageRedraw.sources(for: [page], in: file.pdf)) { source, context in
            source.draw(in: context)
            context.setFillColor(CGColor(red: 0, green: 0, blue: 1, alpha: 1))
            context.fill(CGRect(x: 120, y: 350, width: 30, height: 30))
        })
        Fixtures.asOneStep(undoManager) { model.replacePages(redrawn, for: [page], actionName: "Redraw") }
        let drawn = try saved(file)
        try check(drawn, "drawn again")
        let text = try reopened(drawn).page(at: 1)?.string
        XCTAssertTrue(text?.contains("First") ?? false)
        for _ in 0..<4 { undoManager.undo() }
        let back = try saved(file)
        XCTAssertEqual(try annotations(onPage: 1, in: back)[7]["IRT"], try annotations(onPage: 1, in: back)[6]["Parent"])
        try assertSameLook(try reopened(back).page(at: 1), file.pdf.page(at: 1), "taken back")
        undoManager.undo()
        let untouched = try file.savedData(keepingFile: false)
        XCTAssertEqual(untouched, Self.target)
    }

    /// From encrypted files that open without a password, into encrypted ones.
    func testEncryptedFiles() throws {
        var sources = 0
        for fixture in EncryptedFixture.files {
            let (_, _, file, _) = try insert(Self.source, into: fixture.contents, password: fixture.openPassword)
            let data = try saved(file, onto: fixture.contents), read = try reopened(data, password: fixture.openPassword)
            try assertSameLook(read.page(at: 1), try reopened(Self.source).page(at: 0), "into \(fixture.kind)")
            XCTAssertNil(data[fixture.contents.count...].range(of: Data("Comment".utf8)), fixture.kind)

            let other = try XCTUnwrap(PDFDocument(contents: fixture.contents))
            guard !other.isLocked else { continue }
            sources += 1
            let (_, _, plain, pages) = try insert(fixture.contents)
            XCTAssertNotNil(pages[0].source?.file.structure, fixture.kind)
            let opened = try reopened(try saved(plain))
            XCTAssertEqual(opened.page(at: 1)?.string, other.page(at: 0)?.string, fixture.kind)
            XCTAssertEqual(try drawnPixels(of: try XCTUnwrap(opened.page(at: 1))).bytes, try drawnPixels(of: try XCTUnwrap(other.page(at: 0))).bytes, fixture.kind)
        }
        XCTAssertGreaterThan(sources, 0)
    }

    /// What a layer hides must not come along without the layer that hides it.
    func testPagesWithLayersAreDrawnAgain() throws {
        for (name, type) in [("layer", "/Type /OCG "), ("layer that does not say so", "")] {
            func stream(_ content: String, _ entries: String = "") -> String { "<< \(entries) /Length \(content.utf8.count) >>\nstream\n\(content)\nendstream" }
            let source = Fixtures.handWrittenPDF(objects: [
                "<< /Type /Catalog /Pages 2 0 R /OCProperties << /OCGs [6 0 R] /D << /OFF [6 0 R] >> >> >>", "<< /Type /Pages /Kids [3 0 R] /Count 1 >>",
                """
                << /Type /Page /Parent 2 0 R /MediaBox [0 0 300 200] /Contents 4 0 R /Annots [7 0 R]
                /Resources << /Font << /F1 5 0 R >> /Properties << /L 6 0 R >> >> >>
                """,
                stream("BT /F1 24 Tf 20 100 Td (Seen) Tj ET /OC /L BDC BT /F1 24 Tf 20 50 Td (Hidden) Tj ET EMC"),
                "<< /Type /Font /Subtype /Type1 /BaseFont /Helvetica >>", "<< \(type)/Name (Secret) >>",
                "<< /Type /Annot /Subtype /Square /Rect [200 100 250 150] /C [1 0 0] /OC 6 0 R /AP << /N 8 0 R >> >>",
                stream("1 0 0 rg 0 0 50 50 re f /OC /L BDC 0 0 1 rg 10 10 30 30 re f EMC", "/Type /XObject /Subtype /Form /BBox [0 0 50 50] /Resources << /Properties << /L 6 0 R >> >>"),
            ])
            let (_, _, file, _) = try insert(source)
            let data = try saved(file), text = try addedText(data), read = try reopened(data).page(at: 1)
            for word in ["Secret", "Hidden", "/OCG", "/OC "] { XCTAssertFalse(text.contains(word), "\(name): \(word)") }
            XCTAssertEqual(read?.string?.trimmingCharacters(in: .whitespacesAndNewlines), "Seen", name)
            try assertSameLook(read, try reopened(source).page(at: 0), name)
        }
    }

    /// Quartz repairs what it can, and so the page is drawn again.
    func testPagesOfDamagedFilesAreDrawnAgain() throws {
        // The places of all objects are wrong.
        let source = Data("%PDF-1.7\n%a line too many\n".utf8) + Self.source.dropFirst(9)
        let (_, _, file, pages) = try insert(source)
        XCTAssertNil(pages[0].source?.file.structure)
        let read = try reopened(try saved(file)), original = try reopened(source)
        XCTAssertEqual(read.page(at: 1)?.string, original.page(at: 0)?.string)
        XCTAssertEqual(read.page(at: 1)?.annotations.count, 11)
        // The dashes of the square may start elsewhere.
        for page in [read.page(at: 1), original.page(at: 0)] { page?.annotations.filter { $0.type == "Square" }.forEach { page?.removeAnnotation($0) } }
        try assertSameLook(read.page(at: 1), original.page(at: 0), "damaged")
        try assertSameLook(read.page(at: 2), original.page(at: 1), "damaged, second")
    }

    /// Shapes and texts made here are part of their page in the file, and are inserted as that.
    func testPageObjectsComeAlong() throws {
        let (model, undoManager, file) = try Fixtures.open(Self.target)
        model.documentMode = .editing
        let page = try XCTUnwrap(file.pdf.page(at: 0))
        model.pick(.rectangle)
        let (object, bounds) = try XCTUnwrap(model.drawnObject(on: page, from: CGPoint(x: 20, y: 20), to: CGPoint(x: 60, y: 90)))
        let (annotation, holder) = try XCTUnwrap(object.stamp(bounds: bounds, color: .black))
        model.document.keepAlive(holder)
        Fixtures.asOneStep(undoManager) { model.apply(.add([PlacedAnnotation(annotation: annotation, page: page)]), actionName: "Add") }
        let source = try saved(file)
        let (_, _, other, _) = try insert(source)
        let data = try saved(other)
        XCTAssertEqual(try reopened(data).page(at: 1)?.annotations.count, 0)
        try assertSameLook(try reopened(data).page(at: 1), try reopened(source).page(at: 0), "page object")
        // On an inserted page they are page content like any other.
        XCTAssertFalse(try addedText(data).contains("/KaruwazaPDF"))
        XCTAssertEqual(try PDFFileDocument(contents: data, filename: nil).pdf.page(at: 1)?.annotations.count, 0)
    }

    /// A page is in the file once however often it is inserted from the same one, with the fonts its pages share.
    func testFontsAndPicturesAreSharedAmongThePages() throws {
        let (_, _, file, _) = try insert(Self.source)
        let text = try addedText(try saved(file))
        XCTAssertEqual(text.components(separatedBy: "/BaseFont /Courier-Bold").count, 2)
        XCTAssertEqual(text.components(separatedBy: "/Subtype /Image").count, 2)
    }
}
