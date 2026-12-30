import PDFKit

extension PDFDocument {
    /// Every place that Find shows for `text`, in document order.
    ///
    /// PDFKit's own `findString` is not used: PDFKit reads the small gap that Japanese typesetting
    /// leaves beside a number as a space ("令和7" becomes "令和 7"), and `findString` then misses it.
    ///
    /// Pages whose matches are `known` already are not read again: after a page edit only the
    /// pages it brought or changed are.
    @MainActor
    func findMatches(for text: String, known: [PDFPage: [PDFSelection]] = [:]) -> [PDFSelection] {
        let query = FindableText(text)
        let places = SelectionPlaces()
        return (0..<pageCount).flatMap { index -> [PDFSelection] in
            guard let page = page(at: index) else { return [] }
            if let matches = known[page] { return matches }
            // A page without text, such as a scan, has nothing to find.
            guard let pageText = page.string else { return [] }
            return FindableText(pageText).ranges(of: query).compactMap { range in
                page.selection(for: range).map { FindMatch($0, on: page, places: places) }
            }
        }
    }
}

/// Text with its spaces and line breaks evened out, so that what is typed in the Find field and
/// what PDFKit reads from a page can be compared. It remembers where each character came from.
struct FindableText {
    /// The evened-out text.
    private let text: NSString
    /// For each UTF-16 unit of `text`, its place in the original text.
    private let originalOffsets: [Int]

    init(_ original: String) {
        var units: [UInt16] = []
        var offsets: [Int] = []
        var offset = 0
        var previous: Unicode.Scalar?
        var spaceOffset: Int?
        for scalar in original.unicodeScalars {
            let length = UTF16.width(scalar)
            defer { offset += length }
            // A run of spaces and line breaks is only noted; its neighbours decide what it stands for.
            if scalar.properties.isWhitespace {
                spaceOffset = spaceOffset ?? offset
                continue
            }
            // Japanese does not separate words by spaces, so one beside it only comes from the
            // layout and is left out. Between other characters the run counts as one space.
            if let start = spaceOffset, let previous, !Self.isJapanese(previous), !Self.isJapanese(scalar) {
                units.append(0x20)
                offsets.append(start)
            }
            spaceOffset = nil
            units.append(contentsOf: UTF16.encode(scalar)!)
            offsets.append(contentsOf: offset..<(offset + length))
            previous = scalar
        }
        // Kept as plain UTF-16, which the search below steps through much faster than a Swift string.
        text = NSString(characters: units, length: units.count)
        originalOffsets = offsets
    }

    /// The evened-out text itself, to be kept and searched later.
    var evenedOut: String { text as String }

    /// How Find compares: upper and lower case, and full and half width, are alike.
    static let comparing: NSString.CompareOptions = [.caseInsensitive, .widthInsensitive]

    /// Where `query` stands in the original text, ignoring upper and lower case and full and half width.
    func ranges(of query: FindableText) -> [NSRange] {
        // Looking for nothing finds nothing.
        guard query.text.length > 0 else { return [] }
        let wanted = query.text as String
        var found: [NSRange] = []
        var start = 0
        while start < text.length {
            let rest = NSRange(location: start, length: text.length - start)
            let match = text.range(of: wanted, options: Self.comparing, range: rest)
            guard match.location != NSNotFound, match.length > 0 else { break }
            // The spaces left out inside the match belong to it again in the original text.
            let first = originalOffsets[match.location]
            let last = originalOffsets[match.location + match.length - 1]
            found.append(NSRange(location: first, length: last - first + 1))
            start = match.location + match.length
        }
        return found
    }

    /// Whether the character belongs to Japanese text: kana, kanji, Japanese punctuation, full-width
    /// forms, and the circled numbers and ※ used in forms.
    private static func isJapanese(_ scalar: Unicode.Scalar) -> Bool {
        switch scalar.value {
        case 0x203B, 0x2460...0x24FF, 0x3000...0x30FF, 0x31F0...0x31FF, 0x3400...0x9FFF, 0xF900...0xFAFF,
             0xFF00...0xFFEF, 0x20000...0x3FFFF:
            return true
        default:
            return false
        }
    }
}
