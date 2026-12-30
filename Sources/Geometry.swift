import CoreGraphics
import PDFKit

// The calculations with places, sizes and turns that several features share, so that each of them is
// written once. How a page's own space relates to the page as it is shown is in PageRedraw.swift.

extension CGRect {
    /// The rectangle between two opposite corners, whichever way a drag went from one to the other.
    init(from corner: CGPoint, to opposite: CGPoint) {
        self.init(x: min(corner.x, opposite.x), y: min(corner.y, opposite.y),
                  width: abs(opposite.x - corner.x), height: abs(opposite.y - corner.y))
    }

    /// The least upright rectangle that holds all the points; `.null` when there are none.
    init(holding points: [CGPoint]) {
        guard let first = points.first else {
            self = .null
            return
        }
        let (lowest, highest) = points.reduce((first, first)) { ends, point in
            (CGPoint(x: min(ends.0.x, point.x), y: min(ends.0.y, point.y)),
             CGPoint(x: max(ends.1.x, point.x), y: max(ends.1.y, point.y)))
        }
        self.init(from: lowest, to: highest)
    }
}

extension CGSize {
    /// A size given in millimeters, as things on paper are measured, in points of 1/72 inch.
    init(widthMm: CGFloat, heightMm: CGFloat) {
        let pointsPerMm = LengthUnit.millimeters.points
        self.init(width: widthMm * pointsPerMm, height: heightMm * pointsPerMm)
    }
}

extension Int {
    /// The same turn in degrees from 0 up to, not including, 360. A page's rotation read from a file
    /// may be negative or more than a full turn.
    var withinFullTurn: Int { (self % 360 + 360) % 360 }
}

extension CGVector {
    /// How far text whose characters follow one another this way is turned from left to right,
    /// counterclockwise in quarter turns: 0, 90, 180 or 270 degrees.
    var turnOfText: Int {
        abs(dx) >= abs(dy) ? (dx >= 0 ? 0 : 180) : (dy > 0 ? 90 : 270)
    }
}
