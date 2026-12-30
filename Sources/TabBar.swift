#if os(macOS)
import AppKit
import SwiftUI

// The tab bar, drawn in the window's title bar row: the file tabs, the Lounge's tab at their right
// end (as a browser's Home tab), and +. When the file tabs do not all fit, a menu left of the
// Lounge's tab lists every one of them. The window's title bar is transparent and its content reaches up under it
// (`TabbedWindowController`), so the row starts right of the window buttons, and its empty parts
// act as the title bar. File tabs are dragged in TabDragging.swift.

/// The tab bar. File tabs stand left to right in the order they came, all as wide as each other,
/// narrower as there are more. The Lounge's tab is not one of them: it is drawn on its own right
/// after the last of them, where nothing can move it and no file tab comes to its right, like a
/// browser's Home tab. + comes after it, and the rest of the row is the title bar.
///
/// When there are more file tabs than fit at their least width, as many as fit are shown, the chosen
/// one always among them, and the Show Tabs menu comes between them and the Lounge's tab. The menu,
/// the Lounge's tab and + have their room set aside first, so they are never pushed out of the window.
struct TabBar: View {
    let tabs: WindowTabs
    /// Weak, as the window holds this view: held back by it, a window stayed in memory after closing.
    weak var controller: TabbedWindowController?
    @Environment(\.colorScheme) private var colorScheme
    private let dragging = TabDragging.shared

    /// How wide a file tab may be. At the least, enough of its name is left to tell it by; when the
    /// tabs would be narrower, some give way to the Show Tabs menu instead.
    private static let fileTabMaxWidth: CGFloat = 220
    private static let fileTabMinWidth: CGFloat = 120
    private static let newTabButtonWidth: CGFloat = 30
    private static let loungeTabWidth: CGFloat = 44
    private static let tabsMenuWidth: CGFloat = 30

    var body: some View {
        GeometryReader { geometry in
            let layout = Self.layout(of: tabs, in: geometry.size.width)
            HStack(spacing: 0) {
                if tabs.isBrowsingVersions {
                    versionTitle
                } else {
                    ForEach(tabs.fileTabs[layout.shown]) { tab in
                        FileTabView(tab: tab, isSelected: tabs.selectedTab === tab,
                                    width: layout.tabWidth,
                                    select: { controller?.select(tab) },
                                    close: { controller?.close(tab) })
                            // The tab being dragged stays in its place, faint, until it is dropped.
                            .opacity(dragging.draggedTab === tab ? 0.4 : 1)
                    }
                    if layout.hidesTabs {
                        TabsMenuButton(tabs: tabs, controller: controller)
                            .frame(width: Self.tabsMenuWidth, height: tabs.barHeight)
                    }
                    LoungeTabView(isSelected: tabs.selectedTab == nil, width: Self.loungeTabWidth) {
                        controller?.select(nil)
                    }
                    newTabButton
                }
                Spacer(minLength: 0)
            }
            .padding(.leading, tabs.leadingInset)
            .padding(.trailing, 6)
            .frame(height: geometry.size.height, alignment: .bottom)
            .overlay(alignment: .leading) { dropMarker(in: layout) }
            // The tabs shown stay the same until one that is not among them is chosen.
            .onChange(of: layout.shown.lowerBound, initial: true) { _, first in tabs.firstShownIndex = first }
        }
        // Hidden in Focus (Focus.swift): the row takes no height.
        .frame(height: tabs.isInFocus ? 0 : tabs.barHeight)
        .opacity(tabs.isInFocus ? 0 : 1)
        // The empty parts are the title bar: a drag moves the window, a double-click does what the
        // system setting says.
        .background { TitleBarArea() }
        .background(stripColor)
        .ignoresSafeArea()
    }

    /// The document's name in place of the tabs, while its versions are browsed.
    private var versionTitle: some View {
        Text(tabs.selectedTab?.title ?? "")
            .font(.system(size: 12))
            .lineLimit(1)
            .truncationMode(.middle)
            .padding(.leading, 10)
            .frame(height: tabs.barHeight)
    }

    /// Which file tabs the row shows, and how wide each is.
    struct FileTabLayout: Equatable {
        let tabWidth: CGFloat
        /// The file tabs shown, by their index among all of the window's.
        let shown: Range<Int>
        /// Whether some are not shown, and are reached from the Show Tabs menu.
        let hidesTabs: Bool
    }

    /// The layout of a window's tabs as they are now. Also where a dragged tab would be dropped is
    /// worked out from it (`TabBarHostingView`).
    static func layout(of tabs: WindowTabs, in totalWidth: CGFloat) -> FileTabLayout {
        layout(count: tabs.fileTabs.count, selected: tabs.fileTabs.firstIndex { $0 === tabs.selectedTab },
               firstShown: tabs.firstShownIndex, in: totalWidth, leadingInset: tabs.leadingInset)
    }

