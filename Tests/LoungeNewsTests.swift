#if os(macOS)
import AppKit
import XCTest
@testable import KaruwazaPDF

/// When the Lounge counts as shown, which is when it has its lists read from GitHub (LoungeNews.swift).
@MainActor
final class LoungeNewsTests: XCTestCase {
    /// Behind a document's tab the Lounge is a hidden view in a window on screen: it must stay silent there.
    func testOnlyALoungeOnScreenCountsAsShown() async throws {
        let window = NSWindow(contentRect: NSRect(x: 100, y: 100, width: 300, height: 200), styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        defer { window.close() }
        let content = try XCTUnwrap(window.contentView)
        let tab = NSView(frame: content.bounds), observer = ShownObserver()
        var shownCount = 0
        observer.action = { shownCount += 1 }
        tab.isHidden = true
        tab.addSubview(observer)
        content.addSubview(tab)
        try await Task.sleep(for: .milliseconds(100))
        XCTAssertEqual(shownCount, 0, "in a window not on screen")

        window.orderFrontRegardless()
        try await Task.sleep(for: .milliseconds(500))
        try XCTSkipUnless(window.occlusionState.contains(.visible), "Something covers the window.")
        XCTAssertEqual(shownCount, 0, "behind a document's tab")

        tab.isHidden = false
        try await Task.sleep(for: .milliseconds(200))
        XCTAssertGreaterThan(shownCount, 0)
        // Back from another app.
        shownCount = 0
        NotificationCenter.default.post(name: NSApplication.didBecomeActiveNotification, object: NSApp)
        try await Task.sleep(for: .milliseconds(200))
        XCTAssertGreaterThan(shownCount, 0)

        // Hidden again before the next turn, as when a window opens with a document.
        shownCount = 0
        tab.isHidden = true
        tab.isHidden = false
        tab.isHidden = true
        try await Task.sleep(for: .milliseconds(200))
        XCTAssertEqual(shownCount, 0)
    }
}
#endif
