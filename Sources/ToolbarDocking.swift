#if os(macOS)
import AppKit
import SwiftUI

// Where the two toolbars are. Each lies along an edge of the document's window: the horizontal toolbar
// (HorizontalToolbar.swift) at the top or the bottom, the vertical toolbar (VerticalToolbar.swift) at the
// left or the right. Dragged by its grip it comes off and floats over the windows, as an annotation panel
// does (FloatingAnnotationPanels.swift); let go near one of its edges, it docks there. It has the close
// button and the options of every panel (PanelHeading.swift). The places are the
// same for every window and kept for the next time.

/// One of the two toolbars.
enum ToolbarKind: String, CaseIterable {
    case horizontal, vertical

    /// The edges of a window it docks at, its usual one first.
    var edges: [ToolbarEdge] { self == .horizontal ? [.top, .bottom] : [.left, .right] }

    /// Its name as the window of the floating toolbar has it.
    var localizedName: String {
        self == .horizontal ? String(localized: "Horizontal Toolbar") : String(localized: "Vertical Toolbar")
    }
}

enum ToolbarEdge: String {
    case top, bottom, left, right
}

/// Where a toolbar is, in the form the defaults keep: the edge's name, or "120.0 800.0".
enum ToolbarPlace: RawRepresentable, Equatable {
    case docked(ToolbarEdge)
    /// Floating, with its top left corner there in AppKit's screen coordinates.
    case floating(CGPoint)

    init?(rawValue: String) {
        if let edge = ToolbarEdge(rawValue: rawValue) {
            self = .docked(edge)
            return
        }
        let place = rawValue.split(separator: " ").compactMap { Double($0) }
        guard place.count == 2, place.allSatisfy(\.isFinite) else { return nil }
        self = .floating(CGPoint(x: place[0], y: place[1]))
    }

    var rawValue: String {
        switch self {
        case let .docked(edge): edge.rawValue
        case let .floating(corner): "\(Double(corner.x)) \(Double(corner.y))"
        }
    }
}

/// The places of the toolbars, the windows of the floating ones, and the one drag under way.
@MainActor
@Observable
final class Toolbars {
    static let shared = Toolbars()
    static func isOpenKey(_ toolbar: ToolbarKind) -> String { "is\(toolbar.rawValue.capitalized)ToolbarShown" }
    static func placeKey(_ toolbar: ToolbarKind) -> String { toolbar.rawValue + "ToolbarPlace" }
    /// How near the pointer must come to an edge of the window for the toolbar to dock there.
    static let dockingDistance: CGFloat = 48

    private(set) var places: [ToolbarKind: ToolbarPlace]
    /// The toolbars closed. Each keeps its place, for when it is opened again.
    private(set) var closed: Set<ToolbarKind>
    /// The toolbar being dragged; nil when none is.
    private(set) var dragged: ToolbarKind?
    /// Where it would dock if it were let go now.
    private(set) var dropTarget: (area: ToolbarDockArea, edge: ToolbarEdge)?

    @ObservationIgnored let defaults: UserDefaults
    @ObservationIgnored private let keyDocument: KeyDocumentWindow
    @ObservationIgnored private(set) var windows: [ToolbarKind: FloatingPanel] = [:]
    /// The insides of all windows and tabs that a toolbar can dock in.
    @ObservationIgnored private let areas = NSHashTable<ToolbarDockArea>.weakObjects()
    @ObservationIgnored private var updates: FloatingWindowUpdates?
    /// From the dragged toolbar's top left corner to the pointer.
    @ObservationIgnored private var grabOffset = CGSize.zero
    /// What Escape brings back.
    @ObservationIgnored private var placeBeforeDrag: ToolbarPlace?
    @ObservationIgnored private let dragMonitor = PanelDragMonitor()

    init(defaults: UserDefaults = .standard, keyDocument: KeyDocumentWindow = .shared) {
        self.defaults = defaults
        self.keyDocument = keyDocument
        closed = Set(ToolbarKind.allCases.filter { defaults.object(forKey: Self.isOpenKey($0)) as? Bool == false })
        places = Dictionary(uniqueKeysWithValues: ToolbarKind.allCases.map { toolbar in
            let kept = defaults.string(forKey: Self.placeKey(toolbar)).flatMap(ToolbarPlace.init)
            // An edge of the other toolbar is none of its own.
            if case let .docked(edge)? = kept, !toolbar.edges.contains(edge) { return (toolbar, .docked(toolbar.edges[0])) }
            return (toolbar, kept ?? .docked(toolbar.edges[0]))
        })
    }

