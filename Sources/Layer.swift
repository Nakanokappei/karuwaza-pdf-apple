#if os(macOS)
import PDFKit

// What the Layers panel (LayersPanel.swift) lists of a page. A layer is read from its annotation each time the
// list is built and is never written: the annotation and the file stay the only ones to say what it is.

/// One row of the Layers panel: an annotation, a form field or a page object.
@MainActor
struct Layer: Identifiable {
    /// The kinds the panel divides the layers into, in the order it lists them. They say nothing about which
    /// lies over which, and are no layers of the PDF itself (PDFLayers.swift).
    enum Group: String, CaseIterable, Identifiable {
        /// Signature fields that have been signed. A drawn signature is a picture, and with the stamps.
        case digitalSignatures = "Digital Signatures"
        case signatureAndStamp = "Signature & Stamp"
        case fillIn = "Fill In"
        case annotations = "Annotations"
        case formFields = "Form Fields"
        case objects = "Objects"
        /// Links, and the kinds of annotations this app has no name for.
        case otherAnnotations = "Other Annotations"

        var id: Self { self }

        var systemImage: String {
            switch self {
            case .digitalSignatures: "checkmark.seal"
            case .signatureAndStamp: AnnotationCategory.signatureAndSeal.systemImage
            case .fillIn: AnnotationCategory.fillIn.systemImage
            case .annotations: "text.bubble"
            case .formFields: "rectangle.and.pencil.and.ellipsis"
            case .objects: "square.on.circle"
            case .otherAnnotations: "ellipsis.circle"
            }
        }
    }

    /// The kinds of annotations `CommentItem.kindName` has a name for, besides stamps.
    private static let namedKinds: Set<String> = [
        "Highlight", "Underline", "StrikeOut", "Caret", "Text", "Ink", "Square", "Circle", "Line", "FreeText",
    ]

    let item: CommentItem
    let group: Group

    nonisolated let id: ObjectIdentifier
    var annotation: PDFAnnotation { item.annotation }

    /// `signedFieldNames` are those of the document (`ViewerModel.signedFieldNames`).
    init(_ item: CommentItem, signedFieldNames: Set<String>) {
        self.item = item
        id = item.id
        let annotation = item.annotation
        group = switch annotation.type {
        case _ where annotation.isPageObject: .objects
        case "Widget":
            annotation.widgetFieldType == .signature && signedFieldNames.contains(annotation.fieldName ?? "")
                ? .digitalSignatures : .formFields
        // A stamp of another app is one too. What it was made with is not known, and not guessed.
        case "Stamp": FillInStamp.drawing(of: annotation) != nil ? .fillIn : .signatureAndStamp
        case let kind? where Self.namedKinds.contains(kind): .annotations
        default: .otherAnnotations
        }
    }

    var kindName: String { group == .digitalSignatures ? String(localized: "Digital Signature") : item.kindName }

    /// The name the person gave it. Else the kind, and the first words of what is written in it, or the name of
    /// a field.
    var title: String {
        if let name = annotation.layerName { return name }
        let text = annotation.type == "Widget" ? annotation.fieldName ?? ""
            : PageObject(of: annotation)?.text ?? item.contents
        let line = text.split(whereSeparator: \.isNewline).first.map(String.init) ?? ""
        return line.isEmpty ? kindName : "\(kindName): \(line)"
    }

    /// What it is in the saved file. An object is a Stamp only while the document is open here
    /// (PageObjectFile.swift).
    var formInFile: String {
        switch group {
        case .objects: String(localized: "Page Content")
        case .digitalSignatures, .formFields: String(localized: "Form Field")
        default: String(localized: "Annotation (\(annotation.type ?? ""))")
        }
    }

    /// Whether it is one of the annotations and objects that can be changed here. A form field belongs to its form,
    /// and a link shows nothing by itself.
    var isChangedHere: Bool { !["Widget", "Link"].contains(annotation.type) }

    /// Whether it can be hidden on this screen: not what the file hides already, nor what shows nothing.
    var canBeHiddenHere: Bool { annotation.type != "Link" && !annotation.isHiddenInFile }

    var canBeLockedHere: Bool { isChangedHere && !annotation.isLockedInFile }

    /// An object is printed as the page is, which it becomes part of.
    var isPrinted: Bool { group == .objects || annotation.isPrintedFromFile }
}

