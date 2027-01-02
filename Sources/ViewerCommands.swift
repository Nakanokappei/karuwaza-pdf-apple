import SwiftUI

/// Menu-bar commands (and iPad hardware-keyboard shortcuts) for the focused PDF window.
struct ViewerCommands: Commands {
    @MenuViewerModel private var model

    var body: some Commands {
        CommandGroup(replacing: .printItem) {
            Button("Print…") { model?.printDocument() }
                .keyboardShortcut("p", modifiers: .command)
                .disabled(!(model?.canPrint ?? false))
        }
        CommandMenu("Go") {
            Button("Previous Page") { model?.goToPreviousPage() }
                .keyboardShortcut(.upArrow, modifiers: [.command, .option])
                .disabled(!(model?.canGoToPreviousPage ?? false))
            Button("Next Page") { model?.goToNextPage() }
                .keyboardShortcut(.downArrow, modifiers: [.command, .option])
                .disabled(!(model?.canGoToNextPage ?? false))
            Divider()
            Button("First Page") { model?.goToFirstPage() }
                .keyboardShortcut(.upArrow, modifiers: .command)
                .disabled(model == nil)
            Button("Last Page") { model?.goToLastPage() }
                .keyboardShortcut(.downArrow, modifiers: .command)
                .disabled(model == nil)
        }
        #if os(iOS)
        // Not at `.textEditing` as on the Mac: using that place on iPadOS 26 also brings in the
        // system's own Find submenu, which has the same keys. UIKit then drops these items as
        // duplicates, and the system's stay dimmed because nothing here answers them.
        CommandGroup(after: .pasteboard) {
            findButtons
        }
        #else
        CommandGroup(after: .textEditing) {
            findButtons
        }
        #endif
        CommandGroup(after: .toolbar) {
            Button("Zoom In") { model?.zoomIn() }
                .keyboardShortcut("+", modifiers: .command)
                .disabled(model == nil)
            Button("Zoom Out") { model?.zoomOut() }
                .keyboardShortcut("-", modifiers: .command)
                .disabled(model == nil)
            Button("Actual Size") { model?.zoomToActualSize() }
                .keyboardShortcut("0", modifiers: .command)
                .disabled(model == nil)
            Button("Zoom to Fit") { model?.zoomToFit() }
                .keyboardShortcut("9", modifiers: .command)
                .disabled(model == nil)
            Divider()
            // The layout options act on the focused window; with none there is nothing to show.
            if let model {
                PageDisplayOptions(model: model)
                Divider()
                Menu("Mode") { DocumentModeOptions(model: model) }
                    .disabled(model.isLocked)
                FocusButton(model: model)
                #if os(macOS)
                Divider()
                Toggle("Show Panels", isOn: Bindable(model).arePanelsOpen)
                    .keyboardShortcut("s", modifiers: [.command, .control])
                ToolbarToggles()
                PanelsMenu(model: model, hasToolbars: false)
                #endif
            }
        }
    }

    /// Find, then the steps through the matches of the last search, which stay off until a
    /// search has found something.
    @ViewBuilder
    private var findButtons: some View {
        // The search field has no key of its own, so this item opens it.
        #if os(macOS)
        // On the Lounge's tab it goes to the search of its list, which is there once it has files.
        let loungeSearch = OpenHistory.shared.files.isEmpty ? nil : KeyDocumentWindow.shared.loungeSearch
        Button("Find") {
            if let model { model.openFindField() } else { loungeSearch?.fieldFocusRequests += 1 }
        }
        .keyboardShortcut("f", modifiers: .command)
        .disabled(model == nil && loungeSearch == nil)
        #else
        // While the Lounge is over the document, it goes to the search of the Lounge's list.
        Button("Find") {
            if let loungeSearch = model?.loungeSearch {
                loungeSearch.fieldFocusRequests += 1
            } else {
                model?.openFindField()
            }
        }
        .keyboardShortcut("f", modifiers: .command)
        .disabled(model == nil)
        #endif
        Button("Find Next") { model?.findNext() }
            .keyboardShortcut("g", modifiers: .command)
            .disabled(model?.currentMatchIndex == nil)
        Button("Find Previous") { model?.findPrevious() }
            .keyboardShortcut("g", modifiers: [.command, .shift])
            .disabled(model?.currentMatchIndex == nil)
    }
}

/// Puts the cursor back in the Find field when Find (⌘F) is used while the search is open.
///
/// Opening the search (`isPresented`) does this only the first time: the search stays open after
/// it is run and the pages are tapped, so setting it again changes nothing. Closing and reopening
/// it would clear the typed text and the matches.
struct FindFieldFocus: ViewModifier {
    let model: ViewerModel
    @FocusState private var isFindFieldFocused: Bool

    func body(content: Content) -> some View {
        // `searchFocused` came with iOS 18 and macOS 15; before that only the first ⌘F works.
        if #available(iOS 18, macOS 15, *) {
            content
                .searchFocused($isFindFieldFocused)
                .onChange(of: model.findFieldFocusRequests) { isFindFieldFocused = true }
        } else {
            content
        }
    }
}
