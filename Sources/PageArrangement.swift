import PDFKit

/// All pages of a document in the order and the rotation they are to have, as Organize & Combine
/// Pages gives them. Pages of the document that are not in it are removed, and pages that are not
/// in the document yet are inserted.
struct PageArrangement {
    struct Place {
        let page: PDFPage
        let rotation: Int
    }

    let places: [Place]
    /// Where bookmarks and links led before, in the arrangement that takes one back. PDFKit clears
    /// a destination when its page is removed, and putting the page back does not bring it back.
    private var leads: [Lead] = []

    init(places: [Place]) {
        self.places = places
    }

    /// The pages of a document as they are now.
    @MainActor
    init(of document: PDFDocument) {
        places = (0..<document.pageCount).compactMap { document.page(at: $0) }.map { Place(page: $0, rotation: $0.rotation) }
    }

    /// Whether the document still has these pages, in this order and rotation.
    @MainActor
    func isThat(of document: PDFDocument) -> Bool {
        let now = PageArrangement(of: document).places
        return now.count == places.count && zip(now, places).allSatisfy { $0.page === $1.page && $0.rotation == $1.rotation }
    }

    /// Gives the document this arrangement and returns the one it had, which undoes it.
    @MainActor
    func apply(to document: PDFDocument) -> PageArrangement {
        var before = PageArrangement(of: document)
        before.leads = Lead.all(in: document)
        // The pages that stay where they are at both ends are left alone.
        let (old, new) = (before.places.map(\.page), places.map(\.page))
        let headCount = zip(old, new).prefix { $0 === $1 }.count
        let tailCount = zip(old.dropFirst(headCount).reversed(), new.dropFirst(headCount).reversed()).prefix { $0 === $1 }.count
        for index in (headCount..<old.count - tailCount).reversed() { document.removePage(at: index) }
        for index in headCount..<new.count - tailCount { document.insertKeepingFieldNames(new[index], at: index) }
        for place in places where place.page.rotation != place.rotation { place.page.rotation = place.rotation }
        // Undoing, the destinations from before come back; otherwise those of the pages that stayed.
        for lead in leads.isEmpty ? before.leads : leads { lead.restore(in: document) }
        return before
    }

    /// A bookmark or a link, and the place in the document it leads to.
    private struct Lead {
        private enum Owner {
            case bookmark(PDFOutline)
            case link(PDFAnnotation)
        }

        private let owner: Owner
        private let page: PDFPage
        private let point: CGPoint

        private init?(_ owner: Owner, _ destination: PDFDestination?) {
            guard let destination, let page = destination.page else { return nil }
            (self.owner, self.page, point) = (owner, page, destination.point)
        }

        @MainActor
        static func all(in document: PDFDocument) -> [Lead] {
            var leads: [Lead] = []
            func addBookmarks(under outline: PDFOutline) {
                for child in (0..<outline.numberOfChildren).compactMap(outline.child) {
                    if let lead = Lead(.bookmark(child), child.place) { leads.append(lead) }
                    addBookmarks(under: child)
                }
            }
            if let root = document.outlineRoot { addBookmarks(under: root) }
            for page in (0..<document.pageCount).compactMap(document.page) {
                leads += page.annotations.filter { $0.type == "Link" }.compactMap { Lead(.link($0), $0.place) }
            }
            return leads
        }

        @MainActor
        func restore(in document: PDFDocument) {
            guard page.document === document else { return }
            let destination = PDFDestination(page: page, at: point)
            switch owner {
            case let .bookmark(bookmark): bookmark.lead(to: destination)
            case let .link(link): link.lead(to: destination)
            }
        }
    }
}

extension PDFOutline {
    /// The place in the document the bookmark leads to, held directly or in a Go To action.
    var place: PDFDestination? { destination ?? (action as? PDFActionGoTo)?.destination }

    /// Leads the bookmark to a place, held the way it was before.
    func lead(to place: PDFDestination) {
        if action is PDFActionGoTo { action = PDFActionGoTo(destination: place) } else { destination = place }
    }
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
