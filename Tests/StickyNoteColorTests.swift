import PDFKit
import XCTest
@testable import KaruwazaPDF

/// The one color chosen for sticky notes, which every kind of them gets (StickyNote.swift).
@MainActor
final class StickyNoteColorTests: XCTestCase {
    private static let tools: [AnnotationTool] = [.note, .paperStickyNote, .arrowStickyNote, .filmStickyNote, .callout]

    /// Each kind is placed in the color picked, can be given every color afterwards, one undo step
    /// each, and has it in the saved file.
    func testEveryKindGetsThePickedColorAndAnyOther() throws {
        for tool in Self.tools {
            let blank = Fixtures.document(pages: [{ _ in }], mediaBox: CGRect(x: 0, y: 0, width: 595, height: 842))
            let (model, undoManager, file) = try Fixtures.open(try XCTUnwrap(blank.dataRepresentation()))
            model.documentMode = .reviewing
            let view = PDFView(frame: CGRect(x: 0, y: 0, width: 600, height: 850))
            view.document = file.pdf
            view.layoutDocumentView()
            model.attach(view)
            let page = try XCTUnwrap(file.pdf.page(at: 0))
            // The general color is not for sticky notes.
            model.annotationColor = .black
            model.stickyNoteColor = .pink
            model.annotationTool = tool
            let points = [CGPoint(x: 200, y: 300), CGPoint(x: 330, y: 420)].map { view.convert($0, from: page) }
            Fixtures.asOneStep(undoManager) { model.addDrawing(from: points) }
            model.editingComment = nil
            func note() throws -> PDFAnnotation { try XCTUnwrap(page.annotations.first { $0.type != "Popup" }) }
            try assertColor(.pink, of: note(), tool)
            var previous = StickyNoteColor.pink
            for color in StickyNoteColor.allCases where color != .pink {
                Fixtures.asOneStep(undoManager) { model.setStickyNoteColor(color, of: try! note()) }
                try assertColor(color, of: note(), tool)
                undoManager.undo()
                try assertColor(previous, of: note(), tool)
                undoManager.redo()
                previous = color
            }
            let saved = try XCTUnwrap(file.pdf.dataRepresentation().flatMap(PDFDocument.init(data:)))
            // The colors were tried in order, so the file has the last one.
            try assertColor(.purple, of: XCTUnwrap(saved.page(at: 0)?.annotations.first { $0.type != "Popup" }), tool)
        }
    }

    /// The annotation's own color and, for those that draw themselves, the one they are drawn in.
    private func assertColor(_ color: StickyNoteColor, of annotation: PDFAnnotation, _ tool: AnnotationTool) throws {
        XCTAssertTrue(ViewerModel.hasStickyNoteColor(annotation), tool.rawValue)
        XCTAssertEqual(FillInStamp.stickyNote(of: annotation)?.stickyNoteColor, tool == .note ? nil : color, tool.rawValue)
        guard tool == .note else { return }
        let actual = try XCTUnwrap(annotation.color.usingColorSpace(.sRGB))
        XCTAssertEqual(actual.redComponent, color.components.red, accuracy: 0.02, tool.rawValue)
        XCTAssertEqual(actual.greenComponent, color.components.green, accuracy: 0.02, tool.rawValue)
        XCTAssertEqual(actual.blueComponent, color.components.blue, accuracy: 0.02, tool.rawValue)
    }
}
