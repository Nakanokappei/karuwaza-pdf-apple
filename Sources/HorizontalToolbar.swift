#if os(macOS)
import AppKit
import SwiftUI

/// The horizontal toolbar of a file tab, under the tab bar (as in a browser) unless it was dragged to the
/// bottom of the window or out of it (ToolbarDocking.swift): the sidebar, the find
/// results, the tools that select, the button of the annotation panels, the buttons that open OCR and
/// Organize & Combine Pages, and the Find field. Page navigation, Page Display and zoom are in the status
/// bar along the bottom (`StatusBar`), as in Word.
///
/// The window has no `NSToolbar`: one window holds several documents, and a toolbar that SwiftUI
/// puts on the window came and went with the tabs, changing the window's height. So the row is
/// drawn here, in the document's own view, and the Lounge's tab has none.
struct HorizontalToolbar: View {
    let model: ViewerModel
    @AppStorage(AnnotationDock.isOpenKey) private var isDockOpen = false

    /// The controls need pages: a locked document or one with none has nothing for them to act on.
    private var hasPages: Bool { !model.isLocked && model.pageCount > 0 }

    var body: some View {
        PanelHeading(model: model, name: ToolbarKind.horizontal.localizedName,
                     close: { Toolbars.shared.setOpen(.horizontal, false) }) {
            HStack(spacing: 6) {
                ToolbarGrip(toolbar: .horizontal)
                Group {
                    Button("Sidebar", systemImage: "sidebar.left") { model.isSidebarOpen.toggle() }
                    .help(Text("Sidebar"))
                    Spacer(minLength: 8)
                    FindStatus(model: model)
                    // Needed for whatever is being done, so they are always here rather than in a panel.
                    ForEach(AnnotationTool.selecting) { tool in
                        AnnotationToolToggle(model: model, tool: tool, afterPress: model.returnKeysToPages)
                            .help(Text(tool.title))
                    }
                    Toggle(isOn: Binding(get: { isDockOpen }, set: { isOpen in
                        isDockOpen = isOpen
                        model.returnKeysToPages()
                    })) {
                        ToolbarMenuLabel(title: "Annotation Panels", systemImage: toolPicked?.systemImage
                                         ?? "pencil.tip.crop.circle")
                    }
                    .help(Text("Annotation Panels"))
                    // The icon's own name ("Markup", "Draw") would replace the button's name for VoiceOver.
                    .accessibilityLabel(Text("Annotation Panels"))
                }
                .disabled(!hasPages)
                // Each opens a window of its own, which also takes files: there without pages as well.
                Divider().frame(height: 18)
                OCRButton(model: model).help(Text("OCR"))
                OrganizePagesButton(model: model).help(Text("Organize & Combine Pages"))
                CompressPDFButton(model: model).help(Text("Compress PDF"))
                Divider().frame(height: 18)
                FindField(model: model, text: model.findText, isOpen: model.isFindFieldOpen,
                          focusRequests: model.findFieldFocusRequests)
                    .frame(minWidth: 120, idealWidth: 200, maxWidth: 220)
                    .disabled(!hasPages)
            }
            .labelStyle(.iconOnly)
            .buttonStyle(.borderless)
            .toggleStyle(ToolbarToggleStyle())
            .controlSize(.regular)
        } options: {
            ToolbarMoves(model: model, toolbar: .horizontal)
        }
        .padding(.horizontal, 6)
        .frame(height: 38)
        .coordinateSpace(.named(ToolbarGrip.space))
        .background(Color(nsColor: .windowBackgroundColor))
    }

    /// The tool that draws or fills in, whose icon the panels' button takes: the panels may be
    /// closed or folded while it is picked. The tools that select show it on their own buttons.
    private var toolPicked: AnnotationTool? {
        AnnotationTool.selecting.contains(model.annotationTool) ? nil : model.annotationTool
    }
}

/// An icon of the toolbar that stays pressed while it is on.
struct ToolbarToggleStyle: ToggleStyle {
    func makeBody(configuration: Configuration) -> some View {
        Button { configuration.isOn.toggle() } label: {
            configuration.label
                .frame(width: 26, height: 24)
                .background(configuration.isOn ? Color.accentColor.opacity(0.25) : .clear,
                            in: RoundedRectangle(cornerRadius: 5))
                .contentShape(Rectangle())
        }
        .accessibilityAddTraits(configuration.isOn ? .isSelected : [])
    }
}

/// The label of a toolbar or status bar menu whose icon changes with what is chosen (the
/// annotation tool on the panels' button, the page display, the mode). A symbol image with no description is read out by its symbol name
/// ("rectangle.portrait"), so the icon here carries the menu's name as its description.
struct ToolbarMenuLabel: View {
    let title: String.LocalizationValue
    let systemImage: String

