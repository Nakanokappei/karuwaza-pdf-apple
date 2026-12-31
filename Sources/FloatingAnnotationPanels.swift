#if os(macOS)
import AppKit
import SwiftUI

// Annotation panels out of the dock. A panel dragged out of the dock (AnnotationDock.swift), or sent
// out with the button in its heading, floats over the windows as Illustrator's do, and acts on the
// chosen tab of the window in front, as the menu bar does (`KeyDocumentWindow`). Dragged back over a
// dock, or with the same button, it returns there. The order of the panels and the places of the
// floating ones are the same for every window and kept for the next time.
//
// A floating panel is a window that does not take the keys or the front from the document's window
// when it is clicked, so the text selected there and the menus stay as they are. It is there only
// while there is a document to act on: not on the Lounge's tab, in Focus, or while another app is in
// front.

/// The order of the panels, and which of them float where, in the form the defaults keep:
/// `Markers,Shapes@120.0 800.0,…`.
struct AnnotationPanelArrangement: RawRepresentable, Equatable {
    /// Every panel. A floating one keeps its place in the order, for when it returns to the dock.
    private(set) var order = AnnotationCategory.allCases
    /// The top left corners of the floating panels, in AppKit's screen coordinates. The top, since
    /// it stays where it is when a panel is folded.
    private(set) var floating: [AnnotationCategory: CGPoint] = [:]

    /// The panels in the dock, from the top.
    var docked: [AnnotationCategory] { order.filter { floating[$0] == nil } }

    init() {}

    /// Reads any text: names this version does not know and names said twice are left out, a panel
    /// whose place cannot be read is in the dock, and the panels missing come last.
    init(rawValue: String) {
        order = []
        for item in rawValue.split(separator: ",") {
            let parts = item.split(separator: "@", maxSplits: 1)
            guard let name = parts.first, let category = AnnotationCategory(rawValue: String(name)),
                  !order.contains(category) else { continue }
            order.append(category)
            guard parts.count == 2 else { continue }
            let place = parts[1].split(separator: " ").compactMap { Double($0) }
            if place.count == 2, place.allSatisfy(\.isFinite) {
                floating[category] = CGPoint(x: place[0], y: place[1])
            }
        }
        order += AnnotationCategory.allCases.filter { !order.contains($0) }
    }

    var rawValue: String {
        order.map { category in
            category.rawValue + (floating[category].map { "@\(Double($0.x)) \(Double($0.y))" } ?? "")
        }.joined(separator: ",")
    }

    mutating func float(_ category: AnnotationCategory, at topLeft: CGPoint) {
        floating[category] = topLeft
    }

    /// Puts a panel into the dock where it was in the order.
    mutating func dock(_ category: AnnotationCategory) {
        floating[category] = nil
    }

    /// Puts a panel into the dock, or to another place in it, to stand at `index` among the others there.
    mutating func dock(_ category: AnnotationCategory, at index: Int) {
        floating[category] = nil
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
    @ObservationIgnored private var observers: [NSObjectProtocol] = []
    /// From the dragged panel's top left corner to the pointer.
    @ObservationIgnored private var grabOffset = CGSize.zero
    /// What Escape brings back.
    @ObservationIgnored private var arrangementBeforeDrag = AnnotationPanelArrangement()
    @ObservationIgnored private var dragMonitor: Any?

    init(defaults: UserDefaults = .standard, keyDocument: KeyDocumentWindow = .shared) {
        self.defaults = defaults
        self.keyDocument = keyDocument
        arrangement = AnnotationPanelArrangement(rawValue: defaults.string(forKey: Self.arrangementKey) ?? "")
    }

    // MARK: Windows

    /// Shows the floating panels from now on, whenever there is a document for them.
    func start() {
        // A sheet dims the panels, and a display taken away brings those on it onto another.
        for name in [NSWindow.willBeginSheetNotification, NSWindow.didEndSheetNotification,
                     NSApplication.didChangeScreenParametersNotification] {
            observers.append(NotificationCenter.default.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                // On the next turn, when the window has or has lost its sheet.
                DispatchQueue.main.async { self?.updateWindows() }
            })
        }
        follow()
    }

