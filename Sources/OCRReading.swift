import CoreGraphics
import Foundation
import Vision

/// What OCR takes an area marked on a page for.
enum OCRAreaKind: String, CaseIterable, Identifiable, Sendable {
    case text = "Text"
    /// The Lounge's "List" is another word in Japanese, so this one has a key of its own.
    case list = "List (OCR)"
    case table = "Table"

    var id: Self { self }
}

/// An area marked on a page for OCR to read, instead of the whole page.
struct OCRArea: Identifiable, Equatable, Sendable {
    let id = UUID()
    /// The area on the straightened picture of the page, 0...1 with the origin at the bottom left.
    let box: CGRect
    let kind: OCRAreaKind
}

/// One item of a list, such as "1." and "Make a plan".
struct OCRListItem: Equatable, Sendable {
    /// The bullet or number in front, as it was read; empty for an item without one.
    let marker: String
    let text: String
}

/// A part of what OCR read, in reading order.
enum OCRBlock: Equatable, Sendable {
    /// Level 1 is the title of the page.
    case heading(String, level: Int)
    case paragraph(String)
    case list([OCRListItem])
    /// The cells row by row; every row has the same number.
    case table([[String]])
}

/// What OCR read on one page.
struct OCRPage: Sendable {
    let blocks: [OCRBlock]
    /// The lines of text, placed on the page as it is shown, for Embed Text in PDF.
    let lines: [RecognizedLine]
}

/// Reads the text of a page's picture with its structure: headings, paragraphs, lists and tables.
///
/// From macOS 26 and iOS 26 on, Vision itself tells the structure (`RecognizeDocumentsRequest`),
/// and reads text written downwards too. Before that it gives lines alone, and `OCRLayout` makes
/// paragraphs and lists of them; a table is then found only in an area marked as one.
enum OCRReading {
    /// The languages Vision reads, as it names them.
    static let supportedLanguages: [String] = {
        let request = VNRecognizeTextRequest()
        request.recognitionLevel = .accurate
        return (try? request.supportedRecognitionLanguages()) ?? TextRecognition.languages
    }()

    /// Reads the marked areas in their order, or the whole page when there are none. `languages`
    /// has the primary language first. Throws when Vision cannot read at all.
    nonisolated static func read(_ picture: StraightenedPicture, areas: [OCRArea], languages: [String]) async throws -> OCRPage {
        let wholePage = [OCRArea(box: CGRect(x: 0, y: 0, width: 1, height: 1), kind: .text)]
        let (width, height) = (CGFloat(picture.image.width), CGFloat(picture.image.height))
        var blocks: [OCRBlock] = []
        var lines: [RecognizedLine] = []
        for area in areas.isEmpty ? wholePage : areas {
            // Pixels count from the top. Whole ones are cut out, and measured from again below.
            let cut = CGRect(x: area.box.minX * width, y: (1 - area.box.maxY) * height,
                             width: area.box.width * width, height: area.box.height * height)
                .integral.intersection(CGRect(x: 0, y: 0, width: width, height: height))
            guard cut.width >= 1, cut.height >= 1, let part = picture.image.cropping(to: cut) else { continue }
            let read = try await readPart(part, as: area.kind, languages: languages)
            blocks += read.blocks
            // From the part to the straightened picture, and from there back to the page.
            lines += read.lines.map { line in
                placed(line) { point in
                    picture.originalPlace(of: CGPoint(x: (cut.minX + point.x * cut.width) / width,
                                                      y: 1 - (cut.maxY - point.y * cut.height) / height))
                }
            }
        }
        return OCRPage(blocks: blocks, lines: lines)
    }

