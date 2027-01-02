#if os(macOS)
import SwiftUI

// What the panels with tools show (Panel.swift): one for each `AnnotationCategory`, which the menu bar's Tools menu
// lists as well (`AnnotationActions`), and Elements and Layers. They show the same in every mode; what cannot be used
// in it is dimmed.

/// Why the tools of a category's panel are dimmed, which the panel says under them.
enum AnnotationPanelNote {
    /// Annotating belongs to Reviewing and Editing.
    case usableInReviewingAndEditing
    /// Filling in belongs to Viewing.
    case usableInViewing
    /// It is Viewing, but the file's permissions forbid it; the person can ask why.
    case forbidden
}

extension ViewerModel {
    /// What the category's panel says under its tools, or nil while they can be used.
    func panelNote(for category: AnnotationCategory) -> AnnotationPanelNote? {
        guard !canUse(category) else { return nil }
        switch category {
        case .markers, .stickyNotes, .proofreading, .shapes, .color: return .usableInReviewingAndEditing
        case .fillIn, .signatureAndSeal: return isFillingInForbidden ? .forbidden : .usableInViewing
        }
    }
}

/// What such a panel holds. It scrolls where the panel is lower than that.
struct ToolPanelContent: View {
    let model: ViewerModel
    let panel: Panel
    /// Runs after each press of a button in the panel. It gives the keys back to the pages, or the
    /// Delete key would go on to the thumbnails clicked before and delete a page.
    let afterPress: @MainActor () -> Void

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                if let category = panel.category {
                    tools(of: category)
                        .disabled(!model.canUse(category))
                    // Under the tools, which stay where they are in every mode.
                    if let note = model.panelNote(for: category) { explanation(note) }
                } else if panel == .elements {
                    ElementList(model: model, afterPress: afterPress)
                } else {
                    LayerList(model: model, afterPress: afterPress)
                }
            }
            .buttonStyle(PanelRowStyle())
            .toggleStyle(PanelToggleStyle())
            .padding(.horizontal, 6)
            .padding(.vertical, 4)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        // A click beside the buttons, or on one that is dimmed, takes the keys to the pages as well.
        .contentShape(Rectangle())
        .onTapGesture { model.returnKeysToPages() }
    }

    @ViewBuilder
    private func tools(of category: AnnotationCategory) -> some View {
        if category == .color {
            Swatches(selection: Bindable(model).annotationColor, choices: AnnotationColor.allCases,
                     title: \.title, label: { ColorLabel(color: $0) }, afterPress: afterPress)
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

    @ViewBuilder
    private func explanation(_ note: AnnotationPanelNote) -> some View {
        Group {
            switch note {
            case .usableInReviewingAndEditing: Text("Available in Reviewing and Editing")
            case .usableInViewing: Text("Available in Viewing")
            case .forbidden: ForbiddenFillingInButton(model: model, afterPress: afterPress)
            }
        }
        .font(.caption)
        .foregroundStyle(.secondary)
        .padding(.horizontal, note == .forbidden ? 0 : 6)
        .padding(.vertical, 4)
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
                // Seven of them fit the narrowest column.
                .buttonStyle(PanelRowStyle(isOn: selection == choice, sidePadding: 2))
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
    var sidePadding: CGFloat = 6

    func makeBody(configuration: Configuration) -> some View {
        Button(action: configuration.trigger) {
            configuration.label
                .modifier(PanelRowLook(isOn: isOn, sidePadding: sidePadding))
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
    let sidePadding: CGFloat
    @State private var isHovering = false
    @Environment(\.isEnabled) private var isEnabled

    func body(content: Content) -> some View {
        content
            .labelStyle(PanelLabelStyle())
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, sidePadding)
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
