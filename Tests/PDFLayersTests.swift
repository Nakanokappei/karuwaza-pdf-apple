#if os(macOS)
import PDFKit
import XCTest
@testable import KaruwazaPDF

/// The layers of the PDF itself: how they are listed, and switched on this screen only.
@MainActor
final class PDFLayersTests: XCTestCase {
    private typealias Reference = PDFStructure.Reference

    private static let walls = Reference(number: 5, generation: 0), pipes = Reference(number: 6, generation: 0)
    private static let notes = Reference(number: 7, generation: 0)

    /// A page with ten squares in a row: for the layers Walls, Pipes and Notes; for Walls or Pipes, neither of them
    /// and "not Walls"; a form of Pipes; an annotation; Walls within Pipes; and one without a layer.
    private static func objects(_ settings: String) -> [String] {
        var content = ""
        for (index, name) in ["A", "B", "C", "M1", "M2", "M3"].enumerated() { content += "/OC /\(name) BDC \(index * 20) 0 18 18 re f EMC\n" }
        content += "q 1 0 0 1 120 0 cm /X Do Q\n/OC /B BDC /OC /A BDC 160 0 18 18 re f EMC EMC\n180 0 18 18 re f"
        return [
            "<< /Type /Catalog /Pages 2 0 R /OCProperties << /OCGs [5 0 R 6 0 R 7 0 R] /D << \(settings) >> >> >>",
            "<< /Type /Pages /Kids [3 0 R] /Count 1 >>",
            """
            << /Type /Page /Parent 2 0 R /MediaBox [0 0 200 40] /Contents 4 0 R /Annots [12 0 R] /Resources << /XObject << /X 11 0 R >>
            /Properties << /A 5 0 R /B 6 0 R /C 7 0 R /M1 8 0 R /M2 9 0 R /M3 10 0 R >> >> >>
            """,
            "<< /Length \(content.utf8.count) >>\nstream\n\(content)\nendstream",
            "<< /Type /OCG /Name (Walls) >>", "<< /Type /OCG /Name <FEFF914D7BA1> >>", "<< /Type /OCG /Name (Notes) >>",
            "<< /Type /OCMD /OCGs [5 0 R 6 0 R] >>", "<< /Type /OCMD /OCGs [5 0 R 6 0 R] /P /AllOff >>",
            "<< /Type /OCMD /VE [/And [/Not 5 0 R] [/Or 6 0 R [/Not 6 0 R]]] >>",
            "<< /Type /XObject /Subtype /Form /BBox [0 0 18 18] /OC 6 0 R /Length 15 >>\nstream\n0 0 18 18 re f \nendstream",
            "<< /Type /Annot /Subtype /Square /F 4 /Rect [140 0 158 18] /C [0 0 0] /IC [0 0 0] >>",
        ]
    }

    private func open(_ settings: String) throws -> (ViewerModel, UndoManager, PDFFileDocument, PDFPage) {
        let (model, undoManager, file) = try Fixtures.open(Fixtures.handWrittenPDF(objects: Self.objects(settings)))
        model.documentMode = .editing
        return (model, undoManager, file, try XCTUnwrap(file.pdf.page(at: 0)))
    }

    /// Which of the ten squares are there, as # or a dot.
    private func seen(_ picture: CGImage?) throws -> String {
        let bitmap = NSBitmapImageRep(cgImage: try XCTUnwrap(picture)), scale = Double(bitmap.pixelsWide) / 200
        return try (0..<10).map { index in
            let color = try XCTUnwrap(bitmap.colorAt(x: Int((Double(index) * 20 + 9) * scale), y: Int(31 * scale))?.usingColorSpace(.sRGB))
            return color.redComponent < 0.5 ? "#" : "."
        }.joined()
    }

    private func seen(inFile data: Data?) throws -> String {
        try seen(XCTUnwrap(PDFDocument(data: XCTUnwrap(data))?.page(at: 0)).picture(resolution: 72, showingAnnotations: true))
    }

    /// The page with its annotations, as it is on the screen.
    private func seenOnScreen(_ page: PDFPage) throws -> String {
        let context = try XCTUnwrap(CGContext.paper(width: 200, height: 40))
        PDFLayers.drawingAnnotations { page.draw(with: .cropBox, to: context) }
        return try seen(context.makeImage())
    }

    // MARK: The list

