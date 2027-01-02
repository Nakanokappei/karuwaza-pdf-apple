#if os(macOS)
import SwiftUI

/// The vertical toolbar: the tools for shapes, texts, colors and measuring (PageObjectTools.swift), and the
/// Fill and Stroke of what they draw. It is docked at the left or right of the window or floats
/// (ToolbarDocking.swift), and View > Vertical Toolbar opens and closes it.
struct VerticalToolbar: View {
    let model: ViewerModel
    /// The tool last picked in each group with several, which its button picks again.
    @AppStorage("vertical.shapes") private var shape = PageObjectTool.rectangle
    @AppStorage("vertical.areaTexts") private var areaText = PageObjectTool.areaText
    @AppStorage("vertical.texts") private var text = PageObjectTool.text

    var body: some View {
        VStack(spacing: 4) {
            PanelHeading(model: model, name: ToolbarKind.vertical.localizedName,
                         close: { Toolbars.shared.setOpen(.vertical, false) }) {
                Spacer(minLength: 0)
            } options: {
                SidesPicker(model: model, title: "Points of a Star", count: \.starPoints)
                SidesPicker(model: model, title: "Sides of a Polygon", count: \.polygonSides)
                Divider()
                ToolbarMoves(model: model, toolbar: .vertical)
            }
            ToolbarGrip(toolbar: .vertical)
            ForEach(PageObjectTool.groups, id: \.self) { group in
                // The tools that draw nothing stand apart from those that do.
                if group == [.eyedropper] { Divider().frame(width: 24) }
                ToolGroupButton(model: model, tools: group, chosen: chosen(in: group))
            }
            Divider().frame(width: 24)
            PaintWell(model: model, paint: .fill)
            PaintWell(model: model, paint: .stroke)
        }
        .toggleStyle(ToolbarToggleStyle())
        .buttonStyle(.borderless)
        .padding(.vertical, 6)
        .frame(width: 40)
        .coordinateSpace(.named(ToolbarGrip.space))
        .background(Color(nsColor: .windowBackgroundColor))
        .accessibilityElement(children: .contain)
        .accessibilityLabel(Text("Vertical Toolbar"))
    }

    private func chosen(in group: [PageObjectTool]) -> Binding<PageObjectTool> {
        switch group.first {
        case .rectangle: $shape
        case .areaText: $areaText
        case .text: $text
        default: .constant(group[0])
        }
    }
}

/// The button of a group of tools: a click picks the one it shows, and the menu under the small arrow, or a
/// click with the right button, has the others.
private struct ToolGroupButton: View {
    let model: ViewerModel
    let tools: [PageObjectTool]
    @Binding var chosen: PageObjectTool

    /// Also a tool picked in the menu bar is the one shown.
    private var shown: PageObjectTool { model.pageObjectTool.flatMap { tools.contains($0) ? $0 : nil } ?? chosen }
    private var hasMenu: Bool { tools.count > 1 || shown == .polygon }

    var body: some View {
        let isUsable = model.canUse(shown)
        VStack(spacing: 0) {
            Toggle(isOn: Binding(get: { model.pageObjectTool == shown }, set: { _ in pick(shown) })) {
                Label(shown.title, systemImage: shown.systemImage).labelStyle(.iconOnly)
            }
            .help(Text(shown.title).sayingItIsForbidden(shown.needsEditing && model.isEditingForbidden))
            .contextMenu { if hasMenu { items } }
            if hasMenu {
                Menu { items } label: {
                    Image(systemName: "chevron.down").font(.system(size: 7, weight: .semibold))
                }
                .menuStyle(.borderlessButton)
                .menuIndicator(.hidden)
                .frame(width: 26, height: 9)
                .accessibilityLabel(Text("More Tools") + Text(verbatim: ": ") + Text(shown.title))
            }
        }
        .disabled(!isUsable)
        .onChange(of: model.pageObjectTool) { _, tool in
            if let tool, tools.contains(tool) { chosen = tool }
        }
    }

    @ViewBuilder
    private var items: some View {
        if tools.count > 1 {
            ForEach(tools) { PageObjectToolToggle(model: model, tool: $0) }
        }
        if tools.contains(.star) {
            Divider()
            SidesPicker(model: model, title: "Points of a Star", count: \.starPoints)
        }
        if tools.contains(.polygon) { SidesPicker(model: model, title: "Sides of a Polygon", count: \.polygonSides) }
    }

    private func pick(_ tool: PageObjectTool) {
        model.pick(tool)
        model.returnKeysToPages()
    }
}

/// How many points stars, or sides polygons, have that are drawn from now on: a submenu.
private struct SidesPicker: View {
    let model: ViewerModel
    let title: LocalizedStringKey
    let count: WritableKeyPath<PageObjectStyle, Int>

    var body: some View {
        Picker(title, selection: Binding(get: { model.pageObjectStyle[keyPath: count] },
                                         set: { model.pageObjectStyle[keyPath: count] = $0 })) {
            ForEach(PageObjectStyle.sideCounts, id: \.self) { Text(verbatim: "\($0)").tag($0) }
        }
        .pickerStyle(.menu)
    }
}

/// Picks a tool of the vertical toolbar, in its menus and in the Tools menu.
struct PageObjectToolToggle: View {
    let model: ViewerModel
    let tool: PageObjectTool

