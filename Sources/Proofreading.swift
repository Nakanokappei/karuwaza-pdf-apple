import PDFKit
import SwiftUI

// Proofreading: what is wrong in the text is marked on it, and the text itself stays as it is.
//
// - Insert Text: a press between two characters, a text, and a red mark (a Caret annotation) there.
// - Replace Text: the selected text struck out, and the same mark at its end with the new text.
// - Delete Text: the selected text struck out (`TextMarkup.deleteText`, in Annotations.swift).
//
// The text typed is the mark's contents: the comment list has it, the page shows the mark only.
// PDF has a link for annotations that belong together (/IRT), which PDFKit drops when it saves, so
// the parts of a replacement keep its name under a private key instead. This app treats them as
// one annotation; other apps show a deletion and an insertion.

/// The mark of an insertion or a replacement, with all it takes to draw it again.
struct InsertionMark: FillInDrawing, Equatable {
    /// For a mark its value is what it is, the name of its replacement if it is one, and its turn,
    /// such as "insertion 0" or "replacement 3F2504E0 90"; for text struck out in a replacement,
    /// "struck 3F2504E0".
    static let markerKey = PDFAnnotationKey(rawValue: "/KaruwazaProofreading")
    /// PDFKit has no name for it. It does not draw one by itself either, but keeps the look it brings.
    static let subtype = PDFAnnotationSubtype(rawValue: "/Caret")

    /// The text to put in.
    var text: String
    /// How far the line of text it stands under is turned from left to right in the page's own
    /// space, counterclockwise: 0, 90, 180 or 270. It is the page's rotation for upright text.
    let turn: Int
    /// The replacement's name, which no other on the page has; nil for an insertion.
    let replacement: String?

    init(text: String, turn: Int, replacement: String? = nil) {
        self.text = text
        self.turn = turn
        self.replacement = replacement
    }

    init?(of annotation: PDFAnnotation) {
        guard let value = Self.markerValue(of: annotation),
              case let words = value.split(separator: " ").map(String.init), let turn = words.last.flatMap(Int.init)
        else { return nil }
        switch (words[0], words.count) {
        case ("insertion", 2): self.init(text: annotation.contents ?? "", turn: turn)
        case ("replacement", 3): self.init(text: annotation.contents ?? "", turn: turn, replacement: words[1])
        default: return nil
        }
    }

    var contents: String? { text }
    var markerValue: String { replacement.map { "replacement \($0) \(turn)" } ?? "insertion \(turn)" }

    // MARK: - The parts of a replacement

    /// The name of the replacement that text was struck out for, or nil for anything else.
    private static func replacement(ofStruck annotation: PDFAnnotation) -> String? {
        guard annotation.type == "StrikeOut", let value = annotation.value(forAnnotationKey: markerKey) as? String,
              value.hasPrefix("struck ") else { return nil }
        return String(value.dropFirst("struck ".count))
    }

    /// Makes text struck out a part of a replacement.
    static func setReplacement(_ name: String, ofStruck annotation: PDFAnnotation) {
        annotation.setValue("struck \(name)", forAnnotationKey: markerKey)
    }

    /// The text struck out for a replacement's mark, one annotation for each line; none for anything
    /// else, or when another app deleted it. Looked for on the same page only: a copy of the page
    /// has a replacement of the same name.
    @MainActor
    static func struckText(of annotation: PDFAnnotation) -> [PDFAnnotation] {
        guard let name = InsertionMark(of: annotation)?.replacement, let page = annotation.page else { return [] }
        return page.annotations.filter { replacement(ofStruck: $0) == name }
    }

    /// The mark of the replacement that text was struck out for, which stands for all of it in the
    /// comment list, for Select Annotation and for its text; nil for anything else.
    @MainActor
    static func mark(ofStruck annotation: PDFAnnotation) -> PDFAnnotation? {
        guard let name = replacement(ofStruck: annotation), let page = annotation.page else { return nil }
        return page.annotations.first { InsertionMark(of: $0)?.replacement == name }
    }

    /// The command that made a mark, as the menus name it, and its icon: Insert Text also for a
    /// replacement whose struck out text is gone. Nil when the annotation is no mark.
    @MainActor
    static func command(for annotation: PDFAnnotation) -> (name: String, systemImage: String)? {
        guard InsertionMark(of: annotation) != nil else { return nil }
        return struckText(of: annotation).isEmpty
            ? (AnnotationTool.insertText.rawValue, AnnotationTool.insertText.systemImage)
            : (TextMarkup.replaceText.rawValue, TextMarkup.replaceText.systemImage)
    }

