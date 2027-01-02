#if os(macOS)
import PDFKit
import SwiftUI

/// How the Layers panel lists what lies on the page.
enum LayerListing: String, CaseIterable, Identifiable {
    /// Under headings that say what it is.
    case kinds = "Kinds"
    /// The topmost first: the annotations, under them the objects drawn with the vertical toolbar, and under
    /// all of that the page's own content. That is their order in the saved file, and only here it can be changed.
    /// The content can be opened too, but only looked at.
    case stackingOrder = "Stacking Order"
    /// The layers of the PDF itself, in the whole document. Only offered for a file that has some.
    case pdfLayers = "PDF Layers"

    static let key = "layerListing"

    var id: Self { self }
}

/// What lies on the current page. A click on a layer selects it on the page, or goes there. The panel of
/// `AnnotationCategory.layers`.
struct LayerList: View {
    let model: ViewerModel
    let afterPress: @MainActor () -> Void
    @AppStorage(LayerListing.key) private var chosenListing = LayerListing.kinds
    /// The headings whose layers are out of the way; a form can have hundreds of fields.
    @State private var foldedHeadings: Set<String> = []
    /// The layer being dragged to another place in the stacking order, and the place it would get there.
    @State private var drag: (id: Layer.ID, place: Int)?
    /// Page Content starts closed: it is only read once someone wants to see it.
    @State private var isContentOpen = false
    /// What was read of a page's content last.
    @State private var content: (page: PDFPage, tree: PageContentTree)?
    /// The containers and drawings in it that are open.
    @State private var openParts: Set<PageContentPart.ID> = []
    /// More rows than this scroll, so that a floating panel stays on the screen.
    private static let mostRows = 12
    private static let rowHeight: CGFloat = 24

    /// The choice stays for the next file with layers of its own when this one has none.
    private var listing: LayerListing { chosenListing == .pdfLayers && model.pdfLayers == nil ? .kinds : chosenListing }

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
        let _ = model.layerStateCount
        let pdfLayers = model.pdfLayers
        VStack(alignment: .leading, spacing: 0) {
            Picker("Show By", selection: Binding { listing } set: { chosenListing = $0 }) {
                ForEach(LayerListing.allCases.filter { $0 != .pdfLayers || pdfLayers != nil }) { Text(LocalizedStringKey($0.rawValue)).tag($0) }
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .controlSize(.small)
            .padding(.trailing, 6)
            .padding(.bottom, 4)
            .onChange(of: chosenListing) { afterPress() }
            if listing == .pdfLayers, let pdfLayers {
                PDFLayerList(layers: pdfLayers, model: model, mostRows: Self.mostRows, rowHeight: Self.rowHeight, afterPress: afterPress)
            } else {
                layersOfPage
            }
        }
    }

