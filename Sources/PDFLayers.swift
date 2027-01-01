#if os(macOS)
import os
import PDFKit

// The layers of the PDF itself, which the standard calls optional content: parts of the pages' content that can
// be shown or not, as in drawings and maps. PDFKit draws them as the file says, but does not tell of them and
// cannot show others. So they are read from the bytes of the file here, and shown or hidden by having the page
// view draw the content of the pages from a version of the file in memory that says so.
//
// That is for this screen only, like hiding an annotation (LayersOnThisScreen.swift): it is no edit, it is
// never written, and files, pictures and prints have the layers the file shows.

/// The layers a file has, and which of them are shown on this screen.
final class PDFLayers {
    typealias Reference = PDFStructure.Reference

    /// A line of the list the file gives (/Order).
    struct Row: Identifiable {
        let id: Int
        /// How far it is indented: under another layer, or under a heading.
        let depth: Int
        let title: String
        /// The layer, or nil for a heading.
        let layer: Reference?
    }

    /// What decides whether something is seen that depends on several layers (OCMD).
    private indirect enum Condition {
        case layer(Reference)
        case all([Condition]), any([Condition])
        case not(Condition)
    }

    let rows: [Row]
    /// Layers the file does not let be switched.
    private let locked: Set<Reference>
    /// Layers of which only one is shown at a time, as languages are.
    private let alternatives: [Set<Reference>]
    private let hiddenInFile: Set<Reference>
    private(set) var hidden: Set<Reference>
    /// False once no version of the file could be made.
    private(set) var canBeSwitched = true

    private let file: PDFStructure
    private let password: String
    /// What is seen or not with the layers, besides the parts of a page's content that name a layer. PDFKit and Core
    /// Graphics show all of it whatever the layers are (seen on macOS 26).
    private struct Dependents {
        /// The OCMDs, which parts of the content name in place of a layer.
        var conditions: [(reference: Reference, condition: Condition)] = []
        /// The pictures and drawings (XObjects) that belong to a layer as a whole.
        var drawings: [(reference: Reference, condition: Condition)] = []
    }

    /// Looked for when a layer is switched, as all objects have to be read for it.
    private lazy var dependents: Dependents = {
        var dependents = Dependents()
        for (reference, dictionary) in file.dictionaries(mentioning: "/OC") {
            if dictionary.name("Type") == "OCMD" {
                if let condition = condition(of: dictionary) { dependents.conditions.append((reference, condition)) }
            } else if ["Form", "Image"].contains(dictionary.name("Subtype")), let value = dictionary["OC"] {
                let named = file.resolved(value).flatMap(PDFRawDictionary.init)
                let condition = named?.name("Type") == "OCMD" ? named.flatMap(condition) : Reference(value).map(Condition.layer)
                if let condition { dependents.drawings.append((reference, condition)) }
            }
        }
        return dependents
    }()

    /// The version of the file the page view draws from; nil until a layer is switched. PDFKit draws on threads
    /// of its own. A `CGPDFDocument` never changes, but is not marked Sendable.
    private let shownVersion = OSAllocatedUnfairLock<CGPDFDocument?>(uncheckedState: nil)

