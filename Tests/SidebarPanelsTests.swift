import PDFKit
import SwiftUI
import XCTest
@testable import KaruwazaPDF

/// The sidebar's panels: what is kept of their places, where a drag puts them, and that floating ones show
/// the document in front without keeping it.
@MainActor
final class SidebarPanelsTests: AnnotationPanelTestCase {
    private typealias Arrangement = SidebarPanelArrangement

    private func names(_ groups: [Arrangement.Group]) -> [[SidebarPanel]] { groups.map(\.panels) }

    // MARK: The arrangement

    func testAllPanelsStartAsTabsOnTheLeft() {
        let arrangement = Arrangement()
        XCTAssertEqual(names(arrangement.left), [[.thumbnails, .bookmarks, .comments]])
        XCTAssertTrue(arrangement.right.isEmpty)
        XCTAssertTrue(arrangement.floating.isEmpty)
    }

    func testPanelsComeApartAndTogether() {
        var arrangement = Arrangement()
        arrangement.move([.comments], to: .column(.right))
        arrangement.move([.bookmarks], to: .stacked(beside: .thumbnails, isAbove: false))
        XCTAssertEqual(names(arrangement.left), [[.thumbnails], [.bookmarks]])
        XCTAssertEqual(names(arrangement.right), [[.comments]])
        XCTAssertEqual(arrangement.left.map(\.share), [0.5, 0.5])

        arrangement.move([.thumbnails], to: .tab(beside: .comments, before: .comments))
        XCTAssertEqual(names(arrangement.right), [[.thumbnails, .comments]])
        XCTAssertEqual(arrangement.right[0].front, .thumbnails)

        // The whole group, above the one on the other side.
        arrangement.move([.thumbnails, .comments], to: .stacked(beside: .bookmarks, isAbove: true))
        XCTAssertEqual(names(arrangement.left), [[.thumbnails, .comments], [.bookmarks]])
        XCTAssertTrue(arrangement.right.isEmpty)
    }

    func testTabsChangeTheirOrder() {
        var arrangement = Arrangement()
        arrangement.move([.comments], to: .tab(beside: .thumbnails, before: .thumbnails))
        XCTAssertEqual(names(arrangement.left), [[.comments, .thumbnails, .bookmarks]])
        XCTAssertEqual(arrangement.left[0].front, .comments)
    }

    func testAnotherTabComesToTheFrontWhenTheFrontOneGoes() {
        var arrangement = Arrangement()
        arrangement.float([.thumbnails], at: CGRect(x: 1, y: 2, width: 300, height: 400))
        XCTAssertEqual(arrangement.left[0].front, .bookmarks)
        arrangement.bringToFront(.comments)
        arrangement.move([.comments], to: .column(.right))
        XCTAssertEqual(arrangement.left[0].front, .bookmarks)
    }

    /// A group does not go into itself, and nothing is lost by asking.
    func testAGroupLetGoOnItselfStays() {
        var arrangement = Arrangement()
        let before = arrangement
        arrangement.move(SidebarPanel.allCases, to: .tab(beside: .bookmarks, before: nil))
        arrangement.move(SidebarPanel.allCases, to: .stacked(beside: .bookmarks, isAbove: true))
        arrangement.move([.comments], to: .unchanged)
        XCTAssertEqual(arrangement, before)
    }

    func testArrangementIsKept() throws {
        var arrangement = Arrangement()
        arrangement.move([.comments], to: .column(.right))
        arrangement.float([.bookmarks], at: CGRect(x: -120.5, y: 80, width: 300, height: 400))
        let read = Arrangement(data: try JSONEncoder().encode(arrangement))
        XCTAssertEqual(read, arrangement)
    }

    /// Whatever the defaults hold, every panel is there once.
    func testAClosedPanelComesBackToItsPlace() throws {
        var arrangement = Arrangement()
        arrangement.close([.thumbnails])
        XCTAssertEqual(names(arrangement.left), [[.bookmarks, .comments]])
        XCTAssertEqual(arrangement.left.first?.front, .bookmarks)
        // Kept, it stays closed.
        arrangement = Arrangement(data: try JSONEncoder().encode(arrangement))
        XCTAssertNil(arrangement.group(of: .thumbnails))
        arrangement.open(.thumbnails)
        XCTAssertEqual(names(arrangement.left), [SidebarPanel.allCases])
        XCTAssertEqual(arrangement.left.first?.front, .thumbnails)

        // Alone in its group, above another.
        arrangement.move([.comments], to: .stacked(beside: .bookmarks, isAbove: true))
        let before = names(arrangement.left)
        arrangement.close([.comments])
        arrangement.open(.comments)
        XCTAssertEqual(names(arrangement.left), before)

        let frame = CGRect(x: 1, y: 2, width: 300, height: 400)
        arrangement.float([.comments], at: frame)
        arrangement.close([.comments])
        XCTAssertTrue(arrangement.floating.isEmpty)
        // Nothing goes to the tabs of a closed panel.
        let closed = arrangement
        arrangement.move([.bookmarks], to: .tab(beside: .comments, before: nil))
        XCTAssertEqual(arrangement, closed)
        arrangement.open(.comments)
        XCTAssertEqual(arrangement.floating.first?.frame, frame)

        for panel in SidebarPanel.allCases { arrangement.close([panel]) }
        XCTAssertTrue(arrangement.isEmpty)
        for panel in SidebarPanel.allCases { arrangement.open(panel) }
        XCTAssertTrue(SidebarPanel.allCases.allSatisfy { arrangement.group(of: $0) != nil })
    }

