import PDFKit
import XCTest
@testable import KaruwazaPDF

/// Next Page in Two Pages, and where a match lands sideways when zoomed in (check round C4, C14).
@MainActor
final class PageNavigationTests: XCTestCase {
    private let a4 = CGRect(x: 0, y: 0, width: 595, height: 842)

    /// A model attached to a page view of the given size and layout, as a window has.
    private func attachedModel(pageCount: Int, mode: PDFDisplayMode, scale: CGFloat? = nil,
                               rotation: Int = 0) -> (ViewerModel, PDFView, PDFDocument) {
        let document = Fixtures.document(pages: Array(repeating: { _ in }, count: pageCount), mediaBox: a4)
        for index in 0..<pageCount { document.page(at: index)?.rotation = rotation }
        let (model, _) = Fixtures.model(for: document)
        let view = PDFView(frame: CGRect(x: 0, y: 0, width: 800, height: 600))
        view.displayMode = mode
        if let scale { view.scaleFactor = scale } else { view.autoScales = true }
        view.document = document
        view.layoutDocumentView()
        model.attach(view)
        return (model, view, document)
    }

    /// In the last spread of Two Pages, Next Page has nowhere to go and is not offered, whether
    /// its left or its right page is the current one, or a last page stands alone. It used to
    /// stay enabled on the left page and do nothing (C4). Earlier spreads still offer it.
    func testNextPageIsNotOfferedInTheLastSpread() {
        for (pageCount, layout) in [(12, PageLayout.twoPages), (11, .twoPages)] {
            let (model, _, _) = attachedModel(pageCount: pageCount, mode: .twoUpContinuous)
            model.pageLayout = layout
            for index in 0..<pageCount {
                model.goToPage(index: index)
                let lastRowStart = (pageCount - 1) / 2 * 2
                XCTAssertEqual(model.canGoToNextPage, index < lastRowStart,
                               "\(pageCount) pages, page \(index + 1)")
            }
        }
    }

    /// With one page per row, Next Page is offered up to the last page, as before.
    func testNextPageIsOfferedUpToTheLastPageInSinglePage() {
        let (model, _, _) = attachedModel(pageCount: 5, mode: .singlePageContinuous)
        for index in 0..<5 {
            model.goToPage(index: index)
            XCTAssertEqual(model.canGoToNextPage, index < 4, "page \(index + 1)")
        }
    }

    /// Zoomed in until a page is wider than the view, a match lands in the middle of the view
    /// sideways, or as near as the page's edge allows, and still a quarter of the view below its
    /// top edge. It used to land against the view's left edge (C14). A turned page too.
    func testMatchLandsInTheMiddleSidewaysWhenZoomedIn() throws {
        for rotation in [0, 90] {
            let (model, view, document) = attachedModel(pageCount: 3, mode: .singlePageContinuous,
                                                        scale: 3, rotation: rotation)
            let page = try XCTUnwrap(document.page(at: 1))
            // In the middle of the page as it is shown, and close to its right edge.
            let pageBox = page.bounds(for: view.displayBox)
            let shownWidth = rotation == 0 ? pageBox.width : pageBox.height
            for (name, shownX) in [("middle", shownWidth / 2), ("right", shownWidth - 40)] {
                let match = rotation == 0
                    ? CGRect(x: shownX - 20, y: 400, width: 40, height: 12)
                    : CGRect(x: 300, y: shownX - 20, width: 12, height: 40)
                model.navigate(to: page) { model.go($0, toShow: match, on: page) }
                let rect = try XCTUnwrap(model.viewRect(of: match, on: page))
                let label = "\(rotation)°, \(name)"
                XCTAssertGreaterThanOrEqual(rect.minX, -0.5, "\(label): the match's left is in view")
                XCTAssertLessThanOrEqual(rect.maxX, view.bounds.width, "\(label): the match's right is in view")
                if name == "middle" {
                    // The middle of what shows, left of the vertical scroll bar.
                    let shownWidth = try XCTUnwrap(view.documentView?.enclosingScrollView?.contentView.frame.width)
                    XCTAssertEqual(rect.midX, shownWidth / 2, accuracy: 2, "\(label): in the middle sideways")
                }
                XCTAssertEqual(rect.minY, view.bounds.height / 4, accuracy: 1,
                               "\(label): a quarter of the view below its top edge")
                XCTAssertGreaterThanOrEqual(rect.minY, -0.5, "\(label): the match's top is in view")
                XCTAssertLessThanOrEqual(rect.maxY, view.bounds.height, "\(label): the match's bottom is in view")
            }
        }
    }

