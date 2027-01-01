#if os(macOS)
import SwiftUI

// The annotation panels: one for each `AnnotationCategory`, in a dock to the right of the pages, as
// Illustrator's. The button in the toolbar opens and closes the dock; a click on a panel's heading
// folds it, and a drag moves it: to another place in the dock, or out of it to float over the windows
// (FloatingAnnotationPanels.swift). All are the same in every window and kept for the next time. The
// menu bar's Annotate menu lists the same categories (`AnnotationActions`), but for Layers.

/// Why a category's panel shows a line of words instead of its tools.
enum AnnotationPanelNote {
    /// Annotating belongs to Reviewing and Editing.
    case usableInReviewingAndEditing
    /// Filling in belongs to Viewing.
    case usableInViewing
    /// It is Viewing, but the file's permissions forbid it; the person can ask why.
    case forbidden
}

extension ViewerModel {
    /// What the category's panel says instead of listing its tools, or nil while they can be used.
    func panelNote(for category: AnnotationCategory) -> AnnotationPanelNote? {
        guard !canUse(category) else { return nil }
        switch category {
        case .markers, .stickyNotes, .proofreading, .shapes, .color: return .usableInReviewingAndEditing
        case .layers: return nil
        case .fillIn, .signatureAndSeal: return isFillingInForbidden ? .forbidden : .usableInViewing
        }
    }
}

/// The panels folded to their headings, in the form `AppStorage` keeps.
struct FoldedPanels: RawRepresentable, Equatable {
    var categories: Set<AnnotationCategory> = []

    init() {}

    /// Names this version does not know are left out.
    init(rawValue: String) {
        categories = Set(rawValue.split(separator: ",").compactMap { AnnotationCategory(rawValue: String($0)) })
    }

    var rawValue: String { categories.map(\.rawValue).sorted().joined(separator: ",") }
}

/// Puts the dock beside the pages while it is open. The pages stay the same view whether the dock
/// is there or not: a layout of its own for each would make a new PDFView, and lose the place.
struct AnnotationDockBeside: ViewModifier {
    let model: ViewerModel
    var panels = AnnotationPanels.shared
    /// The width the sidebar's columns take beside the pages.
    var sidebarWidth: CGFloat = 0
    @AppStorage(AnnotationDock.isOpenKey) private var isOpen = false
    /// The width the pages, the sidebar's columns and the dock share; nil until it is measured.
    @State private var sharedWidth: CGFloat?

    func body(content: Content) -> some View {
        HStack(spacing: 0) {
            content
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            // Focus shows the pages only (Focus.swift).
            if isOpen, !model.isInFocus, let sharedWidth {
                Divider()
                AnnotationDock(model: model, isIconColumn: AnnotationDock.isIconColumn(inWidth: sharedWidth - sidebarWidth), panels: panels)
            }
        }
        .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { sharedWidth = $0 }
    }
}

/// The dock: the panels one under another, or a column of their icons where the pages need the room.
struct AnnotationDock: View {
    static let isOpenKey = "isAnnotationDockOpen"
    static let foldedPanelsKey = "foldedAnnotationPanels"
    static let width: CGFloat = 210
    private static let iconColumnWidth: CGFloat = 40

    /// Whether the dock shrinks to icons, so that the pages keep the width the sidebar leaves them too.
    static func isIconColumn(inWidth sharedWidth: CGFloat) -> Bool {
        sharedWidth - width < SidebarWidth.minimumPagesWidth
    }

    let model: ViewerModel
    let isIconColumn: Bool
    var panels = AnnotationPanels.shared
    /// Where the panels are, for dropping one among them.
    @State private var area = AnnotationDockArea()

