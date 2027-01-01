#if os(macOS)
import AppKit
import SwiftUI

// The sidebar's panels as they are seen: the columns beside the pages, and a group of panels with its tabs,
// docked or floating. SidebarPanels.swift has what they do.

/// Puts the columns of panels at the left and the right of the pages. The pages stay the same view
/// whichever are there: a layout of its own for each would make a new PDFView, and lose the place.
struct SidebarDocks: ViewModifier {
    let model: ViewerModel
    var panels = SidebarPanels.shared
    /// The width the pages and the columns share; nil until it is measured.
    @State private var sharedWidth: CGFloat?
    @State private var area = SidebarDockArea()

    func body(content: Content) -> some View {
        // Focus shows the pages only (Focus.swift).
        let widths = model.isSidebarShown && !model.isInFocus ? sharedWidth.map(panels.columnWidths) ?? [:] : [:]
        HStack(spacing: 0) {
            if let width = widths[.left] {
                SidebarColumn(model: model, side: .left, panels: panels).frame(width: width)
                SidebarHandle(side: .left, width: width, panels: panels)
                Divider()
            }
            content.frame(maxWidth: .infinity, maxHeight: .infinity)
            if let width = widths[.right] {
                Divider()
                SidebarHandle(side: .right, width: width, panels: panels)
                SidebarColumn(model: model, side: .right, panels: panels).frame(width: width)
            }
        }
        .background(Color(nsColor: .windowBackgroundColor))
        .background(SidebarDockAreaView(area: area, panels: panels))
        .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { sharedWidth = $0 }
        .overlay(alignment: dropSide == .right ? .trailing : .leading) {
            if dropSide != nil { DropMark().frame(width: SidebarPanels.dockingDistance) }
        }
    }

    /// The side where the panels dragged would start a column.
    private var dropSide: SidebarSide? {
        guard let target = panels.dropTarget, target.area === area, case let .column(side) = target.place else { return nil }
        return side
    }
}

/// Marks where panels would go.
private struct DropMark: View {
    var body: some View {
        Rectangle()
            .fill(Color.accentColor.opacity(0.35))
            .allowsHitTesting(false)
            .accessibilityHidden(true)
    }
}

/// The groups docked at one side, one under another, with handles between them that divide the height.
private struct SidebarColumn: View {
    let model: ViewerModel
    let side: SidebarSide
    let panels: SidebarPanels
    /// The heights when the drag of a handle began.
    @State private var heightsAtStart: [CGFloat] = []

    private static let handleHeight: CGFloat = 9
    private static let minimumHeight: CGFloat = 90

    var body: some View {
        let groups = panels.arrangement.column(side)
        GeometryReader { geometry in
            let heights = Self.heights(of: groups.map(\.share), in: geometry.size.height)
            VStack(spacing: 0) {
                ForEach(Array(groups.enumerated()), id: \.element.id) { index, group in
                    if index > 0 { handle(below: index - 1, heights) }
                    SidebarGroup(model: model, group: group, panels: panels, isFloating: false)
                        .frame(height: heights[index])
                }
            }
        }
    }

    /// Divides the height by the shares; each group keeps the least height while there is room for all.
    static func heights(of shares: [Double], in total: CGFloat) -> [CGFloat] {
        let room = max(total - CGFloat(shares.count - 1) * handleHeight, 0)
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
                    guard heights.indices.contains(index + 1) else { return }
                    let both = heights[index] + heights[index + 1]
                    guard both > 2 * Self.minimumHeight else { return }
                    heights[index] = min(max(heights[index] + distance, Self.minimumHeight), both - Self.minimumHeight)
                    heights[index + 1] = both - heights[index]
                    panels.setHeights(heights, on: side)
                }
            }
            .help(Text("Drag to change the height of the panels"))
            .accessibilityHidden(true)
    }
}

/// One group: the tabs of its panels, and the panel in front.
private struct SidebarGroup: View {
    let model: ViewerModel
    let group: SidebarPanelArrangement.Group
    let panels: SidebarPanels
    let isFloating: Bool
    /// Tells a drag where this group and its tabs are.
    @State private var area = SidebarGroupArea()