    /// All the file tabs, within the least and most width, if they fit; else as many as fit beside
    /// the menu. Those begin at `firstShown`, the first one shown until now, moved only as far as it
    /// takes to have the selected one among them and no room left empty.
    static func layout(count: Int, selected: Int?, firstShown: Int, in totalWidth: CGFloat,
                       leadingInset: CGFloat) -> FileTabLayout {
        guard count > 0 else { return FileTabLayout(tabWidth: fileTabMaxWidth, shown: 0..<0, hidesTabs: false) }
        let available = totalWidth - leadingInset - 6 - newTabButtonWidth - loungeTabWidth - 8
        let width = (available / CGFloat(count)).rounded(.down)
        if width >= fileTabMinWidth {
            return FileTabLayout(tabWidth: min(fileTabMaxWidth, width), shown: 0..<count, hidesTabs: false)
        }
        let availableBesideMenu = max(fileTabMinWidth, available - tabsMenuWidth)
        let shownCount = min(count, Int(availableBesideMenu / fileTabMinWidth))
        var first = min(max(firstShown, 0), count - shownCount)
        if let selected { first = min(max(first, selected - shownCount + 1), selected) }
        return FileTabLayout(tabWidth: (availableBesideMenu / CGFloat(shownCount)).rounded(.down),
                             shown: first..<(first + shownCount), hidesTabs: shownCount < count)
    }

    /// Where a dragged file tab would go, while one is over this tab bar: a bar between two tabs,
    /// at most at the Lounge's left.
    @ViewBuilder
    private func dropMarker(in layout: FileTabLayout) -> some View {
        if let target = dragging.dropTarget, target.controller === controller {
            let x = tabs.leadingInset + CGFloat(target.index - layout.shown.lowerBound) * layout.tabWidth
            Capsule()
                .fill(Color.accentColor)
                .frame(width: 3, height: tabs.barHeight - 12)
                .offset(x: x - 1.5, y: 2.5)
                .allowsHitTesting(false)
                .accessibilityHidden(true)
        }
    }

    /// +: the Open panel. The files chosen become new tabs of this window, left of the Lounge's tab.
    private var newTabButton: some View {
        Button {
            controller?.openInNewTab()
        } label: {
            Image(systemName: "plus")
                .font(.system(size: 12, weight: .medium))
                .frame(width: 24, height: 24)
                .contentShape(Rectangle())
        }
        .buttonStyle(TabBarIconButtonStyle())
        .frame(width: Self.newTabButtonWidth, height: tabs.barHeight)
        .help(Text("Open…"))
        .accessibilityLabel(Text("Open…"))
    }

    /// The row's color: a shade darker than the chosen tab and the toolbar under it, which have the
    /// window's own.
    private var stripColor: some View {
        Color(nsColor: .windowBackgroundColor)
            .overlay(Color.black.opacity(colorScheme == .dark ? 0.28 : 0.08))
    }
}

/// A tab's shape: round at the top corners, open at the bottom into the toolbar.
private let tabShape = UnevenRoundedRectangle(topLeadingRadius: 7, topTrailingRadius: 7)

/// The chosen tab has the toolbar's color; a tab under the pointer is lightly shaded.
private func tabBackground(isSelected: Bool, isHovering: Bool) -> some View {
    tabShape.fill(isSelected ? AnyShapeStyle(Color(nsColor: .windowBackgroundColor))
                  : isHovering ? AnyShapeStyle(Color.primary.opacity(0.07)) : AnyShapeStyle(Color.clear))
}

/// A file tab: its name, and the close button or the edited mark.
///
/// The edited mark (a dot) stands where the close button does, and gives way to it under the
/// pointer. The close button shows on the chosen tab, the one under the pointer, and on tabs wide
/// enough to spare the room.
private struct FileTabView: View {
    let tab: FileTab
    let isSelected: Bool
    let width: CGFloat
    let select: () -> Void
    let close: () -> Void
    @State private var isHovering = false

    var body: some View {
        HStack(spacing: 4) {
            Text(tab.title)
                .font(.system(size: 12))
                .lineLimit(1)
                .truncationMode(.middle)
                .foregroundStyle(isSelected ? .primary : .secondary)
                .frame(maxWidth: .infinity, alignment: .leading)
                .accessibilityAddTraits(isSelected ? [.isButton, .isSelected] : .isButton)
                .accessibilityAction(.default, select)
            // The close button's room; the button itself lies over the drag area, below.
            Color.clear.frame(width: 16, height: 16)
        }
        .padding(.leading, 10)
        .padding(.trailing, 5)
        .frame(width: width)
        .frame(maxHeight: .infinity)
        .background(tabBackground(isSelected: isSelected, isHovering: isHovering))
        // A click chooses the tab and a drag moves it (TabDragging.swift); the close button is
        // over it, so that a click on the button closes the tab instead.
        .overlay { FileTabDragArea(tab: tab, select: select) }
        .overlay(alignment: .trailing) {
            closeButtonOrEditedMark.padding(.trailing, 5)
        }
        .padding(.top, 5)
        .onHover { isHovering = $0 }
        .help(tab.fileURL?.path ?? tab.title)
        // For VoiceOver: the name, which chooses the tab, and the close button.
        .accessibilityElement(children: .contain)
    }