    func testArrangementReadsAnything() throws {
        XCTAssertEqual(names(Arrangement(data: Data("no".utf8)).left), [SidebarPanel.allCases])
        let id = UUID().uuidString
        let twice = """
        {"left":[],"right":[{"id":"\(id)","panels":["Comments","Comments"],"front":"Bookmarks","share":-1}],
         "floating":[{"group":{"id":"\(id)","panels":["Comments"],"front":"Comments","share":1},"frame":[[0,0],[1,1]]}]}
        """
        let read = Arrangement(data: Data(twice.utf8))
        XCTAssertEqual(names(read.left), [[.thumbnails, .bookmarks]])
        XCTAssertEqual(names(read.right), [[.comments]])
        XCTAssertEqual(read.right[0].front, .comments)
        XCTAssertEqual(read.right[0].share, 1)
        XCTAssertTrue(read.floating.isEmpty)
    }

    // MARK: In windows

    private func makePanels() throws -> (SidebarPanels, KeyDocumentWindow) {
        let keyDocument = KeyDocumentWindow()
        let panels = SidebarPanels(defaults: try defaultsOfItsOwn(), keyDocument: keyDocument)
        panels.start()
        addTeardownBlock { @MainActor in
            keyDocument.model = nil
            panels.updateWindows()
        }
        return (panels, keyDocument)
    }