extension ViewerModel {
    /// Everything that lies on the page's own content, the lowest first. In the file the objects are part of
    /// the page, so they come before the annotations.
    func layers(onPage index: Int) -> [Layer] {
        guard let page = document.page(at: index) else { return [] }
        let comments = Dictionary(uniqueKeysWithValues: comments(onPage: index).map { ($0.id, $0) })
        // Besides the comments, which leave out the second part of what is made of two.
        let others: Set<String> = ["Widget", "Link"]
        let items = page.annotations.compactMap { annotation in
            comments[ObjectIdentifier(annotation)]
                ?? (annotation.isPageObject || others.contains(annotation.type ?? "") ? CommentItem(annotation: annotation, pageIndex: index) : nil)
        }
        let layers = items.map { Layer($0, signedFieldNames: signedFieldNames) }
        return layers.filter { $0.group == .objects } + layers.filter { $0.group != .objects }
    }

    /// Whether a click on a layer does something: selects it, where the mode lets it be changed, or goes to
    /// one that is no annotation to change or is locked. One that is not seen has nothing to show.
    func canChooseLayer(_ layer: Layer) -> Bool {
        guard !isMarkingBlackOut, layer.annotation.shouldDisplay else { return false }
        return ["Widget", "Link"].contains(layer.annotation.type) || layer.annotation.isLockedInFile || layer.annotation.isLockedHere || canChange(layer.annotation)
    }

    /// Brings a layer into view, and selects it with the tool it belongs to where it can be.
    func chooseLayer(_ layer: Layer) {
        let annotation = layer.annotation
        guard canChooseLayer(layer), let page = annotation.page else { return }
        // A highlight belongs to its text and cannot be selected; fields and links are not for these tools.
        let part = InsertionMark.mark(ofStruck: annotation) ?? annotation
        if canChange(annotation), Self.canSelect(part) {
            if annotation.isPageObject {
                pick(.selection)
            } else {
                annotationTool = .selectAnnotation
            }
            selectedAnnotation = PlacedAnnotation(annotation: part, page: page)
        } else {
            selectedAnnotation = nil
        }
        if let rect = viewRect(of: annotation.bounds, on: page), !isInView(rect) { go(to: layer.item) }
    }

    // MARK: Hiding, locking and naming

    /// Hides layers on this screen only, or shows them again.
    func setHidden(_ isHidden: Bool, _ layers: [Layer]) {
        changeStateHere(of: layers.filter { $0.canBeHiddenHere || !isHidden }) { $0.isHiddenHere = isHidden }
        // One that is shown again may lie in the margins that were hidden meanwhile.
        showAnnotationsInHiddenMargins(of: layers.compactMap(\.annotation.page))
    }

    /// Locks a layer against changes on this screen only, or unlocks it. Undo still takes back what was done before.
    func setLockedHere(_ isLocked: Bool, _ layer: Layer) {
        changeStateHere(of: layer.canBeLockedHere || !isLocked ? [layer] : []) { $0.isLockedHere = isLocked }
    }

    private func changeStateHere(of layers: [Layer], _ change: (PDFAnnotation) -> Void) {
        let annotations = layers.flatMap { parts(of: $0.annotation) }
        guard !annotations.isEmpty else { return }
        annotations.forEach(change)
        layerStateCount += 1
        // Nothing stays selected that is not seen or cannot be changed.
        if let selected = selectedAnnotation?.annotation, selected.isHiddenHere || selected.isLockedHere { selectedAnnotation = nil }
        for page in Set(layers.compactMap(\.annotation.page)) { LayersHiddenHere.showAgain(on: page) }
    }

    /// Takes off the lock the file has on a layer. Unlike a lock here this is a change to the document.
    func unlockInFile(_ layer: Layer) {
        let locked = parts(of: layer.annotation).filter(\.isLockedInFile)
        guard !locked.isEmpty else { return }
        apply(.setFlags(locked.map { ($0, $0.flagsInFile.subtracting(.locks)) }), actionName: String(localized: "Unlock in the File"))
    }

    func canRename(_ layer: Layer) -> Bool { layer.isChangedHere && canChange(layer.annotation) }

