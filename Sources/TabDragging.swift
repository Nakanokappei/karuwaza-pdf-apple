#if os(macOS)
import AppKit
import SwiftUI

// Dragging file tabs, as in a browser: along the tab bar to put them in another order, onto another
// window's tab bar to move them there, or out of every window to make a new window for them. The
// document is not closed on the way: its edits, its undo steps and its edited mark go with the tab,
// and so does its view, with its page and zoom. The Lounge's tab is never dragged, and no file tab
// goes to its right.
//
// AppKit's own dragging (`NSDraggingSession`) is used, not SwiftUI's `onDrag`: the image follows
// the pointer out of the window and across screens, and only AppKit tells where a drag ended that
// nothing took, which is how a tab dropped outside the windows gets its new window.

/// The one drag of a file tab under way, which the tab bars read to show where it would go.
@MainActor
@Observable
final class TabDragging: NSObject {
    static let shared = TabDragging()

    /// What a file tab's drag puts on the pasteboard: a token for this drag only, so that a drag
    /// from another copy of the app, which has the same type, is not taken for one of ours.
    static let pasteboardType = NSPasteboard.PasteboardType("com.nakanokappei.KaruwazaPDF.file-tab")

    /// The file tab being dragged; nil when none is.
    private(set) var draggedTab: FileTab?
    /// The window whose tab bar the drag is over, and where in its file tabs the tab would go
    /// (the index it would stand at, counted before it is taken out of its place).
    private(set) var dropTarget: (controller: TabbedWindowController, index: Int)?
    @ObservationIgnored private var token = ""

    /// Starts dragging a file tab from where the mouse went down on it.
    func beginDragging(_ tab: FileTab, from view: NSView, event: NSEvent, image: NSImage) {
        guard draggedTab == nil else { return }
        token = UUID().uuidString
        let item = NSPasteboardItem()
        item.setString(token, forType: Self.pasteboardType)
        let draggingItem = NSDraggingItem(pasteboardWriter: item)
        draggingItem.setDraggingFrame(view.bounds, contents: image)
        draggedTab = tab
        let session = view.beginDraggingSession(with: [draggingItem], event: event, source: self)
        // A tab dropped outside the windows stays where it was dropped, in its new window.
        session.animatesToStartingPositionsOnCancelOrFail = false
    }

    /// Whether a drag is one of our file tabs', and which.
    func draggedTab(in info: NSDraggingInfo) -> FileTab? {
        guard let draggedTab, info.draggingPasteboard.string(forType: Self.pasteboardType) == token else {
            return nil
        }
        return draggedTab
    }

    // MARK: Over a tab bar

    /// The drag moved over a window's tab bar: shows where the tab would go.
    func dragMoved(over controller: TabbedWindowController, index: Int) {
        if dropTarget?.controller !== controller || dropTarget?.index != index {
            dropTarget = (controller, index)
        }
    }

    /// The drag left a window's tab bar.
    func dragLeft(_ controller: TabbedWindowController) {
        if dropTarget?.controller === controller { dropTarget = nil }
    }

    /// The tab was dropped on a window's tab bar: it goes there, at `index`, and is chosen.
    func drop(_ tab: FileTab, on controller: TabbedWindowController, at index: Int) {
        dropTarget = nil
        if tab.windowController === controller {
            controller.move(tab, to: index)
            controller.select(tab)
        } else {
            tab.windowController?.takeOut(tab)
            controller.add(tab, at: index)
        }
        controller.showWindow(nil)
    }

    // MARK: Outside the windows

    /// A tab dropped where no window is gets a new window, with its Lounge, whose tab bar is under
    /// the pointer, as big as the window it came from, or as that was before full screen. Dropped on
    /// a window but not on its tab bar, or with Escape, it stays where it was.
    private func dragEnded(_ tab: FileTab, at screenPoint: NSPoint) {
        let isOverWindow = NSApp.windows.contains { window in
            // A window in full screen in another space counts as visible, though nobody sees it.
            window.isVisible && window.isOnActiveSpace && window.windowController is TabbedWindowController
                && window.frame.contains(screenPoint)
        }
        guard !isOverWindow, !Self.isEscapeDown, let source = tab.windowController else { return }
        source.takeOut(tab)
        let controller = TabbedWindowController.openNewWindow()
        if let window = controller.window,
           let screen = NSScreen.screens.first(where: { $0.frame.contains(screenPoint) }) ?? window.screen {
            window.setFrame(Self.newWindowFrame(size: source.sizeOutsideFullScreen, tabDroppedAt: screenPoint,
                                                leadingInset: controller.tabs.leadingInset,
                                                barHeight: controller.tabs.barHeight,
                                                visibleFrame: screen.visibleFrame), display: true)
        }
        controller.add(tab)
        controller.showWindow(nil)
    }

