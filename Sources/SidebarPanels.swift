#if os(macOS)
import AppKit
import SwiftUI

// The sidebar's panels on the Mac. Each of Thumbnails, Bookmarks and Comments is a panel of its own that
// docks at the left or the right of the pages or floats over the windows. Dragged by its tab it goes
// elsewhere: onto another panel, where the two become tabs; to the upper or lower part of one, where it
// stands above or below; to a side of the pages with no panels; or anywhere else, where it floats.
// Dragged beside the tabs, all panels of the group go. Nothing moves before the button is let go.
//
// Where they are is the same for every window and kept for the next time; whether they are shown is the
// document's (`ViewerModel.isSidebarShown`). Floating ones show the document in front.

/// Where the panels dragged would go, and the area there that shows it.
struct SidebarDropTarget {
    let place: SidebarDropPlace
    let area: NSView
}

@MainActor
@Observable
final class SidebarPanels {
    static let shared = SidebarPanels()
    static let arrangementKey = "sidebarPanelArrangement"
    static func widthKey(_ side: SidebarSide) -> String { side == .left ? SidebarWidth.key : "rightSidebarWidth" }
    /// How near the pointer must come to a side of the pages with no panels to dock there.
    static let dockingDistance: CGFloat = 48
    static let floatingSize = CGSize(width: 240, height: 420)

    private(set) var arrangement: SidebarPanelArrangement {
        didSet { defaults.set(try? JSONEncoder().encode(arrangement), forKey: Self.arrangementKey) }
    }
    /// The widths the columns were last dragged to.
    private(set) var widths: [SidebarSide: CGFloat]
    /// The panels being dragged; empty when none are.
    private(set) var dragged: [SidebarPanel] = []
    private(set) var dropTarget: SidebarDropTarget?

    @ObservationIgnored let defaults: UserDefaults
    /// Tells of the document the floating panels show.
    @ObservationIgnored private let keyDocument: KeyDocumentWindow
    @ObservationIgnored private(set) var windows: [UUID: SidebarPanelWindow] = [:]
    @ObservationIgnored private var updates: FloatingWindowUpdates?
    /// The groups and the insides of all windows and tabs, where panels can be dropped.
    @ObservationIgnored private let groupAreas = NSHashTable<SidebarGroupArea>.weakObjects()
    @ObservationIgnored private let dockAreas = NSHashTable<SidebarDockArea>.weakObjects()
    @ObservationIgnored private let dragMonitor = PanelDragMonitor()
    /// What follows the pointer: the window of a floating group dragged whole, or else a small one with the
    /// panels' names.
    @ObservationIgnored private var draggedWindow: FloatingPanel?
    /// The floating group that is dragged whole.
    @ObservationIgnored private var draggedFloatingID: UUID?
    /// From the top left corner of `draggedWindow` to the pointer.
    @ObservationIgnored private var grabOffset = CGSize.zero

    init(defaults: UserDefaults = .standard, keyDocument: KeyDocumentWindow = .shared) {
        self.defaults = defaults
        self.keyDocument = keyDocument
        arrangement = defaults.data(forKey: Self.arrangementKey).map(SidebarPanelArrangement.init) ?? SidebarPanelArrangement()
        widths = Dictionary(uniqueKeysWithValues: SidebarSide.allCases.map { side in
            let kept = defaults.double(forKey: Self.widthKey(side))
            return (side, kept > 0 ? min(max(kept, SidebarWidth.minimum), SidebarWidth.maximum) : SidebarWidth.initial)
        })
    }

    // MARK: Columns

    /// How wide the columns are in a window with room for them and the pages of `total`. The pages keep
    /// their least width as far as the columns can give way.
    func columnWidths(in total: CGFloat) -> [SidebarSide: CGFloat] {
        var room = max(total - SidebarWidth.minimumPagesWidth, 0)
        let sides = SidebarSide.allCases.filter { !arrangement.column($0).isEmpty }
        var result: [SidebarSide: CGFloat] = [:]
        for (index, side) in sides.enumerated() {
            let keptForOthers = CGFloat(sides.count - index - 1) * SidebarWidth.minimum
            let width = max(min(widths[side] ?? SidebarWidth.initial, room - keptForOthers), SidebarWidth.minimum)
            result[side] = width
            room -= width
        }
        return result
    }