    /// Updates the windows now and whenever something they depend on changes.
    private func follow() {
        withObservationTracking {
            updateWindows()
        } onChange: { [weak self] in
            // On the next turn: when another window comes to the front there is no document for a
            // moment, and the panels must not blink. It also lets go of a closed document's model.
            DispatchQueue.main.async { self?.follow() }
        }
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
                windows[category] = FloatingPanel(content, title: String(localized: String.LocalizationValue(category.rawValue)))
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

    // MARK: The button in the heading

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

    /// Starts dragging a panel by its heading, and follows the pointer until the button goes up. A
    /// monitor follows it, as the heading's own view goes when the panel leaves the dock.
    func beginDragging(_ category: AnnotationCategory, at pointer: CGPoint, panelTopLeft: CGPoint) {
        guard draggedPanel == nil else { return }
        draggedPanel = category
        arrangementBeforeDrag = arrangement
        grabOffset = CGSize(width: pointer.x - panelTopLeft.x, height: pointer.y - panelTopLeft.y)
        dragMonitor = NSEvent.addLocalMonitorForEvents(matching: [.leftMouseDragged, .leftMouseUp, .keyDown]) { [weak self] event in
            guard let self else { return event }
            switch event.type {
            // The window moves under the pointer, so the place is asked of the screen.
            case .leftMouseDragged: dragMoved(to: NSEvent.mouseLocation)
            case .leftMouseUp: endDragging()
            default:
                let escape: UInt16 = 53
                guard event.keyCode == escape else { return event }
                cancelDragging()
                return nil
            }
            return event
        }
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
        if let dragMonitor { NSEvent.removeMonitor(dragMonitor) }
        dragMonitor = nil
        draggedPanel.flatMap { windows[$0] }?.alphaValue = 1
        draggedPanel = nil
        dropTarget = nil
        // As after a press: the thumbnails may have had the keys when the drag began.
        keyDocument.model?.returnKeysToPages()
    }

    /// The dock under the pointer that can be seen there. A window with a sheet up takes nothing.
    private func dock(at pointer: CGPoint) -> AnnotationDockArea? {
        let front = NSApp.orderedWindows.first {
            !($0 is NSPanel) && $0.isVisible && $0.isOnActiveSpace && $0.frame.contains(pointer)
        }
        guard let front, front.attachedSheet == nil else { return nil }
        return docks.allObjects.first {
            $0.window === front && !$0.isHiddenOrHasHiddenAncestor && $0.frameOnScreen?.contains(pointer) == true
        }
    }
}

/// A window that floats over the documents' windows: an annotation panel's or a toolbar's.
class FloatingPanel: NSPanel {
    init<Content: View>(_ content: Content, title: String) {
        super.init(contentRect: CGRect(x: 0, y: 0, width: AnnotationDock.width, height: 30),
                   styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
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
        let shape = RoundedRectangle(cornerRadius: 8)
        AnnotationPanel(model: model, category: category, panels: panels, dock: nil)
            .padding(.vertical, 2)
            .frame(width: AnnotationDock.width)
            .background(Color(nsColor: .windowBackgroundColor), in: shape)
            .overlay { shape.strokeBorder(.separator) }
            // As in the dock: a click beside the buttons, or on one that is dimmed, too.
            .contentShape(shape)
            .onTapGesture { model.returnKeysToPages() }
            .disabled(isDimmed)
            .defaultAppStorage(panels.defaults)
            .accessibilityElement(children: .contain)
            .accessibilityLabel(Text(category.title))
    }
}

// MARK: Where panels are dropped and dragged from

/// Lies behind a dock's panels and knows where each is, to tell where a dragged one would go.
final class AnnotationDockArea: NSView {
    /// The panels' frames in this view, or their icons'.
    var rows: [AnnotationCategory: CGRect] = [:]

    /// From the top, as SwiftUI gives the frames.
    override var isFlipped: Bool { true }

    var frameOnScreen: CGRect? { window?.convertToScreen(convert(bounds, to: nil)) }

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

/// Lies over a panel's heading: a click folds the panel and a drag drags it.
struct PanelHeadingDragArea: NSViewRepresentable {
    let category: AnnotationCategory
    let panels: AnnotationPanels
    let click: () -> Void

    func makeNSView(context: Context) -> PanelHeadingDragView { PanelHeadingDragView() }

    func updateNSView(_ view: PanelHeadingDragView, context: Context) {
        view.isEnabled = context.environment.isEnabled
        view.click = click
        view.drag = { [category, panels] pointer, topLeft in
            panels.beginDragging(category, at: pointer, panelTopLeft: topLeft)
        }
    }
}

final class PanelHeadingDragView: ClickOrDragView {
    var isEnabled = true
    var click: () -> Void = {}
    /// Told of the pointer and of the heading's top left corner, both on the screen.
    var drag: (CGPoint, CGPoint) -> Void = { _, _ in }

    override func clicked() {
        if isEnabled { click() }
    }

    override func dragBegan(from event: NSEvent) {
        guard isEnabled, let window else { return }
        let frame = window.convertToScreen(convert(bounds, to: nil))
        drag(window.convertPoint(toScreen: event.locationInWindow), CGPoint(x: frame.minX, y: frame.maxY))
    }
}
#endif
