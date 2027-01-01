import PDFKit
import XCTest
@testable import KaruwazaPDF

/// What lies over what stays as it is through every edit and in the saved file, and can be changed.
@MainActor
final class StackingOrderTests: XCTestCase {
    /// Squares that cover each other, each with a text to tell it by. `over` are further annotations over them, and
    /// `first` is one under them all.
    private static func pdf(_ squares: [String] = ["A", "B", "C"], first: String? = nil, over: [String] = [], form: String = "") -> Data {
        let square = squares.enumerated().map { place, name in
            "<< /Type /Annot /Subtype /Square /Rect [20 20 120 120] /F \(name == "Locked" ? 132 : 4) /C [\(place == 0 ? 1 : 0) 0 \(place == 0 ? 0 : 1)] "
                + "/IC [\(place == 0 ? 1 : 0) 0 \(place == 0 ? 0 : 1)] /Contents (\(name)) /KZ (kept \(name)) >>"
        }
        let annotations = (first.map { [$0] } ?? []) + square + over
        return Fixtures.handWrittenPDF(objects: [
            "<< /Type /Catalog /Pages 2 0 R \(form) >>", "<< /Type /Pages /Kids [3 0 R] /Count 1 >>",
            "<< /Type /Page /Parent 2 0 R /MediaBox [0 0 300 300] /Annots [\(annotations.indices.map { "\($0 + 4) 0 R" }.joined(separator: " "))] >>",
        ] + annotations)
    }

    /// The field has to be the first annotation, object 4.
    private static let field = "<< /Type /Annot /Subtype /Widget /FT /Tx /T (Name) /V (Hanako) /Rect [20 200 120 220] /F 4 /DA (/Helv 12 Tf 0 g) >>"
    private static let form = "/AcroForm << /Fields [4 0 R] >>"

    private func open(_ data: Data) throws -> (ViewerModel, UndoManager, PDFFileDocument, PDFPage) {
        let (model, undoManager, file) = try Fixtures.open(data)
        model.documentMode = .editing
        return (model, undoManager, file, try XCTUnwrap(file.pdf.page(at: 0)))
    }

    private func names(_ page: PDFPage?) -> [String] {
        page?.annotations.map { PageObject(of: $0)?.kind.rawValue ?? ($0.type == "Popup" ? "popup" : $0.fieldName ?? $0.contents ?? "") } ?? []
    }

    private func saved(_ file: PDFFileDocument) throws -> Data { try file.savedData(keepingFile: true) }

    private func move(_ name: String, to place: Int, _ model: ViewerModel, _ undoManager: UndoManager) throws {
        let layer = try XCTUnwrap(model.layers(onPage: 0).first { ($0.annotation.contents ?? "") == name || PageObject(of: $0.annotation)?.kind.rawValue == name })
        Fixtures.asOneStep(undoManager) { model.moveLayer(layer, toPlace: place) }
    }

    private func draw(_ kind: PageObject.Kind, _ model: ViewerModel, _ undoManager: UndoManager, on page: PDFPage) throws {
        var object = PageObject(kind: kind)
        object.fill = PageObjectColor(red: 0, green: 1, blue: 0)
        let stamp = try XCTUnwrap(object.stamp(bounds: CGRect(x: 30, y: 30, width: 60, height: 60), color: .black))
        model.document.keepAlive(stamp.holder)
        Fixtures.asOneStep(undoManager) { model.apply(.add([PlacedAnnotation(annotation: stamp.annotation, page: page)]), actionName: "Add") }
    }

