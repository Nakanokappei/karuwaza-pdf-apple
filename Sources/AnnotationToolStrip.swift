import SwiftUI

// The tool strip of iPhone and iPad: while a tool of the Annotate menu is picked, the other tools of
// its category, its color and a ✕ that ends it stand in a row above the bar of page controls. The
// Mac has the panels instead (AnnotationDock.swift).

extension ViewerModel {
    /// The category the tool strip lists, or nil while there is none to show: no tool is picked, or
    /// Black Out takes the drags first. Markers never come up, as they are applied to the
    /// selected text and not picked.
    var toolStripCategory: AnnotationCategory? { isMarkingBlackOut ? nil : annotationTool.category }

    /// Ends the picked tool: the page scrolls and its text can be selected again.
    func endAnnotationTool() { annotationTool = .selectText }
}

#if os(iOS)
/// The strip itself; it takes no room while there is nothing to show.
struct AnnotationToolStrip: View {
    let model: ViewerModel
    let isTypingPageNumber: Bool
    /// Kept here and not in DocumentView for the same reason as in DismissedKeyboardFix.
    @State private var isKeyboardShown = false

    var body: some View {
        // The stack is there also without a strip, to hear of the keyboard.
        VStack(spacing: 0) {
            if let category = model.toolStripCategory, !needsRoomForTyping {
                // All in one line where it fits; else the tools scroll, and the color and ✕ stay.
                ViewThatFits(in: .horizontal) {
                    row { tools(of: category) }
                    row { ScrolledTools(model: model) { tools(of: category) } }
                }
                // The text stops growing where the bar's below does.
                .dynamicTypeSize(...DynamicTypeSize.xxxLarge)
                .background(.regularMaterial, in: Capsule())
                .padding(.horizontal, 8)
                .padding(.bottom, 8)
                .accessibilityElement(children: .contain)
                .accessibilityLabel(Text("Annotation Tools"))
            }
        }
        .tellsWhetherKeyboardIsShown($isKeyboardShown)
    }

    /// An iPhone on its side has hardly any page left above the keyboard, and nothing is drawn while
    /// typing in the bar or in the Find field. The sheets with a text field cover the strip, so it
    /// stays for them, and the pages under them stay where they are.
    private var needsRoomForTyping: Bool {
        guard UIDevice.current.userInterfaceIdiom == .phone else { return false }
        return isTypingPageNumber || (isKeyboardShown && model.isFindFieldOpen)
    }

    private func row(@ViewBuilder tools: () -> some View) -> some View {
        HStack(spacing: 0) {
            tools()
            // Outside the main actor, as in `AnnotationCategoryItems`.
            ForEach(model.annotationTool.options) { @Sendable [model] in ToolOptionMenu(model: model, option: $0) }
            Button("Stop Using Tool", systemImage: "xmark") { model.endAnnotationTool() }
                .labelStyle(TouchTargetIconLabelStyle())
        }
        .padding(.horizontal, 8)
    }

    /// The same buttons as in the category's submenu.
    private func tools(of category: AnnotationCategory) -> some View {
        HStack(spacing: 0) {
            AnnotationCategoryItems(model: model, category: category, hasKeys: false)
        }
        .toggleStyle(StripToggleStyle())
        .buttonStyle(StripButtonStyle())
    }
}

/// The tools where they do not all fit, with the picked one brought into sight.
private struct ScrolledTools<Tools: View>: View {
    let model: ViewerModel
    @ViewBuilder let tools: Tools
    /// Where the tools are in the part that shows, and how wide that part is.
    @State private var toolsFrame: CGRect = .zero
    @State private var shownWidth: CGFloat = 0

    var body: some View {
        ScrollViewReader { reader in
            ScrollView(.horizontal, showsIndicators: false) {
                tools.onGeometryChange(for: CGRect.self) { $0.frame(in: .scrollView) } action: { toolsFrame = $0 }
            }
                .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { shownWidth = $0 }
                // The last icon can end right at the edge, as if there were no more.
                .mask {
                    HStack(spacing: 0) {
                        edge(isFaded: toolsFrame.minX < -1, from: .leading)
                        Color.black
                        edge(isFaded: toolsFrame.maxX > shownWidth + 1, from: .trailing)
                    }
                }
                // As high as the tools; a scroll view takes all the height there is.
                .fixedSize(horizontal: false, vertical: true)
                .onAppear { showPickedTool(reader) }
                .onChange(of: model.annotationTool) { showPickedTool(reader) }
                .onChange(of: model.paperStickyNoteSize) { showPickedTool(reader) }
        }
    }