    /// The width all columns would like to have.
    var dockedWidth: CGFloat {
        SidebarSide.allCases.filter { !arrangement.column($0).isEmpty }.reduce(0) { $0 + (widths[$1] ?? 0) }
    }

    func setWidth(_ width: CGFloat, of side: SidebarSide) {
        let width = min(max(width, SidebarWidth.minimum), SidebarWidth.maximum)
        guard widths[side] != width else { return }
        widths[side] = width
        defaults.set(Double(width), forKey: Self.widthKey(side))
    }

    func setHeights(_ heights: [CGFloat], on side: SidebarSide) { arrangement.setHeights(heights, on: side) }

    // MARK: Without dragging

    func close(_ panels: [SidebarPanel]) { arrangement.close(panels) }

    func open(_ panel: SidebarPanel) { arrangement.open(panel) }

    func bringToFront(_ panel: SidebarPanel) { arrangement.bringToFront(panel) }

    func move(_ panel: SidebarPanel, to place: SidebarDropPlace) { arrangement.move([panel], to: place) }

    /// Puts a panel into the column at a side, under the panels there.
    func dock(_ panel: SidebarPanel, on side: SidebarSide) {
        let others = arrangement.column(side).flatMap(\.panels).filter { $0 != panel }
        move(panel, to: others.last.map { .stacked(beside: $0, isAbove: false) } ?? .column(side))
    }

    /// Lets a panel float beside its place.
    func float(_ panel: SidebarPanel, from area: SidebarGroupArea) {
        let place = area.frameOnScreen ?? CGRect(origin: NSEvent.mouseLocation, size: .zero)
        arrangement.float([panel], at: Self.floatingFrame(topLeft: CGPoint(x: place.minX + 40, y: place.maxY - 40)))
    }

    private static func floatingFrame(topLeft: CGPoint) -> CGRect {
        CGRect(x: topLeft.x, y: topLeft.y - floatingSize.height, width: floatingSize.width, height: floatingSize.height)
    }

    // MARK: Windows

    /// Shows the floating panels from now on, whenever there is a document for them.
    func start() {
        updates = FloatingWindowUpdates { [weak self] in self?.updateWindows() }
    }

    /// Opens, closes and fills the windows of the floating panels for the document in front.
    func updateWindows() {
        var model = keyDocument.model
        if let shown = model, shown.isInFocus || shown.isLocked || shown.pageCount == 0 || !shown.isSidebarShown { model = nil }
        if model == nil, !dragged.isEmpty { cancelDragging() }
        let shown = model == nil ? [] : arrangement.floating
        // Closed, not hidden: a window kept would keep the model of a closed document. One that asks for a
        // bookmark's name stays until it is answered.
        for (id, window) in windows where !shown.contains(where: { $0.id == id }) && window.attachedSheet == nil {
            window.discard()
            windows[id] = nil
        }
        guard let model else { return }
        let hasSheet = model.pdfView?.window?.attachedSheet != nil
        for floating in shown {
            let content = FloatingSidebarGroup(model: model, group: floating.group, panels: self, isDimmed: hasSheet)
            let title = floating.group.front.localizedName
            if let window = windows[floating.id] {
                window.show(content)
                window.title = title
            } else {
                let window = SidebarPanelWindow(content, title: title, model: model)
                window.resized = { [weak self] in self?.arrangement.setFrame($0, ofFloatingGroup: floating.id) }
                windows[floating.id] = window
            }
            guard let window = windows[floating.id] else { continue }
            window.model = model
            guard window !== draggedWindow, !window.inLiveResize else { continue }
            // The place kept stays the person's: when the display is back, so is the panel.
            let topLeft = AnnotationPanels.placeOnScreen(CGPoint(x: floating.frame.minX, y: floating.frame.maxY),
                                                         size: floating.frame.size,
                                                         visibleFrames: NSScreen.screens.map(\.visibleFrame))
            window.setFrame(CGRect(x: topLeft.x, y: topLeft.y - floating.frame.height,
                                   width: floating.frame.width, height: floating.frame.height), display: true)
            if !window.isVisible {
                window.orderFront(nil)
                // AppKit gives a new window's keys to the first view that takes them. The thumbnails would be
                // marked as if Delete acted on them, while the document's window has the keys.
                window.makeFirstResponder(nil)
            }
        }
    }

