#if os(macOS)
import AppKit
import SwiftUI

// The panels of the Mac (Panel.swift). Each docks at the left or the right of the pages or floats over the
// windows. Dragged by its tab it goes elsewhere: onto another panel, where the two become tabs; to the upper or
// lower part of one, where it stands above or below; to a side of the pages with no panels; or anywhere else,
// where it floats. Dragged beside the tabs, all panels of the group go. Nothing moves before the button is let go.
//
// Where they are is the same for every window and kept for the next time; whether they are shown is the
// document's (`ViewerModel.arePanelsShown`). Floating ones act on the document in front, as the menu bar does
// (`KeyDocumentWindow`), and are there only while there is one: not on the Lounge's tab, in Focus, or while
// another app is in front.

/// Where the panels dragged would go, and the area there that shows it.
struct PanelDropTarget {
    let place: PanelDropPlace
    let area: NSView
}

@MainActor
@Observable
final class Panels {
    static let shared = Panels()
    /// Named as when only the sidebar's panels were kept there; so is the width of the left column.
    static let arrangementKey = "sidebarPanelArrangement"
    static func widthKey(_ side: PanelSide) -> String { side == .left ? SidebarWidth.key : "rightSidebarWidth" }
    /// How near the pointer must come to a side of the pages with no panels to dock there.
    static let dockingDistance: CGFloat = 48
    static let floatingWidth: CGFloat = 240
    /// The width of a column that shows the icons of its panels only.
    static let iconColumnWidth: CGFloat = 40

    private(set) var arrangement: PanelArrangement {
        didSet { defaults.set(try? JSONEncoder().encode(arrangement), forKey: Self.arrangementKey) }
    }
    /// The widths the columns were last dragged to.
    private(set) var widths: [PanelSide: CGFloat]
    /// The panels being dragged; empty when none are.
    private(set) var dragged: [Panel] = []
    private(set) var dropTarget: PanelDropTarget?

