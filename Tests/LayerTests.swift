import PDFKit
import XCTest
@testable import KaruwazaPDF

/// What the Layers panel lists of a page, and that what a file locks or hides is left alone.
@MainActor
final class LayerTests: XCTestCase {
    /// A page with an annotation for each of the flags, a link, one of a kind without a name here, and a form
    /// with a text field, a signature field left empty and one within another field that is signed.
    private static func pdf() -> Data {
        func square(_ place: Int, flags: Int?) -> String {
            "<< /Type /Annot /Subtype /Square /Rect [\(10 + place * 40) 100 \(40 + place * 40) 130] /C [1 0 0] /IC [1 0 0]"
                + (flags.map { " /F \($0)" } ?? "") + " >>"
        }
        func field(_ entries: String, _ place: Int) -> String {
            "<< /Type /Annot /Subtype /Widget /Rect [\(10 + place * 90) 20 \(90 + place * 90) 50] /F 4 \(entries) >>"
        }
        return Fixtures.handWrittenPDF(objects: [
            "<< /Type /Catalog /Pages 2 0 R /AcroForm << /Fields [12 0 R 13 0 R 15 0 R] /SigFlags 3 >> >>",
            "<< /Type /Pages /Kids [3 0 R] /Count 1 >>",
            "<< /Type /Page /Parent 2 0 R /MediaBox [0 0 400 200] /Annots [\((4...14).map { "\($0) 0 R" }.joined(separator: " "))] >>",
            square(0, flags: 4), square(1, flags: 4 + 128), square(2, flags: 4 + 64), square(3, flags: 4 + 512),
            square(4, flags: 4 + 2), square(5, flags: 4 + 32),
            "<< /Type /Annot /Subtype /Link /Rect [300 100 340 130] /F 4 >>",
            "<< /Type /Annot /Subtype /Polygon /Rect [350 100 390 130] /Vertices [350 100 390 100 370 130] /F 0 >>",
            field("/FT /Tx /T (Name)", 0), field("/FT /Sig /T (Empty)", 1), field("/Parent 15 0 R /T (Signed)", 2),
            "<< /T (Contract) /FT /Sig /Kids [14 0 R] /V 16 0 R >>",
            "<< /Type /Sig /Filter /Adobe.PPKLite /ByteRange [0 0 0 0] /Contents <00> >>",
        ])
    }

    private func squares(_ model: ViewerModel) throws -> [PDFAnnotation] {
        try XCTUnwrap(model.document.page(at: 0)).annotations.filter { $0.type == "Square" }
    }

    func testFlagsAreReadAsTheFileHasThem() throws {
        let (model, _, _) = try Fixtures.open(Self.pdf())
        let squares = try squares(model)
        XCTAssertEqual(squares.map(\.isLockedInFile), [false, true, true, true, false, false])
        XCTAssertEqual(squares.map(\.isHiddenInFile), [false, false, false, false, true, true])
        XCTAssertEqual(squares.map(\.isPrintedFromFile), [true, true, true, true, false, true])
        let new = PDFAnnotation(bounds: CGRect(x: 0, y: 0, width: 9, height: 9), forType: .square, withProperties: nil)
        XCTAssertFalse(new.isLockedInFile || new.isHiddenInFile, "one added here")
        XCTAssertTrue(new.isPrintedFromFile)
    }

    /// Moving, recoloring, writing into and deleting a locked annotation are refused, in the mode that allows them.
    func testLockedAnnotationsCannotBeChanged() throws {
        for mode in [DocumentMode.reviewing, .editing] {
            let (model, undoManager, file) = try Fixtures.open(Self.pdf())
            model.documentMode = mode
            let squares = try squares(model), page = try XCTUnwrap(squares[0].page), count = page.annotations.count
            for locked in squares[1...3] {
                let bounds = locked.bounds, color = locked.color
                XCTAssertFalse(model.canChange(locked))
                Fixtures.asOneStep(undoManager) {
                    model.setBounds(bounds.offsetBy(dx: 0, dy: 40), of: locked)
                    model.setColor(.blue, of: locked)
                    model.setContents("Changed", of: locked)
                    model.deleteComment(locked)
                }
                XCTAssertEqual(locked.bounds, bounds)
                XCTAssertEqual(locked.color, color)
                XCTAssertNotEqual(locked.contents, "Changed")
            }
            XCTAssertEqual(page.annotations.count, count)
            XCTAssertEqual(model.revision, 0)
            XCTAssertEqual(try file.savedData(keepingFile: true), Self.pdf())
            // The one beside them can still be moved and deleted.
            Fixtures.asOneStep(undoManager) { model.setBounds(squares[0].bounds.offsetBy(dx: 0, dy: 40), of: squares[0]) }
            XCTAssertEqual(squares[0].bounds.minY, 140, accuracy: 0.01)
            Fixtures.asOneStep(undoManager) { model.deleteComment(squares[0]) }
            XCTAssertEqual(page.annotations.count, count - 1)
        }
    }

