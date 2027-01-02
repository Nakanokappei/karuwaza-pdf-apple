import PDFKit
import SwiftUI
import XCTest
@testable import KaruwazaPDF

/// Panels with tools out of the columns: a floating one acts on the document in front without keeping the keys or
/// the document.
@MainActor
final class FloatingToolPanelsTests: PanelTestCase {
    /// A window with a document's pages and its panels, too faint to be seen, so that it can be on the
    /// screen without getting in the way.
    private func makeWindow(_ model: ViewerModel, _ panels: Panels, at origin: CGPoint = CGPoint(x: 300, y: 100)) -> NSWindow {
        let host = NSHostingView(rootView: PDFKitView(model: model)
            .modifier(PanelDocks(model: model, panels: panels))
            .defaultAppStorage(panels.defaults))
        let window = NSWindow(contentRect: CGRect(origin: origin, size: CGSize(width: 700, height: 900)),
                              styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = host
        window.alphaValue = 0.01
        return window
    }

    /// Panels of a test's own, following a menu target of its own, and let go of afterwards.
    private func makePanels() throws -> (Panels, KeyDocumentWindow) {
        let keyDocument = KeyDocumentWindow()
        let panels = Panels(defaults: try defaultsOfItsOwn(), keyDocument: keyDocument)
        panels.start()
        addTeardownBlock { @MainActor in
            keyDocument.model = nil
            panels.updateWindows()
        }
        return (panels, keyDocument)
    }

    /// The window a panel floats in.
    private func floatingWindow(of panel: Panel, _ panels: Panels) -> PanelWindow? {
        panels.arrangement.group(of: panel).flatMap { panels.windows[$0.id] }
    }

    private static let withTools = Panel.allCases.filter { $0.category != nil }

    /// A panel kept on a display that is gone comes onto the nearest one.
    func testPanelsStayOnAScreen() {
        let screen = CGRect(x: 0, y: 0, width: 1000, height: 700), size = CGSize(width: 210, height: 100)
        func place(_ x: CGFloat, _ y: CGFloat) -> CGPoint {
            Panels.placeOnScreen(CGPoint(x: x, y: y), size: size, visibleFrames: [screen])
        }
        XCTAssertEqual(place(500, 300), CGPoint(x: 500, y: 300))
        XCTAssertEqual(place(500, 50), CGPoint(x: 500, y: 50))
        XCTAssertEqual(place(2500, 900), CGPoint(x: 790, y: 700))
        XCTAssertEqual(place(-900, -300), CGPoint(x: 0, y: 100))
        XCTAssertEqual(Panels.placeOnScreen(CGPoint(x: 5, y: 5), size: size, visibleFrames: []), CGPoint(x: 5, y: 5))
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
        keyDocument.model = first
        panels.float(.shapes)
        wait { floatingWindow(of: .shapes, panels)?.isVisible == true }

        func pressRectangle() throws {
            // The elements hold the document's model; they go before it is looked whether it went.
            try autoreleasepool {
                var button: NSObject?
                wait {
                    button = floatingWindow(of: .shapes, panels)?.contentView.flatMap { view in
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
        let floating = floatingWindow(of: .shapes, panels)
        keyDocument.model = nil
        keyDocument.model = second
        RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.2))
        XCTAssertTrue(floatingWindow(of: .shapes, panels) === floating)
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
        wait { floatingWindow(of: .shapes, panels)?.isVisible == true }
        XCTAssertNotNil(floatingWindow(of: .shapes, panels))

        // The Lounge's tab, or no window at all.
        keyDocument.model = nil
        wait { panels.windows.isEmpty }
        XCTAssertTrue(panels.windows.isEmpty)
        XCTAssertEqual(panels.arrangement.floating.map(\.group.panels), [[.shapes]])
    }

    /// The window of a document that closes takes its model off the panels too.
    func testClosedDocumentIsLetGoOf() throws {
        let (panels, keyDocument) = try makePanels()
        weak var closed: ViewerModel?
        autoreleasepool {
            let model = model(mode: .editing)
            closed = model
            keyDocument.model = model
            panels.float(.markers)
            wait { floatingWindow(of: .markers, panels)?.isVisible == true }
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
        let panels = Panels(defaults: try defaultsOfItsOwn())
        panels.start()
        panels.float(.markers)
        for document in documents {
            controller.select(document.tab)
            wait { KeyDocumentWindow.shared.model === document.tab.model && floatingWindow(of: .markers, panels) != nil }
            XCTAssertTrue(KeyDocumentWindow.shared.model === document.tab.model)
            XCTAssertNotNil(floatingWindow(of: .markers, panels))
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
        for panel in Self.withTools { panels.float(panel) }
        wait { panels.windows.count == Self.withTools.count }
        var pressed = 0
        for panel in Self.withTools {
            var names: [String] = []
            wait {
                names = floatingWindow(of: panel, panels)?.contentView.map { Self.buttons(in: $0).map(\.id) } ?? []
                return !names.isEmpty
            }
            for name in names {
                window.makeFirstResponder(thumbnails)
                XCTAssertTrue(window.firstResponder === thumbnails)
                var button: NSObject?
                wait {
                    button = floatingWindow(of: panel, panels)?.contentView.flatMap { view in
                        Self.buttons(in: view).first { $0.id == name }?.element
                    }
                    return button != nil
                }
                Self.press(try XCTUnwrap(button, name))
                var pagesHaveKeys: Bool { (window.firstResponder as? NSView)?.isDescendant(of: pdfView) == true }
                wait { pagesHaveKeys }
                XCTAssertTrue(pagesHaveKeys, "\(panel) \(name)")
                pressed += 1
                // Closed, it is brought back for the next button.
                panels.open(panel)
            }
        }
        // A button to close in each, and six colors.
        XCTAssertGreaterThanOrEqual(pressed, 7 + 6)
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
        panels.float(.markers)
        wait { floatingWindow(of: .markers, panels)?.isVisible == true }
        let panel = try XCTUnwrap(floatingWindow(of: .markers, panels))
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

    /// The button in the heading closes a panel, in a column and floating. Opened again it is where it was.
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
        let before = panels.arrangement.right.map(\.panels)
        try pressClose { window.contentView }
        XCTAssertNil(panels.arrangement.group(of: .markers))
        panels.open(.markers)
        XCTAssertEqual(panels.arrangement.right.map(\.panels), before)

        panels.float(.markers)
        let place = try XCTUnwrap(panels.arrangement.floating.first?.frame)
        try pressClose { floatingWindow(of: .markers, panels)?.contentView }
        wait { panels.windows.isEmpty }
        XCTAssertTrue(panels.windows.isEmpty)
        panels.open(.markers)
        XCTAssertEqual(panels.arrangement.floating.map(\.frame), [place])
    }

    /// A click leaves the document's window in front, with its keys.
    func testFloatingPanelDoesNotTakeTheFront() throws {
        let (panels, keyDocument) = try makePanels()
        keyDocument.model = model(mode: .editing)
        panels.float(.markers)
        wait { floatingWindow(of: .markers, panels) != nil }
        let panel = try XCTUnwrap(floatingWindow(of: .markers, panels))
        XCTAssertTrue(panel.becomesKeyOnlyIfNeeded)
        XCTAssertFalse(panel.canBecomeMain)
        XCTAssertTrue(panel.styleMask.contains(.nonactivatingPanel))
        // Reached with the keyboard (⌃F6).
        XCTAssertTrue(panel.canBecomeKey)
        XCTAssertTrue(panel.collectionBehavior.contains(.fullScreenAuxiliary))
    }
}
