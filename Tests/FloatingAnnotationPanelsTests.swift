import PDFKit
import SwiftUI
import XCTest
@testable import KaruwazaPDF

/// Annotation panels put in another order and out of the dock: what is kept, what a drag does, and
/// that a floating panel acts on the document in front without keeping the keys or the document.
@MainActor
final class FloatingAnnotationPanelsTests: AnnotationPanelTestCase {
    private typealias Arrangement = AnnotationPanelArrangement

    /// A window with a document's pages and its dock, too faint to be seen, so that it can be on the
    /// screen without getting in the way.
    private func makeWindow(_ model: ViewerModel, _ panels: AnnotationPanels, at origin: CGPoint = CGPoint(x: 300, y: 100)) -> NSWindow {
        let host = NSHostingView(rootView: PDFKitView(model: model)
            .modifier(AnnotationDockBeside(model: model, panels: panels))
            .defaultAppStorage(panels.defaults))
        let window = NSWindow(contentRect: CGRect(origin: origin, size: CGSize(width: 700, height: 900)),
                              styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = host
        window.alphaValue = 0.01
        return window
    }

    /// Panels of a test's own, following a menu target of its own, and let go of afterwards.
    private func makePanels(_ defaults: UserDefaults? = nil) throws -> (AnnotationPanels, KeyDocumentWindow) {
        let keyDocument = KeyDocumentWindow()
        let panels = AnnotationPanels(defaults: try defaults ?? defaultsOfItsOwn(), keyDocument: keyDocument)
        panels.defaults.set(true, forKey: AnnotationDock.isOpenKey)
        panels.start()
        addTeardownBlock { @MainActor in
            keyDocument.model = nil
            panels.updateWindows()
        }
        return (panels, keyDocument)
    }

    private func area(in window: NSWindow) -> AnnotationDockArea? {
        func find(_ view: NSView) -> AnnotationDockArea? {
            view as? AnnotationDockArea ?? view.subviews.lazy.compactMap(find).first
        }
        return window.contentView.flatMap(find)
    }

    // MARK: What is kept

    func testArrangementIsKept() {
        var arrangement = Arrangement()
        XCTAssertEqual(arrangement.docked, AnnotationCategory.allCases)
        arrangement.dock(.color, at: 0)
        arrangement.float(.signatureAndSeal, at: CGPoint(x: -120.5, y: 800))
        arrangement.float(.shapes, at: CGPoint(x: 5, y: 6))
        arrangement.close(.shapes)
        arrangement.close(.markers)
        var read = Arrangement(rawValue: arrangement.rawValue)
        XCTAssertEqual(read, arrangement)
        XCTAssertEqual(read.closed, [.shapes, .markers])
        XCTAssertEqual(read.order.first, .color)
        XCTAssertEqual(read.floating, [.signatureAndSeal: CGPoint(x: -120.5, y: 800)])
        XCTAssertFalse(read.docked.contains(.signatureAndSeal))
        XCTAssertFalse(read.docked.contains(.markers))
        read.open(.shapes)
        XCTAssertEqual(read.floating[.shapes], CGPoint(x: 5, y: 6))
    }

    /// Whatever the defaults hold, every panel is there once.
    func testArrangementReadsAnyText() {
        let read = Arrangement(rawValue: "Shapes,Unknown@1 2,Shapes@5 5,Color@10 20,Markers@nan 3,Fill In@7,,@,Proofreading@a b")
        XCTAssertEqual(read.order, [.shapes, .color, .markers, .fillIn, .proofreading, .stickyNotes, .signatureAndSeal, .layers])
        XCTAssertEqual(read.floating, [.color: CGPoint(x: 10, y: 20)])
        XCTAssertEqual(Arrangement(rawValue: ""), Arrangement())
    }

    func testAnotherOrder() {
        var arrangement = Arrangement()
        arrangement.dock(.markers, at: 2)
        XCTAssertEqual(arrangement.docked.prefix(3), [.stickyNotes, .proofreading, .markers])
        arrangement.dock(.markers, at: 7)
        XCTAssertEqual(arrangement.docked.last, .markers)
        // Returned with the button, a panel goes to where it was.
        let before = arrangement
        arrangement.float(.shapes, at: .zero)
        arrangement.dock(.shapes)
        XCTAssertEqual(arrangement, before)
        // The only one in the dock.
        for category in AnnotationCategory.allCases { arrangement.float(category, at: .zero) }
        arrangement.dock(.fillIn, at: 0)
        XCTAssertEqual(arrangement.docked, [.fillIn])
        XCTAssertEqual(Set(arrangement.order).count, AnnotationCategory.allCases.count)
    }

    /// A panel kept on a display that is gone comes onto the nearest one.
    func testPanelsStayOnAScreen() {
        let screen = CGRect(x: 0, y: 0, width: 1000, height: 700), size = CGSize(width: 210, height: 100)
        func place(_ x: CGFloat, _ y: CGFloat) -> CGPoint {
            AnnotationPanels.placeOnScreen(CGPoint(x: x, y: y), size: size, visibleFrames: [screen])
        }
        XCTAssertEqual(place(500, 300), CGPoint(x: 500, y: 300))
        XCTAssertEqual(place(500, 50), CGPoint(x: 500, y: 50))
        XCTAssertEqual(place(2500, 900), CGPoint(x: 790, y: 700))
        XCTAssertEqual(place(-900, -300), CGPoint(x: 0, y: 100))
        XCTAssertEqual(AnnotationPanels.placeOnScreen(CGPoint(x: 5, y: 5), size: size, visibleFrames: []), CGPoint(x: 5, y: 5))
    }

    // MARK: Dragging

    /// By dragging: to another place in the dock, out of it, along the screen, and back into it.
    func testDraggingAPanel() throws {
        let (panels, keyDocument) = try makePanels()
        let model = model(mode: .editing)
        let window = makeWindow(model, panels)
        window.orderFront(nil)
        defer { window.close() }
        keyDocument.model = model
        wait { (self.area(in: window)?.rows.count ?? 0) == AnnotationCategory.allCases.count }
        let area = try XCTUnwrap(area(in: window)), dock = try XCTUnwrap(area.frameOnScreen)
        func topLeft(_ category: AnnotationCategory) throws -> CGPoint { try XCTUnwrap(area.topLeftOnScreen(of: category)) }
        func grab(_ category: AnnotationCategory, at topLeft: CGPoint) {
            panels.beginDragging(category, at: CGPoint(x: topLeft.x + 20, y: topLeft.y - 10), panelTopLeft: topLeft)
        }

        // Over the lower half of the second panel: after it.
        grab(.markers, at: try topLeft(.markers))
        let second = try XCTUnwrap(area.rows[.stickyNotes]), secondTop = try topLeft(.stickyNotes)
        panels.dragMoved(to: CGPoint(x: dock.midX, y: secondTop.y - second.height + 3))
        XCTAssertTrue(panels.dropTarget?.dock === area)
        XCTAssertEqual(panels.dropTarget?.index, 1)
        XCTAssertTrue(panels.windows.isEmpty)
        panels.endDragging()
        XCTAssertEqual(panels.arrangement.docked.prefix(2), [.stickyNotes, .markers])
        XCTAssertNil(panels.draggedPanel)
        XCTAssertNil(panels.dropTarget)

        // Out of the dock: it floats at once, under the pointer where it was taken hold of.
        wait { area.rows[.stickyNotes]?.minY == 0 }
        grab(.shapes, at: try topLeft(.shapes))
        panels.dragMoved(to: CGPoint(x: dock.minX - 100, y: dock.midY))
        let floating = try XCTUnwrap(panels.windows[.shapes])
        XCTAssertTrue(floating.isVisible)
        XCTAssertEqual(floating.frame.minX, dock.minX - 120, accuracy: 1)
        XCTAssertEqual(floating.frame.maxY, dock.midY + 10, accuracy: 1)
        panels.dragMoved(to: CGPoint(x: dock.minX - 200, y: dock.midY - 50))
        panels.endDragging()
        XCTAssertFalse(panels.arrangement.docked.contains(.shapes))
        XCTAssertEqual(Arrangement(rawValue: try XCTUnwrap(panels.defaults.string(forKey: AnnotationPanels.arrangementKey))),
                       panels.arrangement)
        let place = try XCTUnwrap(panels.arrangement.floating[.shapes])
        XCTAssertEqual(place.x, dock.minX - 220, accuracy: 1)

        // Escape puts it back where it was.
        grab(.shapes, at: place)
        panels.dragMoved(to: CGPoint(x: place.x - 30, y: place.y))
        panels.cancelDragging()
        panels.updateWindows()
        XCTAssertEqual(panels.arrangement.floating[.shapes], place)
        XCTAssertEqual(try XCTUnwrap(panels.windows[.shapes]).frame.minX, place.x, accuracy: 1)
        grab(.shapes, at: place)
        panels.dragMoved(to: CGPoint(x: dock.midX, y: dock.midY))
        XCTAssertLessThan(floating.alphaValue, 1)
        panels.cancelDragging()
        XCTAssertEqual(floating.alphaValue, 1)

        // Back into the dock, at its top.
        grab(.shapes, at: place)
        panels.dragMoved(to: CGPoint(x: dock.midX, y: dock.maxY - 2))
        XCTAssertEqual(panels.dropTarget?.index, 0)
        panels.endDragging()
        wait { panels.windows.isEmpty }
        XCTAssertEqual(panels.arrangement.docked.first, .shapes)
        XCTAssertTrue(panels.windows.isEmpty)
        XCTAssertFalse(floating.isVisible)
    }

    // MARK: The document in front

    /// The floating panels act on the document the menus act on, are there only while there is one
    /// that shows its bars, and let go of it when it closes.
    func testFloatingPanelsFollowTheDocumentInFront() throws {
        let (panels, keyDocument) = try makePanels()
        setScreenReader(true)
        defer { setScreenReader(false) }
        var first: ViewerModel? = model(mode: .editing)
        weak var closed: ViewerModel?
        closed = first
        let second = model(mode: .viewing)
        panels.defaults.set("", forKey: AnnotationDock.foldedPanelsKey)
        keyDocument.model = first
        panels.float(.shapes, from: AnnotationDockArea())
        wait { panels.windows[.shapes]?.isVisible == true }

        func pressRectangle() throws {
            // The elements hold the document's model; they go before it is looked whether it went.
            try autoreleasepool {
                var button: NSObject?
                wait {
                    button = panels.windows[.shapes]?.contentView.flatMap { view in
                        Self.buttons(in: view).first { $0.name == String(localized: "Rectangle") }?.element
                    }
                    return button != nil
                }
                Self.press(try XCTUnwrap(button))
            }
        }
        try pressRectangle()
        XCTAssertEqual(first?.annotationTool, .rectangle)
        XCTAssertNotEqual(second.annotationTool, .rectangle)

        // Another window or tab comes to the front; for a moment there is none, and the panel stays.
        let window = panels.windows[.shapes]
        keyDocument.model = nil
        keyDocument.model = second
        RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.2))
        XCTAssertTrue(panels.windows[.shapes] === window)
        second.documentMode = .editing
        first?.annotationTool = .selectText
        try pressRectangle()
        XCTAssertEqual(second.annotationTool, .rectangle)
        XCTAssertEqual(first?.annotationTool, .selectText)