    /// Only what can be seen and changed is selected by a click on the page.
    func testAClickSelectsNeitherLockedNorUnseenAnnotations() throws {
        let (model, _, _) = try Fixtures.open(Self.pdf())
        model.documentMode = .editing
        let view = PDFView(frame: CGRect(x: 0, y: 0, width: 500, height: 400))
        view.document = model.document
        model.attach(view)
        view.layoutDocumentView()
        model.annotationTool = .selectAnnotation
        let selected = try squares(model).map { square -> Bool in
            let rect = try XCTUnwrap(model.viewRect(of: square.bounds, on: XCTUnwrap(square.page)))
            return model.selectableAnnotation(atView: CGPoint(x: rect.midX, y: rect.midY)) != nil
        }
        // A page view shows the one that is only Hidden, so that can be clicked.
        XCTAssertEqual(selected, [true, false, false, false, true, false])
    }

    func testEverythingOnThePageIsListedOnce() throws {
        let (model, undoManager, _) = try Fixtures.open(Self.pdf())
        let page = try XCTUnwrap(model.document.page(at: 0))
        let area = CGRect(x: 100, y: 150, width: 30, height: 30)
        // A mark and a stamp filled in, one of another app, and an object drawn with the vertical toolbar.
        let mark = try XCTUnwrap(FillMark.Drawing(mark: .check, on: page, from: area.origin, to: CGPoint(x: area.maxX, y: area.maxY))
            .stamp(bounds: area, color: .black))
        let object = try XCTUnwrap(PageObject(kind: .rectangle).stamp(bounds: area, color: .black))
        let stamp = PDFAnnotation(bounds: area, forType: .stamp, withProperties: nil)
        model.document.keepAlive(mark.holder)
        model.document.keepAlive(object.holder)
        model.documentMode = .editing
        for annotation in [mark.annotation, stamp, object.annotation] {
            Fixtures.asOneStep(undoManager) { model.apply(.add([PlacedAnnotation(annotation: annotation, page: page)]), actionName: "Add") }
        }
        let layers = model.layers(onPage: 0)
        XCTAssertEqual(layers.filter { $0.annotation.type == "Square" }.count, 6)
        XCTAssertEqual(layers.filter { ["Link", "Polygon"].contains($0.annotation.type) }.count, 2)
        XCTAssertEqual(Set(layers.filter { $0.annotation.type == "Widget" && !$0.isSignedField }.map(\.annotation.fieldName)), ["Name", "Empty"])
        XCTAssertEqual(layers.filter(\.isSignedField).map(\.annotation.fieldName), ["Contract.Signed"])
        XCTAssertEqual(layers.filter { $0.annotation.type == "Stamp" && !$0.isObject }.map(\.id), [ObjectIdentifier(mark.annotation), ObjectIdentifier(stamp)])
        XCTAssertEqual(layers.filter(\.isObject).map(\.id), [ObjectIdentifier(object.annotation)])
        XCTAssertEqual(layers.first?.id, ObjectIdentifier(object.annotation), "an object is under every annotation, as in the file")
        XCTAssertEqual(layers.first?.formInFile, String(localized: "Page Content"))
        XCTAssertEqual(layers.count, page.annotations.count, "each once")

        // The Elements panel has each of them once too, by what it is.
        func elements(_ kind: ElementKind) -> [Layer] { layers.filter { ElementKind(of: $0) == kind } }
        XCTAssertEqual(elements(.annotations).map(\.annotation.type), Array(repeating: "Square", count: 6))
        XCTAssertEqual(elements(.otherAnnotations).map(\.annotation.type), ["Link", "Polygon"])
        XCTAssertEqual(elements(.formFields).map(\.annotation.fieldName), ["Name", "Empty"])
        XCTAssertEqual(elements(.digitalSignatures).map(\.annotation.fieldName), ["Contract.Signed"])
        XCTAssertEqual(elements(.fillIn).map(\.id), [ObjectIdentifier(mark.annotation)])
        XCTAssertEqual(elements(.signatureAndStamp).map(\.id), [ObjectIdentifier(stamp)])
        XCTAssertEqual(elements(.objects).map(\.id), [ObjectIdentifier(object.annotation)])
    }

    /// Fields that list themselves as their own kids are not followed for ever, and a signature among them is found.
    func testSignedFieldsAreNamedInAFileThatLoops() throws {
        let data = Fixtures.handWrittenPDF(objects: [
            "<< /Type /Catalog /Pages 2 0 R /AcroForm << /Fields [4 0 R 5 0 R] >> >>",
            "<< /Type /Pages /Kids [3 0 R] /Count 1 >>",
            "<< /Type /Page /Parent 2 0 R /MediaBox [0 0 300 200] >>",
            "<< /T (Group) /Kids [4 0 R 4 0 R] >>", "<< /T (Alone) /FT /Sig /V << /Type /Sig >> >>",
        ])
        XCTAssertEqual(DigitalSignature.signedFieldNames(in: try XCTUnwrap(PDFDocument(data: data))), ["Alone"])
    }

    /// Looking at the layers and choosing them writes nothing.
    func testChoosingLayersChangesNothing() throws {
        let (model, _, file) = try Fixtures.open(Self.pdf())
        model.documentMode = .editing
        for layer in model.layers(onPage: 0) {
            _ = (layer.title, layer.formInFile, layer.isPrinted)
            XCTAssertEqual(model.canChooseLayer(layer), layer.annotation.shouldDisplay, layer.title)
            model.chooseLayer(layer)
            XCTAssertEqual(model.selectedAnnotation?.annotation === layer.annotation,
                           [0, 4].contains(try squares(model).firstIndex { $0 === layer.annotation }), layer.title)
        }
        XCTAssertEqual(try file.savedData(keepingFile: true), Self.pdf())
    }
}
