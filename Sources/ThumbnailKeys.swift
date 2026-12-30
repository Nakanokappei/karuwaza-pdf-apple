#if os(macOS)
import SwiftUI

/// Gives the thumbnails the keyboard on the Mac: the arrow keys, Delete, and Edit > Delete. It lies
/// behind them, and a click on a thumbnail makes it the window's first responder.
///
/// An AppKit view, not SwiftUI's `focusable`: with that, SwiftUI also took the page number field
/// for being typed in after a click here, and its number no longer followed the pages. The rest
/// of the window goes by the first responder too (`ViewerModel.returnKeysToPages`).
struct ThumbnailKeys: NSViewRepresentable {
    /// Whether the keyboard is here; setting it to true takes the keyboard.
    @Binding var hasKeys: Bool
    /// An arrow key, with whether Shift is held.
    let move: (MoveCommandDirection, Bool) -> Void
    let delete: () -> Void

    func makeNSView(context: Context) -> KeyView { KeyView() }

    func updateNSView(_ view: KeyView, context: Context) {
        view.keysChanged = { hasKeys = $0 }
        view.move = move
        view.delete = delete
        if hasKeys, let window = view.window, window.firstResponder !== view { window.makeFirstResponder(view) }
    }

    final class KeyView: NSView {
        var keysChanged: (Bool) -> Void = { _ in }
        var move: (MoveCommandDirection, Bool) -> Void = { _, _ in }
        var delete: () -> Void = {}

        override var acceptsFirstResponder: Bool { true }

        // Told on the next turn: the first responder may change while SwiftUI updates its views.
        override func becomeFirstResponder() -> Bool { tellKeys(true) }
        override func resignFirstResponder() -> Bool { tellKeys(false) }

        private func tellKeys(_ hasKeys: Bool) -> Bool {
            DispatchQueue.main.async { [weak self] in
                guard let self, hasKeys == (window?.firstResponder === self) else { return }
                keysChanged(hasKeys)
            }
            return true
        }

        /// Turns the key into one of the commands below, by the person's key bindings.
        override func keyDown(with event: NSEvent) { interpretKeyEvents([event]) }

        override func moveUp(_ sender: Any?) { move(.up, false) }
        override func moveDown(_ sender: Any?) { move(.down, false) }
        override func moveLeft(_ sender: Any?) { move(.left, false) }
        override func moveRight(_ sender: Any?) { move(.right, false) }
        override func moveUpAndModifySelection(_ sender: Any?) { move(.up, true) }
        override func moveDownAndModifySelection(_ sender: Any?) { move(.down, true) }
        override func moveLeftAndModifySelection(_ sender: Any?) { move(.left, true) }
        override func moveRightAndModifySelection(_ sender: Any?) { move(.right, true) }
        override func deleteBackward(_ sender: Any?) { delete() }
        override func deleteForward(_ sender: Any?) { delete() }
        /// Edit > Delete.
        @objc func delete(_ sender: Any?) { delete() }

        /// Page Up, Page Down, Home and End scroll the thumbnails; other keys do nothing here.
        override func doCommand(by selector: Selector) {
            guard let scrollView = enclosingScrollView, let pages = scrollView.documentView else { return }
            let height = scrollView.documentVisibleRect.height
            switch selector {
            case #selector(scrollPageDown(_:)), #selector(pageDown(_:)): scrollView.scrollDown(by: height)
            case #selector(scrollPageUp(_:)), #selector(pageUp(_:)): scrollView.scrollDown(by: -height)
            case #selector(scrollToEndOfDocument(_:)): scrollView.scrollDown(by: pages.frame.height)
            case #selector(scrollToBeginningOfDocument(_:)): scrollView.scrollDown(by: -pages.frame.height)
            default:
                if responds(to: selector) { perform(selector, with: nil) }
            }
        }

        override func insertText(_ insertString: Any) {}
    }
}
#endif