    // MARK: Dragging

    func add(_ area: SidebarGroupArea) { groupAreas.add(area) }
    func add(_ area: SidebarDockArea) { dockAreas.add(area) }

    /// Starts dragging panels of one group, and follows the pointer until the button goes up. `topLeft` is
    /// the corner of what was taken hold of.
    func beginDragging(_ panels: [SidebarPanel], at pointer: CGPoint, topLeft: CGPoint) {
        guard dragged.isEmpty, let first = panels.first, let group = arrangement.group(of: first) else { return }
        dragged = panels
        if group.panels == panels, let window = windows[group.id] {
            draggedFloatingID = group.id
            draggedWindow = window
            grabOffset = CGSize(width: pointer.x - window.frame.minX, height: pointer.y - window.frame.maxY)
        } else {
            let names = FloatingPanel(DraggedPanelNames(panels: panels), title: group.front.localizedName)
            names.ignoresMouseEvents = true
            draggedWindow = names
            grabOffset = CGSize(width: min(pointer.x - topLeft.x, names.frame.width - 8), height: pointer.y - topLeft.y)
        }
        dragMonitor.start(moved: { [weak self] in self?.dragMoved(to: $0) }, ended: { [weak self] in self?.endDragging() },
                          cancelled: { [weak self] in self?.cancelDragging() })
    }

    /// The window dragged follows the pointer, and the area under it shows where the panels would go.
    func dragMoved(to pointer: CGPoint) {
        guard !dragged.isEmpty else { return }
        let target = target(at: pointer)
        if dropTarget?.area !== target?.area || dropTarget?.place != target?.place { dropTarget = target }
        draggedWindow?.setFrameTopLeftPoint(CGPoint(x: pointer.x - grabOffset.width, y: pointer.y - grabOffset.height))
        // What is marked under it is to be seen through it.
        draggedWindow?.alphaValue = target == nil ? 1 : 0.5
        draggedWindow?.orderFront(nil)
    }

    /// The panels go to where they were let go, or float there.
    func endDragging() {
        guard !dragged.isEmpty else { return }
        if let dropTarget {
            arrangement.move(dragged, to: dropTarget.place)
        } else if let draggedWindow, draggedWindow.isVisible {
            if let draggedFloatingID {
                arrangement.setFrame(draggedWindow.frame, ofFloatingGroup: draggedFloatingID)
            } else {
                arrangement.float(dragged, at: Self.floatingFrame(topLeft: CGPoint(x: draggedWindow.frame.minX,
                                                                                   y: draggedWindow.frame.maxY)))
            }
        }
        dragIsOver()
    }

    /// Escape: everything is as before the drag.
    func cancelDragging() {
        guard !dragged.isEmpty else { return }
        dragIsOver()
    }

    private func dragIsOver() {
        dragMonitor.stop()
        draggedWindow?.alphaValue = 1
        if draggedFloatingID == nil { draggedWindow?.discard() }
        draggedWindow = nil
        draggedFloatingID = nil
        dropTarget = nil
        dragged = []
        // Puts a window back whose drag was cancelled.
        updateWindows()
        keyDocument.model?.returnKeysToPages()
    }

    /// What is under the pointer that takes the panels dragged.
    private func target(at pointer: CGPoint) -> SidebarDropTarget? {
        // Floating panels lie over the windows. They take others as tabs only.
        if let window = windows.values.first(where: { $0 !== draggedWindow && $0.isVisible && $0.frame.contains(pointer) }) {
            guard window.attachedSheet == nil, let area = groupAreas.allObjects.first(where: { $0.window === window }),
                  let group = area.groupID.flatMap(arrangement.group) else { return nil }
            return SidebarDropTarget(place: Self.place(of: dragged, at: pointer, in: group, area, canStack: false), area: area)
        }
        guard let front = NSWindow.documentWindow(at: pointer), front.attachedSheet == nil else { return nil }
        func isHit(_ area: NSView) -> Bool {
            area.window === front && !area.isHiddenOrHasHiddenAncestor && area.frameOnScreen?.contains(pointer) == true
        }
        if let area = groupAreas.allObjects.first(where: isHit), let group = area.groupID.flatMap(arrangement.group) {
            return SidebarDropTarget(place: Self.place(of: dragged, at: pointer, in: group, area, canStack: true), area: area)
        }
        guard let area = dockAreas.allObjects.first(where: isHit), let frame = area.frameOnScreen else { return nil }
        let side: SidebarSide
        if pointer.x - frame.minX <= Self.dockingDistance { side = .left }
        else if frame.maxX - pointer.x <= Self.dockingDistance { side = .right }
        else { return nil }
        return arrangement.column(side).isEmpty ? SidebarDropTarget(place: .column(side), area: area) : nil
    }