    /// The edge a toolbar is docked at; nil while it floats.
    func edge(of toolbar: ToolbarKind) -> ToolbarEdge? {
        if case let .docked(edge)? = places[toolbar] { edge } else { nil }
    }

    private func put(_ toolbar: ToolbarKind, _ place: ToolbarPlace) {
        guard places[toolbar] != place else { return }
        places[toolbar] = place
        defaults.set(place.rawValue, forKey: Self.placeKey(toolbar))
    }

    func isOpen(_ toolbar: ToolbarKind) -> Bool { !closed.contains(toolbar) }

    func setOpen(_ toolbar: ToolbarKind, _ isOpen: Bool) {
        guard isOpen != self.isOpen(toolbar) else { return }
        if isOpen { closed.remove(toolbar) } else { closed.insert(toolbar) }
        defaults.set(isOpen, forKey: Self.isOpenKey(toolbar))
    }

    // MARK: Without dragging

    /// Docks a toolbar at an edge of its own, or where it usually is.
    func dock(_ toolbar: ToolbarKind, at edge: ToolbarEdge? = nil) { put(toolbar, .docked(edge ?? toolbar.edges[0])) }

    /// Lets a toolbar float over the document's window, near its top left.
    func float(_ toolbar: ToolbarKind, over window: NSWindow?) {
        guard let frame = areas.allObjects.first(where: { $0.window === window && !$0.isHiddenOrHasHiddenAncestor })?.frameOnScreen
        else { return }
        put(toolbar, .floating(CGPoint(x: frame.minX + 80, y: frame.maxY - 80)))
    }

    // MARK: Windows

    /// Shows the floating toolbars from now on, whenever there is a document for them. It follows the same
    /// changes as `AnnotationPanels.start`.
    func start() {
        updates = FloatingWindowUpdates { [weak self] in self?.updateWindows() }
    }

    /// Opens, closes and fills the windows of the floating toolbars for the document in front.
    func updateWindows() {
        let model = keyDocument.model.flatMap { $0.isInFocus ? nil : $0 }
        if model == nil, dragged != nil { endDragging() }
        for toolbar in ToolbarKind.allCases {
            guard let model, case let .floating(corner)? = places[toolbar], Self.isShown(toolbar, for: model, self) else {
                windows[toolbar]?.discard()
                windows[toolbar] = nil
                continue
            }
            let content = FloatingToolbar(model: model, toolbar: toolbar, isDimmed: model.pdfView?.window?.attachedSheet != nil)
            if let window = windows[toolbar] {
                window.show(content)
            } else {
                windows[toolbar] = FloatingPanel(content, title: toolbar.localizedName)
            }
            guard toolbar != dragged, let window = windows[toolbar] else { continue }
            window.setFrameTopLeftPoint(AnnotationPanels.placeOnScreen(corner, size: window.frame.size,
                                                                       visibleFrames: NSScreen.screens.map(\.visibleFrame)))
            if !window.isVisible { window.orderFront(nil) }
        }
    }

    /// The vertical toolbar needs pages, and both can be closed.
    static func isShown(_ toolbar: ToolbarKind, for model: ViewerModel, _ toolbars: Toolbars) -> Bool {
        toolbars.isOpen(toolbar) && (toolbar == .horizontal || !model.isLocked && model.pageCount > 0)
    }

    // MARK: Dragging

    func add(_ area: ToolbarDockArea) { areas.add(area) }

    /// Starts dragging a toolbar by its grip, and follows the pointer until the button goes up.
    func beginDragging(_ toolbar: ToolbarKind, at pointer: CGPoint, toolbarTopLeft: CGPoint) {
        guard dragged == nil else { return }
        dragged = toolbar
        placeBeforeDrag = places[toolbar]
        grabOffset = CGSize(width: pointer.x - toolbarTopLeft.x, height: pointer.y - toolbarTopLeft.y)
        dragMonitor.start(moved: { [weak self] in self?.dragMoved(to: $0) }, ended: { [weak self] in self?.endDragging() },
                          cancelled: { [weak self] in self?.cancelDragging() })
    }

    /// The toolbar follows the pointer. Near an edge it docks at, the window shows where it would go.
    func dragMoved(to pointer: CGPoint) {
        guard let toolbar = dragged else { return }
        let target = target(of: toolbar, at: pointer)
        if dropTarget?.area !== target?.area || dropTarget?.edge != target?.edge { dropTarget = target }
        let corner = CGPoint(x: pointer.x - grabOffset.width, y: pointer.y - grabOffset.height)
        if edge(of: toolbar) != nil {
            // Still at its own edge, it stays there.
            if let target, .docked(target.edge) == places[toolbar] { return }
            put(toolbar, .floating(corner))
            updateWindows()
        }
        windows[toolbar]?.setFrameTopLeftPoint(corner)
        windows[toolbar]?.alphaValue = target == nil ? 1 : 0.5
        windows[toolbar]?.orderFront(nil)
    }