    var body: some View {
        VStack(spacing: 0) {
            SidebarGroupHeading(model: model, group: group, panels: panels, area: area, isFloating: isFloating)
            SidebarPanelContent(model: model, panel: group.front)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .coordinateSpace(.named(SidebarGroupHeading.space))
        .background(SidebarGroupAreaView(area: area, groupID: group.id, panels: panels))
        .overlay { dropMark }
        .accessibilityElement(children: .contain)
        .accessibilityLabel(Text("Sidebar"))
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
struct SidebarGroupHeading: View {
    static let height: CGFloat = 30
    nonisolated static let space = "SidebarGroup"

    let model: ViewerModel
    let group: SidebarPanelArrangement.Group
    let panels: SidebarPanels
    let area: SidebarGroupArea
    let isFloating: Bool

    var body: some View {
        // The buttons are for the panel in front, as its name is the one seen.
        PanelHeading(model: model, name: group.front.localizedName, close: { panels.close([group.front]) }) {
            // Smaller names where the column is narrow, as all three are at the width it starts with, and
            // icons where those do not fit either.
            ViewThatFits(in: .horizontal) {
                tabs(.names)
                tabs(.smallNames)
                tabs(.icons)
            }
            // Or the room beside the tabs, which takes any width, gets half of it.
            .layoutPriority(1)
            Color.clear
                .frame(minWidth: 6, maxWidth: .infinity)
                .overlay { PanelHeadingDragArea(click: model.returnKeysToPages) { drag(group.panels, $0, $1) } }
                .help(Text("Drag to move the panels"))
                .accessibilityHidden(true)
        } options: {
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

    private func tab(_ panel: SidebarPanel, _ look: TabLook) -> some View {
        let isFront = panel == group.front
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
            .foregroundStyle(isFront ? .primary : .secondary)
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
        .accessibilityAddTraits(isFront ? .isSelected : [])
    }

    private func choose(_ panel: SidebarPanel) {
        panels.bringToFront(panel)
        model.returnKeysToPages()
    }

    private func drag(_ dragged: [SidebarPanel], _ pointer: CGPoint, _ topLeft: CGPoint) {
        panels.beginDragging(dragged, at: pointer, topLeft: topLeft)
    }

    /// The same moves for those who do not drag.
    @ViewBuilder
    private var moves: some View {
        let panel = group.front
        let isAlone = group.panels.count == 1
        Button("Float Panel") { panels.float(panel, from: area) }
            .disabled(isFloating && isAlone)
        ForEach(SidebarSide.allCases, id: \.self) { side in
            Button(side == .left ? "Dock Panel on the Left" : "Dock Panel on the Right") { panels.dock(panel, on: side) }
                .disabled(panels.arrangement.column(side).flatMap(\.panels) == [panel])
        }
        let others = SidebarPanel.allCases.filter { !group.panels.contains($0) && panels.arrangement.group(of: $0) != nil }
        if !others.isEmpty { Divider() }
        ForEach(others) { other in
            Button("Combine with \(other.localizedName)") { panels.move(panel, to: .tab(beside: other, before: nil)) }
        }
        if !isAlone {
            Divider()
            Button("Close All Tabs") { panels.close(group.panels) }
        }
    }
}

/// What a floating group's window shows: the same group as in a column.
struct FloatingSidebarGroup: View {
    let model: ViewerModel
    let group: SidebarPanelArrangement.Group
    let panels: SidebarPanels
    /// While a sheet is up on the document, which dims its columns too.
    let isDimmed: Bool

    var body: some View {
        SidebarGroup(model: model, group: group, panels: panels, isFloating: true)
            // Another document has other pages, and nothing of this one's is to be left.
            .id(ObjectIdentifier(model))
            .frame(minWidth: SidebarWidth.minimum, maxWidth: .infinity, minHeight: 160, maxHeight: .infinity)
            .modifier(FloatingPanelLook(name: group.front.localizedName, isDimmed: isDimmed))
            .defaultAppStorage(panels.defaults)
            // The document's window waits with a file changed elsewhere while a name is typed here.
            .environment(model.inputPanels)
    }
}

/// What follows the pointer while panels are dragged out of a column.
struct DraggedPanelNames: View {
    let panels: [SidebarPanel]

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

private struct SidebarGroupAreaView: NSViewRepresentable {
    let area: SidebarGroupArea
    let groupID: UUID
    let panels: SidebarPanels

    func makeNSView(context: Context) -> SidebarGroupArea {
        panels.add(area)
        return area
    }

    func updateNSView(_ view: SidebarGroupArea, context: Context) { view.groupID = groupID }
}

private struct SidebarDockAreaView: NSViewRepresentable {
    let area: SidebarDockArea
    let panels: SidebarPanels

    func makeNSView(context: Context) -> SidebarDockArea {
        panels.add(area)
        return area
    }

    func updateNSView(_ view: SidebarDockArea, context: Context) {}
}
#endif