    // MARK: - Drawing

    /// Draws the mark over the whole of the bounds, its point up as the text is read.
    func draw(in bounds: CGRect, color: CGColor, context: CGContext) {
        let size = PageRedraw.shownSize(of: bounds.size, turnedBy: turn)
        let lineWidth = size.height * 0.2
        let area = CGRect(origin: .zero, size: size).insetBy(dx: lineWidth / 2, dy: lineWidth / 2)
        context.saveGState()
        context.concatenate(PageRedraw.shownSpace(of: bounds, turnedBy: turn))
        context.addLines(between: [CGPoint(x: area.minX, y: area.minY), CGPoint(x: area.midX, y: area.maxY),
                                   CGPoint(x: area.maxX, y: area.minY)])
        context.setLineCap(.round)
        context.setLineJoin(.round)
        context.setLineWidth(lineWidth)
        context.setStrokeColor(color)
        context.strokePath()
        context.restoreGState()
    }
}

/// A line of the page's text, or where one would be, with the places between its characters. All
/// are in the line's own space, in which it runs from left to right.
@MainActor
struct ProofreadLine {
    /// How far the line is turned from left to right in the page's own space (`InsertionMark.turn`).
    let turn: Int
    /// Maps the line's space to the page's own.
    private let space: CGAffineTransform
    /// The area the page shows, which a mark stays inside.
    private let box: CGRect
    /// The room the line takes, from its lowest letters to its highest.
    private let area: CGRect
    /// The places between the characters, before the first and after the last.
    private let gaps: [CGFloat]

    /// The line of text at a point of the page (page space). Beside any text, as on a scan, it is
    /// an empty line there, so that a mark can be put anywhere.
    init(at point: CGPoint, on page: PDFPage, places: SelectionPlaces) {
        let characters = Self.characters(at: point, on: page, places: places)
        // The way from the first character to the last tells how the line runs, also on a page
        // that is turned or has vertical text.
        if let first = characters.first, let last = characters.last, characters.count > 1 {
            turn = CGVector(dx: last.midX - first.midX, dy: last.midY - first.midY).turnOfText
        } else {
            turn = page.rotation.withinFullTurn
        }
        let space = PageRedraw.shownSpace(of: page.shownArea, turnedBy: turn), toLine = space.inverted()
        self.space = space
        box = page.shownArea.applying(toLine)
        let boxes = characters.map { $0.applying(toLine) }.sorted { $0.midX < $1.midX }
        guard let first = boxes.first, let last = boxes.last else {
            // A mark's point is a quarter up from the bottom of its line, here where the press is.
            let point = point.applying(toLine), height: CGFloat = 20
            area = CGRect(x: point.x, y: point.y - height / 4, width: 0, height: height)
            gaps = [point.x]
            return
        }
        area = boxes.reduce(first) { $0.union($1) }
        // The boxes of vertical characters reach over one another, so the middle is taken.
        gaps = [first.minX] + zip(boxes, boxes.dropFirst()).map { ($0.maxX + $1.minX) / 2 } + [last.maxX]
    }

    /// Where the mark goes that points between the characters nearest to a point (both in page space).
    func markBounds(nearest point: CGPoint) -> CGRect {
        let x = point.applying(space.inverted()).x
        return markBounds(at: gaps.min { abs($0 - x) < abs($1 - x) } ?? x)
    }

    /// Where the mark goes that points at the end of a part of the line (page space).
    func markBounds(atEndOf part: CGRect) -> CGRect {
        let part = part.applying(space.inverted())
        return markBounds(nearest: CGPoint(x: part.maxX, y: part.midY).applying(space))
    }

    /// The mark hangs from the line's lowest quarter, where few letters reach, into the room below
    /// it, and is as large as the text asks for but neither lost nor huge.
    private func markBounds(at x: CGFloat) -> CGRect {
        let height = min(max(area.height * 0.4, 5), 20), width = height * 1.1
        let bounds = CGRect(x: x - width / 2, y: area.minY + area.height / 4 - height, width: width, height: height)
        return ViewerModel.rect(bounds, keptInside: box).applying(space)
    }

