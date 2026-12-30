#if os(macOS)
import AppKit
import SwiftUI

// Show Tabs, the menu left of the Lounge's tab while not all file tabs fit in the tab bar (TabBar.swift).
//
// It is drawn here and not one of the system's menus. Those have chevrons too when they are taller than
// the screen has room for, but a click on one chooses the item under it and closes the menu.

/// The button with the three lines, and the list of tabs it opens.
struct TabsMenuButton: View {
    let tabs: WindowTabs
    /// Weak, as in `TabBar`.
    weak var controller: TabbedWindowController?
    @State private var isShown = false

    var body: some View {
        Button {
            isShown.toggle()
        } label: {
            Image(systemName: "line.3.horizontal")
                .font(.system(size: 12, weight: .medium))
                .frame(width: 24, height: 24)
                .contentShape(Rectangle())
        }
        .buttonStyle(TabBarIconButtonStyle())
        .help(Text("Show Tabs"))
        .accessibilityLabel(Text("Show Tabs"))
        .popover(isPresented: $isShown, arrowEdge: .bottom) {
            TabsMenuList(tabs: tabs, roomHeight: roomHeight) { tab in
                isShown = false
                controller?.select(tab)
            }
        }
    }

    /// How tall the list can be: from under the tab bar to the bottom of the screen, or above the window
    /// if there is more room there, less the popover's arrow and edge.
    private var roomHeight: CGFloat {
        guard let window = controller?.window, let screen = window.screen?.visibleFrame else { return 400 }
        let below = window.frame.maxY - tabs.barHeight - screen.minY, above = screen.maxY - window.frame.maxY
        return max(below, above) - 30
    }
}

/// Which rows of the list are in view, when it has more than it has room for.
struct TabsMenuRows: Equatable {
    static let rowHeight: CGFloat = 24
    static let chevronHeight: CGFloat = 20
    /// The room above and below the rows.
    static let padding: CGFloat = 5

    let count: Int
    /// How many rows are in view at once.
    let shownCount: Int
    /// Whether the rows scroll, with a chevron above and below them.
    var scrolls: Bool { shownCount < count }
    /// The first row in view when scrolled to the end.
    var lastFirst: Int { count - shownCount }

    init(count: Int, roomHeight: CGFloat) {
        self.count = count
        let room = roomHeight - 2 * Self.padding
        let fits = CGFloat(count) * Self.rowHeight <= room
        shownCount = fits ? count : min(count, max(3, Int((room - 2 * Self.chevronHeight) / Self.rowHeight)))
    }

    /// The first row in view after a click on a chevron: a page further, with one row of the page
    /// before still in view.
    func first(afterPage direction: Int, from first: Int) -> Int {
        min(max(first + direction * (shownCount - 1), 0), lastFirst)
    }

    /// The first row in view that has `row` in view too, moved as little as that takes.
    func first(showing row: Int, from first: Int) -> Int {
        min(max(first, row - shownCount + 1), row)
    }
}

/// The names of all file tabs in their order, with a check mark at the one chosen.
///
/// ↑ and ↓ move the highlight and scroll as needed, Return chooses, Escape closes. The wheel scrolls,
/// and so does a click on a chevron.
private struct TabsMenuList: View {
    let tabs: WindowTabs
    let roomHeight: CGFloat
    let choose: (FileTab) -> Void
    /// The row under the pointer or reached with the arrow keys.
    @State private var highlighted: Int?
    /// The first row in view.
    @State private var first: Int? = 0
    /// Where the pointer last chose a row to highlight. Rows that scroll past a pointer at rest must not
    /// take the highlight from the arrow keys.
    @State private var pointer = NSEvent.mouseLocation
    @FocusState private var hasKeys: Bool
    @Environment(\.dismiss) private var dismiss
    @Environment(\.colorScheme) private var colorScheme

    private var rows: TabsMenuRows { TabsMenuRows(count: tabs.fileTabs.count, roomHeight: roomHeight) }

