import PDFKit
import SwiftUI

/// The value one form widget shows, kept so Clear Form can be undone.
struct FieldValue {
    let widget: PDFAnnotation
    let text: String?
    let state: PDFWidgetCellState

    /// Reads what the widget shows now.
    init(of widget: PDFAnnotation) {
        self.widget = widget
        text = widget.widgetStringValue
        state = widget.buttonWidgetState
    }

    /// Puts the value back on the widget.
    func restore() {
        // Buttons keep their value as an on/off state; text and choice fields as a string.
        if widget.widgetFieldType == .button {
            widget.buttonWidgetState = state
        } else {
            widget.widgetStringValue = text ?? ""
        }
    }
}

extension ViewerModel {
    /// True when the document has form fields that Clear Form can empty.
    var hasFormFields: Bool {
        // Refresh the answer only after page edits, since looking means reading every page.
        if let cache = formFieldCache, cache.revision == revision { return cache.hasFields }
        let hasFields = !fillableWidgets().isEmpty
        formFieldCache = (revision, hasFields)
        return hasFields
    }

    /// Shows the first field the person can fill, for the status bar's Form.
    func goToFirstFormField() {
        guard let widget = fillableWidgets().first, let page = widget.page else { return }
        navigate(to: page) { go($0, toShow: widget.bounds, on: page) }
    }

    /// Empties every field the person can fill and turns its check boxes and radio buttons off.
    func clearForm() {
        // Filling in the form, and so clearing it, is Viewing's (DocumentMode.swift).
        guard canFillForms else { return }
        let widgets = fillableWidgets()
        guard !widgets.isEmpty else { return }
        let previousValues = widgets.map(FieldValue.init(of:))
        for widget in widgets { clear(widget) }
        registerUndoOfClearForm(restoring: previousValues)
    }

    /// Registers the undo that restores the given values, whose own undo clears the form again.
    /// The pages are redrawn here too, so both the clearing and every undo or redo show at once.
    private func registerUndoOfClearForm(restoring values: [FieldValue]) {
        showSavingNoticeForForm()
        registerUndo(actionName: String(localized: "Clear Form"), isAddedToFile: true) { model in
            let clearedValues = values.map { FieldValue(of: $0.widget) }
            // Radio buttons share one field value, so turning one off after its sibling went
            // on would switch the sibling off too: put back every off state first.
            let offFirst = values.filter { $0.state == .offState } + values.filter { $0.state != .offState }
            for value in offFirst { value.restore() }
            // Registering the way back redraws the restored pages.
            model.registerUndoOfClearForm(restoring: clearedValues)
        }
        redrawPages(of: values.map(\.widget))
    }

    /// Tells the person when Save cannot add what is in the form to the file. Not while they type: the
    /// notice would take them out of the field, and an emptied field is often about to be filled again.
    func showSavingNoticeForForm() {
        guard canFillForms, !isTypingInFormField, hasFormFields else { return }
        showSavingNoticeIfNeeded { $0.obstacle(toFormOf: document) }
    }

    /// Text, check box, radio button and choice widgets the person can fill, on every page.
    private func fillableWidgets() -> [PDFAnnotation] {
        var widgets: [PDFAnnotation] = []
        for pageIndex in 0..<document.pageCount {
            guard let page = document.page(at: pageIndex) else { continue }
            for annotation in page.annotations where annotation.type == "Widget" {
                // Read-only and hidden fields are the form's own (totals, helpers), not entries.
                if annotation.isReadOnly || !annotation.shouldDisplay { continue }
                // A push button only starts an action, so there is nothing of it to clear.
                if annotation.widgetFieldType == .button && annotation.widgetControlType == .pushButtonControl {
                    continue
                }
                widgets.append(annotation)
            }
        }
        return widgets
    }

    /// Empties a text or choice field, or turns a check box or radio button off.
    /// The form's own defaults (/DV) are not used: PDFKit overwrites them with the current
    /// values whenever it saves, so after one save they no longer say what the form started with.
    private func clear(_ widget: PDFAnnotation) {
        if widget.widgetFieldType == .button {
            widget.buttonWidgetState = .offState
        } else {
            widget.widgetStringValue = ""
        }
    }

    /// Redraws the pages the widgets are on; views learn of the change from registerUndo's count.
    private func redrawPages(of widgets: [PDFAnnotation]) {
        let pages = Set(widgets.compactMap(\.page))
        for page in pages { pdfView?.annotationsChanged(on: page) }
    }
}

/// The Clear Form command, shared by the Edit menu and the iOS page menu.
struct ClearFormButton: View {
    let model: ViewerModel

    var body: some View {
        Button("Clear Form", systemImage: "eraser") { model.clearForm() }
            .disabled(!model.canFillForms || !model.hasFormFields)
    }
}

/// Adds Clear Form, Recognize Text and OCR to the Edit menu of the focused window.
struct FormCommands: Commands {
    @MenuViewerModel private var model

    var body: some Commands {
        CommandGroup(after: .pasteboard) {
            Divider()
            // Without a focused document there is no form to clear.
            if let model {
                ClearFormButton(model: model)
                RecognizeTextButton(model: model)
            } else {
                Button("Clear Form") {}.disabled(true)
                Button("Recognize Text") {}.disabled(true)
            }
            // On the Mac it also reads files, with no document open.
            OCRButton(model: model)
        }
    }
}