    /// On a page turned by any quarter, a match lands a quarter of the view below its top edge, as
    /// on an upright page, whether the page fits the view or is zoomed in. The room above it used
    /// to be added in page space, which on a page turned 90° or 270° lies sideways and on one
    /// turned 180° lies below, so the match landed at the top of the view.
    func testMatchLandsAQuarterDownOnATurnedPage() throws {
        for rotation in [0, 90, 180, 270] {
            for (mode, scale) in [(PDFDisplayMode.singlePageContinuous, nil), (.singlePageContinuous, 3),
                                  (.twoUpContinuous, nil), (.twoUpContinuous, 3)] as [(PDFDisplayMode, CGFloat?)] {
                let (model, view, document) = attachedModel(pageCount: 12, mode: mode,
                                                            scale: scale, rotation: rotation)
                // In the middle of the pages, so neither end of the document stops the scrolling.
                let page = try XCTUnwrap(document.page(at: 4))
                // A square in the middle of the page stands in the middle however it is turned.
                let match = CGRect(x: 290, y: 415, width: 12, height: 12)
                model.navigate(to: page) { model.go($0, toShow: match, on: page) }
                let rect = try XCTUnwrap(model.viewRect(of: match, on: page))
                let pageRect = try XCTUnwrap(model.viewRect(of: page.bounds(for: view.displayBox), on: page))
                // The room above never reaches past the page's top, so on a page shown smaller
                // than that, as a turned one in two-up, the page's top is at the view's top.
                let expected = min(view.bounds.height / 4, rect.minY - pageRect.minY)
                XCTAssertEqual(rect.minY, expected, accuracy: 1,
                               "\(rotation)°, \(mode == .twoUpContinuous ? "two-up" : "single"), scale \(scale.map { "\($0)" } ?? "auto")")
            }
        }
    }

    /// Zoomed into Two Pages, going to a right page by its number shows that page, not the left
    /// page of its spread (C3). A left page still shows too.
    func testGoingToAPageShowsItWhenZoomedIntoTwoPages() throws {
        let (model, view, document) = attachedModel(pageCount: 12, mode: .twoUpContinuous, scale: 2)
        model.pageLayout = .twoPages
        for number in [6, 5, 8] {
            model.goToPage(number: number)
            let page = try XCTUnwrap(document.page(at: number - 1))
            let rect = try XCTUnwrap(model.viewRect(of: page.bounds(for: view.displayBox), on: page))
            let shown = rect.intersection(view.bounds)
            XCTAssertGreaterThan(shown.width, min(rect.width, view.bounds.width) * 0.9,
                                 "page \(number) shows across the view (\(rect))")
            XCTAssertEqual(model.currentPageIndex, number - 1, "page \(number) is current")
        }
    }