    var body: some View {
        Toggle(isOn: Binding(get: { model.pageObjectTool == tool }, set: { isOn in if isOn { model.pick(tool) } })) {
            Label(tool.title, systemImage: tool.systemImage)
        }
        .disabled(!model.canUse(tool))
    }
}

/// The Fill or the Stroke: its color, which a click opens to choose another or none.
private struct PaintWell: View {
    let model: ViewerModel
    let paint: PageObjectStyle.Paint
    @State private var isOpen = false

    private var title: LocalizedStringKey { paint == .fill ? "Fill" : "Stroke" }
    private var color: PageObjectColor? { model.pageObjectStyle[paint] }

    var body: some View {
        Button {
            model.pageObjectStyle.paint = paint
            isOpen = true
        } label: {
            PaintSwatch(color: color, isStroke: paint == .stroke)
                .frame(width: 22, height: 22)
                .padding(3)
                // The one the eyedropper gives its color to.
                .overlay {
                    if model.pageObjectStyle.paint == paint {
                        RoundedRectangle(cornerRadius: 5).strokeBorder(Color.accentColor, lineWidth: 1.5)
                    }
                }
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .opacity(model.canEditDocument ? 1 : 0.4)
        .disabled(!model.canUse(.rectangle))
        .help(Text(title).sayingItIsForbidden(model.isEditingForbidden))
        .accessibilityLabel(Text(title))
        .accessibilityValue(color.map { Text(verbatim: $0.hexadecimal) } ?? Text("No Color"))
        .popover(isPresented: $isOpen, arrowEdge: .trailing) { PaintChoice(model: model, paint: paint, title: title) }
    }
}

/// A color as a square: filled, or as a frame for a stroke. None is a red slash.
private struct PaintSwatch: View {
    let color: PageObjectColor?
    var isStroke = false

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 3)
        ZStack {
            shape.fill(.white)
            if let color {
                if isStroke {
                    shape.strokeBorder(Color(cgColor: color.cgColor), lineWidth: 6)
                } else {
                    shape.fill(Color(cgColor: color.cgColor))
                }
            } else {
                GeometryReader { room in
                    Path { $0.addLines([CGPoint(x: 1, y: room.size.height - 1), CGPoint(x: room.size.width - 1, y: 1)]) }
                        .stroke(.red, lineWidth: 1.5)
                }
            }
            shape.strokeBorder(.secondary, lineWidth: 0.5)
        }
    }
}

/// The colors to choose from, any other, none, and the width of the stroke.
private struct PaintChoice: View {
    let model: ViewerModel
    let paint: PageObjectStyle.Paint
    let title: LocalizedStringKey

    private static let swatches: [PageObjectColor?] = [
        nil, .black, PageObjectColor(red: 0.5, green: 0.5, blue: 0.5), PageObjectColor(red: 1, green: 1, blue: 1),
        PageObjectColor(red: 0.85, green: 0.1, blue: 0.1), PageObjectColor(red: 0.95, green: 0.55, blue: 0),
        PageObjectColor(red: 1, green: 0.85, blue: 0), PageObjectColor(red: 0.1, green: 0.6, blue: 0.25),
        PageObjectColor(red: 0.1, green: 0.4, blue: 0.85), PageObjectColor(red: 0.45, green: 0.2, blue: 0.7),
    ]

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(title).font(.headline)
            LazyVGrid(columns: Array(repeating: GridItem(.fixed(24), spacing: 6), count: 5), spacing: 6) {
                ForEach(Self.swatches, id: \.self) { color in
                    Button { model.setColor(color, for: paint) } label: {
                        PaintSwatch(color: color)
                            .frame(width: 24, height: 24)
                            .overlay {
                                if model.pageObjectStyle[paint] == color {
                                    RoundedRectangle(cornerRadius: 3).strokeBorder(Color.accentColor, lineWidth: 2)
                                }
                            }
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(color.map { Text(verbatim: $0.hexadecimal) } ?? Text("No Color"))
                    .accessibilityAddTraits(model.pageObjectStyle[paint] == color ? .isSelected : [])
                }
            }
            ColorPicker("Other Color", selection: otherColor, supportsOpacity: false)
            if paint == .stroke {
                Picker("Stroke Width", selection: Binding(get: { model.pageObjectStyle.strokeWidth }, set: { model.setStrokeWidth($0) })) {
                    ForEach(widths, id: \.self) { Text(verbatim: "\(Double($0).formatted()) pt").tag($0) }
                }
            }
        }
        .padding(12)
        .frame(width: 180)
    }

    /// The usual widths, and the one there is.
    private var widths: [CGFloat] {
        Set(PageObjectStyle.strokeWidths + [model.pageObjectStyle.strokeWidth]).sorted()
    }

    private var otherColor: Binding<CGColor> {
        Binding { (model.pageObjectStyle[paint] ?? .black).cgColor } set: { color in
            guard let color = PageObjectColor(color), color != model.pageObjectStyle[paint] else { return }
            model.setColor(color, for: paint)
        }
    }
}

private extension Text {
    /// The help of a tool, which says why it cannot be used when that is for the file's permissions.
    func sayingItIsForbidden(_ isForbidden: Bool) -> Text {
        isForbidden ? self + Text(verbatim: " — ") + Text("Not allowed by this document's permissions") : self
    }
}
#endif