    /// Nil when the file has no layers to list.
    init?(file: PDFStructure, password: String) {
        guard let root = file.trailer.reference("Root"), let catalog = file.dictionary(of: root),
              let properties = file.resolved(catalog["OCProperties"]).flatMap(PDFRawDictionary.init),
              let settings = file.resolved(properties["D"]).flatMap(PDFRawDictionary.init) else { return nil }
        func references(_ value: Data?) -> [Reference] {
            file.resolved(value).flatMap(PDFScanner.elements)?.compactMap(Reference.init) ?? []
        }
        let layers = references(properties["OCGs"]), known = Set(layers)
        let names = Dictionary(layers.map { ($0, file.dictionary(of: $0)?.string("Name").map(AppendedSave.decoded) ?? "") }) { first, _ in first }
        // A file without a list of its own gets them all in one; layers its list leaves out are not to be shown.
        rows = if let order = file.resolved(settings["Order"]).flatMap(PDFScanner.elements) {
            Self.rows(of: order, names: names, in: file)
        } else {
            layers.enumerated().map { Row(id: $0, depth: 0, title: names[$1] ?? "", layer: $1) }
        }
        guard rows.contains(where: { $0.layer != nil }) else { return nil }
        locked = Set(references(settings["Locked"]))
        alternatives = (file.resolved(settings["RBGroups"]).flatMap(PDFScanner.elements) ?? []).map { Set(references($0)) }
        let atFirst = settings.name("BaseState") == "OFF" ? known.subtracting(references(settings["ON"])) : []
        hiddenInFile = atFirst.union(references(settings["OFF"])).intersection(known)
        hidden = hiddenInFile
        (self.file, self.password) = (file, password)
    }

    /// The list, in which an array stands for what is under the layer before it, or under the heading it begins with.
    private static func rows(of order: [Data], names: [Reference: String], in file: PDFStructure) -> [Row] {
        var rows: [Row] = []
        func add(_ elements: [Data], depth: Int) {
            // An array that holds itself would never end.
            guard depth < 20, rows.count < 10_000 else { return }
            var elements = elements[...], depth = depth
            if let first = elements.first.flatMap(file.resolved), let heading = PDFRawDictionary.text(first) {
                rows.append(.init(id: rows.count, depth: depth, title: heading, layer: nil))
                elements = elements.dropFirst()
                depth += 1
            }
            var hasLayerBefore = false
            for element in elements {
                if let layer = Reference(element), let name = names[layer] {
                    rows.append(.init(id: rows.count, depth: depth, title: name, layer: layer))
                    hasLayerBefore = true
                } else if let under = file.resolved(element).flatMap(PDFScanner.elements) {
                    let hasHeading = under.first.flatMap(file.resolved).flatMap(PDFRawDictionary.text) != nil
                    add(under, depth: hasLayerBefore && !hasHeading ? depth + 1 : depth)
                }
            }
        }
        add(order, depth: 0)
        return rows
    }

    // MARK: Showing and hiding

    func isShown(_ layer: Reference) -> Bool { !hidden.contains(layer) }

    func isLockedInFile(_ layer: Reference) -> Bool { locked.contains(layer) }

    var isAsInFile: Bool { hidden == hiddenInFile }

    /// Shows a layer or hides it, and hides its alternatives when it is shown. False when that cannot be done.
    func setShown(_ isShown: Bool, _ layer: Reference) -> Bool {
        guard !isLockedInFile(layer) else { return false }
        var new = hidden
        if isShown {
            for group in alternatives where group.contains(layer) { new.formUnion(group) }
            new.remove(layer)
        } else {
            new.insert(layer)
        }
        return show(hiding: new)
    }

    func showAsInFile() { _ = show(hiding: hiddenInFile) }

    private func show(hiding new: Set<Reference>) -> Bool {
        // Also for the layers the file shows: PDFKit does not draw them right where something depends on them.
        guard let version = version(hiding: new) else {
            canBeSwitched = false
            return false
        }
        hidden = new
        shownVersion.withLockUnchecked { $0 = version }
        return true
    }