    /// Where the new window of a tab dropped outside the windows goes: the new tab, its first, comes
    /// under the pointer, a little in from its left end. Where that would put a part of the window
    /// off the screen, it moves in as far as needed, and a window bigger than the screen has room
    /// for is made smaller: AppKit's own `constrainFrameRect` leaves the sides off the screen.
    static func newWindowFrame(size: NSSize, tabDroppedAt point: NSPoint, leadingInset: CGFloat,
                               barHeight: CGFloat, visibleFrame: NSRect) -> NSRect {
        let width = min(size.width, visibleFrame.width), height = min(size.height, visibleFrame.height)
        let x = point.x - leadingInset - 40, y = point.y + barHeight / 2 - height
        return NSRect(x: min(max(x, visibleFrame.minX), visibleFrame.maxX - width),
                      y: min(max(y, visibleFrame.minY), visibleFrame.maxY - height),
                      width: width, height: height)
    }

    /// Escape ends a drag as a drop on nothing does; it is still down when AppKit tells of the end.
    private static var isEscapeDown: Bool {
        CGEventSource.keyState(.combinedSessionState, key: 53)
    }
}

extension TabDragging: NSDraggingSource {
    nonisolated func draggingSession(_ session: NSDraggingSession,
                                     sourceOperationMaskFor context: NSDraggingContext) -> NSDragOperation {
        // Only within this app: another app takes nothing from a tab.
        context == .withinApplication ? .move : []
    }

    nonisolated func draggingSession(_ session: NSDraggingSession, endedAt screenPoint: NSPoint,
                                     operation: NSDragOperation) {
        MainActor.assumeIsolated {
            let tab = draggedTab
            draggedTab = nil
            dropTarget = nil
            if operation.isEmpty, let tab { dragEnded(tab, at: screenPoint) }
        }
    }
}

// MARK: The tab bar as where tabs are dropped

/// The tab bar's hosting view, which takes the file tabs dropped on it.
final class TabBarHostingView: NSHostingView<TabBar> {
    private weak var controller: TabbedWindowController?

    init(tabs: WindowTabs, controller: TabbedWindowController) {
        self.controller = controller
        super.init(rootView: TabBar(tabs: tabs, controller: controller))
        registerForDraggedTypes([TabDragging.pasteboardType])
    }

    @available(*, unavailable)
    required init(rootView: TabBar) { fatalError("made with its window controller") }

    /// The tabs are dragged, not the window. A view SwiftUI puts around an AppKit view (the one a
    /// tab's drag starts from) says the window may be moved from it, so AppKit moved the window
    /// along with the pointer while a tab was dragged, whatever the views inside said. So AppKit
    /// moves the window from nowhere, and the empty parts of the row move it themselves
    /// (`TitleBarAreaView`, `performDrag`), as the system's title bar does.
    override var mouseDownCanMoveWindow: Bool { false }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        window?.isMovable = false
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("not made from a nib") }

    override func draggingEntered(_ sender: NSDraggingInfo) -> NSDragOperation {
        dragMoved(sender)
    }

    override func draggingUpdated(_ sender: NSDraggingInfo) -> NSDragOperation {
        dragMoved(sender)
    }

    override func draggingExited(_ sender: NSDraggingInfo?) {
        if let controller { TabDragging.shared.dragLeft(controller) }
    }

    override func prepareForDragOperation(_ sender: NSDraggingInfo) -> Bool {
        TabDragging.shared.draggedTab(in: sender) != nil
    }

    override func performDragOperation(_ sender: NSDraggingInfo) -> Bool {
        guard let controller, let tab = TabDragging.shared.draggedTab(in: sender) else { return false }
        TabDragging.shared.drop(tab, on: controller, at: insertionIndex(of: sender))
        return true
    }

    override func concludeDragOperation(_ sender: NSDraggingInfo?) {
        if let controller { TabDragging.shared.dragLeft(controller) }
    }

    private func dragMoved(_ sender: NSDraggingInfo) -> NSDragOperation {
        // While a sheet is up on the window, its document keeps its tab chosen (see `forNewTab`), so
        // no tab is taken in.
        guard let controller, window?.attachedSheet == nil,
              TabDragging.shared.draggedTab(in: sender) != nil else { return [] }
        TabDragging.shared.dragMoved(over: controller, index: insertionIndex(of: sender))
        return .move
    }

    /// Where among the file tabs a tab dropped here would go: before the tab whose middle is right
    /// of the pointer. Over the Lounge's tab, +, or the empty part, it is after the last file tab,
    /// still left of the Lounge's.
    private func insertionIndex(of sender: NSDraggingInfo) -> Int {
        let tabs = rootView.tabs
        let x = convert(sender.draggingLocation, from: nil).x
        let width = TabBar.fileTabWidth(count: tabs.fileTabs.count, in: bounds.width, leadingInset: tabs.leadingInset)
        let index = ((x - tabs.leadingInset) / width + 0.5).rounded(.down)
        return Int(min(max(index, 0), CGFloat(tabs.fileTabs.count)))
    }
}