    var body: some View {
        VStack(spacing: 0) {
            if rows.scrolls { chevron("chevron.up", "Scroll Up", direction: -1, isEnabled: (first ?? 0) > 0) }
            ScrollView {
                LazyVStack(spacing: 0) {
                    ForEach(Array(tabs.fileTabs.enumerated()), id: \.offset) { index, tab in row(tab, at: index) }
                }
                .scrollTargetLayout()
            }
            .scrollPosition(id: $first, anchor: .top)
            // Not `.viewAligned`, though rows can stop half in view: it took back each single step of a wheel.
            .scrollIndicators(.never)
            .scrollDisabled(!rows.scrolls)
            .frame(height: CGFloat(rows.shownCount) * TabsMenuRows.rowHeight)
            if rows.scrolls { chevron("chevron.down", "Scroll Down", direction: 1, isEnabled: (first ?? 0) < rows.lastFirst) }
        }
        .padding(TabsMenuRows.padding)
        .frame(width: width)
        // Not the popover's own glass: over a white page in Dark Mode the white names were lost on it.
        // In Light Mode a shade darker than the page, or its edge could not be told from it.
        .background {
            Color(nsColor: .windowBackgroundColor)
                .overlay(Color.black.opacity(colorScheme == .dark ? 0 : 0.08))
                .ignoresSafeArea()
        }
        .focusable()
        .focusEffectDisabled()
        .focused($hasKeys)
        .onKeyPress(.upArrow) { moveHighlight(by: -1) }
        .onKeyPress(.downArrow) { moveHighlight(by: 1) }
        .onKeyPress(.return) {
            guard let highlighted, tabs.fileTabs.indices.contains(highlighted) else { return .ignored }
            choose(tabs.fileTabs[highlighted])
            return .handled
        }
        .onKeyPress(.escape) {
            dismiss()
            return .handled
        }
        .onAppear {
            hasKeys = true
            highlighted = tabs.fileTabs.firstIndex { $0 === tabs.selectedTab }
            if let highlighted { first = rows.first(showing: highlighted, from: 0) }
        }
    }

    private func row(_ tab: FileTab, at index: Int) -> some View {
        let isHighlighted = highlighted == index, isChosen = tabs.selectedTab === tab
        return Button { choose(tab) } label: {
            HStack(spacing: 5) {
                Image(systemName: "checkmark")
                    .font(.system(size: 10, weight: .bold))
                    .opacity(isChosen ? 1 : 0)
                    .accessibilityHidden(true)
                Text(verbatim: tab.title)
                    .lineLimit(1)
                    .truncationMode(.middle)
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 7)
            .frame(height: TabsMenuRows.rowHeight)
            .foregroundStyle(isHighlighted ? Color(nsColor: .selectedMenuItemTextColor) : .primary)
            .background(RoundedRectangle(cornerRadius: 5)
                .fill(isHighlighted ? Color(nsColor: .selectedContentBackgroundColor) : .clear))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .focusable(false)
        .accessibilityAddTraits(isChosen ? .isSelected : [])
        .onContinuousHover { phase in
            guard case .active = phase, NSEvent.mouseLocation != pointer else { return }
            pointer = NSEvent.mouseLocation
            highlighted = index
        }
    }

    private func chevron(_ symbol: String, _ label: LocalizedStringKey, direction: Int, isEnabled: Bool) -> some View {
        Button {
            withAnimation(.easeOut(duration: 0.2)) { first = rows.first(afterPage: direction, from: first ?? 0) }
        } label: {
            Image(systemName: symbol)
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(isEnabled ? .secondary : .quaternary)
                .frame(maxWidth: .infinity)
                .frame(height: TabsMenuRows.chevronHeight)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .focusable(false)
        .disabled(!isEnabled)
        .accessibilityLabel(Text(label))
    }

    private func moveHighlight(by step: Int) -> KeyPress.Result {
        guard rows.count > 0 else { return .ignored }
        let row = highlighted.map { min(max($0 + step, 0), rows.count - 1) } ?? (step > 0 ? 0 : rows.count - 1)
        highlighted = row
        first = rows.first(showing: row, from: first ?? 0)
        return .handled
    }

    /// As wide as the longest name needs, within bounds.
    private var width: CGFloat {
        let font = NSFont.systemFont(ofSize: NSFont.systemFontSize)
        let widest = tabs.fileTabs.map { ($0.title as NSString).size(withAttributes: [.font: font]).width }.max() ?? 0
        return min(max(widest.rounded(.up) + 50, 180), 420)
    }
}
#endif