    /// The file with other layers hidden. It is only drawn from.
    private func version(hiding hidden: Set<Reference>) -> CGPDFDocument? {
        guard let root = file.trailer.reference("Root"), var catalog = file.dictionary(of: root),
              var properties = file.resolved(catalog["OCProperties"]).flatMap(PDFRawDictionary.init),
              var settings = file.resolved(properties["D"]).flatMap(PDFRawDictionary.init) else { return nil }
        // Core Graphics hides what names an OCMD when that is listed as if it were a layer.
        let unseen = dependents.conditions.filter { !isMet($0.condition, hiding: hidden) }.map(\.reference)
        settings.set("BaseState", to: Data("/ON".utf8))
        settings.remove(["ON", "AS"])
        settings.set("OFF", to: Data("[".utf8) + Data((Array(hidden) + unseen).map(\.written).joined(separator: Data(" ".utf8))) + Data("]".utf8))
        properties.set("D", to: settings.written)
        catalog.set("OCProperties", to: properties.written)
        var save = AppendedSave(to: file)
        for (reference, condition) in dependents.drawings where !isMet(condition, hiding: hidden) {
            guard save.set(reference, to: Data("<< /Type /XObject /Subtype /Form /BBox [0 0 0 0] >>".utf8), stream: Data()) else { return nil }
        }
        guard save.set(root, to: catalog.written), let data = save.data(),
              let provider = CGDataProvider(data: (JPEG2000Palettes.removed(from: data) ?? data) as CFData),
              let version = CGPDFDocument(provider), version.isUnlocked || version.unlockWithPassword(password) else { return nil }
        return version
    }

    // MARK: What depends on several layers

    private func isMet(_ condition: Condition, hiding hidden: Set<Reference>) -> Bool {
        switch condition {
        case let .layer(layer): !hidden.contains(layer)
        case let .all(conditions): conditions.allSatisfy { isMet($0, hiding: hidden) }
        case let .any(conditions): conditions.contains { isMet($0, hiding: hidden) }
        case let .not(condition): !isMet(condition, hiding: hidden)
        }
    }

    /// The condition of an OCMD. Nil when it names no layers, and what depends on it is always seen.
    private func condition(of dictionary: PDFRawDictionary) -> Condition? {
        if let expression = dictionary["VE"], let condition = condition(ofExpression: expression) { return condition }
        guard let value = dictionary["OCGs"] else { return nil }
        // One layer may be there without an array.
        let values = file.resolved(value).flatMap(PDFScanner.elements) ?? [value]
        let layers = values.compactMap(Reference.init).filter { file.dictionary(of: $0)?.name("Type") == "OCG" }.map(Condition.layer)
        guard !layers.isEmpty else { return nil }
        return switch dictionary.name("P") {
        case "AllOn": .all(layers)
        case "AnyOff": .not(.all(layers))
        case "AllOff": .not(.any(layers))
        default: .any(layers)
        }
    }

    /// An expression such as [/And 5 0 R [/Not 6 0 R]].
    private func condition(ofExpression value: Data, depth: Int = 0) -> Condition? {
        guard depth < 20 else { return nil }
        if let elements = file.resolved(value).flatMap(PDFScanner.elements) {
            guard let first = elements.first else { return nil }
            let conditions = elements.dropFirst().compactMap { condition(ofExpression: $0, depth: depth + 1) }
            guard conditions.count == elements.count - 1, let one = conditions.first else { return nil }
            return switch String(decoding: first, as: UTF8.self) {
            case "/And": .all(conditions)
            case "/Or": .any(conditions)
            case "/Not": .not(one)
            default: nil
            }
        }
        return Reference(value).map(Condition.layer)
    }

    // MARK: Drawing

    private static let withAnnotations = ThreadFlag(key: "KaruwazaPDF.PDFLayersWithAnnotations")

    /// Draws pages as they are on the screen, with their annotations. The page view draws those by itself, over
    /// what the pages draw.
    static func drawingAnnotations<Result>(_ body: () -> Result) -> Result { withAnnotations.set(during: body) }

    /// The content to draw for a page instead of its own; nil where that is as it should be. A page that was drawn
    /// again or comes from another file is not in the version, and keeps the layers it was made with.
    private static func content(for page: PDFPage) -> CGPDFPage? {
        guard !LayersHiddenHere.areAllShown, let document = page.document, let layers = document.pdfLayersRead,
              let version = layers.shownVersion.withLockUnchecked({ $0 }),
              let own = page.pageRef, own.document === document.documentRef else { return nil }
        return version.page(at: own.pageNumber)
    }

