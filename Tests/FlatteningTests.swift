#if os(macOS)
import PDFKit
import XCTest
@testable import KaruwazaPDF

/// Annotations made part of the page: the page looks the same, here and in the saved file, and Undo brings them back.
@MainActor
final class FlatteningTests: XCTestCase {
    /// A page whose corner is not at zero, cropped and turned, with text, a highlight over it, a square, a stroke, a text box,
    /// a note with its pop-up and a reply, a field, a locked square, a hidden one and one that is not printed.
    private static func data(rotation: Int = 0, over: String = "") -> Data {
        let content = "BT /F1 24 Tf 60 250 Td (Under the mark) Tj ET 0 0.6 0 rg 200 60 40 40 re f"
        return Fixtures.handWrittenPDF(objects: [
            "<< /Type /Catalog /Pages 2 0 R /AcroForm << /Fields [11 0 R] >> >>", "<< /Type /Pages /Kids [3 0 R] /Count 1 >>",
            """
            << /Type /Page /Parent 2 0 R /MediaBox [10 20 310 420] /CropBox [30 40 300 400] /Rotate \(rotation) /Contents 4 0 R /KZ (page)
            /Resources << /Font << /F1 << /Type /Font /Subtype /Type1 /BaseFont /Helvetica >> >> >>
            /Annots [5 0 R 6 0 R 7 0 R 8 0 R 9 0 R 10 0 R 11 0 R 12 0 R 13 0 R 14 0 R \(over.isEmpty ? "" : "15 0 R")] >>
            """,
            "<< /Length \(content.utf8.count) >>\nstream\n\(content)\nendstream",
            "<< /Type /Annot /Subtype /Highlight /Rect [60 245 160 270] /QuadPoints [60 270 160 270 60 245 160 245] /F 4 /C [1 1 0] /Contents (Mark) /T (Hanako) >>",
            "<< /Type /Annot /Subtype /Square /Rect [190 50 230 90] /F 4 /C [1 0 0] /BS << /W 3 >> /Contents (Square) >>",
            "<< /Type /Annot /Subtype /Ink /Rect [60 60 120 120] /InkList [[62 62 90 118 118 62]] /F 4 /C [0 0 1] /BS << /W 2 >> /Contents (Ink) >>",
            "<< /Type /Annot /Subtype /FreeText /Rect [60 150 180 190] /F 4 /DA (/Helv 14 Tf 0 g) /C [0.8 1 0.8] /BS << /W 0 >> /Contents (Box) >>",
            "<< /Type /Annot /Subtype /Text /Rect [240 300 260 320] /F 4 /C [1 0.5 0] /Contents (Note) /Popup 10 0 R >>",
            "<< /Type /Annot /Subtype /Popup /Rect [100 300 200 340] /Parent 9 0 R /Contents (Note) >>",
            "<< /Type /Annot /Subtype /Widget /FT /Tx /T (Name) /V (Taro) /Rect [60 340 160 360] /F 4 /DA (/Helv 12 Tf 0 g) >>",
            "<< /Type /Annot /Subtype /Square /Rect [240 200 280 240] /F 132 /C [0 0 0] /Contents (Locked) /KZ (kept) >>",
            "<< /Type /Annot /Subtype /Square /Rect [60 380 80 395] /F 6 /C [0 0 0] /Contents (Hidden) >>",
            "<< /Type /Annot /Subtype /Square /Rect [200 340 240 380] /F 0 /C [1 0 1] /Contents (Unprinted) >>",
        ] + (over.isEmpty ? [] : [over]))
    }

    private func open(_ data: Data) throws -> (ViewerModel, UndoManager, PDFFileDocument) {
        let (model, undoManager, file) = try Fixtures.open(data)
        model.documentMode = .editing
        return (model, undoManager, file)
    }

    private func layer(_ contents: String, _ model: ViewerModel) throws -> Layer {
        try XCTUnwrap(model.layers(onPage: 0).first { $0.annotation.contents == contents })
    }

    private func contents(_ document: PDFDocument?) -> [String] {
        document?.page(at: 0)?.annotations.filter { $0.type != "Popup" }.map { ($0.type == "Widget" ? $0.fieldName : $0.contents) ?? "" } ?? []
    }

    private func pixels(_ document: PDFDocument?) throws -> (width: Int, values: [UInt8]) {
        let image = try XCTUnwrap(document?.page(at: 0)?.picture(resolution: 144, showingAnnotations: true))
        let data = try XCTUnwrap(image.dataProvider?.data as Data?)
        return (image.width, [UInt8](data))
    }

    /// Few points may differ by a little, at the edges of what is drawn.
    private func assertAlike(_ one: (width: Int, values: [UInt8]), _ other: (width: Int, values: [UInt8]), _ message: String, line: UInt = #line) {
        XCTAssertEqual(one.width, other.width, message, line: line)
        guard one.values.count == other.values.count else { return XCTFail(message, line: line) }
        let different = zip(one.values, other.values).count { abs(Int($0) - Int($1)) > 24 }
        XCTAssertLessThan(Double(different) / Double(one.values.count), 0.0005, "\(message): \(different) of \(one.values.count)", line: line)
    }

