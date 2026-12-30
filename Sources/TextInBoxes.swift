import CoreText
import PDFKit
import SwiftUI

// Fit Text in Boxes: for a form that gives each character a box. The area dragged over is divided
// evenly into the number of boxes typed, and each character goes in the middle of its own.

/// Text filled in one character to a box, with all it takes to draw it again.
struct TextInBoxes: FillInText, Equatable {
    /// The end of the row the boxes are filled from. An amount goes to the right, with the empty
    /// boxes on its left.
    enum Alignment: String, CaseIterable, Identifiable {
        case left = "Align Left"
        case right = "Align Right"

        var id: Self { self }
        var title: LocalizedStringKey { LocalizedStringKey(rawValue) }
        /// The word kept in the file. Not the sheet's, which may change.
        fileprivate var fileName: String { self == .left ? "left" : "right" }
    }

    /// Its value is the page's rotation when the text was placed, the number of boxes, the
    /// alignment, whether hyphens are left out, and the text as typed, such as
    /// "90 7 left withoutHyphens 123-4567".
    static let markerKey = PDFAnnotationKey(rawValue: "/KaruwazaTextInBoxes")
    static let tool = AnnotationTool.textInBoxes

    let text: String
    let boxCount: Int
    let alignment: Alignment
    /// Whether the hyphens of a number are left out; `text` keeps them, for typing it again.
    let leavesOutHyphens: Bool
    let rotation: Int
    /// What goes in the boxes, one each; a space leaves its box empty.
    let characters: [Character]

    /// Nil when there is nothing to see, no box, or more characters than boxes: cut off, an answer
    /// would be wrong without anyone noticing, and past the last box it would cover the form.
    init?(_ typed: String, boxCount: Int, alignment: Alignment, leavesOutHyphens: Bool, rotation: Int) {
        let text = Self.trimmed(typed)
        let characters = Self.characters(in: text, leavingOutHyphens: leavesOutHyphens)
        guard !characters.allSatisfy(\.isWhitespace), characters.count <= boxCount else { return nil }
        self.text = text
        self.boxCount = boxCount
        self.alignment = alignment
        self.leavesOutHyphens = leavesOutHyphens
        self.rotation = rotation
        self.characters = characters
    }

    init?(of annotation: PDFAnnotation) {
        guard let words = Self.markerValue(of: annotation)?
                  .split(separator: " ", maxSplits: 4, omittingEmptySubsequences: false).map(String.init),
              words.count == 5, let rotation = Int(words[0]), let boxCount = Int(words[1]),
              let alignment = Alignment.allCases.first(where: { $0.fileName == words[2] }) else { return nil }
        self.init(words[4], boxCount: boxCount, alignment: alignment, leavesOutHyphens: words[3] == "withoutHyphens",
                  rotation: rotation)
    }

    var markerValue: String {
        "\(rotation) \(boxCount) \(alignment.fileName) \(leavesOutHyphens ? "withoutHyphens" : "withHyphens") \(text)"
    }

    // MARK: - What is typed

    /// The number of boxes typed, also in full-width digits; nil when it is not a number of boxes.
    static func boxCount(typed: String) -> Int? {
        let halfWidth = typed.applyingTransform(.fullwidthToHalfwidth, reverse: false) ?? typed
        return Int(halfWidth.trimmingCharacters(in: .whitespaces)).flatMap { $0 > 0 ? $0 : nil }
    }

    /// The characters that go in the boxes: letters as they are seen, so that one with a voicing
    /// mark or in a variant form of its own takes one box.
    static func characters(in typed: String, leavingOutHyphens: Bool) -> [Character] {
        let characters = Array(trimmed(typed))
        guard leavingOutHyphens else { return characters }
        // Only text that is a number all through, with each hyphen between digits, loses them. So
        // the long vowel mark of a word, the minus of an amount and an address keep theirs.
        let parts = characters.split(omittingEmptySubsequences: false, whereSeparator: hyphens.contains)
        let isNumber = parts.allSatisfy { !$0.isEmpty && $0.allSatisfy(digits.contains) }
        return isNumber ? Array(parts.joined()) : characters
    }

    private static let digits = Set("0123456789０１２３４５６７８９")
    /// The hyphens, dashes and minus signs that keyboards and input methods give. The long vowel
    /// marks are among them, as the hyphen key gives one in Japanese input; between digits it
    /// cannot be a vowel.
    private static let hyphens = Set("-\u{2010}\u{2011}\u{2012}\u{2013}\u{2014}\u{2015}\u{2212}\u{FE63}\u{FF0D}\u{30FC}\u{FF70}")

    /// Pasted lines become one, and the plain spaces around the text go. A full-width space is an
    /// empty box the person asked for, also at the ends.
    private static func trimmed(_ typed: String) -> String {
        typed.components(separatedBy: .newlines).filter { !$0.isEmpty }.joined(separator: " ")
            .trimmingCharacters(in: CharacterSet(charactersIn: " \t"))
    }

    // MARK: - Drawing

    /// How much of a box the text takes at most, so that it stays clear of the printed lines.
    private static let heightShare: CGFloat = 0.72
    private static let widthShare: CGFloat = 0.9

    /// A character laid out, with the box it goes in, counted from the left.
    private func lines(color: CGColor = CGColor(gray: 0, alpha: 1)) -> [(box: Int, line: FillInTextLine)] {
        let first = alignment == .left ? 0 : boxCount - characters.count
        return characters.enumerated().filter { !$1.isWhitespace }
            .map { (first + $0, FillInTextLine(String($1), color: color)) }
    }

    /// The one size all characters get, as a share of the layout size, in boxes of the size: the
    /// largest at which neither the tallest nor the widest takes more than its share.
    private static func scale(of lines: [FillInTextLine], toFit box: CGSize) -> CGFloat {
        let height = lines.reduce(CGRect.null) { $0.union($1.box) }.height
        // A character is centered by its own width, so ink past one side needs that room on both.
        let width = lines.map { 2 * max($0.box.maxX - $0.fontBox.midX, $0.fontBox.midX - $0.box.minX) }.max() ?? 0
        guard width > 0, height > 0 else { return 0 }
        return min(box.width * widthShare / width, box.height * heightShare / height)
    }

    private func boxSize(in size: CGSize) -> CGSize {
        CGSize(width: size.width / CGFloat(boxCount), height: size.height)
    }

    /// The font size, in points, the text gets in an area of the size as shown.
    func fontSize(fitting size: CGSize) -> CGFloat {
        FillInTextLine.fontSize * Self.scale(of: lines().map(\.line), toFit: boxSize(in: size))
    }

    /// Draws each character upright as the page is shown, in the middle of its box, all of them
    /// on one baseline.
    func draw(in bounds: CGRect, color: CGColor, context: CGContext) {
        let shown = PageRedraw.shownSize(of: bounds.size, turnedBy: rotation)
        let lines = lines(color: color)
        let box = boxSize(in: shown)
        let scale = Self.scale(of: lines.map(\.line), toFit: box)
        guard scale > 0 else { return }
        let middle = lines.reduce(CGRect.null) { $0.union($1.line.box) }.midY
        context.saveGState()
        context.concatenate(PageRedraw.shownSpace(of: bounds, turnedBy: rotation))
        context.scaleBy(x: scale, y: scale)
        context.textMatrix = .identity
        for (index, line) in lines {
            context.textPosition = CGPoint(x: (CGFloat(index) + 0.5) * box.width / scale - line.fontBox.midX,
                                           y: box.height / 2 / scale - middle)
            CTLineDraw(line.line, context)
        }
        context.restoreGState()
    }
}
