#if os(macOS)
import AppKit
import SwiftUI

// The panels as they are seen: the columns beside the pages, and a group of panels with its tabs,
// docked or floating. Panels.swift has what they do.

/// Puts the columns of panels at the left and the right of the pages. The pages stay the same view
/// whichever are there: a layout of its own for each would make a new PDFView, and lose the place.
struct PanelDocks: ViewModifier {
    let model: ViewerModel
    var panels = Panels.shared
    /// The width the pages and the columns share; nil until it is measured.
    @State private var sharedWidth: CGFloat?
    @State private var area = PanelDockArea()

    func body(content: Content) -> some View {
        // Focus shows the pages only (Focus.swift).
        let widths = model.arePanelsShown && !model.isInFocus ? sharedWidth.map(panels.columnWidths) ?? [:] : [:]
        HStack(spacing: 0) {
            if let width = widths[.left] {
                PanelColumn(model: model, side: .left, panels: panels).frame(width: width)
                SidebarHandle(side: .left, width: width, panels: panels)
                Divider()
            }
            content.frame(maxWidth: .infinity, maxHeight: .infinity)
            if let width = widths[.right] {
                Divider()
                if width > Panels.iconColumnWidth {
                    SidebarHandle(side: .right, width: width, panels: panels)
                    PanelColumn(model: model, side: .right, panels: panels).frame(width: width)
                } else {
                    PanelIconColumn(model: model, side: .right, panels: panels).frame(width: width)
                }
            }
        }
        .background(Color(nsColor: .windowBackgroundColor))
        .background(PanelDockAreaView(area: area, panels: panels))
        .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { sharedWidth = $0 }
        .overlay(alignment: dropSide == .right ? .trailing : .leading) {
            if dropSide != nil { DropMark().frame(width: Panels.dockingDistance) }
        }
    }

    /// The side where the panels dragged would start a column, or go under the last group of one.
    private var dropSide: PanelSide? {
        guard let target = panels.dropTarget, target.area === area else { return nil }
        switch target.place {
        case let .column(side): return side
        case let .stacked(beside, _): return panels.arrangement.side(of: beside)
        case .tab, .unchanged: return nil
        }
    }
}

/// Marks where the panels or the toolbar that are dragged would go.
struct DropMark: View {
    var body: some View {
        Rectangle()
            .fill(Color.accentColor.opacity(0.35))
            .allowsHitTesting(false)
            .accessibilityHidden(true)
    }
}

/// The groups docked at one side, one under another, with handles between them that divide the height.
private struct PanelColumn: View {
    let model: ViewerModel
    let side: PanelSide
    let panels: Panels
    /// The heights when the drag of a handle began.
    @State private var heightsAtStart: [CGFloat] = []

    private static let handleHeight: CGFloat = 9
    private static let minimumHeight: CGFloat = 90

    var body: some View {
        let groups = panels.arrangement.column(side)
        GeometryReader { geometry in
            let heights = Self.heights(of: groups, in: geometry.size.height)
            VStack(spacing: 0) {
                ForEach(Array(groups.enumerated()), id: \.element.id) { index, group in
                    if index > 0 { handle(below: index - 1, heights) }
                    PanelGroup(model: model, group: group, panels: panels, isFloating: false)
                        .frame(height: heights[index])
                }
            }
        }
    }

    /// A folded group has its heading only, and the others divide the rest by their shares.
    static func heights(of groups: [PanelArrangement.Group], in total: CGFloat) -> [CGFloat] {
        let open = groups.filter { !$0.isFolded }
        let taken = CGFloat(groups.count - 1) * handleHeight + CGFloat(groups.count - open.count) * PanelGroupHeading.height
        var divided = heights(of: open.map(\.share), dividing: max(total - taken, 0))[...]
        return groups.map { $0.isFolded ? PanelGroupHeading.height : divided.removeFirst() }
    }