    func testTheListIsTheOneOfTheFile() throws {
        let (model, _, _, _) = try open("/Order [5 0 R [6 0 R] [(Heading) 7 0 R [5 0 R]] 99 0 R] /OFF [6 0 R] /Locked [7 0 R]")
        let layers = try XCTUnwrap(model.pdfLayers)
        XCTAssertEqual(layers.rows.map(\.title), ["Walls", "配管", "Heading", "Notes", "Walls"])
        XCTAssertEqual(layers.rows.map(\.depth), [0, 1, 0, 1, 2])
        XCTAssertEqual(layers.rows.map(\.layer), [Self.walls, Self.pipes, nil, Self.notes, Self.walls])
        XCTAssertEqual([Self.walls, Self.pipes, Self.notes].map(layers.isShown), [true, false, true])
        XCTAssertEqual([Self.walls, Self.pipes, Self.notes].map(layers.isLockedInFile), [false, false, true])
        model.setShown(false, Self.notes)
        XCTAssertTrue(layers.isShown(Self.notes), "locked in the file")
    }

    func testLayersWithoutAListAndHiddenAtFirst() throws {
        let layers = try XCTUnwrap(try open("/BaseState /OFF /ON [6 0 R]").0.pdfLayers)
        XCTAssertEqual(layers.rows.map(\.title), ["Walls", "配管", "Notes"])
        XCTAssertEqual([Self.walls, Self.pipes, Self.notes].map(layers.isShown), [false, true, false])
    }

    func testFilesWithoutLayersHaveNoList() throws {
        XCTAssertNil(try open("/Order []").0.pdfLayers)
        let plain = Fixtures.handWrittenPDF(objects: ["<< /Type /Catalog /Pages 2 0 R >>", "<< /Type /Pages /Kids [3 0 R] /Count 1 >>",
                                                      "<< /Type /Page /Parent 2 0 R /MediaBox [0 0 200 40] >>"])
        XCTAssertNil(try Fixtures.open(plain).0.pdfLayers)
    }

    /// An order that holds itself, and a condition that does.
    func testAFileThatGoesInCirclesIsRead() throws {
        var objects = Self.objects("/Order 13 0 R")
        objects[9] = "<< /Type /OCMD /VE 14 0 R >>"
        objects += ["[5 0 R 13 0 R]", "[/Not 14 0 R]"]
        let (model, _, _) = try Fixtures.open(Fixtures.handWrittenPDF(objects: objects))
        XCTAssertEqual(model.pdfLayers?.rows.first?.title, "Walls")
        model.setShown(false, Self.walls)
        XCTAssertEqual(model.pdfLayers?.isShown(Self.walls), false)
    }

    // MARK: Switching

    func testSwitchedLayersAreDrawnWithWhatDependsOnThem() throws {
        let (model, _, _, page) = try open("/Order [5 0 R 6 0 R 7 0 R]")
        let layers = try XCTUnwrap(model.pdfLayers)
        model.setShown(false, Self.walls)
        XCTAssertEqual(try seenOnScreen(page), ".###.###.#")
        model.setShown(false, Self.pipes)
        XCTAssertEqual(try seenOnScreen(page), "..#.##.#.#")
        model.setShown(true, Self.walls)
        XCTAssertEqual(try seenOnScreen(page), "#.##...#.#")
        XCTAssertFalse(layers.isAsInFile)
        model.showPDFLayersAsInFile()
        XCTAssertTrue(layers.isAsInFile && layers.isShown(Self.pipes))
        XCTAssertEqual(try seenOnScreen(page), "####..####", "right also where PDFKit draws everything")
    }

    func testOnlyOneOfTheAlternativesIsShown() throws {
        let (model, _, _, _) = try open("/Order [5 0 R 6 0 R 7 0 R] /OFF [6 0 R] /RBGroups [[5 0 R 6 0 R]]")
        let layers = try XCTUnwrap(model.pdfLayers)
        model.setShown(true, Self.pipes)
        XCTAssertEqual([Self.walls, Self.pipes, Self.notes].map(layers.isShown), [false, true, true])
        model.setShown(false, Self.pipes)
        XCTAssertEqual([Self.walls, Self.pipes, Self.notes].map(layers.isShown), [false, false, true])
    }

    /// Nothing of it leaves the window, and nothing counts as an edit.
    func testEveryOutputIsAsTheFileSays() throws {
        let (model, undoManager, file, page) = try open("/Order [5 0 R 6 0 R 7 0 R] /OFF [7 0 R]")
        let before = try file.savedData(keepingFile: true), revision = model.revision, asInFile = "##.#######"
        XCTAssertEqual(try seenOnScreen(page), asInFile)
        model.setShown(true, Self.notes)
        model.setShown(false, Self.walls)
        XCTAssertEqual(try seenOnScreen(page), ".###.###.#")
        XCTAssertFalse(undoManager.canUndo)
        XCTAssertEqual(model.revision, revision)
        XCTAssertEqual(try file.savedData(keepingFile: true), before)
        XCTAssertEqual(try seen(page.picture(resolution: 72, showingAnnotations: true)), asInFile)
        XCTAssertEqual(try seen(inFile: model.pdfData(ofPagesAt: [0])), asInFile)
        let written = try XCTUnwrap(file.pdf.dataRepresentation())
        XCTAssertEqual(try seen(inFile: written), asInFile)
        XCTAssertEqual(try seen(inFile: PDFCompression.compress(written, .init()) { _ in }), asInFile)
        // As PDFKit prints.
        let operation = NSPrintOperation(view: NSView())
        NSPrintOperation.current = operation
        defer { NSPrintOperation.current = nil }
        XCTAssertEqual(try seenOnScreen(page), asInFile)
    }

