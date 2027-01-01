#if os(macOS)
import PDFKit
import SwiftUI

/// How the Layers panel lists what lies on the page.
enum LayerListing: String, CaseIterable, Identifiable {
    /// Under headings that say what it is.
    case kinds = "Kinds"
    /// The topmost first: the annotations, under them the objects drawn with the vertical toolbar, and under
    /// all of that the page's own content. That is their order in the saved file, and only here it can be changed.
    case stackingOrder = "Stacking Order"

    static let key = "layerListing"

    var id: Self { self }
}

/// What lies on the current page. A click on a layer selects it on the page, or goes there. The panel of
/// `AnnotationCategory.layers`.
struct LayerList: View {
    let model: ViewerModel
    let afterPress: @MainActor () -> Void
    @AppStorage(LayerListing.key) private var listing = LayerListing.kinds
    /// The headings whose layers are out of the way; a form can have hundreds of fields.
    @State private var foldedHeadings: Set<String> = []
    /// The layer being dragged to another place in the stacking order, and the place it would get there.
    @State private var drag: (id: Layer.ID, place: Int)?
    /// More rows than this scroll, so that a floating panel stays on the screen.
    private static let mostRows = 12
    private static let rowHeight: CGFloat = 24

    /// A heading with the layers under it, the topmost first.
    private struct Section: Identifiable {
        let heading: String
        let systemImage: String
        let layers: [Layer]
        var id: String { heading }
    }