    /// The line moved to where `place` puts each of its points. Straight on the picture that was
    /// read, it can bend on the page; its lower edge then gets a point wherever it is needed for no
    /// stretch between two of them to stray from the bend by more than a tenth of the line's height.
    private nonisolated static func placed(_ line: RecognizedLine, by place: (CGPoint) -> CGPoint) -> RecognizedLine {
        let corners = line.corners.mapped(place)
        let (start, end) = (line.corners.bottomLeft, line.corners.bottomRight)
        func lowerEdge(at share: CGFloat) -> CGPoint {
            place(CGPoint(x: start.x + (end.x - start.x) * share, y: start.y + (end.y - start.y) * share))
        }
        // How far off the straight way from corner to corner a point is, by areas: their ratio is
        // the same whatever the page's width is to its height.
        func offset(_ point: CGPoint) -> CGFloat {
            let (from, to) = (corners.bottomLeft, corners.bottomRight)
            return (to.x - from.x) * (point.y - from.y) - (to.y - from.y) * (point.x - from.x)
        }
        let height = abs(offset(corners.topLeft))
        guard height > 0 else { return RecognizedLine(text: line.text, corners: corners) }
        let bend = (1..<8).map { abs(offset(lowerEdge(at: CGFloat($0) / 8))) }.max()! / height
        // Halving a stretch of a curve brings it four times as near to straight.
        let stretches = max(1, Int((bend / 0.1).squareRoot().rounded(.up)))
        return RecognizedLine(text: line.text, corners: corners,
                              lowerEdge: (0...stretches).map { lowerEdge(at: CGFloat($0) / CGFloat(stretches)) })
    }

    /// Reads one picture as what its area was marked for.
    private nonisolated static func readPart(_ picture: CGImage, as kind: OCRAreaKind,
                                             languages: [String]) async throws -> (blocks: [OCRBlock], lines: [RecognizedLine]) {
        let aspectRatio = CGFloat(picture.width) / CGFloat(picture.height)
        var lines: [RecognizedLine]
        var blocks: [OCRBlock]?
        if #available(macOS 26, iOS 26, *), let document = try? await document(in: picture, languages: languages) {
            lines = document.text.lines.compactMap(Self.line)
            blocks = Self.blocks(of: document, aspectRatio: aspectRatio)
        } else {
            lines = try TextRecognition.recognizeLines(in: picture, languages: languages)
        }
        guard !lines.isEmpty else { return ([], []) }
        switch kind {
        case .text:
            return (blocks ?? OCRLayout.blocks(of: lines, aspectRatio: aspectRatio), lines)
        case .list:
            return ([.list(OCRLayout.listItems(of: lines))], lines)
        case .table:
            // Vision knows cells of several lines from the rules of the table, but passes over a
            // table without rules, whose cells are then told by where the text stands.
            let tables = (blocks ?? []).filter { if case .table = $0 { true } else { false } }
            return (tables.isEmpty ? [.table(OCRLayout.table(of: lines))] : tables, lines)
        }
    }

    // MARK: Vision's own structure

    @available(macOS 26, iOS 26, *)
    private nonisolated static func document(in picture: CGImage, languages: [String]) async throws -> DocumentObservation.Container? {
        var request = RecognizeDocumentsRequest()
        request.textRecognitionOptions.recognitionLanguages = languages.map(Locale.Language.init(identifier:))
        request.textRecognitionOptions.useLanguageCorrection = true
        return try await request.perform(on: picture).first?.document
    }

    @available(macOS 26, iOS 26, *)
    private nonisolated static func line(_ observation: RecognizedTextObservation) -> RecognizedLine? {
        RecognizedLine(bestCandidate: observation.topCandidates(1).first?.string,
                       corners: Corners(topLeft: observation.topLeft.cgPoint, topRight: observation.topRight.cgPoint,
                                        bottomLeft: observation.bottomLeft.cgPoint, bottomRight: observation.bottomRight.cgPoint))
    }

    /// The document's parts in reading order. Vision lists the text of lists and tables among the
    /// paragraphs as well, so each list or table goes where the first of its text comes.
    @available(macOS 26, iOS 26, *)
    private nonisolated static func blocks(of document: DocumentObservation.Container, aspectRatio: CGFloat) -> [OCRBlock] {
        func box(_ region: NormalizedRegion) -> CGRect { region.boundingBox.cgRect.insetBy(dx: -0.002, dy: -0.002) }
        let tables = document.tables.map { (box: box($0.boundingRegion), table: $0) }
        let lists = document.lists.map { (box: box($0.boundingRegion), list: $0) }
        let bodyThickness = OCRLayout.bodyThickness(of: document.text.lines.compactMap(line), aspectRatio: aspectRatio)
        var placedTables: Set<Int> = [], placedLists: Set<Int> = []
        var hasTitle = false
        var blocks: [OCRBlock] = []
        for paragraph in document.paragraphs {
            let area = paragraph.boundingRegion.boundingBox.cgRect
            let middle = CGPoint(x: area.midX, y: area.midY)
            if let index = tables.firstIndex(where: { $0.box.contains(middle) }) {
                if placedTables.insert(index).inserted { blocks.append(.table(cells(of: tables[index].table))) }
            } else if let index = lists.firstIndex(where: { $0.box.contains(middle) }) {
                guard placedLists.insert(index).inserted else { continue }
                blocks.append(.list(lists[index].list.items.map {
                    OCRListItem(marker: $0.markerString.trimmingCharacters(in: .whitespaces),
                                text: $0.itemString.trimmingCharacters(in: .whitespacesAndNewlines))
                }))
            } else if !hasTitle, let title = document.title, title.transcript == paragraph.transcript {
                hasTitle = true
                blocks.append(.heading(paragraph.transcript, level: 1))
            } else if let line = paragraph.lines.first.flatMap(line), paragraph.lines.count == 1,
                      OCRLayout.isHeading(line, bodyThickness: bodyThickness, aspectRatio: aspectRatio) {
                blocks.append(.heading(paragraph.transcript, level: 2))
            } else {
                blocks.append(.paragraph(paragraph.transcript))
            }
        }
        return blocks
    }

    /// The table's text row by row. A cell over several rows or columns has its text in the first.
    @available(macOS 26, iOS 26, *)
    private nonisolated static func cells(of table: DocumentObservation.Container.Table) -> [[String]] {
        var cells = [[String]](repeating: Array(repeating: "", count: table.columns.count), count: table.rows.count)
        for cell in table.rows.joined() {
            let (row, column) = (cell.rowRange.lowerBound, cell.columnRange.lowerBound)
            guard cells.indices.contains(row), cells[row].indices.contains(column) else { continue }
            cells[row][column] = cell.content.text.transcript
        }
        return cells
    }
}

