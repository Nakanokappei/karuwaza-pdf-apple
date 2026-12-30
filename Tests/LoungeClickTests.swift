#if os(macOS)
import AppKit
import SwiftUI
import XCTest
@testable import KaruwazaPDF

/// What clicks do to a file in the Lounge: one selects it, and two open it (LoungeSharing.swift).
@MainActor
final class LoungeClickTests: XCTestCase {
    @Observable
    final class Record {
        var selection: Set<Int> = []
        var opened: [Int] = []
        var clicks: [LoungeClick] = []
        var isSelected = false
    }

    /// Three rows, as the Lounge's list has them.
    private struct Rows: View {
        @Bindable var record: Record

        var body: some View {
            List(selection: $record.selection) {
                ForEach(0..<3, id: \.self) { row in
                    Text(verbatim: "Row \(row)")
                        .frame(maxWidth: .infinity, minHeight: 30)
                        .modifier(LoungeFileMouse(open: { record.opened.append(row) }, files: { [] }))
                }
            }
        }
    }

    private struct Picture: View {
        let record: Record

        var body: some View {
            Color.gray.modifier(LoungeFileMouse(open: { record.opened.append(0) }, files: { [] }, isSelected: record.isSelected) {
                record.clicks.append($0)
                record.isSelected = true
            })
        }
    }

    private func window(showing view: some View) async throws -> NSWindow {
        let window = NSWindow(contentRect: NSRect(x: 100, y: 100, width: 300, height: 200), styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = NSHostingView(rootView: view)
        window.orderFrontRegardless()
        try await Task.sleep(for: .milliseconds(300))
        return window
    }

    private func views<Kind: NSView>(_ kind: Kind.Type, in window: NSWindow) -> [Kind] {
        func inside(_ view: NSView) -> [Kind] { [view as? Kind].compactMap { $0 } + view.subviews.flatMap(inside) }
        return window.contentView.map(inside) ?? []
    }

    /// Given to the view itself: AppKit holds back the clicks of an app that is behind another one, as this one
    /// can be while it is tested.
    private func click(_ view: LoungeRowMouse.MouseView, count: Int = 1, _ modifiers: NSEvent.ModifierFlags = []) async throws {
        let place = view.convert(NSPoint(x: view.bounds.midX, y: view.bounds.midY), to: nil)
        func event(_ type: NSEvent.EventType) throws -> NSEvent {
            try XCTUnwrap(NSEvent.mouseEvent(with: type, location: place, modifierFlags: modifiers, timestamp: 0,
                                             windowNumber: view.window?.windowNumber ?? 0, context: nil, eventNumber: 0,
                                             clickCount: count, pressure: 1))
        }
        view.mouseDown(with: try event(.leftMouseDown))
        view.mouseUp(with: try event(.leftMouseUp))
        // For SwiftUI to follow.
        try await Task.sleep(for: .milliseconds(150))
    }

    func testAClickSelectsARowAndADoubleClickOpensIt() async throws {
        let record = Record(), window = try await window(showing: Rows(record: record))
        defer { window.close() }
        let table = try XCTUnwrap(views(NSTableView.self, in: window).first)
        let rows = views(LoungeRowMouse.MouseView.self, in: window).sorted { table.row(for: $0) < table.row(for: $1) }
        XCTAssertEqual(rows.count, 3)

        try await click(rows[0])
        XCTAssertEqual(record.selection, [0])
        XCTAssertEqual(record.opened, [])
        XCTAssertTrue(window.firstResponder === table, "the keys go on from the row")

        // One of several is then selected alone.
        table.selectRowIndexes([table.row(for: rows[0]), table.row(for: rows[1])], byExtendingSelection: false)
        try await Task.sleep(for: .milliseconds(150))
        XCTAssertEqual(record.selection, [0, 1])
        try await click(rows[1])
        XCTAssertEqual(record.selection, [1])
        XCTAssertEqual(record.opened, [])

        try await click(rows[2])
        try await click(rows[2], count: 2)
        XCTAssertEqual(record.selection, [2])
        XCTAssertEqual(record.opened, [2])
    }

    func testAClickSelectsAPictureAndADoubleClickOpensIt() async throws {
        let record = Record(), window = try await window(showing: Picture(record: record))
        defer { window.close() }
        let picture = try XCTUnwrap(views(LoungeRowMouse.MouseView.self, in: window).first)
        try await click(picture)
        XCTAssertEqual(record.clicks, [.alone])
        XCTAssertEqual(record.opened, [])
        try await click(picture, count: 2)
        XCTAssertEqual(record.opened, [0])
        XCTAssertEqual(record.clicks, [.alone])
        try await click(picture, .command)
        try await click(picture, .shift)
        XCTAssertEqual(record.clicks, [.alone, .toggling, .extending])
        XCTAssertEqual(record.opened, [0])
    }
}
#endif