    /// An end of the row, faded while there are more tools past it.
    private func edge(isFaded: Bool, from edge: UnitPoint) -> some View {
        LinearGradient(colors: [isFaded ? .clear : .black, .black], startPoint: edge,
                       endPoint: edge == .leading ? .trailing : .leading)
            .frame(width: 28)
    }

    private func showPickedTool(_ reader: ScrollViewProxy) {
        // The paper is listed by its size.
        if model.annotationTool == .paperStickyNote {
            reader.scrollTo(model.paperStickyNoteSize, anchor: .center)
        } else {
            reader.scrollTo(model.annotationTool, anchor: .center)
        }
    }
}

/// The color or pattern chosen for the tool, which opens the choices. Rows of all of them, as in the
/// Mac's panels, would leave an iPhone no room for the tools.
private struct ToolOptionMenu: View {
    let model: ViewerModel
    let option: AnnotationToolOption

    /// Outside the main actor, as the list can be made on SwiftUI's rendering thread.
    nonisolated init(model: ViewerModel, option: AnnotationToolOption) {
        self.model = model
        self.option = option
    }

    var body: some View {
        Menu {
            AnnotationToolOptionPicker(model: model, option: option).pickerStyle(.inline)
        } label: {
            chosen
                .touchTarget()
        }
        .accessibilityLabel(Text(option.title))
        .accessibilityValue(Text(chosenTitle))
    }

    /// Drawn here, as iOS draws the image of a menu's button in one color, that of `ColorLabel` too.
    @ViewBuilder
    private var chosen: some View {
        switch option {
        // Standard is several colors, half filled as in `ColorLabel`. A symbol would add its own name
        // to what VoiceOver reads.
        case .color where model.annotationColor == .standard:
            circle(.clear).overlay { Circle().trim(from: 0.25, to: 0.75).fill(Color(.secondaryLabel)) }
        case .color: circle(model.annotationColor.swatch)
        case .stickyNoteColor: circle(Color(model.stickyNoteColor.color))
        case .pattern: model.arrowStickyNotePattern.swatch
            .clipShape(RoundedRectangle(cornerRadius: 3))
            .overlay { RoundedRectangle(cornerRadius: 3).strokeBorder(Color(.secondaryLabel), lineWidth: 1) }
        }
    }

    /// With a rim, so that black shows on the strip in Dark Mode and pale paper in Light Mode.
    private func circle(_ color: Color) -> some View {
        Circle()
            .fill(color)
            .overlay { Circle().strokeBorder(Color(.secondaryLabel), lineWidth: 1) }
            .frame(width: 20, height: 20)
    }

    private var chosenTitle: LocalizedStringKey {
        switch option {
        case .color: model.annotationColor.title
        case .stickyNoteColor: model.stickyNoteColor.title
        case .pattern: model.arrowStickyNotePattern.title
        }
    }
}

private struct StripToggleStyle: ToggleStyle {
    func makeBody(configuration: Configuration) -> some View {
        Button { configuration.isOn.toggle() } label: { configuration.label }
            .environment(\.isPickedTool, configuration.isOn)
    }
}

/// A tool as its icon in a touch target; the picked one with its name too, as two sizes of paper
/// share an icon and a tint alone is easily missed.
private struct StripButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        Look(label: configuration.label, isPressed: configuration.isPressed)
    }

    private struct Look<ToolLabel: View>: View {
        let label: ToolLabel
        let isPressed: Bool
        @Environment(\.isPickedTool) private var isPicked
        @Environment(\.isEnabled) private var isEnabled

        var body: some View {
            Group {
                if isPicked {
                    label
                        .labelStyle(.titleAndIcon)
                        .font(.subheadline)
                        .lineLimit(1)
                        .fixedSize()
                        .padding(.horizontal, 10)
                        .frame(minHeight: 32)
                        .background(Color.accentColor.opacity(0.25), in: Capsule())
                        .touchTarget()
                } else {
                    label.labelStyle(TouchTargetIconLabelStyle())
                }
            }
            .foregroundStyle(isEnabled ? AnyShapeStyle(.tint) : AnyShapeStyle(.tertiary))
            .opacity(isPressed ? 0.5 : 1)
            // The symbol of a ticked box counts as selected by itself.
            .accessibilityRemoveTraits(isPicked ? [] : .isSelected)
            .accessibilityAddTraits(isPicked ? .isSelected : [])
        }
    }
}
#endif