    /// Only the page is written anew, and taking the move back leaves the file as it was.
    func testAnnotationsAreMovedAndTheFileKeepsThem() throws {
        let data = Self.pdf()
        let (model, undoManager, file, page) = try open(data)
        for (name, place, order) in [("A", 2, ["B", "C", "A"]), ("A", 1, ["B", "A", "C"]), ("C", 0, ["C", "B", "A"])] {
            try move(name, to: place, model, undoManager)
            XCTAssertEqual(names(page), order)
            let written = try saved(file)
            XCTAssertTrue(written.starts(with: data))
            let added = String(decoding: written.dropFirst(data.count), as: UTF8.self)
            XCTAssertFalse(added.contains("/Subtype"), "no annotation is written again")
            let (_, _, _, again) = try open(written)
            XCTAssertEqual(names(again), order)
        }
        for order in [["B", "A", "C"], ["B", "C", "A"], ["A", "B", "C"]] {
            undoManager.undo()
            XCTAssertEqual(names(page), order)
        }
        XCTAssertEqual(try saved(file), data)
        undoManager.redo()
        XCTAssertEqual(names(page), ["B", "C", "A"])
    }

    /// Saved, the page looks as it did before: the annotation moved to the top covers the others.
    func testTheMovedAnnotationCoversTheOthersInTheFile() throws {
        let (model, undoManager, file, page) = try open(Self.pdf())
        func isRed(_ page: PDFPage) throws -> Bool {
            let color = try XCTUnwrap(NSBitmapImageRep(data: XCTUnwrap(page.thumbnail(of: CGSize(width: 300, height: 300), for: .mediaBox).tiffRepresentation))?
                .colorAt(x: 70, y: 230)?.usingColorSpace(.sRGB))
            return color.redComponent > 0.7 && color.blueComponent < 0.3
        }
        XCTAssertFalse(try isRed(page))
        try move("A", to: 2, model, undoManager)
        XCTAssertTrue(try isRed(page))
        let written = try XCTUnwrap(PDFDocument(data: try saved(file))?.page(at: 0))
        XCTAssertTrue(try isRed(written))
    }

    /// Deleting and recoloring keep the place, and bringing back what was deleted leaves nothing to save.
    func testEditsKeepTheOrder() throws {
        for data in [Self.pdf(), Self.pdf(first: Self.field, form: Self.form)] {
            let (model, undoManager, file, page) = try open(data)
            let order = names(page), b = try XCTUnwrap(page.annotations.first { $0.contents == "B" })
            Fixtures.asOneStep(undoManager) { model.deleteComment(b) }
            undoManager.undo()
            XCTAssertEqual(names(page), order)
            XCTAssertEqual(try saved(file), data)
        }
        // A field over them is not taken off its page: the annotation is over it until the file is read again.
        let under = Fixtures.handWrittenPDF(objects: [
            "<< /Type /Catalog /Pages 2 0 R /AcroForm << /Fields [5 0 R] >> >>", "<< /Type /Pages /Kids [3 0 R] /Count 1 >>",
            "<< /Type /Page /Parent 2 0 R /MediaBox [0 0 300 300] /Annots [4 0 R 5 0 R] >>",
            "<< /Type /Annot /Subtype /Square /Rect [20 20 120 120] /F 4 /C [1 0 0] /Contents (A) >>", Self.field,
        ])
        let (model, undoManager, file, page) = try open(under)
        XCTAssertNil(model.placesForLayer(try XCTUnwrap(model.layers(onPage: 0).first)))
        Fixtures.asOneStep(undoManager) { model.deleteComment(page.annotations[0]) }
        undoManager.undo()
        XCTAssertEqual(try saved(file), under)
    }

    /// An object is drawn under the annotations at once, as it is when the file is opened again.
    func testObjectsLieUnderAnnotationsAsInTheFile() throws {
        let (model, undoManager, file, page) = try open(Self.pdf(["A", "B"]))
        try draw(.rectangle, model, undoManager, on: page)
        try draw(.ellipse, model, undoManager, on: page)
        XCTAssertEqual(names(page), ["rectangle", "ellipse", "A", "B"])
        let (_, _, _, again) = try open(try saved(file))
        XCTAssertEqual(names(again), names(page))

        try move("rectangle", to: 1, model, undoManager)
        XCTAssertEqual(names(page), ["ellipse", "rectangle", "A", "B"])
        let written = try saved(file)
        let (second, secondUndo, secondFile, lifted) = try open(written)
        XCTAssertEqual(names(lifted), names(page))
        // So it is for objects that were read from the file, and taking it back leaves that.
        try move("rectangle", to: 0, second, secondUndo)
        let (_, _, _, third) = try open(try saved(secondFile))
        XCTAssertEqual(names(third), ["rectangle", "ellipse", "A", "B"])
        secondUndo.undo()
        XCTAssertEqual(try saved(secondFile), written)
    }

