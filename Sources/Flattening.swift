#if os(macOS)
import PDFKit
import SwiftUI

// Flatten into Page, in the Layers panel: annotations become part of the page's own content, with the look they
// have. The page is drawn again with them (PageRedraw.swift), and they are taken off it. Objects are left out, as
// they are page content in the file already.

extension ViewerModel {
    /// Whether a layer can be made part of its page: an annotation that can be changed and is seen now. One that
    /// is hidden, here or in the file, would come to light.
    func canFlatten(_ layer: Layer) -> Bool {
        canEditDocument && !layer.isObject && layer.isChangedHere && canChange(layer.annotation)
            && !layer.annotation.isHiddenInFile && layer.annotation.shouldDisplay && layer.annotation.page != nil
    }

    /// What the person is told before these layers are flattened: what is lost, what stays in the file, and
    /// what will be otherwise on this page.
    func flattenConsequences(of layers: [Layer]) -> String {
        var sentences = [
            String(localized: "What is seen of them becomes part of the page and can no longer be selected, changed or deleted. Text that is not drawn on the page, such as that of a note, is removed, as are the author and the date. Replies to them become comments of their own."),
            String(localized: "The saved file can still hold the annotations as they were. They are not shown, but can be recovered from it."),
        ]
        if layers.contains(where: { !$0.isPrinted }) {
            sentences.append(String(localized: "Some of them are not printed now. As part of the page they will be."))
        }
        if liesOverWhatStays(layers) {
            sentences.append(String(localized: "Some of them lie over other annotations, objects or form fields, and will lie under these."))
        }
        if pdfLayers != nil {
            sentences.append(String(localized: "The PDF’s own layers can no longer be switched on this page. It keeps what the file shows of them."))
        }
        return sentences.joined(separator: "\n\n")
    }

    /// Whether something that stays on the page, and is seen, lies under one of these layers.
    private func liesOverWhatStays(_ layers: [Layer]) -> Bool {
        guard let page = layers.first?.annotation.page else { return false }
        let flattened = Set(layers.flatMap { parts(of: $0.annotation) }.map(ObjectIdentifier.init))
        var staying: [CGRect] = []
        for annotation in page.annotations where annotation.shouldDisplay && !["Popup", "Link"].contains(annotation.type) {
            if !flattened.contains(ObjectIdentifier(annotation)) {
                staying.append(annotation.bounds)
            } else if staying.contains(where: annotation.bounds.intersects) {
                return true
            }
        }
        return false
    }

    /// Makes layers of one page part of it, as one undo step.
    func flatten(_ layers: [Layer]) {
        // Something may have changed while the question was open.
        let layers = layers.filter(canFlatten)
        guard let page = layers.first?.annotation.page, permitsChangingPages() else { return }
        endFormFieldTyping()
        let flattened = layers.filter { $0.annotation.page === page }.flatMap { parts(of: $0.annotation) }
        let identifiers = Set(flattened.map(ObjectIdentifier.init))
        // The lowest first, as they lie on the page.
        let drawn = page.annotations.filter { identifiers.contains(ObjectIdentifier($0)) && $0.type != "Popup" }
        let removed = page.annotations.filter { identifiers.contains(ObjectIdentifier($0)) }
        guard let source = PageRedraw.source(of: page), let redrawn = PageRedraw.redraw([source], leavingOut: identifiers, drawing: { source, context in
            source.draw(in: context)
            for annotation in drawn {
                context.saveGState()
                // Asked directly, PDFKit draws an annotation where it is on the page as the page is shown.
                context.concatenate(PageRedraw.shownSpace(of: page))
                annotation.draw(with: .cropBox, in: context)
                context.restoreGState()
            }
        }) else {
            editFailure = String(localized: "The annotations could not be made part of the page.")
            return
        }
        let actionName = String(localized: "Flatten into Page")
        // Taken off first, so that what stays is matched with its copies on the new page (`FileAsRead`).
        guard apply(.remove(removed.map { PlacedAnnotation(annotation: $0, page: page) }), actionName: actionName) else { return }
        replacePages(redrawn, for: [page], actionName: actionName)
    }
}

extension View {
    /// Asks before the layers in `ViewerModel.layersToFlatten` are flattened.
    func flattenAlert(_ model: ViewerModel) -> some View {
        let layers = model.layersToFlatten ?? []
        return alert(Text("Flatten \(layers.count) Annotations into the Page?"),
                     isPresented: Binding(presenting: Bindable(model).layersToFlatten), presenting: model.layersToFlatten) { layers in
            Button("Flatten") { model.flatten(layers) }
            Button("Cancel", role: .cancel) {}
        } message: { layers in
            Text(model.flattenConsequences(of: layers))
        }
    }
}
#endif