    /// Where in or beside a group the panels would go: among its tabs over those, above or below it in its
    /// upper or lower quarter, and as its last tab in between.
    private static func place(of dragged: [SidebarPanel], at pointer: CGPoint, in group: SidebarPanelArrangement.Group,
                              _ area: SidebarGroupArea, canStack: Bool) -> SidebarDropPlace {
        // A group does not go into itself.
        let others = group.panels.filter { !dragged.contains($0) }
        guard let anchor = others.first, let window = area.window else { return .unchanged }
        let point = area.convert(window.convertPoint(fromScreen: pointer), from: nil)
        if point.y <= SidebarGroupHeading.height {
            return .tab(beside: anchor, before: others.first { (area.tabFrames[$0]?.midX ?? 0) > point.x })
        }
        let share = (point.y - SidebarGroupHeading.height) / max(area.bounds.height - SidebarGroupHeading.height, 1)
        if canStack, share < 0.25 { return .stacked(beside: anchor, isAbove: true) }
        if canStack, share > 0.75 { return .stacked(beside: anchor, isAbove: false) }
        // Its own tab let go over the panel stays where it is.
        return others.count < group.panels.count ? .unchanged : .tab(beside: anchor, before: nil)
    }
}

extension ViewerModel {
    /// Whether any of the sidebar's panels is to be seen with this document. Shown again after all were
    /// closed, the sidebar has all of them.
    var isSidebarOpen: Bool {
        get { isSidebarShown && !SidebarPanels.shared.arrangement.isEmpty }
        set {
            if newValue, SidebarPanels.shared.arrangement.isEmpty { SidebarPanel.allCases.forEach(SidebarPanels.shared.open) }
            isSidebarShown = newValue
        }
    }
}

/// The window of a floating group. Unlike a toolbar it takes the keys when it is clicked, as the arrow keys
/// and Delete act on thumbnails, bookmarks and comments; the document's window stays the main one.
final class SidebarPanelWindow: FloatingPanel, NSWindowDelegate {
    /// Told of the frame the person has dragged the window's edges to.
    var resized: (CGRect) -> Void = { _ in }
    /// The document shown.
    weak var model: ViewerModel?

    init<Content: View>(_ content: Content, title: String, model: ViewerModel) {
        self.model = model
        super.init(content, title: title)
        styleMask.insert(.resizable)
        becomesKeyOnlyIfNeeded = false
        minSize = CGSize(width: SidebarWidth.minimum, height: 160)
    }

    /// The first click takes the keys and acts as well. Left to AppKit, SwiftUI lost the click that made the
    /// window key, and a thumbnail was chosen only by the second one.
    override func sendEvent(_ event: NSEvent) {
        if event.type == .leftMouseDown, !isKeyWindow { makeKey() }
        super.sendEvent(event)
    }

    /// The highlight in a list says that Delete acts there, so it goes with the keys.
    override func resignKey() {
        super.resignKey()
        if attachedSheet == nil { makeFirstResponder(nil) }
    }

    /// ⌘Z with the keys here undoes in the document. Edit > Undo goes by the delegate only, not by an
    /// `undoManager` of the window's own.
    func windowWillReturnUndoManager(_ window: NSWindow) -> UndoManager? { model?.undoManager }

    func windowDidEndLiveResize(_ notification: Notification) { resized(frame) }
}

// MARK: Where panels are dropped

/// Lies behind a group and knows where its tabs are.
final class SidebarGroupArea: NSView {
    var groupID: UUID?
    /// The tabs' frames in this view.
    var tabFrames: [SidebarPanel: CGRect] = [:]

    /// From the top, as SwiftUI gives the frames.
    override var isFlipped: Bool { true }
}

/// Lies behind the pages and the columns beside them.
final class SidebarDockArea: NSView {}
#endif
