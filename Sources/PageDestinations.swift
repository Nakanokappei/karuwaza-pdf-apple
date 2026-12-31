import PDFKit

// What PDFKit lets go of when pages are put into a document: where links lead, and the names of
// form fields.

extension PDFOutline {
    /// The place in the document the bookmark leads to, held directly or in a Go To action.
    var place: PDFDestination? { destination ?? (action as? PDFActionGoTo)?.destination }
}

extension PDFAnnotation {
    /// The place in the document a link leads to, held directly or in a Go To action.
    var place: PDFDestination? { destination ?? (action as? PDFActionGoTo)?.destination }

    /// Leads the link to a place, held the way it was before.
    func lead(to place: PDFDestination) {
        if action is PDFActionGoTo { action = PDFActionGoTo(destination: place) } else { destination = place }
    }
}

extension PDFDocument {
    /// Inserts a page with its form fields under the names they have. PDFKit takes the names off as
    /// a page is put in, and saves the fields renamed ("text3"), so whoever reads the form would not
    /// know them. The name is also how a field gets what was typed, when a page comes back.
    func insertKeepingFieldNames(_ page: PDFPage, at index: Int) {
        let fields = page.annotations.filter { $0.type == "Widget" }.map { ($0, $0.fieldName) }
        insert(page, at: index)
        for (field, name) in fields where field.fieldName != name { field.fieldName = name }
    }
}
