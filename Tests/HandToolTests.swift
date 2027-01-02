import PDFKit
import XCTest
@testable import KaruwazaPDF

/// The Hand Tool, which is in use until another is picked: it moves the pages and changes nothing.
@MainActor
final class HandToolTests: XCTestCase {
    private var window: NSWindow?

    override func tearDown() async throws { window = nil }

    /// A page view in a window too faint to be seen, zoomed in so that there is something to move.
    private func makeView(_ model: ViewerModel) -> PlaceKeepingPDFView {
        let view = PlaceKeepingPDFView(frame: CGRect(x: 0, y: 0, width: 400, height: 400))
        let window = NSWindow(contentRect: CGRect(x: 300, y: 200, width: 400, height: 400), styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.alphaValue = 0.01
        window.contentView = view
        window.orderFront(nil)
        // Posted events get their place from where the window is, which is settled only after a moment.
        RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.2))
        self.window = window
        view.model = model
        view.displayMode = .singlePageContinuous
        view.document = model.document
        view.scaleFactor = 2
        view.layoutDocumentView()
        model.attach(view)
        // In the middle of the first page, so that there is room to move on every side.
        if let page = model.document.page(at: 0) {
            let center = view.convert(CGPoint(x: page.bounds(for: .cropBox).midX, y: page.bounds(for: .cropBox).midY), from: page)
            if let pages = view.documentView?.enclosingScrollView?.contentView {
                let inPages = pages.convert(center, from: view)
                pages.scroll(to: CGPoint(x: inPages.x - pages.bounds.width / 2, y: inPages.y - pages.bounds.height / 2))
            }
        }
        return view
    }

    private func event(_ type: NSEvent.EventType, _ point: CGPoint, clicks: Int = 1) throws -> NSEvent {
        try XCTUnwrap(NSEvent.mouseEvent(with: type, location: point, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                                         windowNumber: XCTUnwrap(window).windowNumber, context: nil, eventNumber: 0,
                                         clickCount: clicks, pressure: 1))
    }

    /// Presses at the first point, goes through the others and lets go at the last.
    private func drag(_ points: [CGPoint], in view: PDFView, clicks: Int = 1) throws {
        for point in points.dropFirst() { NSApp.postEvent(try event(.leftMouseDragged, point, clicks: clicks), atStart: false) }
        NSApp.postEvent(try event(.leftMouseUp, try XCTUnwrap(points.last), clicks: clicks), atStart: false)
        view.mouseDown(with: try event(.leftMouseDown, points[0], clicks: clicks))
    }

    private func twoPages() -> PDFDocument {
        Fixtures.document(pages: [{ Fixtures.drawText("First", in: $0) }, { Fixtures.drawText("Second", in: $0) }])
    }

    func testItIsInUseAtFirstAndAfterAnotherToolEnds() {
        let (model, _) = Fixtures.model(for: twoPages())
        XCTAssertEqual(model.annotationTool, .hand)
        model.annotationTool = .rectangle
        model.endAnnotationTool()
        XCTAssertEqual(model.annotationTool, .hand)
    }

    /// The place held stays under the pointer, and nothing is selected on the way.
    func testADragMovesThePages() throws {
        let (model, _) = Fixtures.model(for: twoPages())
        let view = makeView(model)
        let pages = try XCTUnwrap(view.documentView?.enclosingScrollView?.contentView)
        let start = CGPoint(x: 200, y: 150), end = CGPoint(x: 170, y: 260)
        let held = pages.convert(start, from: nil)
        try drag([start, CGPoint(x: 190, y: 200), end], in: view)
        let under = pages.convert(end, from: nil)
        XCTAssertEqual(under.y, held.y, accuracy: 1)
        XCTAssertEqual(under.x, held.x, accuracy: 1)
        XCTAssertNil(view.currentSelection?.string)
    }

    /// An annotation under the pointer is neither selected by a click nor moved by a drag, as it is with Select Text.
    func testAnnotationsAreLeftAlone() throws {
        let (model, undoManager) = Fixtures.model(for: twoPages())
        let view = makeView(model)
        let page = try XCTUnwrap(model.document.page(at: 0))
        let middle = view.convert(CGPoint(x: 200, y: 200), from: nil)
        let onPage = view.convert(middle, to: page)
        let bounds = CGRect(x: onPage.x - 30, y: onPage.y - 30, width: 60, height: 60)
        let square = PDFAnnotation(bounds: bounds, forType: .square, withProperties: nil)
        page.addAnnotation(square)
        let inView = CGPoint(x: middle.x, y: view.isFlipped ? middle.y : view.bounds.height - middle.y)
        XCTAssertNil(model.annotationToSelectWithClick(atView: inView))
        try drag([CGPoint(x: 200, y: 200)], in: view)
        try drag([CGPoint(x: 200, y: 200), CGPoint(x: 200, y: 240)], in: view)
        XCTAssertNil(model.selectedAnnotation)
        XCTAssertEqual(model.annotationTool, .hand)
        XCTAssertEqual(square.bounds, bounds)
        XCTAssertFalse(undoManager.canUndo)
        model.annotationTool = .selectText
        XCTAssertNotNil(model.annotationToSelectWithClick(atView: inView), "the annotation was there to be selected")
    }

    /// A press on a form field is PDFKit's, which fills it in.
    func testFormFieldsAreLeftToPDFKit() throws {
        let (model, _) = Fixtures.model(for: twoPages())
        let view = makeView(model)
        let page = try XCTUnwrap(model.document.page(at: 0))
        let onPage = view.convert(view.convert(CGPoint(x: 200, y: 200), from: nil), to: page)
        let field = PDFAnnotation(bounds: CGRect(x: onPage.x - 40, y: onPage.y - 10, width: 80, height: 20), forType: .widget, withProperties: nil)
        field.widgetFieldType = .text
        field.fieldName = "Name"
        page.addAnnotation(field)
        XCTAssertFalse(view.useHand(for: try event(.leftMouseDown, CGPoint(x: 200, y: 200))))
    }

    /// A click on a link still goes to where it leads; a drag that begins on it moves the pages only.
    func testLinksAreFollowedByAClick() throws {
        let (model, _) = Fixtures.model(for: twoPages())
        let view = makeView(model)
        let first = try XCTUnwrap(model.document.page(at: 0)), second = try XCTUnwrap(model.document.page(at: 1))
        let onPage = view.convert(view.convert(CGPoint(x: 200, y: 200), from: nil), to: first)
        let link = PDFAnnotation(bounds: CGRect(x: onPage.x - 40, y: onPage.y - 40, width: 80, height: 80), forType: .link, withProperties: nil)
        link.action = PDFActionGoTo(destination: PDFDestination(page: second, at: CGPoint(x: 0, y: 700)))
        first.addAnnotation(link)
        try drag([CGPoint(x: 200, y: 200), CGPoint(x: 200, y: 210)], in: view)
        XCTAssertTrue(view.currentPage === first)
        try drag([CGPoint(x: 200, y: 210)], in: view)
        // PDFKit may wait for the button in its own loop or be told by AppKit.
        while let next = NSApp.nextEvent(matching: [.leftMouseUp], until: Date(timeIntervalSinceNow: 0.2), inMode: .default, dequeue: true) {
            view.mouseUp(with: next)
        }
        XCTAssertTrue(view.currentPage === second)
    }
}
