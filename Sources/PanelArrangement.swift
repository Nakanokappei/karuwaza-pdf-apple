#if os(macOS)
import Foundation

// How the panels (Panel.swift) are arranged: in groups, whose panels are tabs of one another. Groups stand one under another in a column at the left or the right of the pages,
// or float. A group can be folded to its heading. Only what is where; Panels.swift drags and shows them.

/// The side of the pages a column of panels is on.
enum PanelSide: String, Codable, CaseIterable {
    case left, right
}

/// Where dragged panels go when they are let go.
enum PanelDropPlace: Equatable {
    /// Among the tabs of the panel `beside`, before one of them or last.
    case tab(beside: Panel, before: Panel?)
    /// Into the column of the panel `beside`, as a group of their own above or below it.
    case stacked(beside: Panel, isAbove: Bool)
    /// Into a column that has no panels yet.
    case column(PanelSide)
    /// Where they are already.
    case unchanged
}

struct PanelArrangement: Codable, Equatable {
    /// Panels that share one place, one of them in front.
    struct Group: Codable, Equatable, Identifiable {
        var id = UUID()
        /// In the order of their tabs; never empty.
        var panels: [Panel]
        var front: Panel
        /// How much of the column's height it takes, in proportion to the others there.
        var share = 1.0
        /// Nil for not folded, as in an arrangement kept before groups could be.
        private var folded: Bool?

        init(id: UUID = UUID(), panels: [Panel], front: Panel, share: Double = 1, isFolded: Bool = false) {
            self.id = id
            self.panels = panels
            self.front = front
            self.share = share
            self.isFolded = isFolded
        }

        /// Whether only its heading is seen.
        var isFolded: Bool {
            get { folded == true }
            set { folded = newValue ? true : nil }
        }
    }

    struct FloatingGroup: Codable, Equatable, Identifiable {
        var group: Group
        /// On the screen, in AppKit's coordinates.
        var frame: CGRect
        var id: UUID { group.id }
    }

    /// From the top. At first what the document has is on the left, and what is done to it on the right.
    private(set) var left = Self.groupsAtFirst(on: .left)
    private(set) var right = Self.groupsAtFirst(on: .right)
    private(set) var floating: [FloatingGroup] = []
    /// Nil for none, as in an arrangement kept before panels could be closed.
    private var closedPanels: [ClosedPanel]?

    /// A closed panel, and where it was.
    private struct ClosedPanel: Codable, Equatable {
        var panel: Panel
        /// The panels whose tabs were beside its own.
        var companions: [Panel]
        /// Which of the tabs there was its own.
        var tab: Int
        /// The column it was in, and which group of it from the top; nil if it floated.
        var side: PanelSide?
        var index = 0
        var share = 1.0
        var frame: CGRect?
    }

    init() {}

    private static func groupsAtFirst(on side: PanelSide) -> [Group] {
        switch side {
        case .left: [Group(panels: [.thumbnails, .bookmarks, .comments], front: .thumbnails)]
        case .right: [Group(panels: [.markers, .stickyNotes, .proofreading, .shapes], front: .markers, share: 1.2),
                      Group(panels: [.fillIn, .signatureAndSeal], front: .fillIn),
                      Group(panels: [.color], front: .color, share: 0.5),
                      Group(panels: [.elements, .layers], front: .elements, share: 1.6)]
        }
    }

