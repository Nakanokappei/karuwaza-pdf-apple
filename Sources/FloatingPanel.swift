#if os(macOS)
import AppKit
import SwiftUI

// The window of a panel (Panels.swift) or toolbar (ToolbarDocking.swift) that floats, and what takes the mouse on a
// heading.

/// A window that floats over the documents' windows: a group of panels' or a toolbar's.
class FloatingPanel: NSPanel {
    init<Content: View>(_ content: Content, title: String) {
        super.init(contentRect: CGRect(x: 0, y: 0, width: Panels.floatingWidth, height: 30),
                   styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        // Before there is any content, which asks for the undo manager: a window whose delegate gives none then
        // makes an empty one, and keeps to it.
        if let ownDelegate = self as? NSWindowDelegate { delegate = ownDelegate }
        isFloatingPanel = true
        // A click leaves the keys with the document. Only the keyboard's own way to it (⌃F6) or a text
        // field makes it the key window; `returnKeysToPages` gives the keys back from there.
        becomesKeyOnlyIfNeeded = true
        // Also over a window in full screen, and with the document to its space.
        collectionBehavior = [.fullScreenAuxiliary, .moveToActiveSpace]
        isMovable = false
        isRestorable = false
        isReleasedWhenClosed = false
        animationBehavior = .utilityWindow
        isOpaque = false
        backgroundColor = .clear
        hasShadow = true
        self.title = title
        let view = PanelHostingView(rootView: content)
        contentView = view
        setContentSize(view.fittingSize)
    }

    /// A window with no title bar says no by itself.
    override var canBecomeKey: Bool { true }

    /// Shows the panel for another document, or for the same one after a change.
    func show<Content: View>(_ content: Content) {
        (contentView as? PanelHostingView<Content>)?.rootView = content
    }

    /// Closes the window and lets go of the document.
    func discard() {
        close()
        contentView = nil
    }
}

private final class PanelHostingView<Content: View>: NSHostingView<Content> {
    /// The first click acts, as the panel never becomes the key window by it.
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
}

/// Lies over a panel's heading, a tab or a toolbar's grip, and takes the mouse there.
struct PanelHeadingDragArea: NSViewRepresentable {
    let click: () -> Void
    var doubleClick: () -> Void = {}
    /// Told of the pointer and of the heading's top left corner, both on the screen.
    let drag: (CGPoint, CGPoint) -> Void

    func makeNSView(context: Context) -> PanelHeadingDragView { PanelHeadingDragView() }

    func updateNSView(_ view: PanelHeadingDragView, context: Context) {
        view.isEnabled = context.environment.isEnabled
        view.click = click
        view.doubleClick = doubleClick
        view.drag = drag
    }
}

final class PanelHeadingDragView: ClickOrDragView {
    var isEnabled = true
    var click: () -> Void = {}
    var doubleClick: () -> Void = {}
    /// Told of the pointer and of the heading's top left corner, both on the screen.
    var drag: (CGPoint, CGPoint) -> Void = { _, _ in }

    override func clicked() {
        if isEnabled { click() }
    }

    override func mouseUp(with event: NSEvent) {
        super.mouseUp(with: event)
        if isEnabled, event.clickCount == 2 { doubleClick() }
    }

    override func dragBegan(from event: NSEvent) {
        guard isEnabled, let window else { return }
        let frame = window.convertToScreen(convert(bounds, to: nil))
        drag(window.convertPoint(toScreen: event.locationInWindow), CGPoint(x: frame.minX, y: frame.maxY))
    }
}
#endif
