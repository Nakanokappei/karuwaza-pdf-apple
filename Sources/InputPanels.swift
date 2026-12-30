import SwiftUI

/// The panels of one window that hold input not in the document yet, such as the comment editor,
/// Document Info or Rename Bookmark. What is typed there is in the panel alone until its button
/// is pressed, and reading the file again would take the panel away with it, so a change made
/// elsewhere waits until none is open (see `DocumentView.fileChangedElsewhere`).
@MainActor
@Observable
final class InputPanels {
    /// Each open panel under an id of its own, so one reported twice still counts once.
    private var openPanels: Set<UUID> = []

    var isAnyOpen: Bool { !openPanels.isEmpty }

    fileprivate func set(_ id: UUID, isOpen: Bool) {
        // Unchanged panels are left alone: writing the set would draw the window again.
        guard openPanels.contains(id) != isOpen else { return }
        if isOpen { openPanels.insert(id) } else { openPanels.remove(id) }
    }
}

extension View {
    /// Marks this view as a panel with input of the person's own. A sheet's content is one for as
    /// long as it is there; an alert has no view to ask, so the view that opens it tells `isOpen`.
    func holdsInput(while isOpen: Bool = true) -> some View {
        modifier(InputPanel(isOpen: isOpen))
    }
}

/// Tells the window's `InputPanels` when this panel opens and when it has gone.
private struct InputPanel: ViewModifier {
    let isOpen: Bool
    @State private var id = UUID()
    @Environment(InputPanels.self) private var inputPanels: InputPanels?

    func body(content: Content) -> some View {
        content
            .onAppear { inputPanels?.set(id, isOpen: isOpen) }
            .onChange(of: isOpen) { _, isOpen in inputPanels?.set(id, isOpen: isOpen) }
            #if os(macOS)
            .background(SheetEndReader { inputPanels?.set(id, isOpen: false) })
            #endif
            // For a sheet this comes after it has slid away, when the next alert can open.
            .onDisappear { inputPanels?.set(id, isOpen: false) }
    }
}

#if os(macOS)
/// Runs `ended` as soon as the sheet this view is in has closed. SwiftUI calls `onDisappear` on a
/// closed sheet's content only with the window's next event, and in a window behind other apps
/// that was the person's next click, so a change made elsewhere kept waiting for it.
private struct SheetEndReader: NSViewRepresentable {
    let ended: @MainActor () -> Void

    func makeNSView(context: Context) -> ReaderView { ReaderView() }

    func updateNSView(_ view: ReaderView, context: Context) { view.ended = ended }

    final class ReaderView: NSView {
        var ended: (@MainActor () -> Void)?

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            // Every sheet's end is told here, whichever window it was on.
            NotificationCenter.default.removeObserver(self)
            guard window != nil else { return }
            NotificationCenter.default.addObserver(self, selector: #selector(sheetEnded(_:)),
                                                   name: NSWindow.didEndSheetNotification, object: nil)
        }

        @objc private func sheetEnded(_ notification: Notification) {
            // The notification names the window that had the sheet, and this view's sheet still knows
            // that window, so another document's sheet does not count.
            guard let parent = window?.sheetParent, notification.object as? NSWindow === parent else { return }
            ended?()
        }
    }
}
#endif