    /// Reads what was kept. Every panel is there once whatever it says: one named twice stays in its first
    /// place, one missing comes to where it is at first: an arrangement kept before the tools were such panels
    /// has only those of the left.
    init(data: Data) {
        guard let kept = try? JSONDecoder().decode(Self.self, from: data) else { return }
        self = kept
        var seen: Set<Panel> = []
        func repaired(_ group: Group) -> Group? {
            var group = group
            group.panels = group.panels.filter { seen.insert($0).inserted }
            guard let first = group.panels.first else { return nil }
            if !group.panels.contains(group.front) { group.front = first }
            if !(group.share > 0) { group.share = 1 }
            return group
        }
        left = left.compactMap(repaired)
        right = right.compactMap(repaired)
        floating = floating.compactMap { kept in
            repaired(kept.group).map { FloatingGroup(group: $0, frame: kept.frame) }
        }
        let closed = (closedPanels ?? []).filter { seen.insert($0.panel).inserted }
        closedPanels = closed.isEmpty ? nil : closed
        for side in PanelSide.allCases {
            let kept = column(side)
            // As high as the groups there are on average, whatever unit their shares are in.
            let share = kept.isEmpty ? 1 : kept.map(\.share).reduce(0, +) / Double(kept.count)
            let missing = Self.groupsAtFirst(on: side).compactMap { group -> Group? in
                let panels = group.panels.filter { !seen.contains($0) }
                return panels.first.map { Group(panels: panels, front: $0, share: group.share * share) }
            }
            set(kept + missing, on: side)
        }
    }

    // MARK: Asking

    func column(_ side: PanelSide) -> [Group] { side == .left ? left : right }

    /// Whether all panels are closed.
    var isEmpty: Bool { left.isEmpty && right.isEmpty && floating.isEmpty }

    /// The group a panel is in; nil while it is closed.
    func group(of panel: Panel) -> Group? {
        (left + right + floating.map(\.group)).first { $0.panels.contains(panel) }
    }

    func group(_ id: UUID) -> Group? {
        (left + right + floating.map(\.group)).first { $0.id == id }
    }

    /// The side a panel is docked on; nil while it floats.
    func side(of panel: Panel) -> PanelSide? {
        PanelSide.allCases.first { column($0).contains { $0.panels.contains(panel) } }
    }

    // MARK: Changing

    /// Brings a panel in front of the others in its group, which opens if it is folded.
    mutating func bringToFront(_ panel: Panel) {
        changeGroups { group in
            guard group.panels.contains(panel) else { return }
            group.front = panel
            group.isFolded = false
        }
    }

    /// Folds the group a panel is in to its heading, or opens it again.
    mutating func setFolded(_ isFolded: Bool, groupOf panel: Panel) {
        changeGroups { if $0.panels.contains(panel) { $0.isFolded = isFolded } }
    }

    /// Takes panels from where they are and puts them elsewhere. They stay together as tabs.
    mutating func move(_ panels: [Panel], to place: PanelDropPlace) {
        switch place {
        case .unchanged:
            return
        case let .tab(beside, before):
            guard !panels.contains(beside), group(of: beside) != nil else { return }
            let moved = take(panels)
            changeGroups { group in
                guard group.panels.contains(beside) else { return }
                let index = before.flatMap { group.panels.firstIndex(of: $0) } ?? group.panels.count
                group.panels.insert(contentsOf: moved.panels, at: index)
                group.front = moved.front
                group.isFolded = false
            }
        case let .stacked(beside, isAbove):
            guard !panels.contains(beside), let side = side(of: beside) else { return }
            var moved = take(panels)
            var column = column(side)
            guard let index = column.firstIndex(where: { $0.panels.contains(beside) }) else { return }
            // The two share the height the one had.
            column[index].share /= 2
            moved.share = column[index].share
            column.insert(moved, at: isAbove ? index : index + 1)
            set(column, on: side)
        case let .column(side):
            let moved = take(panels)
            set(column(side) + [moved], on: side)
        }
    }

    /// Takes panels from where they are and lets them float.
    mutating func float(_ panels: [Panel], at frame: CGRect) {
        floating.append(FloatingGroup(group: take(panels), frame: frame))
    }