    /// Replaces how PDFKit's pages draw, once, when a layer is first switched: pages come from many places, so a
    /// class of our own would miss some (see `LayersHiddenHere`).
    fileprivate static let installed: Void = {
        let selector = #selector(PDFPage.draw(with:to:))
        guard let method = class_getInstanceMethod(PDFPage.self, selector) else { return }
        typealias Draw = @convention(c) (PDFPage, Selector, PDFDisplayBox, CGContext) -> Void
        let original = unsafeBitCast(method_getImplementation(method), to: Draw.self)
        let replacement: @convention(block) (PDFPage, PDFDisplayBox, CGContext) -> Void = { page, box, context in
            guard let content = content(for: page) else { return original(page, selector, box, context) }
            context.saveGState()
            page.transform(context, for: box)
            context.clip(to: page.bounds(for: box))
            context.drawPDFPage(content)
            context.restoreGState()
            guard withAnnotations.isSet, page.displaysAnnotations else { return }
            for annotation in page.annotations where annotation.shouldDisplay {
                context.saveGState()
                annotation.draw(with: box, in: context)
                context.restoreGState()
            }
        }
        method_setImplementation(method, imp_implementationWithBlock(replacement))
    }()
}

private extension PDFRawDictionary {
    /// The text a value is; nil for any other value.
    static func text(_ value: Data) -> String? {
        var scanner = PDFScanner(value, at: 0)
        return scanner.string().map(AppendedSave.decoded)
    }
}

extension PDFDocument {
    nonisolated(unsafe) private static var pdfLayersKey: UInt8 = 0

    /// The layers of the file, once they were read.
    fileprivate var pdfLayersRead: PDFLayers? { objc_getAssociatedObject(self, &Self.pdfLayersKey) as? PDFLayers }

    /// The layers of the file this document was read from; nil when it has none.
    @MainActor
    var pdfLayers: PDFLayers? {
        if let read = pdfLayersRead { return read }
        // Most files have none, and need not be read for that.
        guard !isLocked, let catalog = documentRef?.catalog, let fileAsRead else { return nil }
        var properties: CGPDFDictionaryRef?
        guard CGPDFDictionaryGetDictionary(catalog, "OCProperties", &properties) else { return nil }
        guard !fileAsRead.hasNoPDFLayers else { return nil }
        let layers = fileAsRead.pdfLayers()
        fileAsRead.hasNoPDFLayers = layers == nil
        objc_setAssociatedObject(self, &Self.pdfLayersKey, layers, .OBJC_ASSOCIATION_RETAIN)
        return layers
    }
}

extension ViewerModel {
    /// The layers of the PDF itself; nil when it has none.
    var pdfLayers: PDFLayers? {
        _ = layerStateCount
        return document.pdfLayers
    }

    /// Shows or hides a layer of the PDF on this screen only.
    func setShown(_ isShown: Bool, _ layer: PDFLayers.Reference) {
        changePDFLayers { if !$0.setShown(isShown, layer) { NSSound.beep() } }
    }

    /// Shows the layers the file shows.
    func showPDFLayersAsInFile() { changePDFLayers { $0.showAsInFile() } }

    private func changePDFLayers(_ change: (PDFLayers) -> Void) {
        guard let layers = pdfLayers else { return }
        PDFLayers.installed
        change(layers)
        layerStateCount += 1
        pdfView?.drawPagesAgain()
    }
}

private extension PDFView {
    /// Has the pages drawn again although nothing of them changed. PDFKit keeps what it has drawn until the box
    /// shown changes, whatever it is told of the pages; a zoom changed and put back may bring back the old drawing
    /// (seen on macOS 26).
    func drawPagesAgain() {
        let box = displayBox
        displayBox = box == .mediaBox ? .trimBox : .mediaBox
        displayBox = box
    }
}
#endif