    /// Form fields and links stay, annotations can be moved over the fields only, and the form keeps its fields also
    /// when PDFKit writes the file.
    func testFieldsStayInTheForm() throws {
        let data = Self.pdf(first: Self.field, form: Self.form)
        let (model, undoManager, file, page) = try open(data)
        let layers = model.layers(onPage: 0)
        XCTAssertNil(model.placesForLayer(layers[0]))
        XCTAssertEqual(model.placesForLayer(layers[2])?.allowed, 1...3)
        try move("C", to: 0, model, undoManager)
        XCTAssertEqual(names(page), ["Name", "A", "B", "C"])
        try move("C", to: 1, model, undoManager)
        XCTAssertEqual(names(page), ["Name", "C", "A", "B"])
        let (_, _, _, again) = try open(try saved(file))
        XCTAssertEqual(names(again), names(page))
        let byPDFKit = try XCTUnwrap(file.pdf.dataRepresentation().flatMap { PDFStructure($0) })
        let form = try XCTUnwrap(byPDFKit.resolved(byPDFKit.trailer["Root"]).flatMap(PDFRawDictionary.init)?["AcroForm"])
        let fields = byPDFKit.resolved(form).flatMap(PDFRawDictionary.init)?["Fields"]
        XCTAssertEqual(byPDFKit.resolved(fields).flatMap(PDFScanner.elements)?.count, 1)
    }

    /// A note takes its pop-up along, in the file too, so that deleting it there deletes the right one.
    func testANoteMovesWithItsPopUp() throws {
        func note(_ name: String, popup: Int, _ x: Int) -> [String] {
            ["<< /Type /Annot /Subtype /Text /Rect [\(x) 200 \(x + 20) 220] /F 4 /Contents (\(name)) /Popup \(popup) 0 R >>",
             "<< /Type /Annot /Subtype /Popup /Rect [\(x) 100 \(x + 90) 190] /Parent \(popup - 1) 0 R /F 4 /Contents (\(name)) >>"]
        }
        let data = Self.pdf(["A"], over: note("first", popup: 6, 20) + note("second", popup: 8, 150))
        let (model, undoManager, file, page) = try open(data)
        XCTAssertEqual(names(page), ["A", "first", "popup", "second", "popup"])
        try move("second", to: 0, model, undoManager)
        XCTAssertEqual(names(page), ["second", "popup", "A", "first", "popup"])
        let (_, _, _, again) = try open(try saved(file))
        XCTAssertEqual(names(again), names(page))
        for page in [page, again] {
            let second = page.annotations[0]
            XCTAssertTrue(ViewerModel.popup(of: second, on: page) === page.annotations[1])
            XCTAssertEqual(page.annotations[1].contents, "second")
        }
        undoManager.undo()
        XCTAssertEqual(names(page), ["A", "first", "popup", "second", "popup"])
        XCTAssertEqual(try saved(file), data)
    }

    /// Filling in does not change the order, and what is locked stays where it is. Others may be moved past it.
    func testWhatCannotBeMoved() throws {
        let (model, undoManager, file, page) = try open(Self.pdf(["A", "Locked", "C"]))
        XCTAssertNil(model.placesForLayer(model.layers(onPage: 0)[1]))
        try move("Locked", to: 0, model, undoManager)
        XCTAssertEqual(names(page), ["A", "Locked", "C"])
        try move("A", to: 1, model, undoManager)
        XCTAssertEqual(names(page), ["Locked", "A", "C"])
        model.documentMode = .viewing
        XCTAssertTrue(model.layers(onPage: 0).allSatisfy { model.placesForLayer($0) == nil })
        XCTAssertFalse(model.apply(.arrange(page.annotations[1], on: page, order: []), actionName: "Move"))
        _ = file
    }
}