    var body: some View {
        let docked = panels.arrangement.docked
        ScrollView {
            VStack(spacing: 0) {
                ForEach(docked) { category in
                    Group {
                        if isIconColumn {
                            AnnotationPanelIcon(model: model, category: category, panels: panels, dock: area)
                        } else {
                            VStack(spacing: 0) {
                                AnnotationPanel(model: model, category: category, panels: panels, dock: area)
                                Divider()
                            }
                        }
                    }
                    .opacity(panels.draggedPanel == category ? 0.4 : 1)
                    .overlay(alignment: .top) { if category == panelAfterDrop { DropLine() } }
                    .onGeometryChange(for: CGRect.self) { $0.frame(in: .named(Self.space)) } action: { area.rows[category] = $0 }
                }
                // Room for a panel to come back to, also when all of them float.
                if docked.isEmpty, !isIconColumn {
                    Text("Drag panels here to put them back in the dock.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .padding(12)
                }
            }
            .padding(.vertical, isIconColumn ? 6 : 0)
            .overlay(alignment: .bottom) { if isDropAtEnd { DropLine() } }
        }
        .frame(width: isIconColumn ? Self.iconColumnWidth : Self.width)
        .background(AnnotationDockAreaView(area: area, panels: panels))
        .coordinateSpace(.named(Self.space))
        .background(Color(nsColor: .windowBackgroundColor))
        // A click beside the buttons, or on one that is dimmed, takes the keys to the pages as well.
        .contentShape(Rectangle())
        .onTapGesture { model.returnKeysToPages() }
        .accessibilityElement(children: .contain)
        .accessibilityLabel(Text("Annotation Panels"))
    }

    private nonisolated static let space = "AnnotationDock"

    /// The panels a dragged one would go among, while it is over this dock.
    private var panelsAroundDrop: [AnnotationCategory]? {
        guard panels.dropTarget?.dock === area else { return nil }
        return panels.arrangement.docked.filter { $0 != panels.draggedPanel }
    }

    /// The panel that would come right after the dragged one.
    private var panelAfterDrop: AnnotationCategory? {
        guard let others = panelsAroundDrop, let index = panels.dropTarget?.index, index < others.count else { return nil }
        return others[index]
    }

    private var isDropAtEnd: Bool { panelsAroundDrop != nil && panelAfterDrop == nil }
}

/// The line where a dragged panel would go.
private struct DropLine: View {
    var body: some View {
        Rectangle().fill(Color.accentColor).frame(height: 2).accessibilityHidden(true)
    }
}

/// A category's panel, in the dock or floating: its heading, which folds and drags it, and its contents.
struct AnnotationPanel: View {
    let model: ViewerModel
    let category: AnnotationCategory
    let panels: AnnotationPanels
    /// The dock it is in; nil while it floats.
    let dock: AnnotationDockArea?
    @AppStorage(AnnotationDock.foldedPanelsKey) private var foldedPanels = FoldedPanels()

    private var isFolded: Bool { foldedPanels.categories.contains(category) }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 0) {
                Button(action: fold) {
                    HStack(spacing: 6) {
                        Image(systemName: "chevron.right")
                            .font(.caption2.weight(.semibold))
                            .rotationEffect(.degrees(isFolded ? 0 : 90))
                            .foregroundStyle(.secondary)
                            .frame(width: 10)
                        Text(category.title).font(.subheadline.weight(.semibold))
                    }
                }
                .buttonStyle(PanelRowStyle())
                .accessibilityValue(isFolded ? Text("Collapsed") : Text("Expanded"))
                .accessibilityAddTraits(.isHeader)
                // Takes the mouse; the button is for the keyboard and VoiceOver.
                .overlay {
                    PanelHeadingDragArea(click: fold) { panels.beginDragging(category, at: $0, panelTopLeft: $1) }
                }
                FloatOrDockButton(model: model, category: category, panels: panels, dock: dock)
            }
            if !isFolded {
                AnnotationPanelContents(model: model, category: category, afterPress: model.returnKeysToPages)
                    .padding(.leading, 10)
                    .padding(.bottom, 6)
            }
        }
        .padding(.horizontal, 6)
        .padding(.vertical, 2)
    }

    private func fold() {
        foldedPanels.categories.formSymmetricDifference([category])
        model.returnKeysToPages()
    }
}

