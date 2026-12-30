import PDFKit
import SwiftUI

// The paper sticky note: a sheet of colored paper in a real size, with its text readable on the
// page, beside the small icon of Note. It is a FreeText annotation that brings its own look, so
// that every reader shows the paper; the text is its contents, so the comment list and other apps
// have it as well. PDFKit drops that look as soon as the contents change, so another text, size or
// color draws the paper anew (`ViewerModel.redraw`).

/// A paper sticky note on a page, with all it takes to draw it again in another size, color or wording.
struct PaperStickyNote: PlainStickyNote, Equatable {
    /// The sizes to choose from, width by height as the page is shown.
    enum Size: String, CaseIterable, Identifiable {
        case mm76x76, mm76x127, mm38x51, mm75x12_5

        var id: Self { self }

        /// The name of the size, measured in the unit given. Paper sold as 76 × 76 mm is sold as
        /// 3 × 3 inches too, so inches are rounded to those sizes.
        func title(in unit: LengthUnit) -> LocalizedStringKey {
            "Paper \(unit.description(ofPoints: points.width, points.height, precision: unit == .inches ? .rough : .fine))"
        }

        var systemImage: String {
            switch self {
            case .mm76x76: "square"
            case .mm76x127, .mm38x51: "rectangle.portrait"
            case .mm75x12_5: "rectangle"
            }
        }

        /// The size on the page, in points of 1/72 inch.
        var points: CGSize {
            switch self {
            case .mm76x76: CGSize(widthMm: 76, heightMm: 76)
            case .mm76x127: CGSize(widthMm: 76, heightMm: 127)
            case .mm38x51: CGSize(widthMm: 38, heightMm: 51)
            case .mm75x12_5: CGSize(widthMm: 75, heightMm: 12.5)
            }
        }
    }

    static let markerKey = PDFAnnotationKey(rawValue: "/KaruwazaPaperStickyNote")
    static let tool = AnnotationTool.paperStickyNote
    static let canResize = true

    var text: String
    var stickyNoteColor: StickyNoteColor
    /// The page's rotation, which the paper is turned against to be upright.
    let rotation: Int

    // MARK: - Drawing

    /// Draws the paper over the whole of the bounds, upright as the page is shown, with the text
    /// from its top left. The paper has its own color, whatever `color` is: the name kept in the
    /// file gives exactly the same one after any number of saves.
    func draw(in bounds: CGRect, color _: CGColor, context: CGContext) {
        let paper = PageRedraw.shownBox(of: bounds, turnedBy: rotation)
        context.saveGState()
        context.clip(to: bounds)
        context.concatenate(PageRedraw.shownSpace(of: bounds, turnedBy: rotation))
        context.setFillColor(stickyNoteColor.cgColor(brightness: 1))
        context.fill(paper)
        // A little darker toward the top, where a real one sticks to the page. Each step covers the
        // rest up to the top, so no seam shows between them. Not a gradient: PDFKit loses a part of
        // it when it saves, and Adobe Acrobat then stops there and shows the paper without its text.
        let shadeSteps = 10
        for step in 1...shadeSteps {
            let progress = CGFloat(step) / CGFloat(shadeSteps)
            context.setFillColor(stickyNoteColor.cgColor(brightness: 1 - 0.08 * progress))
            let height = paper.height * 0.25 * (1 - (progress - 1 / CGFloat(shadeSteps)))
            context.fill(CGRect(x: 0, y: paper.maxY - height, width: paper.width, height: height))
        }
        // A tiny paper keeps most of its room for the text.
        let margin = min(7, min(paper.width, paper.height) / 6)
        StickyNoteText.draw(text, in: paper.insetBy(dx: margin, dy: margin), context: context)
        context.restoreGState()
    }
}

extension ViewerModel {
    /// Where a new paper goes when the page is pressed at a point (page space): around it, in the
    /// chosen size, and wholly on the page.
    func paperStickyNoteArea(on page: PDFPage, around point: CGPoint) -> CGRect {
        area(ofShownSize: paperStickyNoteSize.points, on: page, around: point)
    }
}

/// The sizes of paper in the Sticky Notes category; choosing one picks the tool as well.
struct PaperStickyNoteToggles: View {
    let model: ViewerModel
    /// Runs after a press, also on the size already picked.
    var afterPress: @MainActor () -> Void = {}

    var body: some View {
        // Outside the main actor, as in `AnnotationCategoryItems`, which lists these.
        ForEach(PaperStickyNote.Size.allCases) { @Sendable [model, afterPress] size in
            PaperStickyNoteToggle(model: model, size: size, afterPress: afterPress)
        }
    }
}

/// One size of paper.
private struct PaperStickyNoteToggle: View {
    let model: ViewerModel
    let size: PaperStickyNote.Size
    let afterPress: @MainActor () -> Void
    @AppStorage(LengthUnit.key) private var lengthUnit = LengthUnit.usual

    /// Outside the main actor, as the list can be made on SwiftUI's rendering thread.
    nonisolated init(model: ViewerModel, size: PaperStickyNote.Size, afterPress: @escaping @MainActor () -> Void) {
        self.model = model
        self.size = size
        self.afterPress = afterPress
    }

    var body: some View {
        Toggle(isOn: Binding(get: { model.annotationTool == .paperStickyNote && model.paperStickyNoteSize == size },
                             set: { isOn in
            if isOn {
                model.paperStickyNoteSize = size
                model.annotationTool = .paperStickyNote
            }
            afterPress()
        })) {
            Label(size.title(in: lengthUnit), systemImage: size.systemImage)
        }
    }
}
