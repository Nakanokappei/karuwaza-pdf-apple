#if os(macOS)
import PDFKit
import SwiftUI

// The Elements panel: what is on the current page, under headings that say what it is. It is for finding something;
// what lies over what is shown, and changed, in the Layers panel (LayersPanel.swift), which has the same rows.

/// The kinds of elements, in the order the panel lists them.
enum ElementKind: String, CaseIterable, Identifiable {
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

    /// The kinds of annotations `CommentItem.kindName` has a name for, besides stamps.
    private static let namedAnnotations: Set<String> = [
        "Highlight", "Underline", "StrikeOut", "Caret", "Text", "Ink", "Square", "Circle", "Line", "FreeText",
    ]

    @MainActor
    init(of layer: Layer) {
        self = switch layer.annotation.type {
        case _ where layer.isObject: .objects
        case "Widget": layer.isSignedField ? .digitalSignatures : .formFields
        // A stamp of another app is one too. What it was made with is not known, and not guessed.
        case "Stamp": FillInStamp.drawing(of: layer.annotation) != nil ? .fillIn : .signatureAndStamp
        case let type? where Self.namedAnnotations.contains(type): .annotations
        default: .otherAnnotations
        }
    }
}

/// The list. A click selects an element on the page, or goes there.
struct ElementList: View {
    let model: ViewerModel
    let afterPress: @MainActor () -> Void
    /// The headings whose elements are out of the way; a form can have hundreds of fields.
    @State private var foldedKinds: Set<ElementKind> = []

    var body: some View {
        // The elements change with every edit.
        let _ = model.revision
        let _ = model.layerStateCount
        let index = model.currentPageIndex
        // The topmost first, as in the Layers panel.
        let layers = Array(model.layers(onPage: index).reversed())
        let byKind = Dictionary(grouping: layers) { ElementKind(of: $0) }
        let hidden = layers.filter(\.annotation.isHiddenHere)
        VStack(alignment: .leading, spacing: 0) {
            PanelPageNumber(pageIndex: index)
            LazyVStack(alignment: .leading, spacing: 0) {
                // Only the kinds there are on the page.
                ForEach(ElementKind.allCases.filter { byKind[$0] != nil }) { kind in
                    rows(of: kind, byKind[kind] ?? [])
                }
            }
            if layers.isEmpty {
                Text("None").font(.caption).foregroundStyle(.tertiary).padding(.horizontal, 6)
            }
            // Under the rows, which would otherwise move away from the pointer that has just hidden one.
            if !hidden.isEmpty { HiddenHereNotice(hidden: hidden, model: model, afterPress: afterPress) }
        }
    }

    @ViewBuilder
    private func rows(of kind: ElementKind, _ layers: [Layer]) -> some View {
        let isFolded = foldedKinds.contains(kind)
        FoldingHeading(title: LocalizedStringKey(kind.rawValue), systemImage: kind.systemImage, isOpen: !isFolded,
                       hidesSomething: layers.contains(where: \.annotation.isHiddenHere)) {
            foldedKinds.formSymmetricDifference([kind])
            afterPress()
        }
        .contextMenu { FlattenAllButton(layers: layers, model: model) }
        if !isFolded {
            ForEach(layers) { LayerRow(layer: $0, model: model, afterPress: afterPress) {} }
        }
    }
}
#endif
