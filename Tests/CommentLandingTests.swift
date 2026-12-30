import PDFKit
import XCTest
@testable import KaruwazaPDF

/// Going to a comment from the comment list (C22).
@MainActor
final class CommentLandingTests: XCTestCase {
    /// A comment in the middle or at the bottom of a page lands a quarter of the view below its
    /// top edge, as a search match does, in Fit Width, Actual Size and Two Pages. It used to land
    /// with its top at the very top of the view, where the top points of a note's icon were cut
    /// off. A comment at the top of a page lands with the page's top at the top of the view:
    /// PDFKit on macOS does not scroll above a page. Either way it lies wholly inside the view,
    /// and its page becomes the current one.
    ///
    /// PDFKit rounds where it scrolls to the screen's pixels, which leaves a page up to about two
    /// pixels off, so that is what the places may differ by: 1 point on a 2x screen, 2 on a 1x one.
    func testCommentLandsBelowTheTopOfTheView() throws {
        let a4 = CGRect(x: 0, y: 0, width: 595, height: 842)
        let layouts: [(name: String, mode: PDFDisplayMode, fitsWidth: Bool)] = [
            ("Fit Width", .singlePageContinuous, true),
            ("Actual Size", .singlePageContinuous, false),
            ("Two Pages", .twoUpContinuous, true),
        ]
        // The note of Long.pdf near the bottom of page 6, one in the middle, one at the top.
        let places: [(name: String, minY: CGFloat, isAtPageTop: Bool)] = [
            ("bottom", 60, false), ("middle", 400, false), ("top", 818, true),
        ]
        for layout in layouts {
            for place in places {
                let name = "\(layout.name), \(place.name) of page 6"
                let document = Fixtures.document(pages: Array(repeating: { _ in }, count: 12), mediaBox: a4)
                let page = try XCTUnwrap(document.page(at: 5))
                let note = PDFAnnotation(bounds: CGRect(x: 480, y: place.minY, width: 24, height: 24),
                                         forType: .text, withProperties: nil)
                page.addAnnotation(note)
                let (model, _) = Fixtures.model(for: document)
                let view = PDFView(frame: CGRect(x: 0, y: 0, width: 800, height: 600))
                view.displayMode = layout.mode
                if layout.fitsWidth { view.autoScales = true } else { view.scaleFactor = 1 }
                view.document = document
                view.layoutDocumentView()
                model.attach(view)
                let twoPixels = 2 / view.convertToBacking(CGSize(width: 1, height: 1)).height

                model.go(to: CommentItem(annotation: note, pageIndex: 5))

                let noteRect = try XCTUnwrap(model.viewRect(of: note.bounds, on: page), name)
                let pageRect = try XCTUnwrap(model.viewRect(of: a4, on: page), name)
                if place.isAtPageTop {
                    XCTAssertEqual(pageRect.minY, 0, accuracy: twoPixels, "\(name): the page's top is at the top of the view")
                } else {
                    XCTAssertEqual(noteRect.minY, view.bounds.height / 4, accuracy: twoPixels,
                                   "\(name): the note is a quarter of the view below its top edge")
                }
                XCTAssertGreaterThanOrEqual(noteRect.minY, -twoPixels, "\(name): the note's top is in view")
                XCTAssertLessThanOrEqual(noteRect.maxY, view.bounds.height, "\(name): the note's bottom is in view")
                XCTAssertEqual(model.currentPageIndex, 5, "\(name): the note's page is the current one")
            }
        }
    }
}
