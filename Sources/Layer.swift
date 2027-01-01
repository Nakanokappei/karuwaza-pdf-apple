#if os(macOS)
import PDFKit

// What the Layers panel (LayersPanel.swift) lists of a page. A layer is read from its annotation each time the
// list is built and is never written: the annotation and the file stay the only ones to say what it is.

/// One row of the Layers panel: an annotation, a form field or a page object.
@MainActor
struct Layer: Identifiable {
    /// The kinds the panel divides the layers into, in the order it lists them. They say nothing about which
    /// lies over which, and are no layers (optional content) of the PDF.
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

    /// The kind, and the first words of what is written in it, or the name of a field.
    var title: String {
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
        return ["Widget", "Link"].contains(layer.annotation.type) || layer.annotation.isLockedInFile || canChange(layer.annotation)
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
}
#endif
