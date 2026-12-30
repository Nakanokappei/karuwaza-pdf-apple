import PDFKit
import SwiftUI

// The ruler: a strip above the pages and one at their left, in the unit chosen in Settings. Each
// counts from the paper's top left corner as the page is shown, also while Hide Margins hides that
// corner. The strips lie beside the pages, not over them, so nothing on a page is covered.

/// Which marks a ruler has at a zoom: how far apart the numbers are and what is between them.
struct RulerScale: Equatable {
    /// What a mark is, which decides how long it is drawn.
    enum Mark { case number, half, small }

    /// The distance between two numbers, in the ruler's unit.
    let numberStep: Int
    /// How many parts the marks divide that distance into.
    let divisions: Int

    /// Numbers closer than this, in screen points, would run into each other.
    private static let closestNumbers: CGFloat = 26
    /// Marks closer than this would look like a gray band.
    private static let closestMarks: CGFloat = 2.5

    /// - Parameter unitLength: how long one of the unit is on the screen, in points.
    init(unit: LengthUnit, unitLength: CGFloat) {
        // Numbers for less than 5 mm would only be clutter.
        let steps = [1, 10, 100, 1000, 10_000].flatMap { [$0, $0 * 2, $0 * 5] }.drop { unit == .millimeters && $0 < 5 }
        numberStep = steps.first { CGFloat($0) * unitLength >= Self.closestNumbers } ?? 50_000
        let length = CGFloat(numberStep) * unitLength
        // An inch is halved again and again; everything else is divided in tenths, or into what
        // the step itself is made of. The marks are as fine as the zoom has room for.
        let candidates: [Int] = switch numberStep.description.first {
        case _ where unit == .inches && numberStep <= 2: [16, 8, 4, 2]
        case "2": [20, 4, 2]
        case "5": [10, 5]
        default: [10, 2]
        }
        divisions = candidates.first { length / CGFloat($0) >= Self.closestMarks } ?? 1
    }

    /// The mark at a place, counted in divisions from the zero.
    func mark(at index: Int) -> Mark {
        if index % divisions == 0 { return .number }
        return divisions % 2 == 0 && index % (divisions / 2) == 0 ? .half : .small
    }
}

/// The page view with the ruler above it and at its left. The page view stays the same view with
/// and without them: a new one would lose the place and the zoom.
struct RulerFrame<Pages: View>: View {
    let model: ViewerModel
    let isShown: Bool
    @ViewBuilder let pages: Pages
    @AppStorage(LengthUnit.key) private var unit = LengthUnit.usual

    /// How wide each strip is.
    static var thickness: CGFloat { 20 }

    var body: some View {
        VStack(spacing: 0) {
            if isShown {
                HStack(spacing: 0) {
                    // Where the strips meet, the unit.
                    Text(verbatim: unit.symbol)
                        .font(.system(size: 9))
                        .foregroundStyle(.secondary)
                        .frame(width: Self.thickness, height: Self.thickness)
                    RulerStrip(model: model, unit: unit, axis: .horizontal)
                        .frame(height: Self.thickness)
                }
                .rulerAccessibility(unit: unit)
                .background(.bar)
            }
            HStack(spacing: 0) {
                if isShown {
                    RulerStrip(model: model, unit: unit, axis: .vertical)
                        .frame(width: Self.thickness)
                        .background(.bar)
                        // As far down as the pages, which reach under the bars.
                        .ignoresSafeArea(edges: .bottom)
                        .accessibilityHidden(true)
                }
                pages
            }
        }
    }
}

private extension View {
    /// Marks and numbers say nothing one by one: VoiceOver reads the ruler and its unit.
    func rulerAccessibility(unit: LengthUnit) -> some View {
        accessibilityElement(children: .ignore)
            .accessibilityLabel(Text("Ruler"))
            .accessibilityValue(Text(unit.title))
    }
}

/// One strip of the ruler, along the pages in view.
private struct RulerStrip: View {
    let model: ViewerModel
    let unit: LengthUnit
    let axis: Axis

    var body: some View {
        // Scrolling, zooming and page edits move the pages under the view; read their places again.
        let _ = model.revision
        let _ = model.scrollPosition
        let spans = model.rulerSpans(along: axis)
        Canvas { context, size in
            for span in spans { draw(span, in: context, size: size) }
            // The edge toward the pages.
            let edge = axis == .horizontal ? CGRect(x: 0, y: size.height - 0.5, width: size.width, height: 0.5)
                : CGRect(x: size.width - 0.5, y: 0, width: 0.5, height: size.height)
            context.fill(Path(edge), with: .style(.separator))
        }
        .clipped()
    }