    var body: some View {
        let name = String(localized: title)
        Label {
            Text(name)
        } icon: {
            // A symbol this OS lacks falls back to SwiftUI's own image (and its name).
            if let image = NSImage(systemSymbolName: systemImage, accessibilityDescription: name) {
                Image(nsImage: image)
            } else {
                Image(systemName: systemImage)
            }
        }
    }
}

/// The Find field: AppKit's search field, as the toolbar's search field was.
///
/// - Return searches (`ViewerModel.find`), the ✕ in the field clears the results.
/// - Find (⌘F) puts the cursor in it with the text selected, also when it has the cursor already.
/// - Esc clears it and the results, and gives the keys back to the pages.
/// - Find Next and Find Previous (⌘G, ⇧⌘G) are menu commands, and work from the field as well.
private struct FindField: NSViewRepresentable {
    let model: ViewerModel
    let text: String
    let isOpen: Bool
    let focusRequests: Int

    func makeCoordinator() -> Coordinator {
        // Find opened the toolbar for this field: to it that is the same as being opened now.
        let isOpenedWithToolbar = model.isToolbarOpenedForFind
        model.isToolbarOpenedForFind = false
        return Coordinator(model: model, isOpen: isOpen && !isOpenedWithToolbar, focusRequests: focusRequests)
    }

    func makeNSView(context: Context) -> NSSearchField {
        let field = NSSearchField()
        field.placeholderString = String(localized: "Find")
        field.setAccessibilityLabel(String(localized: "Find"))
        // The action comes on Return and on the ✕, not with each key typed.
        field.sendsWholeSearchString = true
        field.sendsSearchStringImmediately = false
        field.target = context.coordinator
        field.action = #selector(Coordinator.search(_:))
        field.delegate = context.coordinator
        field.stringValue = text
        return field
    }

    func updateNSView(_ field: NSSearchField, context: Context) {
        let coordinator = context.coordinator
        coordinator.model = model
        if field.stringValue != text { field.stringValue = text }
        // Find opens the field (`isFindFieldOpen` turned true) or, while open, asks for the cursor
        // again (`findFieldFocusRequests`). What the model had when this view was made does not
        // count: a document read again keeps an open field, but not the cursor in it.
        let isNewlyOpened = isOpen && !coordinator.isOpen
        let isFocusAsked = focusRequests != coordinator.focusRequests
        coordinator.isOpen = isOpen
        coordinator.focusRequests = focusRequests
        if isNewlyOpened || isFocusAsked {
            // The text is selected, so typing replaces the search.
            DispatchQueue.main.async { Self.takeCursor(field) }
        }
    }

    private static func takeCursor(_ field: NSSearchField) {
        if let editor = field.currentEditor() {
            editor.selectAll(nil)
        } else {
            // A text field that takes the cursor selects its text.
            field.window?.makeFirstResponder(field)
        }
        // The toolbar may float in a window of its own. That takes the keys only once there is a text field
        // in it that needs them.
        if let panel = field.window as? FloatingPanel { panel.makeKeyAndOrderFront(nil) }
    }

    @MainActor
    final class Coordinator: NSObject, NSSearchFieldDelegate {
        var model: ViewerModel
        /// What the model said when this view was last updated.
        var isOpen: Bool
        var focusRequests: Int

        init(model: ViewerModel, isOpen: Bool, focusRequests: Int) {
            self.model = model
            self.isOpen = isOpen
            self.focusRequests = focusRequests
        }

        /// Return, or the ✕: searches for the text in the field, or goes on to the next match when it
        /// is found already, or clears the results if empty.
        @objc func search(_ field: NSSearchField) {
            model.findText = field.stringValue
            model.findOrGoToNextMatch()
        }

        func controlTextDidBeginEditing(_ notification: Notification) {
            // Clicked into, rather than opened by Find: the search is open all the same. Noted here
            // first, so that the update does not select the text being typed.
            isOpen = true
            if !model.isFindFieldOpen { model.isFindFieldOpen = true }
        }

        func controlTextDidChange(_ notification: Notification) {
            guard let field = notification.object as? NSSearchField else { return }
            // Clearing the field removes the highlights (DocumentView watches `findText`).
            model.findText = field.stringValue
        }

        func control(_ control: NSControl, textView: NSTextView, doCommandBy selector: Selector) -> Bool {
            guard selector == #selector(NSResponder.cancelOperation(_:)) else { return false }
            // Esc ends the search: no text, no highlights, the keys back on the pages.
            control.stringValue = ""
            model.findText = ""
            model.clearFind()
            model.isFindFieldOpen = false
            model.returnKeysToPages()
            return true
        }
    }
}
#endif