    /// The toolbar stays where it was let go: at the edge, or floating.
    func endDragging() {
        guard let toolbar = dragged else { return }
        if let dropTarget {
            put(toolbar, .docked(dropTarget.edge))
        } else if let window = windows[toolbar] {
            put(toolbar, .floating(CGPoint(x: window.frame.minX, y: window.frame.maxY)))
        }
        dragIsOver()
    }

    /// Escape: the toolbar is where it was before the drag.
    func cancelDragging() {
        guard let toolbar = dragged else { return }
        if let placeBeforeDrag { put(toolbar, placeBeforeDrag) }
        dragIsOver()
    }

    private func dragIsOver() {
        dragMonitor.stop()
        dragged.flatMap { windows[$0] }?.alphaValue = 1
        dragged = nil
        dropTarget = nil
        keyDocument.model?.returnKeysToPages()
    }

    /// The edge near the pointer in the window under it that a toolbar would dock at.
    private func target(of toolbar: ToolbarKind, at pointer: CGPoint) -> (area: ToolbarDockArea, edge: ToolbarEdge)? {
        // Somewhat outside of the window is near its edge as well.
        let area = areas.allObjects.first { area in
            guard let window = area.window, window.isVisible, window.isOnActiveSpace, window.attachedSheet == nil,
                  !area.isHiddenOrHasHiddenAncestor, let frame = area.frameOnScreen,
                  frame.insetBy(dx: -Self.dockingDistance, dy: -Self.dockingDistance).contains(pointer) else { return false }
            // Not one covered by another document's window there.
            let front = NSWindow.documentWindow(at: pointer)
            return front == nil || front === window
        }
        guard let area, let frame = area.frameOnScreen else { return nil }
        return Self.edge(of: toolbar, near: pointer, in: frame).map { (area, $0) }
    }

    /// The edge of a frame on the screen that a toolbar docks at from there.
    static func edge(of toolbar: ToolbarKind, near pointer: CGPoint, in frame: CGRect) -> ToolbarEdge? {
        func distance(_ edge: ToolbarEdge) -> CGFloat {
            switch edge {
            case .top: abs(frame.maxY - pointer.y)
            case .bottom: abs(pointer.y - frame.minY)
            case .left: abs(pointer.x - frame.minX)
            case .right: abs(frame.maxX - pointer.x)
            }
        }
        return toolbar.edges.filter { distance($0) <= dockingDistance }.min { distance($0) < distance($1) }
    }
}

/// A toolbar out of its window's edge.
private struct FloatingToolbar: View {
    let model: ViewerModel
    let toolbar: ToolbarKind
    /// While a sheet is up on the document, which dims the docked ones too.
    let isDimmed: Bool
    /// As wide as its buttons and the Find field need.
    private static let horizontalWidth: CGFloat = 680

    var body: some View {
        Group {
            switch toolbar {
            case .horizontal: HorizontalToolbar(model: model).frame(width: Self.horizontalWidth)
            case .vertical: VerticalToolbar(model: model).fixedSize()
            }
        }
        .modifier(FloatingPanelLook(name: toolbar.localizedName, isDimmed: isDimmed))
    }
}

/// Puts the docked toolbars around what a document's window shows. That stays the same view wherever they
/// are: a layout of its own for each would make a new PDFView, and lose the place.
struct DockedToolbars: ViewModifier {
    let model: ViewerModel
    var toolbars = Toolbars.shared
    @State private var area = ToolbarDockArea()

    func body(content: Content) -> some View {
        VStack(spacing: 0) {
            if isDocked(.horizontal, at: .top) {
                HorizontalToolbar(model: model)
                Divider()
            }
            HStack(spacing: 0) {
                if isDocked(.vertical, at: .left) {
                    dockedVerticalToolbar
                    Divider()
                }
                content.frame(maxWidth: .infinity, maxHeight: .infinity)
                if isDocked(.vertical, at: .right) {
                    Divider()
                    dockedVerticalToolbar
                }
            }
            if isDocked(.horizontal, at: .bottom) {
                Divider()
                HorizontalToolbar(model: model)
            }
        }
        .background(ToolbarDockAreaView(area: area, toolbars: toolbars))
        .overlay(alignment: dropAlignment) { dropMark }
    }