    /// Gives a layer a name, which is saved with it. An empty one takes the name away.
    func rename(_ layer: Layer, to name: String) {
        let name = name.trimmingCharacters(in: .whitespacesAndNewlines)
        let new = name.isEmpty ? nil : name
        guard canRename(layer), layer.annotation.page != nil, new != layer.annotation.layerName else { return }
        apply(.setName(layer.annotation, new), actionName: String(localized: "Rename Layer"))
    }

    // MARK: Stacking order

    /// The layers one can be moved among: the objects, or everything that lies over them. The lowest first.
    private func layersAround(_ layer: Layer) -> [Layer] {
        layers(onPage: layer.item.pageIndex).filter { ($0.group == .objects) == (layer.group == .objects) }
    }

    /// The places a layer can be moved to among the other layers around it, counted from the lowest, and the
    /// one it has. Nil when it stays where it is: what the mode or the file does not let be changed, form
    /// fields and links, and an annotation that lies under a form field (`StackingOrder`).
    func placesForLayer(_ layer: Layer) -> (now: Int, allowed: ClosedRange<Int>)? {
        guard canAnnotate, canChange(layer.annotation), layer.isChangedHere else { return nil }
        let around = layersAround(layer)
        guard let now = around.firstIndex(where: { $0.id == layer.id }) else { return nil }
        let lowest = (around.lastIndex { $0.annotation.type == "Widget" } ?? -1) + 1
        return now >= lowest && around.count - 1 > lowest ? (now, lowest...(around.count - 1)) : nil
    }

    /// Moves a layer to a place among those around it, with all the parts it has.
    func moveLayer(_ layer: Layer, toPlace place: Int) {
        guard let places = placesForLayer(layer), places.allowed.contains(place), place != places.now,
              let page = layer.annotation.page else { return }
        let parts = Set(parts(of: layer.annotation).map(ObjectIdentifier.init))
        let order = orderWithPopups(of: page)
        let moved = order.filter { parts.contains(ObjectIdentifier($0)) }
        var rest = order.filter { !parts.contains(ObjectIdentifier($0)) }
        let others = layersAround(layer).filter { $0.id != layer.id }
        /// Where the parts of a layer are among the rest.
        func partPlaces(of other: Layer) -> [Int] {
            let parts = self.parts(of: other.annotation)
            return rest.indices.filter { index in parts.contains { $0 === rest[index] } }
        }
        // Right over the one below it. Where that is a form field, which is not in the order, or there is
        // none, right under the one above it.
        let over = place > 0 ? partPlaces(of: others[place - 1]).max().map { $0 + 1 } : nil
        let under = place < others.count ? partPlaces(of: others[place]).min() : nil
        guard let gap = over ?? under else { return }
        rest.insert(contentsOf: moved, at: gap)
        apply(.arrange(layer.annotation, on: page, order: rest), actionName: String(localized: "Change Stacking Order"))
    }

    /// What is listed as one layer: an arrow sticky note with its tab, a replacement with the text struck
    /// out, and a comment with its pop-up.
    private func parts(of annotation: PDFAnnotation) -> [PDFAnnotation] {
        guard let page = annotation.page, !annotation.isPageObject else { return [annotation] }
        return [annotation, ArrowStickyNote.partner(of: annotation), Self.popup(of: annotation, on: page)].compactMap { $0 }
            + InsertionMark.struckText(of: annotation)
    }

    /// The order of the page with each pop-up right after its comment. Where no link leads to a pop-up, its
    /// place is what tells whose it is (`popup(of:on:)`), and moving a comment alone would change that.
    private func orderWithPopups(of page: PDFPage) -> [PDFAnnotation] {
        let order = StackingOrder.order(of: page)
        guard order.contains(where: { $0.type == "Popup" }) else { return order }
        var popups: [ObjectIdentifier: PDFAnnotation] = [:]
        let onPage = Set(order.map(ObjectIdentifier.init))
        for annotation in order where annotation.type != "Popup" && !annotation.isPageObject {
            // A link that works is quicker to follow.
            let linked = annotation.popup.flatMap { onPage.contains(ObjectIdentifier($0)) ? $0 : nil }
            popups[ObjectIdentifier(annotation)] = linked ?? Self.popup(of: annotation, on: page)
        }
        let paired = Set(popups.values.map(ObjectIdentifier.init))
        return order.filter { !paired.contains(ObjectIdentifier($0)) }.flatMap { annotation in
            [annotation] + (popups[ObjectIdentifier(annotation)].map { [$0] } ?? [])
        }
    }
}
#endif
