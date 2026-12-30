import PDFKit
import XCTest
@testable import KaruwazaPDF

/// Clear Form empties what a person can fill in, and Undo brings it back.
@MainActor
final class FormTests: XCTestCase {
    func testClearFormAndUndo() throws {
        let document = Fixtures.formDocument(text: "Karuwaza", isChecked: true)
        let (model, undoManager) = Fixtures.model(for: document, mode: .viewing)
        let widgets = try XCTUnwrap(document.page(at: 0)).annotations.filter { $0.type == "Widget" }
        let textField = try XCTUnwrap(widgets.first { $0.widgetFieldType == .text })
        let checkbox = try XCTUnwrap(widgets.first { $0.widgetFieldType == .button })
        XCTAssertTrue(model.hasFormFields)

        Fixtures.asOneStep(undoManager) { model.clearForm() }
        XCTAssertEqual(textField.widgetStringValue ?? "", "")
        XCTAssertEqual(checkbox.buttonWidgetState, .offState)

        undoManager.undo()
        XCTAssertEqual(textField.widgetStringValue, "Karuwaza")
        XCTAssertEqual(checkbox.buttonWidgetState, .onState)
    }
}