    /// Going into Focus and out of it makes the page view as large as the screen and small again.
    /// PDFKit alone went to another page then; the place read has to stay at the top of the view.
    func testPlaceReadStaysWhenPageViewChangesSize() throws {
        for layout in PageLayout.allCases {
            for zoom in [nil, 1.1] as [CGFloat?] {
                for (pageIndex, height) in [(0, 792.0), (0, 500.0), (8, 500.0)] {
                    let name = "\(layout.rawValue), zoom \(zoom.map { "\($0)" } ?? "fitted"), page \(pageIndex + 1) at \(height)"
                    let (model, view) = pageView(layout: layout, zoom: zoom)
                    let page = try XCTUnwrap(model.document.page(at: pageIndex))
                    model.scroll(view, toPutAtTop: CGPoint(x: 300, y: height), on: page)
                    let place = try XCTUnwrap(model.spotAtTop(of: view))

                    // In steps, as in the animation to full screen, and in one go; then back.
                    for size in [CGSize(width: 900, height: 600), CGSize(width: 1728, height: 1117)] {
                        view.setFrameSize(size)
                        assertPlace(place, isAtTopOf: view, name)
                    }
                    view.setFrameSize(CGSize(width: 680, height: 360))
                    assertPlace(place, isAtTopOf: view, name + ", back")
                }
            }
        }
    }

    /// A page shown whole in the large view does not scroll there, and the end of the document cannot
    /// come to the top of it. Back in the small view the place is still the one read before.
    func testPlaceReadComesBackWhereLargeViewCouldNotKeepIt() throws {
        for (isContinuous, pageIndex) in [(false, 4), (true, 11)] {
            let (model, view) = pageView(layout: .singlePage, zoom: 1.1, isContinuous: isContinuous)
            let page = try XCTUnwrap(model.document.page(at: pageIndex))
            view.go(to: page)
            model.scroll(view, toPutAtTop: CGPoint(x: 300, y: 400), on: page)
            let place = try XCTUnwrap(model.spotAtTop(of: view))
            XCTAssertEqual(place.pageIndex, pageIndex)
            view.setFrameSize(CGSize(width: 1728, height: 1117))
            view.setFrameSize(CGSize(width: 680, height: 360))
            assertPlace(place, isAtTopOf: view, "continuous \(isContinuous)")
        }
    }

    /// Someone who reads on in Focus stays at the new place on leaving it.
    func testPlaceReadOnInLargeViewIsKept() throws {
        let (model, view) = pageView(layout: .singlePage, zoom: nil)
        view.setFrameSize(CGSize(width: 1728, height: 1117))
        let page = try XCTUnwrap(model.document.page(at: 6))
        model.scroll(view, toPutAtTop: CGPoint(x: 300, y: 600), on: page)
        let place = try XCTUnwrap(model.spotAtTop(of: view))
        view.setFrameSize(CGSize(width: 680, height: 360))
        assertPlace(place, isAtTopOf: view, "read on")
    }

    /// The app's page view in a small window with twelve pages of Letter size.
    private func pageView(layout: PageLayout, zoom: CGFloat?, isContinuous: Bool = true) -> (ViewerModel, PDFView) {
        let document = Fixtures.document(pages: Array(repeating: { _ in }, count: 12),
                                         mediaBox: CGRect(x: 0, y: 0, width: 612, height: 792))
        let (model, _) = Fixtures.model(for: document)
        let view = PlaceKeepingPDFView(frame: CGRect(x: 0, y: 0, width: 680, height: 360))
        view.model = model
        model.pageLayout = layout
        model.isContinuousScrolling = isContinuous
        view.displayMode = model.displayMode
        view.autoScales = true
        view.document = document
        model.attach(view)
        if let zoom {
            view.autoScales = false
            view.scaleFactor = zoom
        }
        view.layoutDocumentView()
        return (model, view)
    }

    /// Checks that a place read is at the top of the view, give or take two points. In Two Pages the
    /// middle of the top lies between the pages, so either of them may be the nearer one.
    private func assertPlace(_ place: ReadingPlace.Spot, isAtTopOf view: PDFView, _ message: String,
                             line: UInt = #line) {
        guard let page = view.document?.page(at: place.pageIndex) else { return XCTFail(message, line: line) }
        let distance = view.convert(place.point, from: page).y - (view.isFlipped ? view.bounds.minY : view.bounds.maxY)
        XCTAssertEqual(distance, 0, accuracy: 2, message, line: line)
    }
}