    /// In a low window it scrolls.
    private var dockedVerticalToolbar: some View {
        ScrollView(.vertical, showsIndicators: false) { VerticalToolbar(model: model) }
            .fixedSize(horizontal: true, vertical: false)
            .frame(maxHeight: .infinity)
            .background(Color(nsColor: .windowBackgroundColor))
    }

    /// Focus shows the pages only (Focus.swift).
    private func isDocked(_ toolbar: ToolbarKind, at edge: ToolbarEdge) -> Bool {
        !model.isInFocus && toolbars.edge(of: toolbar) == edge && Toolbars.isShown(toolbar, for: model, toolbars)
    }

    private var dropEdge: ToolbarEdge? { toolbars.dropTarget.flatMap { $0.area === area ? $0.edge : nil } }

    private var dropAlignment: Alignment {
        switch dropEdge {
        case .bottom: .bottom
        case .left: .leading
        case .right: .trailing
        case .top, nil: .top
        }
    }

    /// The strip along the edge where the dragged toolbar would dock.
    @ViewBuilder
    private var dropMark: some View {
        if let dropEdge {
            let isHorizontal = dropEdge == .top || dropEdge == .bottom
            Rectangle()
                .fill(Color.accentColor.opacity(0.35))
                .frame(width: isHorizontal ? nil : 40, height: isHorizontal ? 38 : nil)
                .allowsHitTesting(false)
                .accessibilityHidden(true)
        }
    }
}

/// Lies behind what a window shows and tells where that is on the screen.
final class ToolbarDockArea: NSView {}

private struct ToolbarDockAreaView: NSViewRepresentable {
    let area: ToolbarDockArea
    let toolbars: Toolbars

    func makeNSView(context: Context) -> ToolbarDockArea {
        toolbars.add(area)
        return area
    }

    func updateNSView(_ view: ToolbarDockArea, context: Context) {}
}

/// The bar a toolbar is dragged by. A double click docks a floating one.
struct ToolbarGrip: View {
    /// What each toolbar is called as a coordinate space, to tell where in it the grip is.
    nonisolated static let space = "Toolbar"

    let toolbar: ToolbarKind
    var toolbars = Toolbars.shared
    @State private var placeInToolbar = CGPoint.zero

    var body: some View {
        let isHorizontal = toolbar == .horizontal
        Capsule()
            .fill(.tertiary)
            .frame(width: isHorizontal ? 4 : 20, height: isHorizontal ? 20 : 4)
            .frame(width: isHorizontal ? 14 : 28, height: isHorizontal ? 28 : 14)
            .overlay {
                PanelHeadingDragArea(click: {}, doubleClick: dock) { pointer, topLeft in
                    // The place on the screen counts upward, the one in the toolbar downward.
                    toolbars.beginDragging(toolbar, at: pointer,
                                           toolbarTopLeft: CGPoint(x: topLeft.x - placeInToolbar.x, y: topLeft.y + placeInToolbar.y))
                }
            }
            .onGeometryChange(for: CGPoint.self) { $0.frame(in: .named(Self.space)).origin } action: { placeInToolbar = $0 }
            .help(Text("Drag to move the toolbar. Near an edge of the window it docks."))
            .accessibilityElement()
            .accessibilityLabel(Text("Move Toolbar"))
            .accessibilityAddTraits(.isButton)
            .accessibilityAction(.default, dock)
    }

    private func dock() {
        if toolbars.edge(of: toolbar) == nil { toolbars.dock(toolbar) }
    }
}

/// A toolbar's options that move it, for those who do not drag.
struct ToolbarMoves: View {
    let model: ViewerModel
    let toolbar: ToolbarKind
    var toolbars = Toolbars.shared

    var body: some View {
        Button("Float Toolbar") { toolbars.float(toolbar, over: model.pdfView?.window) }
            .disabled(toolbars.edge(of: toolbar) == nil)
        ForEach(toolbar.edges, id: \.self) { edge in
            Button(title(edge)) { toolbars.dock(toolbar, at: edge) }
                .disabled(toolbars.edge(of: toolbar) == edge)
        }
    }

    private func title(_ edge: ToolbarEdge) -> LocalizedStringKey {
        switch edge {
        case .top: "Dock Toolbar at the Top"
        case .bottom: "Dock Toolbar at the Bottom"
        case .left: "Dock Toolbar on the Left"
        case .right: "Dock Toolbar on the Right"
        }
    }
}
#endif