    @ViewBuilder
    private var closeButtonOrEditedMark: some View {
        ZStack {
            if tab.isEdited && !isHovering {
                Circle()
                    .fill(.secondary)
                    .frame(width: 7, height: 7)
                    // A click on the mark is one on the tab.
                    .allowsHitTesting(false)
                    .accessibilityLabel(Text("Edited"))
            } else if isSelected || isHovering || width >= 120 {
                Button(action: close) {
                    Image(systemName: "xmark")
                        .font(.system(size: 9, weight: .bold))
                        .frame(width: 16, height: 16)
                        .contentShape(Rectangle())
                }
                .buttonStyle(TabBarIconButtonStyle(cornerRadius: 4))
                .help(Text("Close Tab"))
                // Every tab has one; VoiceOver says whose, as it reads them out of their tabs.
                .accessibilityLabel(Text("Close \(tab.title)"))
            }
        }
        .frame(width: 16, height: 16)
    }
}

/// The Lounge's tab, fixed right after the file tabs, with a bookshelf for its sign.
private struct LoungeTabView: View {
    let isSelected: Bool
    let width: CGFloat
    let select: () -> Void
    @State private var isHovering = false

    var body: some View {
        Image(systemName: "books.vertical")
            .font(.system(size: 13))
            .foregroundStyle(isSelected ? .primary : .secondary)
            .frame(width: width)
            .frame(maxHeight: .infinity)
            .background(tabBackground(isSelected: isSelected, isHovering: isHovering))
            .padding(.top, 5)
            .contentShape(Rectangle())
            .onTapGesture(perform: select)
            .onHover { isHovering = $0 }
            .help(Text("Lounge"))
            .accessibilityElement()
            .accessibilityLabel(Text("Lounge"))
            .accessibilityAddTraits(isSelected ? [.isButton, .isSelected] : .isButton)
            .accessibilityAction(.default, select)
    }
}

/// The small icon buttons of the tab bar (+, close): shaded only under the pointer and when pressed.
struct TabBarIconButtonStyle: ButtonStyle {
    var cornerRadius: CGFloat = 6

    func makeBody(configuration: Configuration) -> some View {
        IconButton(configuration: configuration, cornerRadius: cornerRadius)
    }

    private struct IconButton: View {
        let configuration: Configuration
        let cornerRadius: CGFloat
        @State private var isHovering = false

        var body: some View {
            configuration.label
                .foregroundStyle(.secondary)
                .background(RoundedRectangle(cornerRadius: cornerRadius)
                    .fill(Color.primary.opacity(configuration.isPressed ? 0.16 : isHovering ? 0.09 : 0)))
                .onHover { isHovering = $0 }
        }
    }
}

/// The empty part of the tab bar, which is the title bar: a drag moves the window, and a
/// double-click does what System Settings › Desktop & Dock says for double-clicking a title bar.
private struct TitleBarArea: NSViewRepresentable {
    func makeNSView(context: Context) -> TitleBarAreaView { TitleBarAreaView() }
    func updateNSView(_ view: TitleBarAreaView, context: Context) {}
}

final class TitleBarAreaView: NSView {
    override var mouseDownCanMoveWindow: Bool { true }
    /// The window's frame before Fill, to go back to on the next double-click, as the system's
    /// own Fill does. One tab bar per window, so one frame here.
    private var frameBeforeFill: NSRect?

    override func mouseDown(with event: NSEvent) {
        guard let window else { return }
        if event.clickCount == 2 {
            performDoubleClickAction(on: window)
        } else {
            window.performDrag(with: event)
        }
    }

    /// Does what the setting for double-clicking a title bar says. AppKit has no public call for
    /// it, so the setting (`AppleActionOnDoubleClick`) is read; with none, it is Zoom. Fill (from
    /// macOS 15) has no public call either, so the window is set to the screen's visible frame,
    /// and set back when it is double-clicked again while still filling it.
    private func performDoubleClickAction(on window: NSWindow) {
        let defaults = UserDefaults.standard
        switch defaults.string(forKey: "AppleActionOnDoubleClick") {
        case "Minimize":
            window.performMiniaturize(nil)
        case "None":
            break
        case "Fill":
            guard let screen = window.screen else { break }
            if let frameBeforeFill, window.frame == screen.visibleFrame {
                window.setFrame(frameBeforeFill, display: true, animate: true)
                self.frameBeforeFill = nil
            } else {
                frameBeforeFill = window.frame
                window.setFrame(screen.visibleFrame, display: true, animate: true)
            }
        case "Maximize":
            window.performZoom(nil)
        default:
            // Only the older setting (a check box for minimizing) may be there.
            if defaults.bool(forKey: "AppleMiniaturizeOnDoubleClick") {
                window.performMiniaturize(nil)
            } else {
                window.performZoom(nil)
            }
        }
    }
}
#endif
