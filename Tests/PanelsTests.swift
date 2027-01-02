import PDFKit
import SwiftUI
import XCTest
@testable import KaruwazaPDF

/// The panels: what is kept of their places, where a drag puts them, and that floating ones show
/// the document in front without keeping it.
@MainActor
final class PanelsTests: PanelTestCase {
    private typealias Arrangement = PanelArrangement

    private func names(_ groups: [Arrangement.Group]) -> [[Panel]] { groups.map(\.panels) }

    // MARK: The arrangement

    private static let listsOfTheDocument: [Panel] = [.thumbnails, .bookmarks, .comments]

    /// The three panels at the left only, for what is the same with any panels.
    private func threePanels() -> Arrangement {
        var arrangement = Arrangement()
        for panel in Panel.allCases where !Self.listsOfTheDocument.contains(panel) { arrangement.close([panel]) }
        return arrangement
    }

    func testEveryPanelStartsInAColumn() {
        let arrangement = Arrangement()
        XCTAssertEqual(names(arrangement.left), [Self.listsOfTheDocument])
        XCTAssertEqual(names(arrangement.right), [[.markers, .stickyNotes, .proofreading, .shapes], [.fillIn, .signatureAndSeal],
                                                  [.color], [.elements, .layers]])
        XCTAssertTrue(arrangement.floating.isEmpty)
        XCTAssertEqual((arrangement.left + arrangement.right).flatMap(\.panels), Panel.allCases, "each once")
    }

    /// The names are kept, and lead to what a panel shows.
    func testEveryPanelKnowsWhatItShows() {
        XCTAssertEqual(Panel.allCases.compactMap(\.sidebarPanel), SidebarPanel.allCases)
        XCTAssertEqual(Panel.allCases.compactMap(\.category), AnnotationCategory.allCases)
        XCTAssertEqual(Panel.allCases.filter { $0.sidebarPanel == nil && $0.category == nil }, [.elements, .layers])
        for panel in Panel.allCases {
            XCTAssertNotNil(NSImage(systemSymbolName: panel.systemImage, accessibilityDescription: nil), panel.rawValue)
        }
    }

    /// Any panel goes beside, above, below or among the tabs of any other, on both sides.
    func testEveryPanelGoesWithEveryOther() {
        for panel in Panel.allCases {
            for other in Panel.allCases where other != panel {
                var arrangement = Arrangement()
                arrangement.move([panel], to: .tab(beside: other, before: nil))
                XCTAssertEqual(arrangement.group(of: panel)?.id, arrangement.group(of: other)?.id)
                XCTAssertEqual(arrangement.group(of: panel)?.front, panel)
                for side in PanelSide.allCases {
                    arrangement.move([other], to: .stacked(beside: arrangement.column(side).first!.panels.first { $0 != other } ?? panel, isAbove: true))
                    XCTAssertEqual(arrangement.column(side).first?.panels, [other], "\(panel) \(other) \(side)")
                }
                let all = arrangement.left + arrangement.right
                XCTAssertEqual(Set(all.flatMap(\.panels)), Set(Panel.allCases))
                XCTAssertEqual(all.flatMap(\.panels).count, Panel.allCases.count)
            }
        }
    }

    func testFolding() throws {
        var arrangement = Arrangement()
        arrangement.setFolded(true, groupOf: .stickyNotes)
        XCTAssertTrue(try XCTUnwrap(arrangement.group(of: .markers)).isFolded)
        XCTAssertEqual(Arrangement(data: try JSONEncoder().encode(arrangement)), arrangement)
        // Its proportion to the others stays, in the units the others get.
        let before = arrangement.right.map(\.share)
        arrangement.setHeights([30, 200, 100, 320], on: .right)
        XCTAssertEqual(arrangement.right[0].share / arrangement.right[1].share, before[0] / before[1], accuracy: 0.001)
        XCTAssertEqual(arrangement.right.dropFirst().map(\.share), [200, 100, 320])
        // A tab chosen, opened or put there is to be seen.
        arrangement.bringToFront(.shapes)
        XCTAssertFalse(try XCTUnwrap(arrangement.group(of: .markers)).isFolded)
        arrangement.setFolded(true, groupOf: .markers)
        arrangement.move([.comments], to: .tab(beside: .markers, before: nil))
        XCTAssertFalse(try XCTUnwrap(arrangement.group(of: .markers)).isFolded)
        arrangement.setFolded(true, groupOf: .markers)
        arrangement.close([.comments])
        arrangement.open(.comments)
        XCTAssertFalse(try XCTUnwrap(arrangement.group(of: .markers)).isFolded)
        // Moved whole, a folded group stays so.
        arrangement.setFolded(true, groupOf: .fillIn)
        arrangement.move([.fillIn, .signatureAndSeal], to: .stacked(beside: .thumbnails, isAbove: false))
        XCTAssertTrue(try XCTUnwrap(arrangement.left.last).isFolded)
    }

