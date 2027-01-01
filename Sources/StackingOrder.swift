import PDFKit

/// What lies over what on a page: the order of its annotations, the lowest first, which is also their order in
/// the file. Every edit keeps it, and `AppendedAnnotations` writes it, so a page looks the same when the file is
/// opened again.
///
/// Page objects come first, under every annotation: in the file they are part of the page's own content.
///
/// Form fields are left out. PDFKit forgets that a field belongs to the form once it was taken off its page, even
/// if it is put back, and would save a form without it. As it can only add on top, what is put in order
/// again comes to lie over the page's fields here; in the file each field keeps its place.
@MainActor
enum StackingOrder {
    static func isOrdered(_ annotation: PDFAnnotation) -> Bool { annotation.type != "Widget" }

    static func order(of page: PDFPage) -> [PDFAnnotation] { page.annotations.filter(isOrdered) }

    /// Puts the annotations that are on the page into this order. One that is not in it goes on top, and the
    /// objects under all the others. What is in its place already is not touched.
    static func arrange(_ page: PDFPage, as order: [PDFAnnotation]) {
        let now = Self.order(of: page)
        let onPage = Set(now.map(ObjectIdentifier.init)), known = Set(order.map(ObjectIdentifier.init))
        let all = order.filter { onPage.contains(ObjectIdentifier($0)) } + now.filter { !known.contains(ObjectIdentifier($0)) }
        // Telling an object means reading its description, so each is asked once.
        let areObjects = all.map(\.isPageObject)
        let wanted = zip(all, areObjects).filter(\.1).map(\.0) + zip(all, areObjects).filter { !$1 }.map(\.0)

        let inPlace = zip(now, wanted).prefix { $0 === $1 }.count
        guard inPlace < wanted.count else { return }
        for annotation in wanted[inPlace...] { takeOff(annotation, page) }
        for annotation in wanted[inPlace...] {
            // A note brings its pop-up along, which may have another place.
            takeOff(annotation, page)
            page.addAnnotation(annotation)
        }
        // PDFKit gives a note a new pop-up when it does not know the one it has.
        for extra in Self.order(of: page) where !onPage.contains(ObjectIdentifier(extra)) { takeOff(extra, page) }
    }

    private static func takeOff(_ annotation: PDFAnnotation, _ page: PDFPage) {
        guard annotation.page === page else { return }
        AnnotationEdit.removeFromPage(PlacedAnnotation(annotation: annotation, page: page))
    }
}
