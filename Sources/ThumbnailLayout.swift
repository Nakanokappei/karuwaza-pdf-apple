import SwiftUI

/// How the thumbnails are laid out for the size chosen with the slider and the sidebar's width:
/// one column, or as many as fit side by side. Pages run left to right, then down.
@MainActor
struct ThumbnailLayout: Equatable {
    /// The page widths the slider goes through, in points, and the one it starts at.
    nonisolated static let widthRange: ClosedRange<Double> = 60...300
    nonisolated static let defaultWidth = 120.0
    /// The one it starts at in Organizing. On an iPhone two columns must fit.
    nonisolated static let defaultPageGridWidth: Double = {
        #if os(iOS)
        120
        #else
        160
        #endif
    }()
    /// The room left and right of a single column.
    private static let margin: CGFloat = 8

    let columnCount: Int
    /// The room for a page's picture, 3 to 4 as most pages nearly are.
    let pageWidth: CGFloat
    /// The width of one column: in several, the gap to the left of the page, its circle and its picture.
    let columnWidth: CGFloat

    var pageHeight: CGFloat { (pageWidth * 4 / 3).rounded() }
    var hasSeveralColumns: Bool { columnCount > 1 }
    /// The free width right of a page's picture; side by side the next page follows.
    var roomBesidePage: CGFloat {
        hasSeveralColumns ? 0 : max(0, (columnWidth - PageCircle.width - pageWidth) / 2)
    }

    /// - Parameter keepsPagesApart: whether a document of one page still gets two columns where they
    ///   fit, for a place much wider than a page, which a single column would take all of.
    init(chosenWidth: CGFloat, availableWidth: CGFloat, pageCount: Int, keepsPagesApart: Bool = false) {
        let gap = InsertionGap.thickness
        let column = gap + PageCircle.width + chosenWidth
        // The last column has a gap on its right as well. Few pages take no more columns than that.
        let fitting = min(Int((availableWidth - gap) / column), keepsPagesApart ? max(pageCount, 2) : pageCount)
        if fitting > 1 {
            columnCount = fitting
            pageWidth = chosenWidth
            columnWidth = column
        } else {
            // One column takes the whole width, and its pages no more than that.
            columnCount = 1
            columnWidth = max(availableWidth, 0)
            pageWidth = max(min(chosenWidth, availableWidth - PageCircle.width - 2 * Self.margin), 1)
        }
    }

    /// The gap nearest to a place in the pages laid out `height` tall, where dragged pages would
    /// land: the index of the page after it.
    func gap(at place: CGPoint, height: CGFloat, pageCount: Int) -> Int {
        let rowCount = (pageCount + columnCount - 1) / columnCount
        guard rowCount > 0, height > 0 else { return 0 }
        let row = place.y / (height / CGFloat(rowCount))
        guard hasSeveralColumns else { return min(max(Int(row.rounded()), 0), pageCount) }
        let column = min(max(Int((place.x / columnWidth).rounded()), 0), columnCount)
        return min(min(max(Int(row), 0), rowCount - 1) * columnCount + column, pageCount)
    }
}