    /// Divides the height by the shares; each group keeps the least height while there is room for all.
    private static func heights(of shares: [Double], dividing room: CGFloat) -> [CGFloat] {
        let least = min(minimumHeight, room / CGFloat(max(shares.count, 1)))
        let sum = shares.reduce(0, +)
        let spare = room - least * CGFloat(shares.count)
        // What is over the least height is divided in proportion to what each would have over it.
        let wishes = shares.map { max(room * $0 / sum - least, 0) }
        let wished = wishes.reduce(0, +)
        return wishes.map { least + (wished > 0 ? spare * $0 / wished : spare / CGFloat(shares.count)) }
    }

    private func handle(below index: Int, _ heights: [CGFloat]) -> some View {
        Divider()
            .frame(maxWidth: .infinity)
            .frame(height: Self.handleHeight)
            .overlay {
                DividerDragArea(isVertical: false) {
                    heightsAtStart = heights
                } moved: { distance in
                    var heights = heightsAtStart
                    let groups = panels.arrangement.column(side)
                    // A folded group keeps its height; the next open ones above and below change theirs.
                    guard heights.count == groups.count, let upper = groups.indices.last(where: { $0 <= index && !groups[$0].isFolded }),
                          let lower = groups.indices.first(where: { $0 > index && !groups[$0].isFolded }) else { return }
                    let both = heights[upper] + heights[lower]
                    guard both > 2 * Self.minimumHeight else { return }
                    heights[upper] = min(max(heights[upper] + distance, Self.minimumHeight), both - Self.minimumHeight)
                    heights[lower] = both - heights[upper]
                    panels.setHeights(heights, on: side)
                }
            }
            .help(Text("Drag to change the height of the panels"))
            .accessibilityHidden(true)
    }
}

/// One group: the tabs of its panels, and the panel in front.
private struct PanelGroup: View {
    let model: ViewerModel
    let group: PanelArrangement.Group
    let panels: Panels
    let isFloating: Bool
    /// Tells a drag where this group and its tabs are.
    @State private var area = PanelGroupArea()

