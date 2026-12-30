import PDFKit

/// Tells where selected text stands on its page.
///
/// A moment after a page is shown, PDFKit (seen on iOS 26.2 and macOS 26) works out its layout
/// anew. On pages with tables or columns `PDFSelection.bounds(for:)` is then `CGRect.null` for text chosen
/// by its place in the page's string, and for every line of `selectionsByLine()`. Used as it is,
/// the empty rect crashed Find and left the text unmarked by Highlight. A copy of the page that is
/// not shown still knows where its text is, so the place is then read from one. Each page is
/// copied once, so one of these serves all lines of a selection.
@MainActor
final class SelectionPlaces {
    /// For each page read from a copy, where the characters of its string stand.
    private var characterPlaces: [PDFPage: [Int: CGRect]] = [:]

    /// The rect the selected text covers on a page, or nil when that cannot be told.
    func place(of selection: PDFSelection, on page: PDFPage) -> CGRect? {
        let bounds = selection.bounds(for: page)
        return bounds.isPlace ? bounds : placeInUnshownCopy(of: selection, on: page)
    }

    /// The rects the selected text covers on a page, one for each line.
    func linePlaces(of selection: PDFSelection, on page: PDFPage) -> [CGRect] {
        let places = selection.selectionsByLine().compactMap { place(of: $0, on: page) }
        // A selection made before the new layout, as a match of Find can be, keeps its bounds, but
        // its lines may now stand for other text elsewhere. What is inside the bounds is then
        // selected anew.
        let bounds = selection.bounds(for: page)
        guard bounds.isPlace, !places.allSatisfy({ bounds.contains(CGPoint(x: $0.midX, y: $0.midY)) }),
              let current = page.selection(inside: bounds) else { return places }
        return current.selectionsByLine().compactMap { place(of: $0, on: page) }
    }

    /// The rect the selected text covers in a copy of the page.
    func placeInUnshownCopy(of selection: PDFSelection, on page: PDFPage) -> CGRect? {
        let ranges = (0..<selection.numberOfTextRanges(on: page)).map { selection.range(at: $0, on: page) }
        guard !ranges.isEmpty else { return nil }
        let characters = characterPlaces[page] ?? Self.charactersInUnshownCopy(of: page)
        characterPlaces[page] = characters
        // Only asked whether a character is in them: PDFKit may give a range that is not found.
        let place = characters.lazy.filter { character in ranges.contains { NSLocationInRange(character.key, $0) } }
            .reduce(CGRect.null) { $0.union($1.value) }
        return place.isPlace ? place : nil
    }

    /// Where each character of the page's string stands, as a copy of the page has it.
    ///
    /// The copy may hold the text in another order, as the new layout can reorder it, so the two
    /// are matched by place: wherever the copy has a character, the page is asked which of its own
    /// is there. `characterBounds(at:)` is no way around this, because it skips spaces in its count
    /// and turns with a rotated page.
    private static func charactersInUnshownCopy(of page: PDFPage) -> [Int: CGRect] {
        guard let copy = page.copy() as? PDFPage, let text = copy.string else { return [:] }
        var characters: [Int: CGRect] = [:]
        for index in 0..<(text as NSString).length {
            // Line breaks and the like take no room on the page.
            guard let spot = copy.selection(for: NSRange(location: index, length: 1))?.bounds(for: copy),
                  spot.isPlace else { continue }
            // Only the middle of the character is asked for, so that its neighbours stay out.
            let middle = spot.insetBy(dx: spot.width / 4, dy: spot.height / 4)
            guard let found = page.selection(for: middle), found.numberOfTextRanges(on: page) > 0 else { continue }
            characters[found.range(at: 0, on: page).location] = spot
        }
        return characters
    }
}

/// A match of Find, which can be copied safely.
///
/// PDFKit copies the matches it is given, and copies them again each time a page comes into view,
/// to draw their highlight. A copy does not inherit the bounds of the match: on a page with a new
/// layout (see `SelectionPlaces`) it can have empty rects, at which iOS crashes. So a match
/// remembers the place where the text was found, and its copies still stand there.
final class FindMatch: PDFSelection {
    private var foundPlace = CGRect.null

    /// The match for a selection on one page.
    @MainActor
    convenience init(_ selection: PDFSelection, on page: PDFPage, places: SelectionPlaces) {
        self.init(document: page.document ?? PDFDocument())
        foundPlace = places.place(of: selection, on: page) ?? .null
        // On a page that already has its new layout, the selection is made by its place instead.
        add(isInPlace(selection, on: page) ? selection : page.selection(inside: foundPlace) ?? selection)
        // A selection keeps the bounds it was once asked for, also when the layout changes later.
        _ = bounds(for: page)
    }

    override func copy(with zone: NSZone? = nil) -> Any {
        let copy = super.copy(with: zone)
        // Copies are copied again, so they remember the place too.
        (copy as? FindMatch)?.foundPlace = foundPlace
        guard let selection = copy as? PDFSelection, let page = pages.first, !isInPlace(selection, on: page)
        else { return copy }
        // Text selected by its place has its rects also after the new layout. Where even that
        // fails, an empty selection is safe: only the highlight is missing then.
        let current = FindMatch(document: page.document ?? PDFDocument())
        current.foundPlace = foundPlace
        current.color = color
        if let text = page.selection(inside: foundPlace), isInPlace(text, on: page) { current.add(text) }
        return current
    }

    /// Whether a selection covers the place of this match, to within a point.
    private func isInPlace(_ selection: PDFSelection, on page: PDFPage) -> Bool {
        let bounds = selection.bounds(for: page)
        return bounds.isPlace && foundPlace.isPlace
            && foundPlace.insetBy(dx: -1, dy: -1).contains(bounds) && bounds.insetBy(dx: -1, dy: -1).contains(foundPlace)
    }
}

extension PDFPage {
    /// The text inside a rect that was read from a selection. The rect is made a little smaller,
    /// so that characters and lines that only touch it stay out.
    func selection(inside place: CGRect) -> PDFSelection? {
        guard place.isPlace else { return nil }
        return selection(for: place.insetBy(dx: min(0.5, place.width / 4), dy: min(2, place.height / 4)))
    }
}

extension CGRect {
    /// Whether this is an area one can scroll to or mark: not null, not endless, and not empty.
    var isPlace: Bool {
        !isNull && !isInfinite && minX.isFinite && minY.isFinite && width > 0 && height > 0
            && width.isFinite && height.isFinite
    }
}