    /// The boxes of the characters of the line at a point, in the order they are read; empty when
    /// no line is within half its height of the point.
    private static func characters(at point: CGPoint, on page: PDFPage, places: SelectionPlaces) -> [CGRect] {
        // PDFKit gives the nearest line above or below, however far away, but none just past a line's
        // ends, where the first and last places to insert are; so it is asked a little to each side too.
        let nudges = [CGVector.zero, CGVector(dx: -8, dy: 0), CGVector(dx: 8, dy: 0), CGVector(dx: 0, dy: -8), CGVector(dx: 0, dy: 8)]
        guard let line = nudges.lazy.compactMap({ page.selectionForLine(at: CGPoint(x: point.x + $0.dx, y: point.y + $0.dy)) })
            .first(where: { $0.numberOfTextRanges(on: page) > 0 }),
              let bounds = places.place(of: line, on: page),
              case let reach = min(bounds.width, bounds.height) / 2, bounds.insetBy(dx: -reach, dy: -reach).contains(point),
              let string = page.string as NSString? else { return [] }

        /// The box of the character at an index, or nil for a line break, which has that of the one before.
        func box(at index: Int) -> CGRect? {
            let range = string.rangeOfComposedCharacterSequence(at: index)
            guard string.substring(with: range).rangeOfCharacter(from: .newlines) == nil,
                  let character = page.selection(for: range) else { return nil }
            return places.place(of: character, on: page)
        }
        var indexes: [Int] = []
        for range in (0..<line.numberOfTextRanges(on: page)).map({ line.range(at: $0, on: page) }) {
            var index = range.location
            while index < min(NSMaxRange(range), string.length) {
                indexes.append(index)
                index = NSMaxRange(string.rangeOfComposedCharacterSequence(at: index))
            }
        }
        let read = indexes.compactMap { index in box(at: index).map { (index: index, box: $0) } }
        guard read.count == 1, let only = read.first else { return read.map(\.box) }

        // Vertical text is to PDFKit a line for each character. The ones right above and below then
        // belong to the same column: alone on their lines too, and no further away than their height.
        func neighbor(at index: Int) -> CGRect? {
            guard index >= 0, index < string.length, let other = box(at: string.rangeOfComposedCharacterSequence(at: index).location),
                  abs(other.midX - only.box.midX) < only.box.width / 2,
                  abs(other.midY - only.box.midY) <= max(only.box.width, only.box.height) * 1.1,
                  let line = page.selectionForLine(at: CGPoint(x: other.midX, y: other.midY))?.string,
                  line.trimmingCharacters(in: .whitespacesAndNewlines).count == 1 else { return nil }
            return other
        }
        let end = NSMaxRange(string.rangeOfComposedCharacterSequence(at: only.index))
        // A line break lies between.
        return [neighbor(at: only.index - 2), only.box, neighbor(at: end + 1)].compactMap { $0 }
    }
}

/// What the proofreading sheet is open for: a mark that is placed once its text is typed.
struct ProofreadingEntry: Identifiable {
    let id = UUID()
    /// The mark, still without a text, and its bounds on the page.
    let mark: InsertionMark
    let bounds: CGRect
    let page: PDFPage
    /// The text struck out along with it; none for an insertion.
    let struckText: [PlacedAnnotation]

    /// The command it was opened with, as the menus name it.
    var name: String { mark.replacement == nil ? AnnotationTool.insertText.rawValue : TextMarkup.replaceText.rawValue }
}

extension ViewerModel {
    /// The color of new proofreading marks: the one picked, red for Standard.
    var proofreadingColor: PlatformColor { TextMarkup.deleteText.color(in: annotationColor) }

    /// The mark a press on the page at a point (page space) makes, still without a text, and its bounds.
    func newInsertion(on page: PDFPage, at point: CGPoint, places: SelectionPlaces) -> (mark: InsertionMark, bounds: CGRect) {
        let line = ProofreadLine(at: Self.point(point, keptInside: page.shownArea), on: page, places: places)
        return (InsertionMark(text: "", turn: line.turn), line.markBounds(nearest: point))
    }

    /// Asks for the text to insert at a point of the page (page space). Unlike a sticky note, the mark
    /// is placed with its text: without one it would say nothing, and one Undo takes back all of it.
    func askForInsertion(on page: PDFPage, at point: CGPoint) {
        let (mark, bounds) = newInsertion(on: page, at: point, places: SelectionPlaces())
        proofreadingEntry = ProofreadingEntry(mark: mark, bounds: bounds, page: page, struckText: [])
    }