    /// Closes panels of one group. Each keeps in mind where it was.
    mutating func close(_ panels: [Panel]) {
        guard let first = panels.first, let group = group(of: first), panels.allSatisfy(group.panels.contains) else { return }
        let side = side(of: first)
        let index = side.flatMap { column($0).firstIndex { $0.id == group.id } } ?? 0
        let frame = floating.first { $0.id == group.id }?.frame
        closedPanels = (closedPanels ?? []) + panels.map { panel in
            ClosedPanel(panel: panel, companions: group.panels.filter { $0 != panel },
                        tab: group.panels.firstIndex(of: panel) ?? 0, side: side, index: index, share: group.share, frame: frame)
        }
        _ = take(panels)
    }

    /// Opens a closed panel where it was: among the tabs of a panel that was beside it, or else alone. One that
    /// is open comes to the front.
    mutating func open(_ panel: Panel) {
        guard let closed = closedPanels?.first(where: { $0.panel == panel }) else { return bringToFront(panel) }
        closedPanels?.removeAll { $0.panel == panel }
        if closedPanels?.isEmpty == true { closedPanels = nil }
        if let companion = closed.companions.first(where: { group(of: $0) != nil }) {
            changeGroups { group in
                guard group.panels.contains(companion) else { return }
                group.panels.insert(panel, at: min(max(closed.tab, 0), group.panels.count))
                group.front = panel
                group.isFolded = false
            }
        } else if let frame = closed.frame {
            floating.append(FloatingGroup(group: Group(panels: [panel], front: panel), frame: frame))
        } else {
            let side = closed.side ?? .left
            var column = column(side)
            column.insert(Group(panels: [panel], front: panel, share: closed.share), at: min(max(closed.index, 0), column.count))
            set(column, on: side)
        }
    }

    /// Keeps where the person has put a floating group, or how large they have made it.
    mutating func setFrame(_ frame: CGRect, ofFloatingGroup id: UUID) {
        guard let index = floating.firstIndex(where: { $0.id == id }) else { return }
        floating[index].frame = frame
    }

    /// Divides a column's height anew, in proportion to the heights given. A folded group has the height of its
    /// heading, which is not what it is to have when it is opened: it keeps its proportion to the others.
    mutating func setHeights(_ heights: [CGFloat], on side: PanelSide) {
        var column = column(side)
        guard heights.count == column.count, heights.allSatisfy({ $0 > 0 }) else { return }
        let open = column.indices.filter { !column[$0].isFolded }
        let scale = open.reduce(0) { $0 + heights[$1] } / open.reduce(0) { $0 + column[$1].share }
        guard !open.isEmpty, scale.isFinite, scale > 0 else { return }
        for index in column.indices { column[index].share = column[index].isFolded ? column[index].share * scale : heights[index] }
        set(column, on: side)
    }

    /// Takes panels out of their groups, as a group of their own. A group taken whole keeps its identity, so
    /// that a floating one keeps its window.
    private mutating func take(_ panels: [Panel]) -> Group {
        let whole = panels.first.flatMap { group(of: $0) }.flatMap { $0.panels == panels ? $0 : nil }
        changeGroups { group in
            guard let frontIndex = group.panels.firstIndex(of: group.front) else { return }
            group.panels.removeAll { panels.contains($0) }
            // The tab that moves into the place of the one taken comes to the front.
            if panels.contains(group.front), !group.panels.isEmpty {
                group.front = group.panels[min(frontIndex, group.panels.count - 1)]
            }
        }
        left.removeAll(where: \.panels.isEmpty)
        right.removeAll(where: \.panels.isEmpty)
        floating.removeAll(where: \.group.panels.isEmpty)
        return Group(id: whole?.id ?? UUID(), panels: panels, front: whole?.front ?? panels[0], isFolded: whole?.isFolded ?? false)
    }

    private mutating func set(_ column: [Group], on side: PanelSide) {
        if side == .left { left = column } else { right = column }
    }

    private mutating func changeGroups(_ change: (inout Group) -> Void) {
        for index in left.indices { change(&left[index]) }
        for index in right.indices { change(&right[index]) }
        for index in floating.indices { change(&floating[index].group) }
    }
}
#endif