    var body: some View {
        // The place of a layer in the list, and the list itself, change with every edit.
        let _ = model.revision
        let index = model.currentPageIndex
        let sections = sections(of: model.layers(onPage: index).reversed())
        VStack(alignment: .leading, spacing: 0) {
            Picker("Show By", selection: $listing) {
                ForEach(LayerListing.allCases) { Text(LocalizedStringKey($0.rawValue)).tag($0) }
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .controlSize(.small)
            .padding(.trailing, 6)
            .padding(.bottom, 4)
            .onChange(of: listing) { afterPress() }
            Text("Page \(index + 1)")
                .font(.caption)
                .foregroundStyle(.secondary)
                .monospacedDigit()
                .padding(.horizontal, 6)
                .padding(.bottom, 2)
            // The headings, the rows under those that are open, and the page's content.
            if sections.reduce(1, { $0 + 1 + (foldedHeadings.contains($1.id) ? 0 : $1.layers.count) }) > Self.mostRows {
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 0) { rows(sections) }
                }
                .frame(height: CGFloat(Self.mostRows) * Self.rowHeight)
            } else {
                rows(sections)
            }
        }
    }

    private func sections(of layers: [Layer]) -> [Section] {
        switch listing {
        case .kinds:
            Layer.Group.allCases.compactMap { group in
                let layers = layers.filter { $0.group == group }
                return layers.isEmpty ? nil : Section(heading: group.rawValue, systemImage: group.systemImage, layers: layers)
            }
        case .stackingOrder:
            [(Layer.Group.annotations, layers.filter { $0.group != .objects }), (.objects, layers.filter { $0.group == .objects })]
                .map { Section(heading: $0.rawValue, systemImage: $0.systemImage, layers: $1) }
        }
    }

    @ViewBuilder
    private func rows(_ sections: [Section]) -> some View {
        ForEach(sections) { section in
            let isFolded = foldedHeadings.contains(section.id)
            Button {
                foldedHeadings.formSymmetricDifference([section.id])
                afterPress()
            } label: {
                HStack(spacing: 4) {
                    heading(LocalizedStringKey(section.heading), systemImage: section.systemImage)
                    Spacer(minLength: 0)
                    Image(systemName: "chevron.right")
                        .font(.system(size: 9, weight: .semibold))
                        .foregroundStyle(.secondary)
                        .rotationEffect(.degrees(isFolded ? 0 : 90))
                        .padding(.trailing, 10)
                        .accessibilityHidden(true)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityValue(isFolded ? Text("Collapsed") : Text("Expanded"))
            if !isFolded {
                ForEach(section.layers) { layer in
                    Group {
                        if listing == .stackingOrder, let places = model.placesForLayer(layer) {
                            movable(layer, places)
                        } else {
                            LayerRow(layer: layer, model: model, afterPress: afterPress)
                        }
                    }
                    .overlay(alignment: .top) { dropLine(at: layer, in: section) }
                    .overlay(alignment: .bottom) { dropLine(under: layer, in: section) }
                }
                if section.layers.isEmpty {
                    Text("None")
                        .font(.caption)
                        .foregroundStyle(.tertiary)
                        .padding(.leading, 44)
                }
            }
        }
        heading("Page Content", systemImage: "doc.text")
    }

    /// A row that can be dragged to another place, or moved there with its context menu.
    private func movable(_ layer: Layer, _ places: (now: Int, allowed: ClosedRange<Int>)) -> some View {
        func move(to place: Int) {
            model.moveLayer(layer, toPlace: place)
            afterPress()
        }
        func button(_ title: LocalizedStringKey, to place: Int) -> some View {
            Button(title) { move(to: place) }.disabled(place == places.now || !places.allowed.contains(place))
        }
        return LayerRow(layer: layer, model: model, afterPress: afterPress)
            .opacity(drag?.id == layer.id ? 0.5 : 1)
            // Ahead of the row's button, which takes what is no drag.
            .highPriorityGesture(DragGesture(minimumDistance: 4)
                .onChanged { drag = (layer.id, place(draggedBy: $0.translation.height, from: places)) }
                .onEnded {
                    drag = nil
                    move(to: place(draggedBy: $0.translation.height, from: places))
                })
            .contextMenu {
                button("Bring to Front", to: places.allowed.upperBound)
                button("Bring Forward", to: places.now + 1)
                button("Send Backward", to: places.now - 1)
                button("Send to Back", to: places.allowed.lowerBound)
            }
    }

    /// The place of a layer dragged this far down; the rows are all of one height, the topmost first.
    private func place(draggedBy distance: CGFloat, from places: (now: Int, allowed: ClosedRange<Int>)) -> Int {
        let place = places.now - Int((distance / Self.rowHeight).rounded())
        return min(max(place, places.allowed.lowerBound), places.allowed.upperBound)
    }

    /// The line over a row that shows where the dragged layer goes, and for the last place under the last row.
    @ViewBuilder
    private func dropLine(at layer: Layer, in section: Section) -> some View {
        if let row = droppedRow(in: section), row < section.layers.count, section.layers[row].id == layer.id { DropLine() }
    }

    @ViewBuilder
    private func dropLine(under layer: Layer, in section: Section) -> some View {
        if droppedRow(in: section) == section.layers.count, section.layers.last?.id == layer.id { DropLine() }
    }

    /// The row the dragged layer would be put over, or nil where it would stay.
    private func droppedRow(in section: Section) -> Int? {
        guard let drag, let from = section.layers.firstIndex(where: { $0.id == drag.id }) else { return nil }
        let to = section.layers.count - 1 - drag.place
        return to == from ? nil : to > from ? to + 1 : to
    }

    private func heading(_ title: LocalizedStringKey, systemImage: String) -> some View {
        Label(title, systemImage: systemImage)
            .labelStyle(PanelLabelStyle())
            .font(.callout.weight(.medium))
            .padding(.horizontal, 6)
            .frame(minHeight: 24)
            .accessibilityAddTraits(.isHeader)
    }
}

private struct DropLine: View {
    var body: some View {
        Capsule().fill(Color.accentColor).frame(height: 2).padding(.leading, 14).allowsHitTesting(false)
    }
}

/// A layer, with marks for what the file says of it, and the button that shows its details.
private struct LayerRow: View {
    let layer: Layer
    let model: ViewerModel
    let afterPress: @MainActor () -> Void
    @State private var isShowingDetails = false

    var body: some View {
        HStack(spacing: 0) {
            Button {
                model.chooseLayer(layer)
                afterPress()
            } label: {
                HStack(spacing: 4) {
                    Label(layer.title, systemImage: layer.item.systemImage)
                    Spacer(minLength: 0)
                    if layer.annotation.isHiddenInFile { mark("eye.slash", "Hidden in the File") }
                    if layer.annotation.isLockedInFile { mark("lock.fill", "Locked in the File") }
                }
            }
            .buttonStyle(PanelRowStyle(isOn: model.selectedAnnotation?.annotation === layer.annotation))
            .disabled(!model.canChooseLayer(layer))
            .help(Text(verbatim: layer.title))
            Button { isShowingDetails = true } label: {
                Image(systemName: "info.circle")
                    .foregroundStyle(.secondary)
                    .frame(width: 20, height: 24)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help(Text("Show Details"))
            .accessibilityLabel(Text("Show Details") + Text(verbatim: ": \(layer.title)"))
            .popover(isPresented: $isShowingDetails, arrowEdge: .leading) { LayerDetails(layer: layer) }
            .onChange(of: isShowingDetails) { _, isShown in if !isShown { afterPress() } }
        }
        .padding(.leading, 14)
    }

    private func mark(_ systemImage: String, _ name: LocalizedStringKey) -> some View {
        Image(systemName: systemImage)
            .font(.caption)
            .foregroundStyle(.secondary)
            .accessibilityLabel(Text(name))
    }
}

/// What the file says of a layer. Nothing is guessed: what is not in the file is left out.
private struct LayerDetails: View {
    let layer: Layer

    var body: some View {
        Grid(alignment: .leadingFirstTextBaseline, horizontalSpacing: 12, verticalSpacing: 4) {
            line("Kind", layer.kindName)
            if let name = layer.annotation.fieldName, !name.isEmpty, layer.annotation.type == "Widget" { line("Field Name", name) }
            line("In the File", layer.formInFile)
            // An object is part of the page, which has none of these of its own.
            if layer.group != .objects {
                line("Hidden in the File", yesOrNo(layer.annotation.isHiddenInFile))
                line("Printed", yesOrNo(layer.isPrinted))
                line("Locked", yesOrNo(layer.annotation.isLockedInFile))
                if !layer.item.author.isEmpty { line("Author", layer.item.author) }
                if let date = layer.annotation.modificationDate {
                    line("Modified", date.formatted(date: .abbreviated, time: .shortened))
                }
            }
        }
        .font(.callout)
        .textSelection(.enabled)
        .frame(maxWidth: 260, alignment: .leading)
        .padding(12)
    }

    private func line(_ name: LocalizedStringKey, _ value: String) -> some View {
        GridRow {
            Text(name).foregroundStyle(.secondary).gridColumnAlignment(.trailing)
            Text(verbatim: value)
        }
        .accessibilityElement(children: .combine)
    }

    private func yesOrNo(_ value: Bool) -> String { value ? String(localized: "Yes") : String(localized: "No") }
}
#endif
