#if os(macOS)
import AppKit
import PDFKit
import SwiftUI
import XCTest
@testable import KaruwazaPDF

/// The choice of a typeface in Add Stamp, made in the sheet itself (SealSheet.swift): what the sheet writes into
/// the stamp depends on how its controls are bound to it, which no test of `Seal` alone sees.
@MainActor
final class SealTypefaceChoiceTests: XCTestCase {
    private var folder: URL!
    private var store: SealStore { SealStore(folder: folder) }

    override func setUp() async throws {
        folder = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    }

    override func tearDown() async throws {
        try? FileManager.default.removeItem(at: folder)
    }

    private func sheet(editing seal: Seal? = nil) async throws -> NSWindow {
        let (model, _) = Fixtures.model(for: Fixtures.document(pages: [{ _ in }]))
        let window = NSWindow(contentRect: NSRect(x: 100, y: 100, width: 640, height: 620), styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = NSHostingView(rootView: SealSheet(model: model, store: store, editing: seal))
        window.orderFrontRegardless()
        try await Task.sleep(for: .milliseconds(300))
        return window
    }

    /// As the sheet names it in the language the tests run in.
    private func title(_ typeface: Seal.Typeface) -> String {
        switch typeface {
        case .mincho: String(localized: "Mincho")
        case .gothic: String(localized: "Gothic")
        case .roundGothic: String(localized: "Round Gothic")
        case .clerical: String(localized: "Clerical")
        }
    }

    /// The segments with the typefaces, looked up each time, as SwiftUI may make them anew.
    private func typefaces(in window: NSWindow) throws -> NSSegmentedControl {
        func inside(_ view: NSView) -> [NSSegmentedControl] { [view as? NSSegmentedControl].compactMap { $0 } + view.subviews.flatMap(inside) }
        return try XCTUnwrap(window.contentView.map(inside)?.first { $0.label(forSegment: 0) == title(.mincho) })
    }

    /// The title of the typeface shown as chosen; nil if none is.
    private func chosen(in window: NSWindow) throws -> String? {
        let control = try typefaces(in: window)
        return control.selectedSegment < 0 ? nil : control.label(forSegment: control.selectedSegment)
    }

    private func choose(_ typeface: Seal.Typeface, in window: NSWindow) async throws {
        let control = try typefaces(in: window)
        let segment = try XCTUnwrap((0..<control.segmentCount).first { control.label(forSegment: $0) == title(typeface) })
        control.selectedSegment = segment
        XCTAssertTrue(control.sendAction(control.action, to: control.target))
        // For SwiftUI to follow.
        try await Task.sleep(for: .milliseconds(200))
    }

    func testEachTypefaceCanBeChosen() async throws {
        let window = try await sheet()
        defer { window.close() }
        var shown = try chosen(in: window)
        XCTAssertEqual(shown, title(.mincho), "the usual one of a square seal")
        for typeface in [Seal.Typeface.gothic, .roundGothic, .clerical, .mincho] {
            try await choose(typeface, in: window)
            shown = try chosen(in: window)
            XCTAssertEqual(shown, title(typeface))
        }
    }

    /// None of the typefaces is shown as chosen while the stamp has a font on this Mac, so one that is has replaced it.
    func testTypefaceTakesThePlaceOfAFontOnThisMac() async throws {
        var seal = Seal()
        seal.text = "みほん"
        seal.fontOnThisMac = "Helvetica"
        let window = try await sheet(editing: seal)
        defer { window.close() }
        var shown = try chosen(in: window)
        XCTAssertNil(shown, "the font is none of the typefaces")

        try await choose(.gothic, in: window)
        shown = try chosen(in: window)
        XCTAssertEqual(shown, title(.gothic))
    }
}
#endif