    /// Edits go on working while layers are switched, and the page is drawn as it is turned.
    func testEditsWhileLayersAreSwitched() throws {
        let (model, undoManager, file, page) = try open("/Order [5 0 R 6 0 R 7 0 R]")
        model.setShown(false, Self.walls)
        let square = try XCTUnwrap(page.annotations.first)
        Fixtures.asOneStep(undoManager) { model.apply(.remove([PlacedAnnotation(annotation: square, page: page)]), actionName: "Delete") }
        XCTAssertEqual(try seenOnScreen(page), ".###.##..#")
        undoManager.undo()
        XCTAssertEqual(try seenOnScreen(page), ".###.###.#")
        page.rotation = 90
        let context = try XCTUnwrap(CGContext.paper(width: 40, height: 200))
        PDFLayers.drawingAnnotations { page.draw(with: .cropBox, to: context) }
        let bitmap = NSBitmapImageRep(cgImage: try XCTUnwrap(context.makeImage()))
        // Turned clockwise, what was at the left is at the top.
        let turned = (0..<10).map { (bitmap.colorAt(x: 9, y: $0 * 20 + 9)?.redComponent ?? 1) < 0.5 ? "#" : "." }.joined()
        XCTAssertEqual(turned, ".###.###.#")
        page.rotation = 0

        // A page of another file is not taken for the one with its number.
        let other = try open("/Order [5 0 R 6 0 R 7 0 R] /OFF [6 0 R]")
        let copy = try XCTUnwrap(other.3.copy() as? PDFPage)
        file.pdf.insert(copy, at: 0)
        XCTAssertEqual(try seenOnScreen(copy), "#.######.#", "as PDFKit draws it")
        XCTAssertEqual(try seenOnScreen(page), ".###.###.#")
    }

    /// The version drawn from is encrypted as the file is.
    func testLayersOfAnEncryptedFile() throws {
        let plain = try XCTUnwrap(PDFDocument(data: Fixtures.handWrittenPDF(objects: [
            "<< /Type /Catalog /Pages 2 0 R >>", "<< /Type /Pages /Kids [3 0 R] /Count 1 >>", "<< /Type /Page /Parent 2 0 R /MediaBox [0 0 200 40] >>",
        ])))
        let password = "sample"
        let encrypted = try XCTUnwrap(plain.dataRepresentation(options: [PDFDocumentWriteOption.userPasswordOption: password, PDFDocumentWriteOption.ownerPasswordOption: password]))
        let structure = try XCTUnwrap(PDFStructure(encrypted, password: password))
        var save = AppendedSave(to: structure)
        let layer = save.newReference(), content = save.newReference()
        let root = try XCTUnwrap(structure.trailer.reference("Root")), pageReference = try XCTUnwrap(structure.pages()?.first)
        var catalog = try XCTUnwrap(structure.dictionary(of: root)), page = try XCTUnwrap(structure.dictionary(of: pageReference))
        let name = String(decoding: layer.written, as: UTF8.self)
        catalog.set("OCProperties", to: Data("<< /OCGs [\(name)] /D << /Order [(Plan) \(name)] >> >>".utf8))
        page.set("Resources", to: Data("<< /Properties << /A \(name) >> >>".utf8))
        page.set("Contents", to: content.written)
        XCTAssertTrue(save.set(layer, to: Data("<< /Type /OCG /Name (Walls) >>".utf8)))
        XCTAssertTrue(save.set(content, to: Data("<< >>".utf8), stream: Data("/OC /A BDC 0 0 18 18 re f EMC 180 0 18 18 re f".utf8)))
        XCTAssertTrue(save.set(root, to: catalog.written) && save.set(pageReference, to: page.written))

        let (model, _, file) = try Fixtures.open(try XCTUnwrap(save.data()))
        XCTAssertNil(model.pdfLayers, "locked")
        XCTAssertTrue(file.pdf.unlock(withPassword: password))
        file.pdf.fileAsRead?.wasUnlocked(with: password)
        let layers = try XCTUnwrap(model.pdfLayers), shownPage = try XCTUnwrap(file.pdf.page(at: 0))
        XCTAssertEqual(layers.rows.map(\.title), ["Plan", "Walls"])
        XCTAssertEqual(try seenOnScreen(shownPage), "#........#")
        model.setShown(false, layer)
        XCTAssertEqual(try seenOnScreen(shownPage), ".........#")
    }
}
#endif