    /// An arrangement kept when only the sidebar's panels were in it keeps them, and has the others at the right.
    func testAnEarlierArrangementGetsTheOtherPanels() {
        let (first, second) = (UUID().uuidString, UUID().uuidString)
        let kept = """
        {"left":[{"id":"\(first)","panels":["Thumbnails","Bookmarks"],"front":"Bookmarks","share":1}],
         "right":[{"id":"\(second)","panels":["Comments"],"front":"Comments","share":300}],"floating":[]}
        """
        let read = Arrangement(data: Data(kept.utf8))
        XCTAssertEqual(names(read.left), [[.thumbnails, .bookmarks]])
        XCTAssertEqual(read.left.first?.front, .bookmarks)
        XCTAssertEqual(names(read.right), [[.comments]] + names(Arrangement().right))
        XCTAssertEqual(read.right[1].share, 360, accuracy: 0.001)
    }

    func testPanelsComeApartAndTogether() {
        var arrangement = threePanels()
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
        var arrangement = threePanels()
        arrangement.move([.comments], to: .tab(beside: .thumbnails, before: .thumbnails))
        XCTAssertEqual(names(arrangement.left), [[.comments, .thumbnails, .bookmarks]])
        XCTAssertEqual(arrangement.left[0].front, .comments)
    }

    func testAnotherTabComesToTheFrontWhenTheFrontOneGoes() {
        var arrangement = threePanels()
        arrangement.float([.thumbnails], at: CGRect(x: 1, y: 2, width: 300, height: 400))
        XCTAssertEqual(arrangement.left[0].front, .bookmarks)
        arrangement.bringToFront(.comments)
        arrangement.move([.comments], to: .column(.right))
        XCTAssertEqual(arrangement.left[0].front, .bookmarks)
    }

    /// A group does not go into itself, and nothing is lost by asking.
    func testAGroupLetGoOnItselfStays() {
        var arrangement = threePanels()
        let before = arrangement
        arrangement.move(Self.listsOfTheDocument, to: .tab(beside: .bookmarks, before: nil))
        arrangement.move(Self.listsOfTheDocument, to: .stacked(beside: .bookmarks, isAbove: true))
        arrangement.move([.comments], to: .unchanged)
        XCTAssertEqual(arrangement, before)
    }

    func testArrangementIsKept() throws {
        var arrangement = threePanels()
        arrangement.move([.comments], to: .column(.right))
        arrangement.float([.bookmarks], at: CGRect(x: -120.5, y: 80, width: 300, height: 400))
        let read = Arrangement(data: try JSONEncoder().encode(arrangement))
        XCTAssertEqual(read, arrangement)
    }

    /// Whatever the defaults hold, every panel is there once.
    func testAClosedPanelComesBackToItsPlace() throws {
        var arrangement = threePanels()
        arrangement.close([.thumbnails])
        XCTAssertEqual(names(arrangement.left), [[.bookmarks, .comments]])
        XCTAssertEqual(arrangement.left.first?.front, .bookmarks)
        // Kept, it stays closed.
        arrangement = Arrangement(data: try JSONEncoder().encode(arrangement))
        XCTAssertNil(arrangement.group(of: .thumbnails))
        arrangement.open(.thumbnails)
        XCTAssertEqual(names(arrangement.left), [Self.listsOfTheDocument])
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

        for panel in Self.listsOfTheDocument { arrangement.close([panel]) }
        XCTAssertTrue(arrangement.isEmpty)
        for panel in Self.listsOfTheDocument { arrangement.open(panel) }
        XCTAssertTrue(Self.listsOfTheDocument.allSatisfy { arrangement.group(of: $0) != nil })
    }

