#if os(macOS)
import SwiftUI

// What every panel has alike, whether it is an annotation panel (AnnotationDock.swift), a group of the
// sidebar's panels (SidebarDocks.swift) or a toolbar (ToolbarDocking.swift): the button at the left that
// closes it, the menu at the right with its options, and the look it has while it floats. A panel that was
// closed comes back to its place from View > Panels, or from the same submenu in the options of another.

/// The heading of a panel: the close button, what the panel puts between, and its options. The horizontal
/// toolbar, which is all one row, has its buttons there.
struct PanelHeading<Middle: View, Options: View>: View {
    static var buttonWidth: CGFloat { 18 }

    let model: ViewerModel
    /// The panel's name, for VoiceOver: there are buttons like these in each.
    let name: String
    /// Nil where there is nothing to close, as in the panel that an icon of the dock opens.
    var close: (() -> Void)?
    @ViewBuilder let middle: Middle
    /// What can be done with this panel. Closing it and the other panels are added here.
    @ViewBuilder let options: Options

    var body: some View {
        HStack(spacing: 2) {
            if let close {
                Button { act(close) } label: { symbol("xmark", size: 9) }
                    .buttonStyle(.plain)
                    .help(Text("Close"))
                    .accessibilityLabel(Text("Close") + Text(verbatim: ": \(name)"))
            }
            middle
            Menu {
                options
                Divider()
                PanelsMenu(model: model)
                if let close { Button("Close") { act(close) } }
            } label: {
                symbol("line.3.horizontal", size: 11)
            }
            .menuStyle(.button)
            .buttonStyle(.plain)
            .menuIndicator(.hidden)
            .fixedSize()
            .help(Text("Options"))
            .accessibilityLabel(Text("Options") + Text(verbatim: ": \(name)"))
        }
    }

    /// The keys go back to the pages, or Delete would go on to the thumbnails clicked before.
    private func act(_ action: () -> Void) {
        action()
        model.returnKeysToPages()
    }

    private func symbol(_ name: String, size: CGFloat) -> some View {
        Image(systemName: name)
            .font(.system(size: size, weight: .semibold))
            .foregroundStyle(.secondary)
            .frame(width: Self.buttonWidth, height: 22)
            .contentShape(Rectangle())
    }
}

/// The look of a panel that floats in a window of its own (`FloatingPanel`).
struct FloatingPanelLook: ViewModifier {
    let name: String
    /// While a sheet is up on the document, which dims what is docked there too.
    let isDimmed: Bool

    func body(content: Content) -> some View {
        let shape = RoundedRectangle(cornerRadius: 8)
        content
            .background(Color(nsColor: .windowBackgroundColor))
            .clipShape(shape)
            .overlay { shape.strokeBorder(.separator).allowsHitTesting(false) }
            .disabled(isDimmed)
            .accessibilityElement(children: .contain)
            .accessibilityLabel(Text(verbatim: name))
    }
}

/// Opens and closes each panel: a submenu of the View menu and of each panel's options.
struct PanelsMenu: View {
    let model: ViewerModel
    /// The View menu has the toolbars beside this submenu.
    var hasToolbars = true
    @AppStorage(AnnotationDock.isOpenKey) private var isDockOpen = false

    var body: some View {
        let sidebar = SidebarPanels.shared, annotations = AnnotationPanels.shared
        Menu("Panels") {
            ForEach(SidebarPanel.allCases) { panel in
                Toggle(panel.title, isOn: Binding {
                    model.isSidebarShown && sidebar.arrangement.group(of: panel) != nil
                } set: { isOpen in
                    if isOpen {
                        sidebar.open(panel)
                        model.isSidebarShown = true
                    } else {
                        sidebar.close([panel])
                    }
                })
            }
            Divider()
            ForEach(AnnotationCategory.allCases) { category in
                Toggle(category.title, isOn: Binding {
                    annotations.arrangement.floating[category] != nil
                        || isDockOpen && annotations.arrangement.docked.contains(category)
                } set: { isOpen in
                    if isOpen { annotations.open(category) } else { annotations.close(category) }
                })
            }
            if hasToolbars {
                Divider()
                ToolbarToggles()
            }
        }
        .disabled(model.isLocked || model.pageCount == 0)
    }
}

/// Shows and hides the two toolbars.
struct ToolbarToggles: View {
    var body: some View {
        ForEach(ToolbarKind.allCases, id: \.self) { toolbar in
            Toggle(toolbar.localizedName, isOn: Binding { Toolbars.shared.isOpen(toolbar) }
                   set: { Toolbars.shared.setOpen(toolbar, $0) })
        }
    }
}
#endif