    /// A window with a document's pages and the columns beside them, too faint to be seen.
    private func makeWindow(_ model: ViewerModel, _ panels: SidebarPanels) -> NSWindow {
        let window = NSWindow(contentRect: CGRect(x: 200, y: 100, width: 1000, height: 700),
                              styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = NSHostingView(rootView: PDFKitView(model: model)
            .modifier(SidebarDocks(model: model, panels: panels))
            .defaultAppStorage(panels.defaults))
        window.alphaValue = 0.01
        window.orderFront(nil)
        return window
    }

    private func areas(in window: NSWindow) -> [SidebarGroupArea] {
        func find(_ view: NSView) -> [SidebarGroupArea] {
            (view as? SidebarGroupArea).map { [$0] } ?? view.subviews.flatMap(find)
        }
        return window.contentView.map(find) ?? []
    }

    /// Drags panels from their tab to a place on the screen and lets them go.
    private func drag(_ dragged: [SidebarPanel], to end: CGPoint, _ panels: SidebarPanels, letsGo: Bool = true) {
        panels.beginDragging(dragged, at: CGPoint(x: 220, y: 780), topLeft: CGPoint(x: 210, y: 790))
        panels.dragMoved(to: end)
        if letsGo { panels.endDragging() }
    }

    func testDraggingFromPlaceToPlace() throws {
        let (panels, keyDocument) = try makePanels()
        let model = model(mode: .editing)
        let window = makeWindow(model, panels)
        defer { window.close() }
        keyDocument.model = model
        wait { areas(in: window).first?.tabFrames.count == 3 && model.pdfView != nil }
        let pdfView = try XCTUnwrap(model.pdfView)
        let content = window.convertToScreen(try XCTUnwrap(window.contentView).frame)
        let middle = CGPoint(x: content.midX, y: content.midY)

        // To the right edge, where no panels are.
        drag([.comments], to: CGPoint(x: content.maxX - 10, y: content.midY), panels)
        XCTAssertEqual(names(panels.arrangement.right), [[.comments]])
        wait { areas(in: window).count == 2 }

        // To the lower part of the left column: below the thumbnails.
        drag([.bookmarks], to: CGPoint(x: content.minX + 60, y: content.minY + 20), panels)
        XCTAssertEqual(names(panels.arrangement.left), [[.thumbnails], [.bookmarks]])
        wait { areas(in: window).count == 3 }

        // Over the pages it floats, and shows the document in front.
        drag([.bookmarks], to: middle, panels)
        XCTAssertEqual(names(panels.arrangement.floating.map(\.group)), [[.bookmarks]])
        wait { panels.windows.values.first?.isVisible == true && areas(in: window).count == 2 }
        let floating = try XCTUnwrap(panels.windows.values.first)
        XCTAssertEqual(floating.frame.size, SidebarPanels.floatingSize)
        XCTAssertFalse(floating.canBecomeMain)

        // Another one let go on the floating one: tabs there, and the right column goes.
        wait { areas(in: floating).first?.tabFrames.isEmpty == false }
        drag([.comments], to: CGPoint(x: floating.frame.midX, y: floating.frame.midY), panels)
        XCTAssertEqual(names(panels.arrangement.floating.map(\.group)), [[.bookmarks, .comments]])
        XCTAssertTrue(panels.arrangement.right.isEmpty)
        wait { areas(in: window).count == 1 }

        // The floating group whole, onto the middle of the thumbnails.
        drag([.bookmarks, .comments], to: CGPoint(x: content.minX + 60, y: content.midY), panels)
        XCTAssertEqual(names(panels.arrangement.left), [[.thumbnails, .bookmarks, .comments]])
        wait { panels.windows.isEmpty }
        XCTAssertTrue(panels.windows.isEmpty)
        XCTAssertTrue(model.pdfView === pdfView, "the pages stay the same view")
    }

    /// Nothing moves before the button is let go, so Escape has nothing to bring back.
    func testEscapeLeavesEverythingAsItWas() throws {
        let (panels, keyDocument) = try makePanels()
        let model = model(mode: .viewing)
        let window = makeWindow(model, panels)
        defer { window.close() }
        keyDocument.model = model
        wait { areas(in: window).first?.tabFrames.count == 3 }
        let before = panels.arrangement
        let content = window.convertToScreen(try XCTUnwrap(window.contentView).frame)
        drag([.comments], to: CGPoint(x: content.maxX - 10, y: content.midY), panels, letsGo: false)
        XCTAssertEqual(panels.dropTarget?.place, .column(.right))
        XCTAssertEqual(panels.arrangement, before)
        panels.cancelDragging()
        XCTAssertEqual(panels.arrangement, before)
        XCTAssertNil(panels.dropTarget)
        XCTAssertTrue(panels.dragged.isEmpty)
    }

    func testFloatingPanelsGoWithTheSidebarAndTheDocument() throws {
        let (panels, keyDocument) = try makePanels()
        var model: ViewerModel? = model(mode: .viewing)
        weak let shown = model
        keyDocument.model = model
        panels.float(.bookmarks, from: SidebarGroupArea())
        wait { panels.windows.count == 1 }
        XCTAssertEqual(panels.windows.count, 1)
        model?.isSidebarShown = false
        wait { panels.windows.isEmpty }
        XCTAssertTrue(panels.windows.isEmpty)
        model?.isSidebarShown = true
        wait { panels.windows.count == 1 }
        XCTAssertEqual(panels.windows.count, 1)
        // The Lounge's tab is chosen and the document closed.
        keyDocument.model = nil
        model = nil
        wait { panels.windows.isEmpty && shown == nil }
        XCTAssertTrue(panels.windows.isEmpty)
        XCTAssertNil(shown, "a closed document's model is let go")
    }

    /// Edit > Undo, with the keys in a floating panel, is that of the document shown, also after another one
    /// has come to the front.
    func testUndoInAFloatingPanelIsTheDocuments() throws {
        let (panels, keyDocument) = try makePanels()
        let (first, second) = (model(mode: .editing), model(mode: .editing))
        for model in [first, second] {
            // The last page cannot be deleted.
            model.document.insert(PDFPage(), at: model.pageCount)
            model.undoManager = UndoManager()
            // Steps are made here, outside an event.
            model.undoManager?.groupsByEvent = false
        }
        func deletePage(of model: ViewerModel) {
            model.undoManager?.beginUndoGrouping()
            model.deletePages(at: [0])
            model.undoManager?.endUndoGrouping()
        }
        keyDocument.model = first
        panels.float(.thumbnails, from: SidebarGroupArea())
        wait { panels.windows.count == 1 }
        let panel = try XCTUnwrap(panels.windows.values.first)
        let undo = NSMenuItem(title: "", action: Selector(("undo:")), keyEquivalent: "")
        XCTAssertFalse(panel.validateMenuItem(undo))

        for model in [first, second] {
            keyDocument.model = model
            wait { panel.model === model }
            let count = model.pageCount
            deletePage(of: model)
            XCTAssertEqual(model.pageCount, count - 1)
            XCTAssertTrue(panel.validateMenuItem(undo))
            XCTAssertTrue(panel.tryToPerform(Selector(("undo:")), with: nil))
            XCTAssertEqual(model.pageCount, count)
        }
    }

    func testThePagesKeepTheirRoom() throws {
        let (panels, _) = try makePanels()
        panels.setWidth(600, of: .left)
        panels.setWidth(600, of: .right)
        panels.dock(.comments, on: .right)
        for total in [700.0, 1000, 1500, 2000] {
            let widths = panels.columnWidths(in: total)
            XCTAssertEqual(widths.count, 2)
            XCTAssertLessThanOrEqual(widths.values.reduce(0, +), total - SidebarWidth.minimumPagesWidth)
            XCTAssertTrue(widths.values.allSatisfy { $0 >= SidebarWidth.minimum })
        }
    }
}