// MARK: Where a file tab's drag starts

/// Lies over a file tab, under its close button: a click chooses the tab, and a drag drags it.
/// SwiftUI's gestures could choose it, but a drag of AppKit's must start from an AppKit view.
struct FileTabDragArea: NSViewRepresentable {
    let tab: FileTab
    let select: () -> Void

    func makeNSView(context: Context) -> FileTabDragView { FileTabDragView(tab: tab, select: select) }

    func updateNSView(_ view: FileTabDragView, context: Context) {
        view.tab = tab
        view.select = select
    }
}

/// A view that tells a click from a drag, for what is dragged by AppKit: a file tab, or the heading of
/// an annotation panel (FloatingAnnotationPanels.swift).
class ClickOrDragView: NSView {
    /// Where the mouse went down, until the drag starts or the mouse goes up.
    private var mouseDownEvent: NSEvent?
    /// How far the mouse must go before it is a drag, so that a click with a shaky hand is still one.
    private static let dragDistance: CGFloat = 4

    /// The mouse went down.
    func pressed() {}
    /// The mouse went up with no drag.
    func clicked() {}
    /// A drag began, where the mouse went down.
    func dragBegan(from event: NSEvent) {}

    /// Also in the title bar's row, a drag here does not move the window.
    override var mouseDownCanMoveWindow: Bool { false }

    /// Works at once in a window behind, without a click first to bring it to the front.
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func mouseDown(with event: NSEvent) {
        mouseDownEvent = event
        pressed()
    }

    override func mouseDragged(with event: NSEvent) {
        guard let mouseDownEvent else { return }
        let start = mouseDownEvent.locationInWindow, now = event.locationInWindow
        guard hypot(now.x - start.x, now.y - start.y) >= Self.dragDistance else { return }
        self.mouseDownEvent = nil
        dragBegan(from: mouseDownEvent)
    }

    override func mouseUp(with event: NSEvent) {
        guard mouseDownEvent != nil else { return }
        mouseDownEvent = nil
        clicked()
    }
}

final class FileTabDragView: ClickOrDragView {
    var tab: FileTab
    var select: () -> Void

    init(tab: FileTab, select: @escaping () -> Void) {
        self.tab = tab
        self.select = select
        super.init(frame: .zero)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("not made from a nib") }

    /// The tab is chosen as the mouse goes down, as in a browser, so that it is the one shown
    /// while it is dragged.
    override func pressed() { select() }

    override func dragBegan(from event: NSEvent) {
        TabDragging.shared.beginDragging(tab, from: self, event: event, image: dragImage())
    }

    /// The picture that follows the pointer: the tab, with its name, as it looks chosen.
    private func dragImage() -> NSImage {
        let renderer = ImageRenderer(content: FileTabDragImage(title: tab.title, size: bounds.size)
            .environment(\.colorScheme, effectiveAppearance.isDark ? .dark : .light))
        renderer.scale = window?.backingScaleFactor ?? 2
        return renderer.nsImage ?? NSImage(size: bounds.size)
    }
}

/// How a dragged tab looks under the pointer.
private struct FileTabDragImage: View {
    let title: String
    let size: CGSize

    var body: some View {
        Text(title)
            .font(.system(size: 12))
            .lineLimit(1)
            .truncationMode(.middle)
            .padding(.horizontal, 10)
            .frame(width: size.width, height: size.height, alignment: .leading)
            .background(RoundedRectangle(cornerRadius: 7).fill(Color(nsColor: .windowBackgroundColor)))
            .overlay(RoundedRectangle(cornerRadius: 7).strokeBorder(Color.primary.opacity(0.15)))
            // Faint enough to show the mark of where the tab would go, under it.
            .opacity(0.8)
    }
}

private extension NSAppearance {
    var isDark: Bool { bestMatch(from: [.darkAqua, .aqua]) == .darkAqua }
}

#endif