    func testThePageLooksTheSameInEveryTurn() throws {
        for rotation in [0, 90, 180, 270] {
            let data = Self.data(rotation: rotation)
            let (model, undoManager, file) = try open(data)
            let before = try pixels(file.pdf)
            let layers = model.layers(onPage: 0).filter(model.canFlatten)
            XCTAssertEqual(layers.map(\.annotation.contents), ["Mark", "Square", "Ink", "Box", "Note", "Unprinted"])
            Fixtures.asOneStep(undoManager) { model.flatten(layers) }
            XCTAssertEqual(contents(file.pdf), ["Name", "Locked", "Hidden"])
            assertAlike(before, try pixels(file.pdf), "open, turned \(rotation)")

            let saved = try file.savedData(keepingFile: true)
            XCTAssertTrue(saved.starts(with: data), "the change is added to the file")
            let again = try XCTUnwrap(PDFDocument(data: saved))
            XCTAssertEqual(contents(again), ["Name", "Locked", "Hidden"])
            assertAlike(before, try pixels(again), "saved, turned \(rotation)")
            let text = try XCTUnwrap(again.page(at: 0)?.string)
            XCTAssertTrue(text.contains("Under the mark") && text.contains("Box"), "text stays text: \(text)")
            let structure = try XCTUnwrap(PDFStructure(saved)), page = try XCTUnwrap(structure.pages()?.first.flatMap(structure.dictionary))
            XCTAssertNotNil(page["KZ"])
            XCTAssertFalse(try XCTUnwrap(page["Annots"].flatMap(structure.resolved).flatMap(PDFScanner.elements)).contains(Data("10 0 R".utf8)), "the pop-up goes too")

            undoManager.undo()
            XCTAssertEqual(contents(file.pdf), ["Name", "Mark", "Square", "Ink", "Box", "Note", "Locked", "Hidden", "Unprinted"],
                           "only the field keeps its place, as in every edit (StackingOrder)")
            assertAlike(before, try pixels(file.pdf), "taken back")
            undoManager.redo()
            XCTAssertEqual(contents(file.pdf), ["Name", "Locked", "Hidden"])
            assertAlike(before, try pixels(file.pdf), "done again")
        }
    }

    /// What the app itself places has looks of its own, which go into the page, and the objects stay objects.
    func testWhatIsPlacedHereAndObjects() throws {
        let (model, undoManager, file) = try open(Self.data())
        let page = try XCTUnwrap(file.pdf.page(at: 0))
        var object = PageObject(kind: .rectangle)
        object.fill = PageObjectColor(red: 0, green: 1, blue: 0)
        let drawn = try XCTUnwrap(object.stamp(bounds: CGRect(x: 100, y: 200, width: 40, height: 30), color: .black))
        let mark = try XCTUnwrap(FillMark.Drawing(mark: XCTUnwrap(FillMark.allCases.first), on: page, from: CGPoint(x: 200, y: 150), to: CGPoint(x: 230, y: 180))
            .stamp(bounds: CGRect(x: 200, y: 150, width: 30, height: 30), color: .black))
        for made in [drawn, mark] {
            model.document.keepAlive(made.holder)
            Fixtures.asOneStep(undoManager) { model.apply(.add([PlacedAnnotation(annotation: made.annotation, page: page)]), actionName: "Add") }
        }
        let before = try pixels(file.pdf)
        let layers = model.layers(onPage: 0)
        XCTAssertFalse(model.canFlatten(try XCTUnwrap(layers.first { $0.isObject })))
        let placed = try XCTUnwrap(layers.first { FillInStamp.drawing(of: $0.annotation) != nil && !$0.isObject })
        Fixtures.asOneStep(undoManager) { model.flatten([placed]) }
        assertAlike(before, try pixels(file.pdf), "open")
        let (reopened, _, again) = try open(try file.savedData(keepingFile: true))
        assertAlike(before, try pixels(again.pdf), "saved")
        XCTAssertEqual(reopened.layers(onPage: 0).filter { $0.isObject }.count, 1)
        XCTAssertTrue(reopened.layers(onPage: 0).filter { FillInStamp.drawing(of: $0.annotation) != nil && !$0.isObject }.isEmpty)
        XCTAssertEqual(try layer("Locked", reopened).annotation.contents, "Locked")
    }

    func testWhatCannotBeFlattened() throws {
        let (model, _, _) = try open(Self.data())
        for name in ["Locked", "Hidden"] { XCTAssertFalse(model.canFlatten(try layer(name, model)), name) }
        let square = try layer("Square", model)
        model.setHidden(true, [square])
        XCTAssertFalse(model.canFlatten(square))
        model.setHidden(false, [square])
        XCTAssertTrue(model.canFlatten(square))
        for mode in [DocumentMode.viewing, .reviewing] {
            model.documentMode = mode
            XCTAssertFalse(model.canFlatten(square))
            model.flatten([square])
            XCTAssertNotNil(square.annotation.page)
        }
    }

    /// The question says more only where it is so.
    func testWhatIsSaidBefore() throws {
        let over = "<< /Type /Annot /Subtype /Square /Rect [205 55 215 65] /F 4 /C [0 0 0] /Contents (Over) >>"
        let (model, _, _) = try open(Self.data(over: over))
        func paragraphs(_ names: [String]) throws -> Int {
            model.flattenConsequences(of: try names.map { try layer($0, model) }).components(separatedBy: "\n\n").count
        }
        XCTAssertEqual(try paragraphs(["Square"]), 2)
        XCTAssertEqual(try paragraphs(["Unprinted"]), 3)
        XCTAssertEqual(try paragraphs(["Over"]), 3)
        XCTAssertEqual(try paragraphs(["Square", "Over"]), 2)
    }
}
#endif