    func testArrangementReadsAnything() throws {
        XCTAssertEqual(names(Arrangement(data: Data("no".utf8)).left), [Self.listsOfTheDocument])
        let id = UUID().uuidString
        let twice = """
        {"left":[],"right":[{"id":"\(id)","panels":["Comments","Comments"],"front":"Bookmarks","share":-1}],
         "floating":[{"group":{"id":"\(id)","panels":["Comments"],"front":"Comments","share":1},"frame":[[0,0],[1,1]]}]}
        """
        let read = Arrangement(data: Data(twice.utf8))
        XCTAssertEqual(names(read.left), [[.thumbnails, .bookmarks]])
        XCTAssertEqual(names(read.right).first, [.comments])
        XCTAssertEqual(read.right[0].front, .comments)
        XCTAssertEqual(read.right[0].share, 1)
        XCTAssertTrue(read.floating.isEmpty)
    }

    // MARK: In windows

    /// The three lists of the document at the left, or with all panels.
    private func makePanels(all: Bool = false) throws -> (Panels, KeyDocumentWindow) {
        let keyDocument = KeyDocumentWindow()
        let panels = Panels(defaults: try defaultsOfItsOwn(), keyDocument: keyDocument)
        if !all { for panel in Panel.allCases where !Self.listsOfTheDocument.contains(panel) { panels.close([panel]) } }
        panels.start()
        addTeardownBlock { @MainActor in
            keyDocument.model = nil
            panels.updateWindows()
        }
        return (panels, keyDocument)
    }

