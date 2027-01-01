#if os(macOS)
import AppKit
import SwiftUI

// Annotation panels out of the dock. A panel dragged out of the dock (AnnotationDock.swift), or sent
// out with the options in its heading, floats over the windows as Illustrator's do, and acts on the
// chosen tab of the window in front, as the menu bar does (`KeyDocumentWindow`). Dragged back over a
// dock, or with the same menu, it returns there. The order of the panels and the places of the
// floating ones are the same for every window and kept for the next time.
//
// A floating panel is a window that does not take the keys or the front from the document's window
// when it is clicked, so the text selected there and the menus stay as they are. It is there only
// while there is a document to act on: not on the Lounge's tab, in Focus, or while another app is in
// front.

/// The order of the panels, which of them float where, and which are closed (`!`), in the form the defaults
/// keep: `Markers,Color!,Shapes@120.0 800.0,…`.
struct AnnotationPanelArrangement: RawRepresentable, Equatable {
    /// Every panel. A floating one keeps its place in the order, for when it returns to the dock.
    private(set) var order = AnnotationCategory.allCases
    /// The top left corners of the panels out of the dock, in AppKit's screen coordinates. The top, since
    /// it stays where it is when a panel is folded.
    private var places: [AnnotationCategory: CGPoint] = [:]
    /// The panels closed. Each keeps its place, for when it is opened again.
    private(set) var closed: Set<AnnotationCategory> = []

    /// Where the floating panels are.
    var floating: [AnnotationCategory: CGPoint] { places.filter { !closed.contains($0.key) } }

    /// The panels in the dock, from the top.
    var docked: [AnnotationCategory] { order.filter { places[$0] == nil && !closed.contains($0) } }

    init() {}

    /// Reads any text: names this version does not know and names said twice are left out, a panel
    /// whose place cannot be read is in the dock, and the panels missing come last.
    init(rawValue: String) {
        order = []
        for item in rawValue.split(separator: ",") {
            let parts = item.split(separator: "@", maxSplits: 1)
            guard let name = parts.first else { continue }
            let isClosed = name.hasSuffix(Self.closedMark)
            guard let category = AnnotationCategory(rawValue: String(isClosed ? name.dropLast() : name)),
                  !order.contains(category) else { continue }
            order.append(category)
            if isClosed { closed.insert(category) }
            guard parts.count == 2 else { continue }
            let place = parts[1].split(separator: " ").compactMap { Double($0) }
            if place.count == 2, place.allSatisfy(\.isFinite) {
                places[category] = CGPoint(x: place[0], y: place[1])
            }
        }
        order += AnnotationCategory.allCases.filter { !order.contains($0) }
    }

    var rawValue: String {
        order.map { category in
            category.rawValue + (closed.contains(category) ? Self.closedMark : "")
                + (places[category].map { "@\(Double($0.x)) \(Double($0.y))" } ?? "")
        }.joined(separator: ",")
    }

    private static let closedMark = "!"

    mutating func close(_ category: AnnotationCategory) { closed.insert(category) }

    /// Opens a closed panel where it was.
    mutating func open(_ category: AnnotationCategory) { closed.remove(category) }

    mutating func float(_ category: AnnotationCategory, at topLeft: CGPoint) {
        places[category] = topLeft
        closed.remove(category)
    }

    /// Puts a panel into the dock where it was in the order.
    mutating func dock(_ category: AnnotationCategory) {
        places[category] = nil
        closed.remove(category)
    }

    /// Puts a panel into the dock, or to another place in it, to stand at `index` among the others there.
    mutating func dock(_ category: AnnotationCategory, at index: Int) {
        dock(category)
        let others = docked.filter { $0 != category }
        order.removeAll { $0 == category }
        if index < others.count, let next = order.firstIndex(of: others[index]) {
            order.insert(category, at: next)
        } else {
            let last = others.last.flatMap { order.firstIndex(of: $0) }
            order.insert(category, at: last.map { $0 + 1 } ?? 0)
        }
    }
}

/// Where the annotation panels are: their arrangement, the windows of the floating ones, and the one
/// drag of a panel under way.
@MainActor
@Observable
final class AnnotationPanels {
    static let shared = AnnotationPanels()
    static let arrangementKey = "annotationPanelArrangement"

    private(set) var arrangement: AnnotationPanelArrangement {
        didSet { defaults.set(arrangement.rawValue, forKey: Self.arrangementKey) }
    }
    /// The panel being dragged by its heading; nil when none is.
    private(set) var draggedPanel: AnnotationCategory?
    /// The dock the drag is over, and where among its other panels the dragged one would go.
    private(set) var dropTarget: (dock: AnnotationDockArea, index: Int)?