    private var layersOfPage: some View {
        let index = model.currentPageIndex
        let layers = model.layers(onPage: index)
        let hidden = layers.filter(\.annotation.isHiddenHere)
        let sections = sections(of: layers.reversed())
        let page = model.document.page(at: index)
        let contentRows = contentRows(of: page)
        return VStack(alignment: .leading, spacing: 0) {
            Text("Page \(index + 1)")
                .font(.caption)
                .foregroundStyle(.secondary)
                .monospacedDigit()
                .padding(.horizontal, 6)
                .padding(.bottom, 2)
            // The headings, the rows under those that are open, and the page's content.
            if sections.reduce(1, { $0 + 1 + (foldedHeadings.contains($1.id) ? 0 : $1.layers.count) }) + contentRows.count > Self.mostRows {
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 0) { rows(sections, contentRows) }
                }
                .frame(height: CGFloat(Self.mostRows) * Self.rowHeight)
            } else {
                rows(sections, contentRows)
            }
            // Under the rows, which would otherwise move away from the pointer that has just hidden one.
            if !hidden.isEmpty { hiddenNotice(hidden) }
        }
        // An edit that changes the content puts another page in the place of this one.
        .task(id: listing == .stackingOrder && isContentOpen ? page : nil) { await readContent(of: page) }
        // The frame belongs to a row: without that it could not be taken away.
        .onChange(of: listing == .stackingOrder && isContentOpen ? page : nil) { model.framedContentPart = nil }
        .onChange(of: model.selectedAnnotation?.annotation) { _, selected in if selected != nil { model.framedContentPart = nil } }
        .onDisappear { model.framedContentPart = nil }
    }

    private func readContent(of page: PDFPage?) async {
        guard listing == .stackingOrder, isContentOpen, let page, content?.page !== page else { return }
        content = nil
        openParts = []
        let tree = await PageContentTree.read(page)
        if !Task.isCancelled { content = (page, tree) }
    }

    /// The rows under Page Content, those in an open container after it. None while it is closed.
    private func contentRows(of page: PDFPage?) -> [PageContentRow.Content] {
        guard listing == .stackingOrder, isContentOpen else { return [] }
        guard let content, content.page === page else { return [.note("Reading…")] }
        var rows: [PageContentRow.Content] = content.tree.isComplete ? [] : [.note("There is more than is listed here.")]
        func add(_ parts: [PageContentPart], depth: Int) {
            for part in parts {
                rows.append(.part(part, depth: depth))
                if openParts.contains(part.id) { add(part.parts, depth: depth + 1) }
            }
        }
        add(content.tree.parts, depth: 0)
        return rows.isEmpty ? [.note("None")] : rows
    }

    /// Says that something is missing on the screen only, and brings it back.
    private func hiddenNotice(_ hidden: [Layer]) -> some View {
        ThisScreenNotice(text: "Hidden on this screen only. The file and prints still have it.", button: "Show All") {
            model.setHidden(false, hidden)
            afterPress()
        }
    }

    private func sections(of layers: [Layer]) -> [Section] {
        switch listing {
        // The layers of the PDF itself are listed by `PDFLayerList`.
        case .kinds, .pdfLayers:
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
    private func rows(_ sections: [Section], _ contentRows: [PageContentRow.Content]) -> some View {
        ForEach(sections) { section in
            let isFolded = foldedHeadings.contains(section.id)
            Button {
                foldedHeadings.formSymmetricDifference([section.id])
                afterPress()
            } label: {
                HStack(spacing: 4) {
                    heading(LocalizedStringKey(section.heading), systemImage: section.systemImage)
                    Spacer(minLength: 0)
                    // Seen also while the rows are folded away.
                    if section.layers.contains(where: \.annotation.isHiddenHere) {
                        Image(systemName: "eye.slash")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .accessibilityLabel(Text("Hidden on This Screen"))
                    }
                    FoldingMark(isOpen: !isFolded)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityValue(isFolded ? Text("Collapsed") : Text("Expanded"))
            .contextMenu {
                let layers = section.layers.filter(model.canFlatten)
                Button("Flatten All into Page…") { model.layersToFlatten = layers }.disabled(layers.isEmpty)
            }
            if !isFolded {
                ForEach(section.layers) { layer in
                    Group {
                        if listing == .stackingOrder, let places = model.placesForLayer(layer) {
                            movable(layer, places)
                        } else {
                            LayerRow(layer: layer, model: model, afterPress: afterPress) {}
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
        if listing == .stackingOrder {
            Button {
                isContentOpen.toggle()
                afterPress()
            } label: {
                HStack(spacing: 4) {
                    heading("Page Content", systemImage: "doc.text")
                    Spacer(minLength: 0)
                    FoldingMark(isOpen: isContentOpen)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityValue(isContentOpen ? Text("Expanded") : Text("Collapsed"))
            ForEach(contentRows) { row in
                PageContentRow(content: row, page: content?.page, model: model, isOpen: openParts.contains(row.id), height: Self.rowHeight,
                               afterPress: afterPress) { openParts.formSymmetricDifference([row.id]) }
            }
        } else {
            heading("Page Content", systemImage: "doc.text")
        }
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
        return LayerRow(layer: layer, model: model, afterPress: afterPress) {
            button("Bring to Front", to: places.allowed.upperBound)
            button("Bring Forward", to: places.now + 1)
            button("Send Backward", to: places.now - 1)
            button("Send to Back", to: places.allowed.lowerBound)
            Divider()
        }
            .opacity(drag?.id == layer.id ? 0.5 : 1)
            // Ahead of the row's button, which takes what is no drag.
            .highPriorityGesture(DragGesture(minimumDistance: 4)
                .onChanged { drag = (layer.id, place(draggedBy: $0.translation.height, from: places)) }
                .onEnded {
                    drag = nil
                    move(to: place(draggedBy: $0.translation.height, from: places))
                })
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

/// At the right end of a row that can be opened.
private struct FoldingMark: View {
    let isOpen: Bool

    var body: some View {
        Image(systemName: "chevron.right")
            .font(.system(size: 9, weight: .semibold))
            .foregroundStyle(.secondary)
            .rotationEffect(.degrees(isOpen ? 90 : 0))
            .padding(.trailing, 10)
            .accessibilityHidden(true)
    }
}

/// A part of the page's content. It can only be looked at, so it is paler than a layer and has neither eye nor lock.
/// A click frames it on the page where its place is known. A container or drawing with something in it opens with the
/// mark at its end, and with a click anywhere when it has no place.
private struct PageContentRow: View {
    enum Content: Identifiable {
        case part(PageContentPart, depth: Int)
        /// Said in place of parts, or over them.
        case note(LocalizedStringKey)

        var id: PageContentPart.ID { if case let .part(part, _) = self { part.id } else { -1 } }
    }

    let content: Content
    let page: PDFPage?
    let model: ViewerModel
    let isOpen: Bool
    let height: CGFloat
    let afterPress: @MainActor () -> Void
    let toggle: () -> Void

    var body: some View {
        Group {
            switch content {
            case let .note(text):
                Text(text).font(.caption).foregroundStyle(.tertiary).padding(.leading, 44)
            case let .part(part, depth):
                let title = Self.title(of: part.kind)
                let framedPage = page.flatMap { ViewerModel.place(of: part, on: $0) == nil ? nil : $0 }
                HStack(spacing: 0) {
                    if framedPage != nil || !part.parts.isEmpty {
                        Button {
                            if let framedPage { model.frame(part, on: framedPage) } else { toggle() }
                            afterPress()
                        } label: { label(title, part.kind) }
                            .buttonStyle(PanelRowStyle(isOn: framedPage != nil && model.framedContentPart?.part.id == part.id))
                    } else {
                        label(title, part.kind).padding(.horizontal, 6)
                    }
                    if !part.parts.isEmpty {
                        Button {
                            toggle()
                            afterPress()
                        } label: {
                            FoldingMark(isOpen: isOpen).padding(.leading, 8).frame(height: height).contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel(Text(verbatim: title))
                        .accessibilityValue(isOpen ? Text("Expanded") : Text("Collapsed"))
                    }
                }
                .padding(.leading, 20 + CGFloat(min(depth, 6)) * 12)
                .help(Text(verbatim: title))
            }
        }
        .frame(maxWidth: .infinity, minHeight: height, maxHeight: height, alignment: .leading)
    }

    private func label(_ title: String, _ kind: PageContentPart.Kind) -> some View {
        Label { Text(verbatim: Self.shortTitle(of: kind) ?? title).accessibilityLabel(Text(verbatim: title)) } icon: { Image(systemName: Self.systemImage(of: kind)) }
            .labelStyle(PanelLabelStyle())
            .font(.callout)
            .foregroundStyle(.secondary)
    }

    private static func title(of kind: PageContentPart.Kind) -> String {
        switch kind {
        case let .container(tag): String(localized: "Container <\(tag)>")
        case let .pdfLayer(name): String(localized: "PDF Layer “\(name)”")
        case .drawing: String(localized: "Drawing")
        case let .text(words): Self.words(ofText: words).map { String(localized: "Text “\($0)”") } ?? String(localized: "Text")
        case let .image(width, height): String(localized: "Image, \(String(width)) × \(String(height))")
        case let .paths(count): count == 1 ? String(localized: "Path") : String(localized: "\(count) Paths")
        case .gradient: String(localized: "Gradient")
        }
    }

    /// What tells a part from others of its kind, which the icon shows already: the panel is narrow, and the whole title
    /// would be cut off before it.
    private static func shortTitle(of kind: PageContentPart.Kind) -> String? {
        switch kind {
        case let .container(tag): "<\(tag)>"
        case let .pdfLayer(name): name.isEmpty ? nil : name
        case let .text(words): Self.words(ofText: words)
        default: nil
        }
    }

    /// The words on one line. Nil when there is nothing to read.
    private static func words(ofText words: String?) -> String? {
        let line = words?.split(whereSeparator: \.isWhitespace).joined(separator: " ") ?? ""
        return line.isEmpty ? nil : line
    }

    private static func systemImage(of kind: PageContentPart.Kind) -> String {
        switch kind {
        case .container: "shippingbox"
        case .pdfLayer: "square.3.layers.3d"
        case .drawing: "square.on.square.dashed"
        case .text: "textformat"
        case .image: "photo"
        case .paths: "scribble"
        case .gradient: "circle.lefthalf.filled"
        }
    }
}

/// Says that the screen shows something else than the file, with a button that ends it.
private struct ThisScreenNotice: View {
    let text: LocalizedStringKey
    let button: LocalizedStringKey
    let action: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Label(text, systemImage: "eye.slash").fixedSize(horizontal: false, vertical: true)
            Button(button, action: action).controlSize(.small)
        }
        .font(.caption)
        .padding(.horizontal, 6)
        .padding(.vertical, 4)
    }
}

/// The layers of the PDF itself, as the file lists them, each with an eye that shows or hides it on this screen.
private struct PDFLayerList: View {
    let layers: PDFLayers
    let model: ViewerModel
    let mostRows: Int
    let rowHeight: CGFloat
    let afterPress: @MainActor () -> Void

    var body: some View {
        let _ = model.layerStateCount
        VStack(alignment: .leading, spacing: 0) {
            Text("All Pages")
                .font(.caption)
                .foregroundStyle(.secondary)
                .padding(.horizontal, 6)
                .padding(.bottom, 2)
            if layers.rows.count > mostRows {
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 0) { rows }
                }
                .frame(height: CGFloat(mostRows) * rowHeight)
            } else {
                rows
            }
            if !layers.isAsInFile {
                ThisScreenNotice(text: "Switched on this screen only. The file and prints stay as they are.", button: "Show as in the File") {
                    model.showPDFLayersAsInFile()
                    afterPress()
                }
            }
        }
    }

    private var rows: some View {
        ForEach(layers.rows) { PDFLayerRow(row: $0, layers: layers, model: model, height: rowHeight, afterPress: afterPress) }
    }
}

/// A layer of the PDF, or a heading among them.
private struct PDFLayerRow: View {
    let row: PDFLayers.Row
    let layers: PDFLayers
    let model: ViewerModel
    let height: CGFloat
    let afterPress: @MainActor () -> Void

    var body: some View {
        // The row stays the same one when its layer is switched, so nothing else tells of it.
        let _ = model.layerStateCount
        Group {
            if let layer = row.layer {
                let isShown = layers.isShown(layer), isLocked = layers.isLockedInFile(layer)
                Button {
                    model.setShown(!isShown, layer)
                    afterPress()
                } label: {
                    HStack(spacing: 4) {
                        Image(systemName: isShown ? "eye" : "eye.slash")
                            .foregroundStyle(.secondary)
                            .frame(width: 20)
                        title.foregroundStyle(isShown ? .primary : .secondary)
                        Spacer(minLength: 0)
                        if isLocked {
                            Image(systemName: "lock.fill")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                                .padding(.trailing, 6)
                                .accessibilityLabel(Text("Locked in the File"))
                        }
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .disabled(isLocked || !layers.canBeSwitched)
                .accessibilityValue(isShown ? Text("Shown") : Text("Hidden"))
            } else {
                title.fontWeight(.medium).padding(.leading, 6).accessibilityAddTraits(.isHeader)
            }
        }
        .font(.callout)
        .frame(maxWidth: .infinity, minHeight: height, maxHeight: height, alignment: .leading)
        .padding(.leading, CGFloat(min(row.depth, 6)) * 12)
        .help(Text(verbatim: row.title))
        .lineLimit(1)
    }

    private var title: Text { Text(verbatim: row.title) }
}

private struct DropLine: View {
    var body: some View {
        Capsule().fill(Color.accentColor).frame(height: 2).padding(.leading, 14).allowsHitTesting(false)
    }
}

/// A layer: the eye that hides it on this screen, its title with marks for what the file says of it, the lock for
/// this screen and the button that shows its details. The context menu has all of that, after `moves`.
private struct LayerRow<Moves: View>: View {
    let layer: Layer
    let model: ViewerModel
    let afterPress: @MainActor () -> Void
    @ViewBuilder let moves: Moves
    @State private var isShowingDetails = false
    @State private var isHovering = false

    private var annotation: PDFAnnotation { layer.annotation }

    var body: some View {
        // The annotation is the same one after it was hidden, locked or renamed, so nothing else tells of it.
        let _ = model.revision
        let _ = model.layerStateCount
        HStack(spacing: 0) {
            // The titles stay in line where there is no eye.
            Group { if layer.canBeHiddenHere { eye } }.frame(width: 20, height: 24)
            Button {
                model.chooseLayer(layer)
                afterPress()
            } label: {
                HStack(spacing: 4) {
                    Label(layer.title, systemImage: layer.item.systemImage)
                    Spacer(minLength: 0)
                    if annotation.isHiddenInFile { mark("eye.slash", "Hidden in the File") }
                    if annotation.isLockedInFile { mark("lock.fill", "Locked in the File") }
                }
            }
            .buttonStyle(PanelRowStyle(isOn: model.selectedAnnotation?.annotation === annotation))
            .disabled(!model.canChooseLayer(layer))
            .help(Text(verbatim: layer.title))
            if layer.canBeLockedHere, annotation.isLockedHere || isHovering {
                iconButton(annotation.isLockedHere ? "lock" : "lock.open", annotation.isLockedHere ? Self.unlock : Self.lock, toggleLock)
            }
            iconButton("info.circle", "Show Details") { isShowingDetails = true }
                .popover(isPresented: $isShowingDetails, arrowEdge: .leading) { LayerDetails(layer: layer, model: model) }
                .onChange(of: isShowingDetails) { _, isShown in if !isShown { afterPress() } }
        }
        .contentShape(Rectangle())
        .onHover { isHovering = $0 }
        .contextMenu {
            moves
            Button("Rename…") { isShowingDetails = true }.disabled(!model.canRename(layer))
            if layer.canBeHiddenHere { Button(annotation.isHiddenHere ? Self.show : Self.hide, action: toggleHidden) }
            if layer.canBeLockedHere { Button(annotation.isLockedHere ? Self.unlock : Self.lock, action: toggleLock) }
            if annotation.isLockedInFile, layer.isChangedHere {
                Button("Unlock in the File") {
                    model.unlockInFile(layer)
                    afterPress()
                }
                .disabled(!model.canUnlockInFile(annotation))
            }
            if layer.isChangedHere, layer.group != .objects {
                Divider()
                Button("Flatten into Page…") { model.layersToFlatten = [layer] }.disabled(!model.canFlatten(layer))
            }
        }
    }

    private static var hide: LocalizedStringKey { "Hide on This Screen" }
    private static var show: LocalizedStringKey { "Show on This Screen" }
    private static var lock: LocalizedStringKey { "Lock on This Screen" }
    private static var unlock: LocalizedStringKey { "Unlock on This Screen" }

    private var eye: some View {
        iconButton(annotation.isHiddenHere ? "eye.slash" : "eye", annotation.isHiddenHere ? Self.show : Self.hide, toggleHidden)
    }

    private func toggleHidden() {
        model.setHidden(!annotation.isHiddenHere, [layer])
        afterPress()
    }

    private func toggleLock() {
        model.setLockedHere(!annotation.isLockedHere, layer)
        afterPress()
    }

    private func iconButton(_ systemImage: String, _ name: LocalizedStringKey, _ action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: systemImage)
                .font(.callout)
                .foregroundStyle(.secondary)
                .frame(width: 20, height: 24)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help(Text(name))
        .accessibilityLabel(Text(name) + Text(verbatim: ": \(layer.title)"))
    }

    private func mark(_ systemImage: String, _ name: LocalizedStringKey) -> some View {
        Image(systemName: systemImage)
            .font(.caption)
            .foregroundStyle(.secondary)
            .accessibilityLabel(Text(name))
    }
}

/// The name of a layer, which can be changed here, and what the file says of it. Nothing is guessed: what is not in
/// the file is left out.
private struct LayerDetails: View {
    let layer: Layer
    let model: ViewerModel
    @State private var name: String
    /// The name given last, so that closing the popover does not give it again after Undo.
    @State private var givenName: String

    init(layer: Layer, model: ViewerModel) {
        self.layer = layer
        self.model = model
        _name = State(initialValue: layer.annotation.layerName ?? "")
        _givenName = State(initialValue: layer.annotation.layerName ?? "")
    }

    private func rename() {
        guard name != givenName else { return }
        givenName = name
        model.rename(layer, to: name)
    }

    var body: some View {
        Grid(alignment: .leadingFirstTextBaseline, horizontalSpacing: 12, verticalSpacing: 4) {
            if model.canRename(layer) {
                GridRow {
                    Text("Name").foregroundStyle(.secondary).fixedSize().gridColumnAlignment(.trailing)
                    TextField("Name", text: $name, prompt: Text(verbatim: layer.kindName))
                        .labelsHidden()
                        .textFieldStyle(.roundedBorder)
                        .onSubmit(rename)
                }
            } else if let name = layer.annotation.layerName {
                line("Name", name)
            }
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
        .frame(maxWidth: 280, alignment: .leading)
        .padding(12)
        // A name typed counts also when the popover is closed without Return.
        .onDisappear(perform: rename)
    }

    private func line(_ name: LocalizedStringKey, _ value: String) -> some View {
        GridRow {
            // Whole, whatever room the field for the name would take.
            Text(name).foregroundStyle(.secondary).fixedSize().gridColumnAlignment(.trailing)
            Text(verbatim: value)
        }
        .accessibilityElement(children: .combine)
    }

    private func yesOrNo(_ value: Bool) -> String { value ? String(localized: "Yes") : String(localized: "No") }
}
#endif