/// Makes paragraphs, lists and tables of lines of text by where they stand. Kept free of Vision
/// so the tests can hand it lines.
enum OCRLayout {
    /// How thick a line of text is, in shares of the picture's height, whichever way it runs.
    static func thickness(of line: RecognizedLine, aspectRatio: CGFloat) -> CGFloat {
        hypot((line.corners.topLeft.x - line.corners.bottomLeft.x) * aspectRatio,
              line.corners.topLeft.y - line.corners.bottomLeft.y)
    }

    /// The thickness of the body text: the middle one of all the letters.
    static func bodyThickness(of lines: [RecognizedLine], aspectRatio: CGFloat) -> CGFloat {
        let letters = lines.flatMap { Array(repeating: thickness(of: $0, aspectRatio: aspectRatio), count: $0.text.count) }.sorted()
        return letters.isEmpty ? 0 : letters[letters.count / 2]
    }

    /// Whether a line on its own is a heading: clearly larger than the body text.
    static func isHeading(_ line: RecognizedLine, bodyThickness: CGFloat, aspectRatio: CGFloat) -> Bool {
        thickness(of: line, aspectRatio: aspectRatio) > 1.4 * bodyThickness
    }

    /// Two pieces of text that follow one another on lines: with a space between words, and
    /// without one in Japanese and Chinese, which use none.
    static func joined(_ first: String, _ second: String) -> String {
        guard let end = first.unicodeScalars.last, let start = second.unicodeScalars.first else { return first + second }
        return first + (isWrittenWithoutSpaces(end) || isWrittenWithoutSpaces(start) ? "" : " ") + second
    }

    private static func isWrittenWithoutSpaces(_ scalar: Unicode.Scalar) -> Bool {
        switch scalar.value {
        // Punctuation, kana, ideographs and full-width forms; not Hangul, which puts spaces between words.
        case 0x3000...0x30FF, 0x3400...0x4DBF, 0x4E00...0x9FFF, 0xF900...0xFAFF, 0xFF00...0xFF9F, 0x20000...0x3FFFF: true
        default: false
        }
    }