    /// Asks for the text to put in the place of the selected text. Where the selection goes over
    /// several pages, the mark is on the last one, and is one annotation with the text struck out
    /// there; what is struck out on the pages before is a deletion of its own.
    func askForReplacement() {
        let struckText = markupOfSelection(.replaceText)
        guard let last = struckText.last else { return }
        let name = String(UUID().uuidString.prefix(8)), end = last.annotation.bounds
        for item in struckText where item.page === last.page {
            InsertionMark.setReplacement(name, ofStruck: item.annotation)
        }
        let line = ProofreadLine(at: CGPoint(x: end.midX, y: end.midY), on: last.page, places: SelectionPlaces())
        proofreadingEntry = ProofreadingEntry(mark: InsertionMark(text: "", turn: line.turn, replacement: name),
                                              bounds: line.markBounds(atEndOf: end), page: last.page, struckText: struckText)
    }

    /// Puts what the sheet was open for on the page with the text typed, as one undo step, and closes
    /// the sheet. Insert Text stays picked and Select Text too, as mistakes are marked in a row.
    func finishProofreading(_ text: String) {
        guard let entry = proofreadingEntry, !text.isEmpty else { return }
        proofreadingEntry = nil
        var mark = entry.mark
        mark.text = text
        guard let (annotation, holder) = mark.stamp(bounds: entry.bounds, color: proofreadingColor) else {
            editFailure = String(localized: "The proofreading mark could not be added to the page.")
            return
        }
        document.keepAlive(holder)
        let placed = PlacedAnnotation(annotation: annotation, page: entry.page)
        if apply(.add(entry.struckText + [placed]), actionName: String(localized: String.LocalizationValue(entry.name))) {
            selectPlaced(placed)
        }
        if mark.replacement != nil { pdfView?.clearSelection() }
    }

    /// Gives a mark, and the text struck out with it, another color as one undo step. PDFKit drops
    /// the look of a mark whose color is set, so all are made anew.
    func setColor(_ color: PlatformColor, of mark: InsertionMark, _ annotation: PDFAnnotation) {
        guard let page = annotation.page,
              let made = mark.stamp(bounds: annotation.bounds, color: color),
              let change = replacement(of: annotation, by: made, bounds: annotation.bounds) else { return }
        let struckText = InsertionMark.struckText(of: annotation).map { old in
            let new = Self.markup(.replaceText, covering: old.bounds, turn: mark.turn, color: color)
            if let name = mark.replacement { InsertionMark.setReplacement(name, ofStruck: new) }
            new.contents = old.contents
            new.userName = old.userName
            new.layerName = old.layerName
            return (old: PlacedAnnotation(annotation: old, page: page), new: PlacedAnnotation(annotation: new, page: page))
        }
        apply(.swap(struckText + [change]), actionName: String(localized: "Change Color"))
    }
}

/// Asks for the text to insert, or to put in the place of the selected text.
struct ProofreadingSheet: View {
    let model: ViewerModel
    let entry: ProofreadingEntry
    @State private var text = ""

    var body: some View {
        let title = LocalizedStringKey(entry.name)
        SheetFrame(title, confirm: "Place on Page", minimumSize: CGSize(width: 360, height: 180),
                   isConfirmDisabled: text.isEmpty) {
            model.finishProofreading(text)
        } content: {
            CommentTextEditor(title: title, text: $text)
        }
    }
}

/// The insertion mark under the finger or pointer, between the characters it will point at, or the
/// one whose text is being typed.
struct InsertionPreview: View {
    let model: ViewerModel
    /// Where the finger or pointer is, in the page view's coordinates; nil when it is lifted.
    let location: CGPoint?
    /// Kept through a drag, as reading the places from a copy of the page takes a while.
    @State private var places = SelectionPlaces()

    var body: some View {
        if let entry = model.proofreadingEntry {
            DrawingPreview(model: model, drawing: entry.mark, area: entry.bounds, page: entry.page, color: model.proofreadingColor)
        } else if let location, let (page, point) = model.pagePoint(fromView: location) {
            let (mark, bounds) = model.newInsertion(on: page, at: point, places: places)
            DrawingPreview(model: model, drawing: mark, area: bounds, page: page, color: model.proofreadingColor)
        }
    }
}