    var body: some View {
        VStack(spacing: 0) {
            PanelGroupHeading(model: model, group: group, panels: panels, area: area, isFloating: isFloating)
            if !group.isFolded {
                PanelContent(model: model, panel: group.front)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .coordinateSpace(.named(PanelGroupHeading.space))
        .background(PanelGroupAreaView(area: area, groupID: group.id, panels: panels))
        .overlay { dropMark }
        .accessibilityElement(children: .contain)
        .accessibilityLabel(Text("Panels"))
    }

    /// The whole group where the panels dragged would become tabs, or the half they would take.
    @ViewBuilder
    private var dropMark: some View {
        if let target = panels.dropTarget, target.area === area {
            switch target.place {
            case .tab: DropMark()
            case let .stacked(_, isAbove):
                VStack(spacing: 0) {
                    if !isAbove { Color.clear.allowsHitTesting(false) }
                    DropMark()
                    if isAbove { Color.clear.allowsHitTesting(false) }
                }
            case .column, .unchanged: EmptyView()
            }
        }
    }
}

/// The tabs of a group, and the buttons of every panel (PanelHeading.swift) for the one in front. A tab is dragged alone, the room beside
/// the tabs drags the whole group.
struct PanelGroupHeading: View {
    static let height: CGFloat = 30
    nonisolated static let space = "PanelGroup"

    let model: ViewerModel
    let group: PanelArrangement.Group
    let panels: Panels
    let area: PanelGroupArea
    let isFloating: Bool

    var body: some View {
        // The buttons are for the panel in front, as its name is the one seen.
        PanelHeading(model: model, name: group.front.localizedName, close: { panels.close([group.front]) }) {
            // Smaller names where the column is narrow, as all three are at the width it starts with, and
            // icons where those do not fit either. With many panels even those scroll.
            ViewThatFits(in: .horizontal) {
                tabs(.names)
                tabs(.smallNames)
                tabs(.icons)
                ScrollViewReader { reader in
                    ScrollView(.horizontal, showsIndicators: false) { tabs(.icons) }
                        .onAppear { reader.scrollTo(group.front) }
                        .onChange(of: group.front) { _, front in reader.scrollTo(front) }
                }
            }
            // Or the room beside the tabs, which takes any width, gets half of it.
            .layoutPriority(1)
            Color.clear
                .frame(minWidth: 6, maxWidth: .infinity)
                .overlay { PanelHeadingDragArea(click: model.returnKeysToPages) { drag(group.panels, $0, $1) } }
                .help(Text("Drag to move the panels"))
                .accessibilityHidden(true)
        } options: {
            Button(group.isFolded ? "Expand Panel" : "Collapse Panel") {
                panels.setFolded(!group.isFolded, groupOf: group.front)
                model.returnKeysToPages()
            }
            moves
        }
        .padding(.horizontal, 4)
        .frame(height: Self.height)
    }

    private enum TabLook { case names, smallNames, icons }

    private func tabs(_ look: TabLook) -> some View {
        HStack(spacing: look == .smallNames ? 0 : 2) {
            ForEach(group.panels) { panel in tab(panel, look) }
        }
    }

    private func tab(_ panel: Panel, _ look: TabLook) -> some View {
        let isFront = panel == group.front
        // The tool picked may be in a panel that is not seen.
        let hasPickedTool = panel.category != nil && model.annotationTool.category == panel.category
        return Button { choose(panel) } label: {
            Group {
                if look == .icons {
                    Image(systemName: panel.systemImage)
                } else {
                    Text(panel.title)
                        .font((look == .names ? Font.subheadline : .caption).weight(isFront ? .semibold : .regular))
                        .fixedSize()
                }
            }
            .foregroundStyle(hasPickedTool ? AnyShapeStyle(.tint) : isFront ? AnyShapeStyle(.primary) : AnyShapeStyle(.secondary))
            .padding(.horizontal, look == .smallNames ? 4 : 6)
            .frame(height: 22)
            .background(isFront ? Color.primary.opacity(0.1) : .clear, in: RoundedRectangle(cornerRadius: 5))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        // Takes the mouse; the button is for the keyboard and VoiceOver.
        .overlay { PanelHeadingDragArea(click: { choose(panel) }) { drag([panel], $0, $1) } }
        .opacity(panels.dragged.contains(panel) ? 0.4 : 1)
        .onGeometryChange(for: CGRect.self) { $0.frame(in: .named(Self.space)) } action: { area.tabFrames[panel] = $0 }
        .help(Text(panel.title))
        .accessibilityLabel(Text(panel.title))
        .accessibilityValue(hasPickedTool ? Text(model.annotationTool.title) : Text(verbatim: ""))
        .accessibilityAddTraits(isFront ? .isSelected : [])
    }

    private func choose(_ panel: Panel) {
        panels.bringToFront(panel)
        model.returnKeysToPages()
    }

    private func drag(_ dragged: [Panel], _ pointer: CGPoint, _ topLeft: CGPoint) {
        panels.beginDragging(dragged, at: pointer, topLeft: topLeft)
    }

    /// The same moves for those who do not drag.
    @ViewBuilder
    private var moves: some View {
        let panel = group.front
        let isAlone = group.panels.count == 1
        Button("Float Panel") { panels.float(panel, from: area) }
            .disabled(isFloating && isAlone)
        ForEach(PanelSide.allCases, id: \.self) { side in
            Button(side == .left ? "Dock Panel on the Left" : "Dock Panel on the Right") { panels.dock(panel, on: side) }
                .disabled(panels.arrangement.column(side).flatMap(\.panels) == [panel])
        }
        let others = Panel.allCases.filter { !group.panels.contains($0) && panels.arrangement.group(of: $0) != nil }
        Menu("Combine With") {
            ForEach(others) { other in
                Button(other.title) { panels.move(panel, to: .tab(beside: other, before: nil)) }
            }
        }
        .disabled(others.isEmpty)
        if !isAlone {
            Divider()
            Button("Close All Tabs") { panels.close(group.panels) }
        }
    }
}

/// The panels of a side as icons, each of which opens its panel over the pages: where the window has no room for
/// the column.
private struct PanelIconColumn: View {
    let model: ViewerModel
    let side: PanelSide
    let panels: Panels

    var body: some View {
        ScrollView {
            VStack(spacing: 0) {
                ForEach(Array(panels.arrangement.column(side).enumerated()), id: \.element.id) { index, group in
                    if index > 0 { Divider().padding(4) }
                    ForEach(group.panels) { PanelIcon(model: model, panel: $0, panels: panels) }
                }
            }
            .padding(.vertical, 6)
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel(Text("Panels"))
    }
}

private struct PanelIcon: View {
    let model: ViewerModel
    let panel: Panel
    let panels: Panels
    @State private var isPanelShown = false

    var body: some View {
        Button {
            isPanelShown = true
            model.returnKeysToPages()
        } label: {
            Label(panel.title, systemImage: panel.systemImage)
                .labelStyle(.iconOnly)
                .frame(maxWidth: .infinity)
        }
        .buttonStyle(PanelRowStyle(isOn: panel.category != nil && model.annotationTool.category == panel.category))
        .padding(.horizontal, 4)
        .help(Text(panel.title))
        .popover(isPresented: $isPanelShown, arrowEdge: .leading) {
            VStack(spacing: 4) {
                PanelHeading(model: model, name: panel.localizedName) {
                    Text(panel.title).font(.subheadline.weight(.semibold)).padding(.leading, 6)
                    Spacer(minLength: 0)
                } options: {
                    Button("Float Panel") { leave { panels.float(panel) } }
                    Button("Close Panel") { leave { panels.close([panel]) } }
                }
                // A tool picked is used on the pages next, so the panel goes out of their way.
                PanelContent(model: model, panel: panel) { isPanelShown = false }
            }
            .padding(8)
            .frame(width: Panels.floatingWidth, height: panel.floatingHeight)
        }
    }

    private func leave(_ action: () -> Void) {
        isPanelShown = false
        action()
        model.returnKeysToPages()
    }
}

/// What a panel shows, wherever it is.
private struct PanelContent: View {
    let model: ViewerModel
    let panel: Panel
    /// Runs after each press of a button in a panel with tools.
    var afterPress: () -> Void = {}

    var body: some View {
        if let sidebarPanel = panel.sidebarPanel {
            SidebarPanelContent(model: model, panel: sidebarPanel)
        } else {
            ToolPanelContent(model: model, panel: panel) {
                afterPress()
                model.returnKeysToPages()
            }
        }
    }
}

/// What a floating group's window shows: the same group as in a column.
struct FloatingPanelGroup: View {
    let model: ViewerModel
    let group: PanelArrangement.Group
    let panels: Panels
    /// While a sheet is up on the document, which dims its columns too.
    let isDimmed: Bool

    var body: some View {
        PanelGroup(model: model, group: group, panels: panels, isFloating: true)
            // Another document has other pages, and nothing of this one's is to be left.
            .id(ObjectIdentifier(model))
            .frame(minWidth: SidebarWidth.minimum, maxWidth: .infinity,
                   minHeight: PanelWindow.minimumSize(isFolded: group.isFolded).height, maxHeight: .infinity)
            .modifier(FloatingPanelLook(name: group.front.localizedName, isDimmed: isDimmed))
            .defaultAppStorage(panels.defaults)
            // The document's window waits with a file changed elsewhere while a name is typed here.
            .environment(model.inputPanels)
    }
}

/// What follows the pointer while panels are dragged out of a column.
struct DraggedPanelNames: View {
    let panels: [Panel]

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 6)
        HStack(spacing: 8) {
            ForEach(panels) { Label($0.title, systemImage: $0.systemImage).labelStyle(.titleAndIcon) }
        }
        .font(.subheadline.weight(.semibold))
        .padding(.horizontal, 10)
        .frame(height: 28)
        .fixedSize()
        .background(Color(nsColor: .windowBackgroundColor), in: shape)
        .overlay { shape.strokeBorder(.separator) }
    }
}

// MARK: The areas behind

private struct PanelGroupAreaView: NSViewRepresentable {
    let area: PanelGroupArea
    let groupID: UUID
    let panels: Panels

    func makeNSView(context: Context) -> PanelGroupArea {
        panels.add(area)
        return area
    }

    func updateNSView(_ view: PanelGroupArea, context: Context) { view.groupID = groupID }
}

private struct PanelDockAreaView: NSViewRepresentable {
    let area: PanelDockArea
    let panels: Panels

    func makeNSView(context: Context) -> PanelDockArea {
        panels.add(area)
        return area
    }

    func updateNSView(_ view: PanelDockArea, context: Context) {}
}
#endif