/// Lets a panel float, or returns it to the dock, for those who do not drag.
private struct FloatOrDockButton: View {
    let model: ViewerModel
    let category: AnnotationCategory
    let panels: AnnotationPanels
    /// The dock the panel is in; nil while it floats.
    let dock: AnnotationDockArea?
    /// Runs before the panel goes.
    var beforeMove: () -> Void = {}

    var body: some View {
        let title: LocalizedStringKey = dock == nil ? "Return Panel to Dock" : "Float Panel"
        Button {
            beforeMove()
            if let dock { panels.float(category, from: dock) } else { panels.returnToDock(category) }
            model.returnKeysToPages()
        } label: {
            Image(systemName: dock == nil ? "sidebar.right" : "macwindow.on.rectangle")
                .font(.caption)
                .foregroundStyle(.secondary)
                .frame(width: 24, height: 24)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help(Text(title))
        // Which panel, as there is a button like this in each.
        .accessibilityLabel(Text(title) + Text(verbatim: ": ") + Text(category.title))
    }
}

/// A category as an icon, which opens its panel over the pages.
private struct AnnotationPanelIcon: View {
    let model: ViewerModel
    let category: AnnotationCategory
    let panels: AnnotationPanels
    let dock: AnnotationDockArea
    @State private var isPanelShown = false

    var body: some View {
        Button {
            isPanelShown = true
            model.returnKeysToPages()
        } label: {
            Label(category.title, systemImage: category.systemImage)
                .labelStyle(.iconOnly)
                .frame(maxWidth: .infinity)
        }
        .buttonStyle(PanelRowStyle(isOn: model.annotationTool.category == category))
        .foregroundStyle(model.canUse(category) ? .primary : .tertiary)
        .padding(.horizontal, 4)
        .help(Text(category.title))
        .popover(isPresented: $isPanelShown, arrowEdge: .leading) {
            VStack(alignment: .leading, spacing: 4) {
                HStack {
                    Text(category.title).font(.subheadline.weight(.semibold)).padding(.leading, 6)
                    Spacer(minLength: 0)
                    FloatOrDockButton(model: model, category: category, panels: panels, dock: dock) { isPanelShown = false }
                }
                AnnotationPanelContents(model: model, category: category) {
                    // Out of the way of the pages, where the tool is used next.
                    isPanelShown = false
                    model.returnKeysToPages()
                }
            }
            .padding(8)
            .frame(width: AnnotationDock.width)
        }
    }
}

/// What a panel holds: the category's tools, the colors, or one line where they cannot be used.
private struct AnnotationPanelContents: View {
    let model: ViewerModel
    let category: AnnotationCategory
    /// Runs after each press of a button in the panel. It gives the keys back to the pages, or the
    /// Delete key would go on to the thumbnails clicked before and delete a page.
    let afterPress: @MainActor () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            switch model.panelNote(for: category) {
            case .usableInReviewingAndEditing: note("Available in Reviewing and Editing")
            case .usableInViewing: note("Available in Viewing")
            case .forbidden: ForbiddenFillingInButton(model: model, afterPress: afterPress).font(.caption)
            case nil:
                if category == .color {
                    Swatches(selection: Bindable(model).annotationColor, choices: AnnotationColor.allCases,
                             title: \.title, label: { ColorLabel(color: $0) }, afterPress: afterPress)
                } else if category == .layers {
                    LayerList(model: model, afterPress: afterPress)
                } else {
                    AnnotationCategoryItems(model: model, category: category, hasKeys: false, afterPress: afterPress, hasInkButton: false)
                    if category == .signatureAndSeal { KeptStampList(model: model, afterPress: afterPress) }
                    if category == .stickyNotes {
                        Swatches(selection: Bindable(model).stickyNoteColor,
                                 choices: StickyNoteColor.allCases, title: \.title,
                                 label: { ColorLabel(stickyNoteColor: $0) }, name: "Sticky Note Color", afterPress: afterPress)
                            .accessibilityElement(children: .contain)
                            .accessibilityLabel(Text("Sticky Note Color"))
                        // Only the arrow sticky note has one.
                        Swatches(selection: Bindable(model).arrowStickyNotePattern,
                                 choices: ArrowStickyNote.Pattern.allCases, title: \.title,
                                 label: { ArrowStickyNotePatternLabel(pattern: $0) }, name: "Pattern", afterPress: afterPress)
                            .accessibilityElement(children: .contain)
                            .accessibilityLabel(Text("Pattern"))
                    }
                }
            }
        }
        .buttonStyle(PanelRowStyle())
        .toggleStyle(PanelToggleStyle())
    }

    private func note(_ text: LocalizedStringKey) -> some View {
        Text(text)
            .font(.caption)
            .foregroundStyle(.secondary)
            .padding(.horizontal, 6)
            .padding(.vertical, 2)
    }
}