    @ObservationIgnored let defaults: UserDefaults
    /// Tells of the document the floating panels show.
    @ObservationIgnored private let keyDocument: KeyDocumentWindow
    @ObservationIgnored private(set) var windows: [UUID: PanelWindow] = [:]
    @ObservationIgnored private var updates: FloatingWindowUpdates?
    /// The groups and the insides of all windows and tabs, where panels can be dropped.
    @ObservationIgnored private let groupAreas = NSHashTable<PanelGroupArea>.weakObjects()
    @ObservationIgnored private let dockAreas = NSHashTable<PanelDockArea>.weakObjects()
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
        arrangement = defaults.data(forKey: Self.arrangementKey).map(PanelArrangement.init) ?? PanelArrangement()
        widths = Dictionary(uniqueKeysWithValues: PanelSide.allCases.map { side in
            let kept = defaults.double(forKey: Self.widthKey(side))
            return (side, kept > 0 ? min(max(kept, SidebarWidth.minimum), SidebarWidth.maximum) : SidebarWidth.initial)
        })
    }

    // MARK: Columns

    /// How wide the columns are in a window with room for them and the pages of `total`. The pages keep
    /// their least width as far as the columns can give way. Where there is no room for two columns, the right
    /// one shrinks to icons.
    func columnWidths(in total: CGFloat) -> [PanelSide: CGFloat] {
        var room = max(total - SidebarWidth.minimumPagesWidth, 0)
        var sides = PanelSide.allCases.filter { !arrangement.column($0).isEmpty }
        var result: [PanelSide: CGFloat] = [:]
        if sides.count == 2, room < 2 * SidebarWidth.minimum {
            sides = [.left]
            result[.right] = Self.iconColumnWidth
            room = max(room - Self.iconColumnWidth, 0)
        }
        for (index, side) in sides.enumerated() {
            let keptForOthers = CGFloat(sides.count - index - 1) * SidebarWidth.minimum
            let width = max(min(widths[side] ?? SidebarWidth.initial, room - keptForOthers), SidebarWidth.minimum)
            result[side] = width
            room -= width
        }
        return result
    }

    func setWidth(_ width: CGFloat, of side: PanelSide) {
        let width = min(max(width, SidebarWidth.minimum), SidebarWidth.maximum)
        guard widths[side] != width else { return }
        widths[side] = width
        defaults.set(Double(width), forKey: Self.widthKey(side))
    }

    func setHeights(_ heights: [CGFloat], on side: PanelSide) { arrangement.setHeights(heights, on: side) }

    // MARK: Without dragging

    func close(_ panels: [Panel]) { arrangement.close(panels) }

    func open(_ panel: Panel) { arrangement.open(panel) }

    func bringToFront(_ panel: Panel) { arrangement.bringToFront(panel) }

    func setFolded(_ isFolded: Bool, groupOf panel: Panel) { arrangement.setFolded(isFolded, groupOf: panel) }

    func move(_ panel: Panel, to place: PanelDropPlace) { arrangement.move([panel], to: place) }

    /// Puts a panel into the column at a side, under the panels there.
    func dock(_ panel: Panel, on side: PanelSide) {
        let others = arrangement.column(side).flatMap(\.panels).filter { $0 != panel }
        move(panel, to: others.last.map { .stacked(beside: $0, isAbove: false) } ?? .column(side))
    }

    /// Lets a panel float beside its place, or at the pointer where that is not known.
    func float(_ panel: Panel, from area: PanelGroupArea? = nil) {
        let place = area?.frameOnScreen ?? CGRect(origin: NSEvent.mouseLocation, size: .zero)
        arrangement.float([panel], at: Self.floatingFrame(of: [panel], topLeft: CGPoint(x: place.minX + 40, y: place.maxY - 40)))
    }

    private static func floatingFrame(of panels: [Panel], topLeft: CGPoint) -> CGRect {
        let height = panels.map(\.floatingHeight).max() ?? 0
        return CGRect(x: topLeft.x, y: topLeft.y - height, width: floatingWidth, height: height)
    }

    // MARK: Windows

    /// Shows the floating panels from now on, whenever there is a document for them.
    func start() {
        updates = FloatingWindowUpdates { [weak self] in self?.updateWindows() }
    }

    /// Opens, closes and fills the windows of the floating panels for the document in front.
    func updateWindows() {
        var model = keyDocument.model
        if let shown = model, shown.isInFocus || shown.isLocked || shown.pageCount == 0 || !shown.arePanelsShown { model = nil }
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
            let content = FloatingPanelGroup(model: model, group: floating.group, panels: self, isDimmed: hasSheet)
            let title = floating.group.front.localizedName
            if let window = windows[floating.id] {
                window.show(content)
                window.title = title
            } else {
                let window = PanelWindow(content, title: title, model: model)
                window.resized = { [weak self] in self?.arrangement.setFrame($0, ofFloatingGroup: floating.id) }
                windows[floating.id] = window
            }
            guard let window = windows[floating.id] else { continue }
            window.model = model
            window.takesKeys = floating.group.front.sidebarPanel != nil
            window.isFolded = floating.group.isFolded
            guard window !== draggedWindow, !window.inLiveResize else { continue }
            // The place kept stays the person's: when the display is back, so is the panel.
            // Folded, only the top of it is there.
            let size = CGSize(width: floating.frame.width,
                              height: floating.group.isFolded ? PanelGroupHeading.height : floating.frame.height)
            let topLeft = Self.placeOnScreen(CGPoint(x: floating.frame.minX, y: floating.frame.maxY), size: size,
                                             visibleFrames: NSScreen.screens.map(\.visibleFrame))
            window.setFrame(CGRect(origin: CGPoint(x: topLeft.x, y: topLeft.y - size.height), size: size), display: true)
            if !window.isVisible {
                window.orderFront(nil)
                // AppKit gives a new window's keys to the first view that takes them. The thumbnails would be
                // marked as if Delete acted on them, while the document's window has the keys.
                window.makeFirstResponder(nil)
            }
        }
    }

    /// Where a panel or toolbar kept at `topLeft` goes: there, while its heading is on a screen, or else whole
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

    // MARK: Dragging

    func add(_ area: PanelGroupArea) { groupAreas.add(area) }
    func add(_ area: PanelDockArea) { dockAreas.add(area) }

    /// Starts dragging panels of one group, and follows the pointer until the button goes up. `topLeft` is
    /// the corner of what was taken hold of.
    func beginDragging(_ panels: [Panel], at pointer: CGPoint, topLeft: CGPoint) {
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
            let topLeft = CGPoint(x: draggedWindow.frame.minX, y: draggedWindow.frame.maxY)
            if let draggedFloatingID, let kept = arrangement.floating.first(where: { $0.id == draggedFloatingID })?.frame {
                // The size kept, not the window's: that of a folded group is the heading's.
                arrangement.setFrame(CGRect(origin: CGPoint(x: topLeft.x, y: topLeft.y - kept.height), size: kept.size),
                                     ofFloatingGroup: draggedFloatingID)
            } else {
                arrangement.float(dragged, at: Self.floatingFrame(of: dragged, topLeft: topLeft))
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
    private func target(at pointer: CGPoint) -> PanelDropTarget? {
        // Floating panels lie over the windows. They take others as tabs only.
        if let window = windows.values.first(where: { $0 !== draggedWindow && $0.isVisible && $0.frame.contains(pointer) }) {
            guard window.attachedSheet == nil, let area = groupAreas.allObjects.first(where: { $0.window === window }),
                  let group = area.groupID.flatMap(arrangement.group) else { return nil }
            return PanelDropTarget(place: Self.place(of: dragged, at: pointer, in: group, area, canStack: false), area: area)
        }
        guard let front = NSWindow.documentWindow(at: pointer), front.attachedSheet == nil else { return nil }
        func isHit(_ area: NSView) -> Bool {
            area.window === front && !area.isHiddenOrHasHiddenAncestor && area.frameOnScreen?.contains(pointer) == true
        }
        if let area = groupAreas.allObjects.first(where: isHit), let group = area.groupID.flatMap(arrangement.group) {
            return PanelDropTarget(place: Self.place(of: dragged, at: pointer, in: group, area, canStack: true), area: area)
        }
        guard let area = dockAreas.allObjects.first(where: isHit), let frame = area.frameOnScreen else { return nil }
        // The room a column has left, when its groups are folded: under the last one.
        let widths = columnWidths(in: frame.width)
        for side in PanelSide.allCases where (side == .left ? pointer.x - frame.minX : frame.maxX - pointer.x) <= widths[side] ?? 0 {
            guard let last = arrangement.column(side).last?.panels.last(where: { !dragged.contains($0) }) else { return nil }
            return PanelDropTarget(place: .stacked(beside: last, isAbove: false), area: area)
        }
        let side: PanelSide
        if pointer.x - frame.minX <= Self.dockingDistance { side = .left }
        else if frame.maxX - pointer.x <= Self.dockingDistance { side = .right }
        else { return nil }
        return arrangement.column(side).isEmpty ? PanelDropTarget(place: .column(side), area: area) : nil
    }

    /// Where in or beside a group the panels would go: among its tabs over those, above or below it in its
    /// upper or lower quarter, and as its last tab in between.
    private static func place(of dragged: [Panel], at pointer: CGPoint, in group: PanelArrangement.Group,
                              _ area: PanelGroupArea, canStack: Bool) -> PanelDropPlace {
        // A group does not go into itself.
        let others = group.panels.filter { !dragged.contains($0) }
        guard let anchor = others.first, let window = area.window else { return .unchanged }
        let point = area.convert(window.convertPoint(fromScreen: pointer), from: nil)
        if point.y <= PanelGroupHeading.height {
            return .tab(beside: anchor, before: others.first { (area.tabFrames[$0]?.midX ?? 0) > point.x })
        }
        let share = (point.y - PanelGroupHeading.height) / max(area.bounds.height - PanelGroupHeading.height, 1)
        if canStack, share < 0.25 { return .stacked(beside: anchor, isAbove: true) }
        if canStack, share > 0.75 { return .stacked(beside: anchor, isAbove: false) }
        // Its own tab let go over the panel stays where it is.
        return others.count < group.panels.count ? .unchanged : .tab(beside: anchor, before: nil)
    }
}

extension ViewerModel {
    /// Whether any panel is to be seen with this document. Shown again after all were closed, all are opened.
    var arePanelsOpen: Bool {
        get { arePanelsShown && !Panels.shared.arrangement.isEmpty }
        set {
            if newValue, Panels.shared.arrangement.isEmpty { Panel.allCases.forEach(Panels.shared.open) }
            arePanelsShown = newValue
        }
    }
}

/// The window of a floating group. The document's window stays the main one.
final class PanelWindow: FloatingPanel, NSWindowDelegate {
    /// Told of the frame the person has dragged the window's edges to.
    var resized: (CGRect) -> Void = { _ in }
    /// The document shown.
    weak var model: ViewerModel?
    /// Whether a click takes the keys: with thumbnails, bookmarks or comments in front, as the arrow keys and
    /// Delete act on those. A click on a tool leaves them, and the text selected, with the document.
    var takesKeys = true {
        didSet { becomesKeyOnlyIfNeeded = !takesKeys }
    }
    /// Whether only the heading is there, whose height is not to be changed.
    var isFolded = false {
        didSet {
            guard isFolded != oldValue else { return }
            if isFolded { styleMask.remove(.resizable) } else { styleMask.insert(.resizable) }
            minSize = Self.minimumSize(isFolded: isFolded)
        }
    }

    static func minimumSize(isFolded: Bool) -> CGSize {
        CGSize(width: SidebarWidth.minimum, height: isFolded ? PanelGroupHeading.height : 90)
    }

    init<Content: View>(_ content: Content, title: String, model: ViewerModel) {
        self.model = model
        super.init(content, title: title)
        styleMask.insert(.resizable)
        becomesKeyOnlyIfNeeded = false
        minSize = Self.minimumSize(isFolded: false)
    }

    /// The first click takes the keys and acts as well. Left to AppKit, SwiftUI lost the click that made the
    /// window key, and a thumbnail was chosen only by the second one.
    override func sendEvent(_ event: NSEvent) {
        if takesKeys, event.type == .leftMouseDown, !isKeyWindow { makeKey() }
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
final class PanelGroupArea: NSView {
    var groupID: UUID?
    /// The tabs' frames in this view.
    var tabFrames: [Panel: CGRect] = [:]

    /// From the top, as SwiftUI gives the frames.
    override var isFlipped: Bool { true }
}

/// Lies behind the pages and the columns beside them.
final class PanelDockArea: NSView {}
#endif
