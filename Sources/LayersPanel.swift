#if os(macOS)
import PDFKit
import SwiftUI

/// What lies on the current page, the topmost first: the annotations, under them the objects drawn with the
/// vertical toolbar, and under all of that the page's own content. That is their order in the saved file. A
/// click on one selects it on the page. The panel of `AnnotationCategory.layers`.
struct LayerList: View {
    let model: ViewerModel
    let afterPress: @MainActor () -> Void
    /// More rows than this scroll, so that a floating panel stays on the screen.
    private static let mostRows = 12
    private static let rowHeight: CGFloat = 24

    var body: some View {
        // The place of a layer in the list, and the list itself, change with every edit.
        let _ = model.revision
        let index = model.currentPageIndex
        let annotations = Array(model.comments(onPage: index).reversed())
        let objects = Array(model.objects(onPage: index).reversed())
        VStack(alignment: .leading, spacing: 0) {
            Text("Page \(index + 1)")
                .font(.caption)
                .foregroundStyle(.secondary)
                .monospacedDigit()
                .padding(.horizontal, 6)
                .padding(.bottom, 2)
            // Three headings and the rows under two of them.
            if annotations.count + objects.count + 3 > Self.mostRows {
                ScrollView { rows(annotations, objects) }.frame(height: CGFloat(Self.mostRows) * Self.rowHeight)
            } else {
                rows(annotations, objects)
            }
        }
    }

    private func rows(_ annotations: [CommentItem], _ objects: [CommentItem]) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            LayerGroup(title: "Annotations", systemImage: "text.bubble", layers: annotations, model: model, afterPress: afterPress)
            LayerGroup(title: "Objects", systemImage: "square.on.circle", layers: objects, model: model, afterPress: afterPress)
            heading("Page Content", systemImage: "doc.text")
        }
    }
}

@MainActor
private func heading(_ title: LocalizedStringKey, systemImage: String) -> some View {
    Label(title, systemImage: systemImage)
        .labelStyle(PanelLabelStyle())
        .font(.callout.weight(.medium))
        .padding(.horizontal, 6)
        .frame(minHeight: 24)
        .accessibilityAddTraits(.isHeader)
}

/// The annotations or the objects of the page.
private struct LayerGroup: View {
    let title: LocalizedStringKey
    let systemImage: String
    let layers: [CommentItem]
    let model: ViewerModel
    let afterPress: @MainActor () -> Void

    var body: some View {
        heading(title, systemImage: systemImage)
        ForEach(layers) { layer in
            Button {
                model.selectLayer(layer.annotation)
                afterPress()
            } label: {
                Label(words(layer), systemImage: layer.systemImage)
            }
            .buttonStyle(PanelRowStyle(isOn: model.selectedAnnotation?.annotation === layer.annotation))
            .padding(.leading, 14)
            .disabled(!model.canSelectLayer(layer.annotation))
        }
        if layers.isEmpty {
            Text("None")
                .font(.caption)
                .foregroundStyle(.tertiary)
                .padding(.leading, 44)
        }
    }

    /// The kind, and the first words of what is written in it.
    private func words(_ layer: CommentItem) -> String {
        let text = PageObject(of: layer.annotation)?.text ?? layer.contents
        let line = text.split(whereSeparator: \.isNewline).first.map(String.init) ?? ""
        return line.isEmpty ? layer.kindName : "\(layer.kindName): \(line)"
    }
}

extension ViewerModel {
    /// The page objects of a page, the lowest first.
    func objects(onPage index: Int) -> [CommentItem] {
        (document.page(at: index)?.annotations ?? []).filter(\.isPageObject).map { CommentItem(annotation: $0, pageIndex: index) }
    }

    /// Whether the mode lets a layer be selected. A highlight belongs to its text and cannot be; it is gone to.
    func canSelectLayer(_ annotation: PDFAnnotation) -> Bool { !isMarkingBlackOut && canChange(annotation) }

    /// Selects a layer with the tool it belongs to, and brings it into view.
    func selectLayer(_ annotation: PDFAnnotation) {
        guard canSelectLayer(annotation), let page = annotation.page else { return }
        let part = InsertionMark.mark(ofStruck: annotation) ?? annotation
        if annotation.isPageObject {
            pick(.selection)
        } else {
            annotationTool = .selectAnnotation
        }
        selectedAnnotation = Self.canSelect(part) ? PlacedAnnotation(annotation: part, page: page) : nil
        if let rect = viewRect(of: annotation.bounds, on: page), !isInView(rect) {
            go(to: CommentItem(annotation: annotation, pageIndex: document.index(for: page)))
        }
    }
}
#endif