    /// Draws the ruler of one page: a pale ground as long as the paper, with its marks and numbers.
    private func draw(_ span: RulerSpan, in context: GraphicsContext, size: CGSize) {
        let length = axis == .horizontal ? size.width : size.height
        let thickness = axis == .horizontal ? size.height : size.width
        let unitLength = unit.points * span.zoom
        guard unitLength.isFinite, unitLength > 0 else { return }
        /// A rectangle from its place along the strip and its reach in from the pages' side.
        func rect(at place: CGFloat, width: CGFloat, reach: CGFloat) -> CGRect {
            axis == .horizontal ? CGRect(x: place, y: thickness - reach, width: width, height: reach)
                : CGRect(x: thickness - reach, y: place, width: reach, height: width)
        }
        context.fill(Path(rect(at: span.start, width: span.end - span.start, reach: thickness)),
                     with: .color(.primary.opacity(0.08)))

        let scale = RulerScale(unit: unit, unitLength: unitLength)
        let markLength = CGFloat(scale.numberStep) * unitLength / CGFloat(scale.divisions)
        // Only what is in view: far zoomed in, a page has many more marks than the strip shows.
        // One number more at the start, whose digits may still reach into view.
        let first = max(Int(((max(span.start, 0) - span.start) / markLength).rounded(.down)) - scale.divisions, 0)
        let last = Int(((min(span.end, length) - span.start) / markLength + 0.01).rounded(.down))
        guard first <= last else { return }
        for index in first...last {
            let place = span.start + CGFloat(index) * markLength
            let mark = scale.mark(at: index)
            let reach = switch mark {
            case .number: thickness
            case .half: thickness * 0.4
            case .small: thickness * 0.22
            }
            context.fill(Path(rect(at: place - 0.25, width: 0.5, reach: reach)), with: .color(.primary.opacity(0.6)))
            guard mark == .number else { continue }
            draw("\(index / scale.divisions * scale.numberStep)", at: place, in: context)
        }
    }

    /// Writes a number right after its mark; along the vertical strip it is turned to read upward.
    private func draw(_ number: String, at place: CGFloat, in context: GraphicsContext) {
        let text = Text(verbatim: number).font(.system(size: 9)).foregroundStyle(.secondary)
        guard axis == .vertical else {
            return context.draw(text, at: CGPoint(x: place + 2, y: 1), anchor: .topLeading)
        }
        var turned = context
        turned.translateBy(x: 1, y: place + 2)
        turned.rotate(by: .degrees(-90))
        turned.draw(text, at: .zero, anchor: .topTrailing)
    }
}

/// Where a page's paper lies along a strip of the ruler, in the page view's points.
struct RulerSpan: Equatable {
    let start: CGFloat
    let end: CGFloat
    /// How many screen points a point of the page takes.
    let zoom: CGFloat
}

extension ViewerModel {
    /// Where the ruler is kept shown or not, for the whole app.
    static let showsRulerKey = "showsRuler"

    /// The pages a strip of the ruler measures. The current page comes first; another page in view
    /// has its own ruler where that does not run over one already there: the pages below on the
    /// vertical strip, the other page of a spread on the horizontal one.
    func rulerSpans(along axis: Axis) -> [RulerSpan] {
        let indices = pageIndicesInView
        let others = indices.filter { $0 != currentPageIndex }
        let current = indices.contains(currentPageIndex) ? [currentPageIndex] : []
        return (current + others).reduce(into: []) { spans, index in
            guard let span = rulerSpan(ofPageAt: index, along: axis) else { return }
            // Neighbors may touch by a rounded point.
            if spans.allSatisfy({ span.start > $0.end - 1 || span.end < $0.start + 1 }) { spans.append(span) }
        }
    }

    /// The whole paper of a page, its crop box, also where Hide Margins shows less of it.
    private func rulerSpan(ofPageAt index: Int, along axis: Axis) -> RulerSpan? {
        guard let page = document.page(at: index),
              let frame = viewRect(of: page.bounds(for: .cropBox), on: page) else { return nil }
        let size = PageRedraw.shownSize(of: page)
        return axis == .horizontal ? RulerSpan(start: frame.minX, end: frame.maxX, zoom: frame.width / size.width)
            : RulerSpan(start: frame.minY, end: frame.maxY, zoom: frame.height / size.height)
    }
}
