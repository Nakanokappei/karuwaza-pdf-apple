import PDFKit
import SwiftUI
import XCTest
@testable import KaruwazaPDF

/// What the panels with tools show.
@MainActor
final class ToolPanelsTests: PanelTestCase {
    /// Nothing is said while every panel can be used, nor where there is no page to use one on.
    func testPanelsSayNothingWhereNothingIsForbidden() {
        for model in [model(), ViewerModel(document: PDFDocument())] {
            XCTAssertEqual(AnnotationCategory.allCases.compactMap(model.panelNote), [])
        }
    }

    /// Where the file's permissions are the reason, the panels say so, and those that fill in offer to tell more.
    func testWhatIsForbiddenIsSaid() throws {
        // The bytes, not PDFKit, tell that contents may not be changed, so the file is opened whole.
        let (model, _, _) = try Fixtures.open(RestrictedFixture.allowingAssembly)
        XCTAssertFalse(model.document.allowsCommenting)
        for category in AnnotationCategory.withTools {
            XCTAssertEqual(model.panelNote(for: category), category.isFillingIn ? .fillingInForbidden : .annotatingForbidden, category.rawValue)
        }
        XCTAssertNil(model.panelNote(for: .color))
    }

    /// A panel lists the same in every document: what cannot be used is dimmed, not gone.
    func testPanelsShowTheSameInEveryDocument() throws {
        setScreenReader(true)
        defer { setScreenReader(false) }
        let (restricted, _, _) = try Fixtures.open(RestrictedFixture.allowingAssembly)
        for panel in Panel.allCases {
            guard let category = panel.category else { continue }
            var listed: [[String]] = []
            for model in [model(), restricted] {
                let host = NSHostingView(rootView: ToolPanelContent(model: model, panel: panel) {})
                let window = NSWindow(contentRect: CGRect(x: 0, y: 0, width: 240, height: 700),
                                      styleMask: [.titled], backing: .buffered, defer: false)
                window.isReleasedWhenClosed = false
                window.contentView = host
                defer { window.close() }
                let why = String(localized: "Why Filling In Is Unavailable…")
                wait { !Self.buttons(in: host, withDimmed: true).isEmpty }
                listed.append(Self.buttons(in: host, withDimmed: true).map(\.name).filter { $0 != why })
                if !model.canUse(category) {
                    XCTAssertEqual(Self.buttons(in: host).map(\.name).filter { $0 != why }, [], "\(category)")
                }
            }
            XCTAssertFalse(listed[0].isEmpty, category.rawValue)
            XCTAssertEqual(Set(listed).count, 1, "\(category) \(listed)")
        }
    }

    /// Nothing in a panel is wider than the narrowest column, or it would push the headings of its group, and of
    /// those above and below, out of the window.
    func testContentsFitTheNarrowestColumn() throws {
        let (restricted, _, _) = try Fixtures.open(RestrictedFixture.allowingAssembly)
        for panel in Panel.allCases where panel.sidebarPanel == nil {
            for model in [model(), restricted] {
                let host = NSHostingController(rootView: ToolPanelContent(model: model, panel: panel) {})
                let width = host.sizeThatFits(in: CGSize(width: SidebarWidth.minimum, height: 700)).width
                XCTAssertLessThanOrEqual(width, SidebarWidth.minimum, "\(panel)")
            }
        }
    }
}