    @ObservationIgnored let defaults: UserDefaults
    /// Tells of the document the floating panels act on.
    @ObservationIgnored private let keyDocument: KeyDocumentWindow
    @ObservationIgnored private(set) var windows: [AnnotationCategory: FloatingPanel] = [:]
    /// The docks of all windows and tabs, where a panel can be dropped.
    @ObservationIgnored private let docks = NSHashTable<AnnotationDockArea>.weakObjects()
    @ObservationIgnored private var updates: FloatingWindowUpdates?
    /// From the dragged panel's top left corner to the pointer.
    @ObservationIgnored private var grabOffset = CGSize.zero
    /// What Escape brings back.
    @ObservationIgnored private var arrangementBeforeDrag = AnnotationPanelArrangement()
    @ObservationIgnored private let dragMonitor = PanelDragMonitor()

    init(defaults: UserDefaults = .standard, keyDocument: KeyDocumentWindow = .shared) {
        self.defaults = defaults
        self.keyDocument = keyDocument
        arrangement = AnnotationPanelArrangement(rawValue: defaults.string(forKey: Self.arrangementKey) ?? "")
    }

    // MARK: Windows

    /// Shows the floating panels from now on, whenever there is a document for them.
    func start() {
        updates = FloatingWindowUpdates { [weak self] in self?.updateWindows() }
    }

    /// Opens, closes and fills the windows of the floating panels for the document in front.
    func updateWindows() {
        var model = keyDocument.model
        if let shown = model, shown.isInFocus || shown.isLocked || shown.pageCount == 0 { model = nil }
        guard let model else {
            if draggedPanel != nil { endDragging() }
            // Closed, not hidden: a window kept would keep the model of a closed document.
            for window in windows.values { window.discard() }
            windows = [:]
            return
        }
        for (category, window) in windows where arrangement.floating[category] == nil {
            window.discard()
            windows[category] = nil
        }
        let hasSheet = model.pdfView?.window?.attachedSheet != nil
        for (category, topLeft) in arrangement.floating {
            let content = FloatingPanelContent(model: model, category: category, panels: self, isDimmed: hasSheet)
            if let window = windows[category] {
                window.show(content)
            } else {
                windows[category] = FloatingPanel(content, title: category.localizedName)
            }
            guard category != draggedPanel, let window = windows[category] else { continue }
            // The place kept stays the person's: when the display is back, so is the panel.
            window.setFrameTopLeftPoint(Self.placeOnScreen(topLeft, size: window.frame.size,
                                                           visibleFrames: NSScreen.screens.map(\.visibleFrame)))
            if !window.isVisible { window.orderFront(nil) }
        }
    }

    /// Where a panel kept at `topLeft` goes: there, while its heading is on a screen, or else whole
    /// on the nearest one.
    static func placeOnScreen(_ topLeft: CGPoint, size: CGSize, visibleFrames: [CGRect]) -> CGPoint {
        let heading = CGPoint(x: topLeft.x + size.width / 2, y: topLeft.y - 12)
        func distance(_ frame: CGRect) -> CGFloat {
            hypot(max(frame.minX - heading.x, heading.x - frame.maxX, 0),
                  max(frame.minY - heading.y, heading.y - frame.maxY, 0))
        }
        guard let nearest = visibleFrames.min(by: { distance($0) < distance($1) }), distance(nearest) > 0 else {
            return topLeft
        }
        return CGPoint(x: max(min(topLeft.x, nearest.maxX - size.width), nearest.minX),
                       y: min(max(topLeft.y, nearest.minY + size.height), nearest.maxY))
    }

    // MARK: The buttons in the heading

    /// Closes a panel. With the last one in it the dock closes too.
    func close(_ category: AnnotationCategory) {
        let wasDocked = arrangement.docked.contains(category)
        arrangement.close(category)
        if wasDocked, arrangement.docked.isEmpty { defaults.set(false, forKey: AnnotationDock.isOpenKey) }
    }

    /// Opens a closed panel where it was, and the dock if it is there.
    func open(_ category: AnnotationCategory) {
        arrangement.open(category)
        if arrangement.floating[category] == nil { defaults.set(true, forKey: AnnotationDock.isOpenKey) }
    }

    /// Lets a panel float, left of its place in the dock.
    func float(_ category: AnnotationCategory, from dock: AnnotationDockArea) {
        let gap: CGFloat = 16
        let place = dock.topLeftOnScreen(of: category) ?? NSEvent.mouseLocation
        arrangement.float(category, at: CGPoint(x: place.x - AnnotationDock.width - gap, y: place.y))
    }

    /// Returns a floating panel to its place in the dock, which opens so that the panel is seen there.
    func returnToDock(_ category: AnnotationCategory) {
        arrangement.dock(category)
        defaults.set(true, forKey: AnnotationDock.isOpenKey)
    }

    // MARK: Dragging

    func add(_ dock: AnnotationDockArea) { docks.add(dock) }

    /// Starts dragging a panel by its heading, and follows the pointer until the button goes up.
    func beginDragging(_ category: AnnotationCategory, at pointer: CGPoint, panelTopLeft: CGPoint) {
        guard draggedPanel == nil else { return }
        draggedPanel = category
        arrangementBeforeDrag = arrangement
        grabOffset = CGSize(width: pointer.x - panelTopLeft.x, height: pointer.y - panelTopLeft.y)
        dragMonitor.start(moved: { [weak self] in self?.dragMoved(to: $0) }, ended: { [weak self] in self?.endDragging() },
                          cancelled: { [weak self] in self?.cancelDragging() })
    }