/// The color of annotations, or the color or pattern of sticky notes, added from now on: a row of swatches with the
/// chosen one's name under it, so that color is not the only signal.
private struct Swatches<Choice: Hashable, ChoiceLabel: View>: View {
    @Binding var selection: Choice
    let choices: [Choice]
    let title: KeyPath<Choice, LocalizedStringKey>
    let label: (Choice) -> ChoiceLabel
    /// What is chosen here, said before the chosen one's name where a panel has several rows.
    var name: LocalizedStringKey?
    let afterPress: () -> Void

    var body: some View {
        HStack(spacing: 0) {
            ForEach(choices, id: \.self) { choice in
                Button {
                    selection = choice
                    afterPress()
                } label: {
                    label(choice)
                        .labelStyle(.iconOnly)
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(PanelRowStyle(isOn: selection == choice))
                .help(Text(choice[keyPath: title]))
            }
        }
        ((name.map { Text($0) + Text(verbatim: ": ") } ?? Text(verbatim: "")) + Text(selection[keyPath: title]))
            .font(.caption)
            .foregroundStyle(.secondary)
            .padding(.horizontal, 6)
            // Each swatch says its own name, and which one is chosen.
            .accessibilityHidden(true)
    }
}

/// A row of a panel, as wide as the panel.
struct PanelRowStyle: PrimitiveButtonStyle {
    var isOn = false

    func makeBody(configuration: Configuration) -> some View {
        Button(action: configuration.trigger) {
            configuration.label
                .modifier(PanelRowLook(isOn: isOn))
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(isOn ? .isSelected : [])
    }
}

/// The same row for a tool, marked while the tool is picked.
private struct PanelToggleStyle: ToggleStyle {
    func makeBody(configuration: Configuration) -> some View {
        Button { configuration.isOn.toggle() } label: { configuration.label }
            .buttonStyle(PanelRowStyle(isOn: configuration.isOn))
    }
}

private struct PanelRowLook: ViewModifier {
    let isOn: Bool
    @State private var isHovering = false
    @Environment(\.isEnabled) private var isEnabled

    func body(content: Content) -> some View {
        content
            .labelStyle(PanelLabelStyle())
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, 6)
            .frame(minHeight: 24)
            .background(background, in: RoundedRectangle(cornerRadius: 5))
            .contentShape(Rectangle())
            .onHover { isHovering = $0 }
    }

    private var background: Color {
        if isOn { return .accentColor.opacity(0.25) }
        return isHovering && isEnabled ? .primary.opacity(0.08) : .clear
    }
}

/// The icon in a column of its own, so that the names line up.
struct PanelLabelStyle: LabelStyle {
    func makeBody(configuration: Configuration) -> some View {
        HStack(spacing: 6) {
            configuration.icon.frame(width: 18)
            configuration.title.lineLimit(1)
        }
    }
}
#endif