    /// Headings, paragraphs and lists, from lines in reading order.
    static func blocks(of lines: [RecognizedLine], aspectRatio: CGFloat) -> [OCRBlock] {
        let body = bodyThickness(of: lines, aspectRatio: aspectRatio)
        var blocks: [OCRBlock] = []
        var previous: RecognizedLine?
        for line in lines {
            defer { previous = line }
            let item = listItem(line.text)
            if !item.marker.isEmpty {
                // Items right after one another are one list.
                if case var .list(items)? = blocks.last {
                    items.append(item)
                    blocks[blocks.count - 1] = .list(items)
                } else {
                    blocks.append(.list([item]))
                }
            } else if isHeading(line, bodyThickness: body, aspectRatio: aspectRatio) {
                blocks.append(.heading(line.text, level: blocks.isEmpty ? 1 : 2))
            } else if let previous, case let .paragraph(text)? = blocks.last, continues(previous, with: line) {
                blocks[blocks.count - 1] = .paragraph(joined(text, line.text))
            } else {
                blocks.append(.paragraph(line.text))
            }
        }
        return blocks
    }

    /// Whether a line goes on with the paragraph of the line before it: right below it, starting
    /// no further in, and after a line that was full.
    private static func continues(_ previous: RecognizedLine, with line: RecognizedLine) -> Bool {
        let (above, below) = (previous.normalizedBox, line.normalizedBox)
        let gap = above.minY - below.maxY
        let height = min(above.height, below.height)
        return gap < 1.2 * height && gap > -height
            && below.minX < above.minX + 0.02
            && above.maxX > below.maxX - 0.08
    }

    /// A line as an item of a list, with its bullet or number taken off; without one, the marker
    /// is empty.
    static func listItem(_ text: String) -> OCRListItem {
        let text = text.trimmingCharacters(in: .whitespaces)
        // A bullet; "-" and "*" only before a space, as they also begin a number or a footnote.
        // A number with its period needs more than digits after it, or "3.14" would be an item.
        let markers = #/^([・•●○■□◆◇▪◦‣]|[-*–](?=\s)|[①-⑳]|[(（][0-9０-９a-zA-Z]{1,3}[)）]|[0-9０-９]{1,3}[.．)）](?![0-9０-９]))\s*(\S.*)$/#
        guard let match = text.firstMatch(of: markers) else { return OCRListItem(marker: "", text: text) }
        return OCRListItem(marker: String(match.1), text: String(match.2))
    }

    /// The items of an area marked as a list. Where some lines have markers, a line without one
    /// goes on with the item above; where none has, every line is an item.
    static func listItems(of lines: [RecognizedLine]) -> [OCRListItem] {
        let rows = rows(of: lines).map { row in row.map(\.text).reduce("") { $0.isEmpty ? $1 : joined($0, $1) } }
        let items = rows.map(listItem)
        guard items.contains(where: { !$0.marker.isEmpty }) else { return items }
        return items.reduce(into: []) { result, item in
            if item.marker.isEmpty, let last = result.last {
                result[result.count - 1] = OCRListItem(marker: last.marker, text: joined(last.text, item.text))
            } else {
                result.append(item)
            }
        }
    }

    /// The lines that stand beside one another, from the top down, each row from the left.
    static func rows(of lines: [RecognizedLine]) -> [[RecognizedLine]] {
        var rows: [[RecognizedLine]] = []
        for line in lines.sorted(by: { $0.normalizedBox.midY > $1.normalizedBox.midY }) {
            // Beside the last row when its middle is level with that row's first piece.
            if let first = rows.last?.first,
               abs(first.normalizedBox.midY - line.normalizedBox.midY) < 0.5 * min(first.normalizedBox.height, line.normalizedBox.height) {
                rows[rows.count - 1].append(line)
            } else {
                rows.append([line])
            }
        }
        return rows.map { $0.sorted { $0.normalizedBox.minX < $1.normalizedBox.minX } }
    }