    /// The panel follows the pointer. Out of the docks, one from a dock begins to float; over a dock,
    /// the dock shows where the panel would go.
    func dragMoved(to pointer: CGPoint) {
        guard let category = draggedPanel else { return }
        let target = dock(at: pointer).map { ($0, $0.index(for: category, at: pointer, in: arrangement)) }
        if dropTarget?.dock !== target?.0 || dropTarget?.index != target?.1 { dropTarget = target }
        let topLeft = CGPoint(x: pointer.x - grabOffset.width, y: pointer.y - grabOffset.height)
        if arrangement.floating[category] == nil {
            guard target == nil else { return }
            arrangement.float(category, at: topLeft)
            updateWindows()
        }
        windows[category]?.setFrameTopLeftPoint(topLeft)
        // The line in the dock under it is to be seen through it.
        windows[category]?.alphaValue = target == nil ? 1 : 0.5
        windows[category]?.orderFront(nil)
    }

    /// The panel stays where it was let go: in the dock under the pointer, or floating there.
    func endDragging() {
        guard let category = draggedPanel else { return }
        if let dropTarget {
            arrangement.dock(category, at: dropTarget.index)
        } else if let window = windows[category] {
            arrangement.float(category, at: CGPoint(x: window.frame.minX, y: window.frame.maxY))
        }
        dragIsOver()
    }

    /// Escape: everything is as before the drag.
    func cancelDragging() {
        guard draggedPanel != nil else { return }
        arrangement = arrangementBeforeDrag
        dragIsOver()
    }

    private func dragIsOver() {
        dragMonitor.stop()
        draggedPanel.flatMap { windows[$0] }?.alphaValue = 1
        draggedPanel = nil
        dropTarget = nil
        // As after a press: the thumbnails may have had the keys when the drag began.
        keyDocument.model?.returnKeysToPages()
    }

    /// The dock under the pointer that can be seen there. A window with a sheet up takes nothing.
    private func dock(at pointer: CGPoint) -> AnnotationDockArea? {
        guard let front = NSWindow.documentWindow(at: pointer), front.attachedSheet == nil else { return nil }
        return docks.allObjects.first {
            $0.window === front && !$0.isHiddenOrHasHiddenAncestor && $0.frameOnScreen?.contains(pointer) == true
        }
    }
}

/// A window that floats over the documents' windows: an annotation panel's, a toolbar's or a sidebar panel's.
class FloatingPanel: NSPanel {
    init<Content: View>(_ content: Content, title: String) {
        super.init(contentRect: CGRect(x: 0, y: 0, width: AnnotationDock.width, height: 30),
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

/// What a floating panel's window shows: the same panel as in the dock.
private struct FloatingPanelContent: View {
    let model: ViewerModel
    let category: AnnotationCategory
    let panels: AnnotationPanels
    /// While a sheet is up on the document, which dims its dock too.
    let isDimmed: Bool

    var body: some View {
        AnnotationPanel(model: model, category: category, panels: panels, dock: nil)
            .padding(.vertical, 2)
            .frame(width: AnnotationDock.width)
            // As in the dock: a click beside the buttons, or on one that is dimmed, too.
            .contentShape(Rectangle())
            .onTapGesture { model.returnKeysToPages() }
            .modifier(FloatingPanelLook(name: category.localizedName, isDimmed: isDimmed))
            .defaultAppStorage(panels.defaults)
    }
}

// MARK: Where panels are dropped and dragged from

/// Lies behind a dock's panels and knows where each is, to tell where a dragged one would go.
final class AnnotationDockArea: NSView {
    /// The panels' frames in this view, or their icons'.
    var rows: [AnnotationCategory: CGRect] = [:]

    /// From the top, as SwiftUI gives the frames.
    override var isFlipped: Bool { true }

    func topLeftOnScreen(of category: AnnotationCategory) -> CGPoint? {
        guard let window, let row = rows[category] else { return nil }
        return window.convertPoint(toScreen: convert(row.origin, to: nil))
    }

    /// Where a panel dropped here would stand among the others in the dock: before the one whose
    /// middle is under the pointer.
    func index(for category: AnnotationCategory, at pointer: CGPoint, in arrangement: AnnotationPanelArrangement) -> Int {
        guard let window else { return 0 }
        let y = convert(window.convertPoint(fromScreen: pointer), from: nil).y
        return arrangement.docked.count { $0 != category && (rows[$0]?.midY ?? .infinity) < y }
    }
}

/// Puts the area behind a dock.
struct AnnotationDockAreaView: NSViewRepresentable {
    let area: AnnotationDockArea
    let panels: AnnotationPanels

    func makeNSView(context: Context) -> AnnotationDockArea {
        panels.add(area)
        return area
    }

    func updateNSView(_ view: AnnotationDockArea, context: Context) {}
}

/// Lies over a panel's heading, a tab of the sidebar's panels or a toolbar's grip, and takes the mouse there.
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
