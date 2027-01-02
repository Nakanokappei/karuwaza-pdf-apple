import PDFKit
import SwiftUI
import XCTest
@testable import KaruwazaPDF

/// What the panels with tools show in each mode.
@MainActor
final class ToolPanelsTests: PanelTestCase {
    /// A panel says which mode it belongs to exactly while it cannot be used.
    func testPanelsNameTheModeTheyNeed() {
        for mode in DocumentMode.allCases {
            let model = model(mode: mode)
            for category in AnnotationCategory.allCases {
                let note = model.panelNote(for: category)
                XCTAssertEqual(note == nil, model.canUse(category), "\(mode) \(category)")
                XCTAssertNotEqual(note, .forbidden, "\(mode) \(category)")
            }
        }
        XCTAssertEqual(model(mode: .viewing).panelNote(for: .shapes), .usableInReviewingAndEditing)
        XCTAssertEqual(model(mode: .editing).panelNote(for: .fillIn), .usableInViewing)
    }

    /// Where the file's permissions are the reason, the filling-in panels offer to say so.
    func testForbiddenFillingInCanBeExplained() throws {
        let document = try XCTUnwrap(PDFDocument(data: RestrictedFixture.allowingAssembly))
        // The bytes, not PDFKit, tell that contents may not be changed, so the file is opened whole.
        let (model, _, _) = try Fixtures.open(RestrictedFixture.allowingAssembly)
        XCTAssertFalse(document.allowsCommenting)
        model.documentMode = .viewing
        XCTAssertEqual(model.panelNote(for: .fillIn), .forbidden)
        XCTAssertEqual(model.panelNote(for: .signatureAndSeal), .forbidden)
        XCTAssertEqual(model.panelNote(for: .markers), .usableInReviewingAndEditing)
    }

    /// A panel lists the same in every mode: what cannot be used is dimmed, not gone.
    func testPanelsShowTheSameInEveryMode() throws {
        setScreenReader(true)
        defer { setScreenReader(false) }
        for panel in Panel.allCases {
            guard let category = panel.category else { continue }
            var listed: [[String]] = []
            for mode in DocumentMode.allCases {
                let model = model(mode: mode)
                let host = NSHostingView(rootView: ToolPanelContent(model: model, panel: panel) {})
                let window = NSWindow(contentRect: CGRect(x: 0, y: 0, width: 240, height: 700),
                                      styleMask: [.titled], backing: .buffered, defer: false)
                window.isReleasedWhenClosed = false
                window.contentView = host
                defer { window.close() }
                wait { !Self.buttons(in: host, withDimmed: true).isEmpty }
                listed.append(Self.buttons(in: host, withDimmed: true).map(\.name))
                if !model.canUse(category) {
                    XCTAssertEqual(Self.buttons(in: host).map(\.name), [], "\(mode) \(category)")
                }
            }
            XCTAssertFalse(listed[0].isEmpty, category.rawValue)
            XCTAssertEqual(Set(listed).count, 1, "\(category) \(listed)")
        }
    }

    /// Nothing in a panel is wider than the narrowest column, or it would push the headings of its group, and of
    /// those above and below, out of the window.
    func testContentsFitTheNarrowestColumn() {
        for panel in Panel.allCases where panel.sidebarPanel == nil {
            for mode in DocumentMode.allCases {
                let host = NSHostingController(rootView: ToolPanelContent(model: model(mode: mode), panel: panel) {})
                let width = host.sizeThatFits(in: CGSize(width: SidebarWidth.minimum, height: 700)).width
                XCTAssertLessThanOrEqual(width, SidebarWidth.minimum, "\(panel) \(mode)")
            }
        }
    }
}
