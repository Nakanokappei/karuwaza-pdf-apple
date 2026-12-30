import PDFKit
import SwiftUI

// The film sticky note: a strip to lay over a line of text without hiding it. The end at the page's
// edge is a colored tab for a few words, the rest a clear film the page is read through. It is one
// annotation, drawn and changed like the other sticky notes (StickyNote.swift).

/// A film sticky note on a page, with all it takes to draw it again in another color or wording.
struct FilmStickyNote: PlainStickyNote, Equatable {
    /// The size as the page is shown, in points: 44 × 10 mm.
    static let size = CGSize(widthMm: 44, heightMm: 10)
    /// How much of the length the tab takes; the film has the rest.
    static let tabShare: CGFloat = 1 / 3

    static let markerKey = PDFAnnotationKey(rawValue: "/KaruwazaFilmStickyNote")
    static let tool = AnnotationTool.filmStickyNote

    var text: String
    /// The color of the tab, which the film has a trace of.
    var stickyNoteColor: StickyNoteColor
    /// The page's rotation, which the note is turned against to be upright.
    let rotation: Int

    /// Draws the note over the whole of the bounds, upright as the page is shown, with the tab at
    /// the right. The color is the note's own, whatever `color` is, as for the paper sticky note.
    func draw(in bounds: CGRect, color _: CGColor, context: CGContext) {
        let area = PageRedraw.shownBox(of: bounds, turnedBy: rotation)
        let (tab, film) = area.divided(atDistance: area.width * Self.tabShare, from: .maxXEdge)
        context.saveGState()
        context.clip(to: bounds)
        context.concatenate(PageRedraw.shownSpace(of: bounds, turnedBy: rotation))
        // Multiplied, the film tints the paper and leaves black text as black as it was; painted
        // over it thinly, it would gray the text. PDFKit keeps this when it saves, and Adobe
        // Acrobat shows it.
        context.saveGState()
        context.setBlendMode(.multiply)
        context.setFillColor(stickyNoteColor.cgColor(brightness: 1, opacity: 0.25))
        context.fill(film)
        context.restoreGState()
        context.setFillColor(stickyNoteColor.cgColor(brightness: 1))
        context.fill(tab)
        StickyNoteText.draw(text, in: tab.insetBy(dx: 3, dy: 2), isCentered: true, context: context)
        // The thin edge shows where the film is, also on a page of its own color.
        context.setStrokeColor(stickyNoteColor.cgColor(brightness: 0.55))
        context.setLineWidth(0.5)
        context.stroke(area.insetBy(dx: 0.25, dy: 0.25))
        context.restoreGState()
    }
}

extension ViewerModel {
    /// Where a new film sticky note goes when the page is pressed at a point (page space): at the
    /// right edge, over the line pressed. That is the edge of the page itself, also while the margins
    /// are hidden; the page is then shown that far (`showAnnotationsInHiddenMargins`). It keeps to its
    /// line even over another note there, as beside the line it would mark the wrong one.
    func filmStickyNoteArea(on page: PDFPage, beside point: CGPoint) -> CGRect {
        Self.placeAtRightEdge(ofShownSize: FilmStickyNote.size, in: page.bounds(for: .cropBox), rotation: page.rotation,
                              beside: Self.point(point, keptInside: page.shownArea))
    }
}