    /// A window with a document's pages and the columns beside them, too faint to be seen.
    private func makeWindow(_ model: ViewerModel, _ panels: Panels) -> NSWindow {
        let window = NSWindow(contentRect: CGRect(x: 200, y: 100, width: 1000, height: 700),
                              styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = NSHostingView(rootView: PDFKitView(model: model)
            .modifier(PanelDocks(model: model, panels: panels))
            .defaultAppStorage(panels.defaults))
        window.alphaValue = 0.01
        window.orderFront(nil)
        return window
    }

    private func areas(in window: NSWindow) -> [PanelGroupArea] {
        func find(_ view: NSView) -> [PanelGroupArea] {
            (view as? PanelGroupArea).map { [$0] } ?? view.subviews.flatMap(find)
        }
        return window.contentView.map(find) ?? []
    }

    /// Drags panels from their tab to a place on the screen and lets them go.
    private func drag(_ dragged: [Panel], to end: CGPoint, _ panels: Panels, letsGo: Bool = true) {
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
        XCTAssertEqual(floating.frame.size, CGSize(width: Panels.floatingWidth, height: Panel.bookmarks.floatingHeight))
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

    func testFloatingPanelsAreHiddenWithTheOthersAndTheDocument() throws {
        let (panels, keyDocument) = try makePanels()
        var model: ViewerModel? = model(mode: .viewing)
        weak let shown = model
        keyDocument.model = model
        panels.float(.bookmarks, from: PanelGroupArea())
        wait { panels.windows.count == 1 }
        XCTAssertEqual(panels.windows.count, 1)
        model?.arePanelsShown = false
        wait { panels.windows.isEmpty }
        XCTAssertTrue(panels.windows.isEmpty)
        model?.arePanelsShown = true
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
        panels.float(.thumbnails, from: PanelGroupArea())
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
        // With room for one column only, the right one shows icons.
        XCTAssertEqual(panels.columnWidths(in: 639)[.right], Panels.iconColumnWidth)
        XCTAssertEqual(panels.columnWidths(in: 480)[.left], SidebarWidth.minimum)
        panels.close([.thumbnails, .bookmarks])
        XCTAssertEqual(panels.columnWidths(in: 480), [.right: SidebarWidth.minimum])
    }

    /// Tools go to the left, among the tabs of the thumbnails and below them, as lists go among the tools.
    func testToolsAndListsShareColumnsAndTabs() throws {
        let (panels, keyDocument) = try makePanels(all: true)
        let model = model(mode: .viewing)
        let window = makeWindow(model, panels)
        defer { window.close() }
        keyDocument.model = model
        wait { areas(in: window).count == 5 && areas(in: window).allSatisfy { !$0.tabFrames.isEmpty } }
        let content = window.convertToScreen(try XCTUnwrap(window.contentView).frame)
        drag([.markers], to: CGPoint(x: content.minX + 60, y: content.midY), panels)
        XCTAssertEqual(names(panels.arrangement.left), [[.thumbnails, .bookmarks, .comments, .markers]])
        drag([.color], to: CGPoint(x: content.minX + 60, y: content.minY + 20), panels)
        XCTAssertEqual(names(panels.arrangement.left), [[.thumbnails, .bookmarks, .comments, .markers], [.color]])
        func area(of panel: Panel) -> PanelGroupArea? {
            areas(in: window).first { $0.groupID == panels.arrangement.group(of: panel)?.id }
        }
        wait { areas(in: window).count == 5 }
        let elements = try XCTUnwrap(area(of: .elements)?.frameOnScreen)
        drag([.comments], to: CGPoint(x: elements.midX, y: elements.midY), panels)
        XCTAssertEqual(panels.arrangement.group(of: .comments)?.panels, [.elements, .layers, .comments])
    }

    /// Folded, a group is as high as its heading, and the others get its room. Under a column of folded groups
    /// another one can be put.
    func testFoldedGroups() throws {
        let (panels, keyDocument) = try makePanels()
        let model = model(mode: .viewing)
        let window = makeWindow(model, panels)
        defer { window.close() }
        keyDocument.model = model
        panels.dock(.comments, on: .left)
        wait { areas(in: window).count == 2 }
        panels.setFolded(true, groupOf: .thumbnails)
        func heights() -> [CGFloat] { areas(in: window).map(\.bounds.height).sorted() }
        wait { heights().first == PanelGroupHeading.height }
        XCTAssertEqual(heights().first, PanelGroupHeading.height)
        XCTAssertEqual(heights().reduce(0, +), 700 - 9, accuracy: 1)
        panels.setFolded(true, groupOf: .comments)
        wait { heights().last == PanelGroupHeading.height }
        panels.float(.bookmarks)
        wait { panels.windows.count == 1 }
        let content = window.convertToScreen(try XCTUnwrap(window.contentView).frame)
        drag([.bookmarks], to: CGPoint(x: content.minX + 60, y: content.minY + 60), panels)
        XCTAssertEqual(names(panels.arrangement.left), [[.thumbnails], [.comments], [.bookmarks]])

        // A floating one keeps its top and, for when it is opened again, its height.
        panels.float(.bookmarks)
        wait { panels.windows.count == 1 }
        let floating = try XCTUnwrap(panels.windows.values.first), frame = floating.frame
        panels.setFolded(true, groupOf: .bookmarks)
        wait { floating.frame.height == PanelGroupHeading.height }
        XCTAssertEqual(floating.frame.height, PanelGroupHeading.height)
        XCTAssertEqual(floating.frame.maxY, frame.maxY)
        let content2 = CGPoint(x: content.midX, y: content.midY)
        panels.beginDragging([.bookmarks], at: CGPoint(x: floating.frame.midX, y: floating.frame.midY), topLeft: floating.frame.origin)
        panels.dragMoved(to: content2)
        panels.endDragging()
        XCTAssertEqual(panels.arrangement.floating.first?.frame.size, frame.size)
        panels.setFolded(false, groupOf: .bookmarks)
        wait { floating.frame.height == frame.height }
        XCTAssertEqual(floating.frame.height, frame.height)
    }

    /// Hiding and showing the panels, Focus and a narrow window keep the same PDFView, and with it the place.
    func testThePagesStayTheSameView() throws {
        let (panels, _) = try makePanels(all: true)
        let model = model(mode: .viewing)
        let window = makeWindow(model, panels)
        defer { window.close() }
        wait { model.pdfView != nil && model.pdfView!.frame.width < 700 }
        let pdfView = try XCTUnwrap(model.pdfView)
        func widthBecomes(_ isRight: @escaping (CGFloat) -> Bool, line: UInt = #line) {
            wait { isRight(pdfView.frame.width) }
            XCTAssertTrue(isRight(pdfView.frame.width), "\(pdfView.frame.width)", line: line)
            XCTAssertTrue(model.pdfView === pdfView, line: line)
        }
        model.arePanelsShown = false
        widthBecomes { $0 == 1000 }
        model.arePanelsShown = true
        widthBecomes { $0 < 620 }
        model.enterFocus()
        widthBecomes { $0 == 1000 }
        model.exitFocus()
        window.setContentSize(CGSize(width: 480, height: 700))
        widthBecomes { $0 > 250 && $0 < 290 }
    }
}