    /// The cells of an area marked as a table. A column is a stretch across the area where text
    /// stands in some row, parted from the next by a gap that runs through all rows.
    static func table(of lines: [RecognizedLine]) -> [[String]] {
        var columns: [ClosedRange<CGFloat>] = []
        for box in lines.map(\.normalizedBox).sorted(by: { $0.minX < $1.minX }) {
            if let last = columns.last, box.minX <= last.upperBound {
                columns[columns.count - 1] = last.lowerBound...max(last.upperBound, box.maxX)
            } else {
                columns.append(box.minX...box.maxX)
            }
        }
        return rows(of: lines).map { row in
            var cells = Array(repeating: "", count: columns.count)
            for piece in row {
                guard let column = columns.firstIndex(where: { $0.contains(piece.normalizedBox.midX) }) else { continue }
                cells[column] = cells[column].isEmpty ? piece.text : joined(cells[column], piece.text)
            }
            return cells
        }
    }
}

/// The forms OCR gives its text in.
enum OCRTextFormat: String, CaseIterable, Identifiable {
    case plainText = "Plain Text"
    case markdown = "Markdown"

    var id: Self { self }

    /// The text of one page.
    func text(of blocks: [OCRBlock]) -> String {
        blocks.map(text).joined(separator: "\n\n")
    }

    /// The text of several pages in one file. Plain text parts them as Export Text does, Markdown
    /// with a rule.
    func text(ofPages pages: [[OCRBlock]]) -> String {
        pages.map(text).joined(separator: self == .markdown ? "\n\n---\n\n" : DocumentText.pageSeparator)
    }

    private func text(_ block: OCRBlock) -> String {
        switch self {
        case .plainText: plainText(block)
        case .markdown: markdown(block)
        }
    }

    /// A list keeps its markers, and the cells of a table are parted by tabs, so that it goes
    /// into a spreadsheet as it is.
    private func plainText(_ block: OCRBlock) -> String {
        switch block {
        case let .heading(text, _), let .paragraph(text):
            return text
        case let .list(items):
            return items.map { $0.marker.isEmpty ? $0.text : "\($0.marker) \($0.text)" }.joined(separator: "\n")
        case let .table(rows):
            // A line break or tab inside a cell would start a new one.
            return rows.map { $0.map { $0.split(whereSeparator: \.isWhitespace).joined(separator: " ") }.joined(separator: "\t") }
                .joined(separator: "\n")
        }
    }

    private func markdown(_ block: OCRBlock) -> String {
        switch block {
        case let .heading(text, level):
            return String(repeating: "#", count: level) + " " + escaped(oneLine(text))
        case let .paragraph(text):
            return text.split(separator: "\n").map { escapedStart(escaped(String($0))) }.joined(separator: "\n")
        case let .list(items):
            return items.map { "\(markdownMarker($0.marker)) \(escaped(oneLine($0.text)))" }.joined(separator: "\n")
        case let .table(rows):
            guard let header = rows.first else { return "" }
            func line(_ cells: [String]) -> String { "| " + cells.joined(separator: " | ") + " |" }
            let written = rows.map { row in
                line(row.map { cell in
                    escaped(cell.trimmingCharacters(in: .whitespacesAndNewlines))
                        .replacingOccurrences(of: "|", with: "\\|").replacingOccurrences(of: "\n", with: "<br>")
                })
            }
            // Markdown knows no table without a header, so the first row is one.
            return ([written[0], line(header.map { _ in "---" })] + written.dropFirst()).joined(separator: "\n")
        }
    }

    private func oneLine(_ text: String) -> String { text.replacingOccurrences(of: "\n", with: " ") }

    /// A number stays the number it was; any other marker is a bullet.
    private func markdownMarker(_ marker: String) -> String {
        let halfWidth = marker.applyingTransform(.fullwidthToHalfwidth, reverse: false) ?? marker
        guard let number = halfWidth.firstMatch(of: #/^\(?([0-9]+)[.)]$/#) else { return "-" }
        return "\(number.1)."
    }

    /// Text whose signs would mean something in Markdown, with those signs written out.
    private func escaped(_ text: String) -> String {
        text.replacing(#/[\\`*_<\[\]]/#) { "\\\($0.output)" }
    }

    /// The same for what means something only at the start of a line.
    private func escapedStart(_ text: String) -> String {
        if text.starts(with: #/#{1,6}\s|[-+>]/#) { return "\\" + text }
        return text.replacing(#/^([0-9]+)([.)])(?=\s)/#) { "\($0.output.1)\\\($0.output.2)" }
    }
}