        // Closed, the first document is let go of.
        first = nil
        wait { closed == nil }
        XCTAssertNil(closed)

        second.enterFocus()
        wait { panels.windows.isEmpty }
        XCTAssertTrue(panels.windows.isEmpty)
        second.exitFocus()
        wait { panels.windows[.shapes]?.isVisible == true }
        XCTAssertNotNil(panels.windows[.shapes])

        // The Lounge's tab, or no window at all.
        keyDocument.model = nil
        wait { panels.windows.isEmpty }
        XCTAssertTrue(panels.windows.isEmpty)
        XCTAssertNotNil(panels.arrangement.floating[.shapes])
    }

    /// The window of a document that closes takes its model off the panels too.
    func testClosedDocumentIsLetGoOf() throws {
        let (panels, keyDocument) = try makePanels()
        weak var closed: ViewerModel?
        autoreleasepool {
            let model = model(mode: .editing)
            closed = model
            keyDocument.model = model
            panels.float(.markers, from: AnnotationDockArea())
            wait { panels.windows[.markers]?.isVisible == true }
            keyDocument.model = nil
        }
        wait { closed == nil }
        XCTAssertNil(closed)
        XCTAssertTrue(panels.windows.isEmpty)
    }

    /// Lets a window answer that it is the main one until the test ends: the tests' app is behind the
    /// others, where none is.
    private func saysItIsMain(_ window: NSWindow) throws {
        let method = try XCTUnwrap(class_getInstanceMethod(NSWindow.self, #selector(getter: NSWindow.isMainWindow)))
        let main = ObjectIdentifier(window)
        let answer: @convention(block) (AnyObject) -> Bool = { ObjectIdentifier($0) == main }
        let original = method_setImplementation(method, imp_implementationWithBlock(answer))
        addTeardownBlock { method_setImplementation(method, original) }
    }

    /// The chosen tab of the window is what the panels act on, and the Lounge's tab has none.
    func testFloatingPanelsFollowTheChosenTab() throws {
        let controller = TabbedWindowController()
        let documents = [TabbedDocument(), TabbedDocument()]
        defer {
            documents.forEach { $0.updateChangeCount(.changeCleared); $0.close() }
            controller.window?.close()
        }
        for document in documents {
            document.tab.file.pdf.insert(PDFPage(), at: 0)
            controller.add(document.tab)
        }
        let window = try XCTUnwrap(controller.window)
        window.alphaValue = 0.01
        controller.showWindow(nil)
        try saysItIsMain(window)
        wait { documents.allSatisfy { $0.tab.model != nil } }
        let panels = AnnotationPanels(defaults: try defaultsOfItsOwn())
        panels.start()
        panels.float(.markers, from: AnnotationDockArea())
        for document in documents {
            controller.select(document.tab)
            wait { KeyDocumentWindow.shared.model === document.tab.model && panels.windows[.markers] != nil }
            XCTAssertTrue(KeyDocumentWindow.shared.model === document.tab.model)
            XCTAssertNotNil(panels.windows[.markers])
        }
        controller.select(nil)
        wait { panels.windows.isEmpty }
        XCTAssertTrue(panels.windows.isEmpty)
    }

    // MARK: Keys and keyboard

    /// Every button of a floating panel gives the keys back to the pages, or the Delete key pressed
    /// next would remove the pages selected in the thumbnails.
    func testEveryPressInAFloatingPanelReturnsTheKeys() throws {
        let (panels, keyDocument) = try makePanels()
        setScreenReader(true)
        defer { setScreenReader(false) }
        let model = model(mode: .editing)
        let window = makeWindow(model, panels)
        let thumbnails = ThumbnailKeys.KeyView(frame: CGRect(x: 0, y: 0, width: 50, height: 50))
        window.contentView?.addSubview(thumbnails)
        window.orderFront(nil)
        defer { window.close() }
        wait { model.pdfView != nil }
        let pdfView = try XCTUnwrap(model.pdfView)
        keyDocument.model = model
        for category in AnnotationCategory.allCases { panels.float(category, from: AnnotationDockArea()) }
        wait { panels.windows.count == AnnotationCategory.allCases.count }
        var pressed = 0
        for category in AnnotationCategory.allCases {
            var names: [String] = []
            wait {
                names = panels.windows[category]?.contentView.map { Self.buttons(in: $0).map(\.id) } ?? []
                return !names.isEmpty
            }
            for name in names {
                window.makeFirstResponder(thumbnails)
                XCTAssertTrue(window.firstResponder === thumbnails)
                var button: NSObject?
                wait {
                    button = panels.windows[category]?.contentView.flatMap { view in
                        Self.buttons(in: view).first { $0.id == name }?.element
                    }
                    return button != nil
                }
                Self.press(try XCTUnwrap(button, name))
                var pagesHaveKeys: Bool { (window.firstResponder as? NSView)?.isDescendant(of: pdfView) == true }
                wait { pagesHaveKeys }
                XCTAssertTrue(pagesHaveKeys, "\(category) \(name)")
                pressed += 1
                // Closed, it is brought back for the next button.
                panels.open(category)
            }
        }
        // A button to close in each, and six colors.
        XCTAssertGreaterThanOrEqual(pressed, 8 + 6)
    }

    /// A click on a dimmed button acts on nothing, but gives the keys back as well.
    func testAClickOnADimmedButtonReturnsTheKeys() throws {
        let (panels, keyDocument) = try makePanels()
        let model = model(mode: .editing)
        let window = makeWindow(model, panels)
        let thumbnails = ThumbnailKeys.KeyView(frame: CGRect(x: 0, y: 0, width: 50, height: 50))
        window.contentView?.addSubview(thumbnails)
        window.orderFront(nil)
        defer { window.close() }
        wait { model.pdfView != nil }
        let pdfView = try XCTUnwrap(model.pdfView)
        keyDocument.model = model
        // With no text selected, both of its buttons are dimmed.
        panels.float(.markers, from: AnnotationDockArea())
        wait { panels.windows[.markers]?.isVisible == true }
        let panel = try XCTUnwrap(panels.windows[.markers])
        window.makeFirstResponder(thumbnails)
        for type in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
            let event = NSEvent.mouseEvent(with: type, location: CGPoint(x: 60, y: 20), modifierFlags: [],
                                           timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: panel.windowNumber,
                                           context: nil, eventNumber: 1, clickCount: 1, pressure: 1)
            panel.sendEvent(try XCTUnwrap(event))
        }
        var pagesHaveKeys: Bool { (window.firstResponder as? NSView)?.isDescendant(of: pdfView) == true }
        wait { pagesHaveKeys }
        XCTAssertTrue(pagesHaveKeys)
    }

    /// The button in the heading closes a panel, in the dock and floating. Opened again it is where it was, and
    /// the dock opens for it.
    func testClosingWithTheButton() throws {
        let (panels, keyDocument) = try makePanels()
        setScreenReader(true)
        defer { setScreenReader(false) }
        let model = model(mode: .viewing)
        let window = makeWindow(model, panels)
        window.orderFront(nil)
        defer { window.close() }
        keyDocument.model = model
        func pressClose(in view: () -> NSView?) throws {
            var button: NSObject?
            wait {
                let name = String(localized: "Close") + ": " + String(localized: "Markers")
                button = view().flatMap { Self.buttons(in: $0).first { $0.name == name }?.element }
                return button != nil
            }
            Self.press(try XCTUnwrap(button))
        }
        try pressClose { window.contentView }
        XCTAssertEqual(panels.arrangement.docked, AnnotationCategory.allCases.filter { $0 != .markers })
        panels.defaults.set(false, forKey: AnnotationDock.isOpenKey)
        panels.open(.markers)
        XCTAssertEqual(panels.arrangement.docked, AnnotationCategory.allCases)
        XCTAssertTrue(panels.defaults.bool(forKey: AnnotationDock.isOpenKey))

        panels.float(.markers, from: AnnotationDockArea())
        let place = try XCTUnwrap(panels.arrangement.floating[.markers])
        try pressClose { panels.windows[.markers]?.contentView }
        wait { panels.windows.isEmpty }
        XCTAssertTrue(panels.windows.isEmpty)
        XCTAssertTrue(panels.defaults.bool(forKey: AnnotationDock.isOpenKey))
        panels.open(.markers)
        XCTAssertEqual(panels.arrangement.floating, [.markers: place])
        panels.returnToDock(.markers)
        XCTAssertEqual(panels.arrangement.docked, AnnotationCategory.allCases)

        for category in AnnotationCategory.allCases { panels.close(category) }
        XCTAssertFalse(panels.defaults.bool(forKey: AnnotationDock.isOpenKey), "the dock closes with its last panel")
    }

    /// A click leaves the document's window in front, with its keys.
    func testFloatingPanelDoesNotTakeTheFront() throws {
        let (panels, keyDocument) = try makePanels()
        keyDocument.model = model(mode: .editing)
        panels.float(.markers, from: AnnotationDockArea())
        wait { panels.windows[.markers] != nil }
        let panel = try XCTUnwrap(panels.windows[.markers])
        XCTAssertTrue(panel.becomesKeyOnlyIfNeeded)
        XCTAssertFalse(panel.canBecomeMain)
        XCTAssertTrue(panel.styleMask.contains(.nonactivatingPanel))
        // Reached with the keyboard (⌃F6).
        XCTAssertTrue(panel.canBecomeKey)
        XCTAssertTrue(panel.collectionBehavior.contains(.fullScreenAuxiliary))
    }
}
