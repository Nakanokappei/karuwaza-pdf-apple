import PDFKit
import SwiftUI
import XCTest
@testable import KaruwazaPDF

/// The Mac's annotation panels: what they show in each mode, what is kept, and that the dock leaves
/// the page view alone.
@MainActor
final class AnnotationDockTests: AnnotationPanelTestCase {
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

    /// The folded panels come back from what is kept, without names this version does not know.
    func testFoldedPanelsAreKept() {
        var folded = FoldedPanels()
        folded.categories = [.shapes, .signatureAndSeal]
        XCTAssertEqual(FoldedPanels(rawValue: folded.rawValue), folded)
        XCTAssertEqual(FoldedPanels(rawValue: "Shapes,Unknown").categories, [.shapes])
        XCTAssertEqual(FoldedPanels(rawValue: "").categories, [])
    }

    /// The panels shrink to icons as soon as the pages would have less than 320 points.
    func testDockShrinksToKeepThePagesWide() {
        XCTAssertFalse(AnnotationDock.isIconColumn(inWidth: AnnotationDock.width + 320))
        XCTAssertTrue(AnnotationDock.isIconColumn(inWidth: AnnotationDock.width + 319))
    }

    /// Opening and closing the dock, and Focus, keep the same PDFView, and with it the place.
    func testDockKeepsThePageView() throws {
        let defaults = try defaultsOfItsOwn()
        let model = ViewerModel(document: Fixtures.document(pages: [{ Fixtures.drawText("Text", in: $0) }]))
        let host = NSHostingView(rootView: PDFKitView(model: model)
            .modifier(AnnotationDockBeside(model: model, panels: AnnotationPanels(defaults: defaults, keyDocument: KeyDocumentWindow())))
            .defaultAppStorage(defaults))
        let window = NSWindow(contentRect: CGRect(x: 0, y: 0, width: 900, height: 600),
                              styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = host
        defer { window.close() }

        func settle() {
            RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.3))
            host.layoutSubtreeIfNeeded()
        }
        settle()
        let pdfView = try XCTUnwrap(model.pdfView)
        XCTAssertEqual(pdfView.frame.width, 900, accuracy: 1)

        defaults.set(true, forKey: AnnotationDock.isOpenKey)
        settle()
        XCTAssertTrue(model.pdfView === pdfView)
        XCTAssertEqual(pdfView.frame.width, 900 - AnnotationDock.width, accuracy: 2)

        model.enterFocus()
        settle()
        XCTAssertTrue(model.pdfView === pdfView)
        XCTAssertEqual(pdfView.frame.width, 900, accuracy: 1)

        model.exitFocus()
        window.setContentSize(CGSize(width: 480, height: 600))
        settle()
        XCTAssertTrue(model.pdfView === pdfView)
        XCTAssertGreaterThan(pdfView.frame.width, 420)

        defaults.set(false, forKey: AnnotationDock.isOpenKey)
        settle()
        XCTAssertTrue(model.pdfView === pdfView)
        XCTAssertEqual(pdfView.frame.width, 480, accuracy: 1)
    }

    /// Every button of the panels gives the keys back to the pages, also when VoiceOver presses it:
    /// that runs the button's action without the button its style draws, and with the keys left on
    /// the thumbnails Delete removed a page.
    func testEveryPressReturnsTheKeysToThePages() throws {
        let defaults = try defaultsOfItsOwn()
        for mode in [DocumentMode.viewing, .editing] {
            let model = model(mode: mode)
            /// Holds the keys as the thumbnails do.
            let thumbnails = ThumbnailKeys.KeyView(frame: CGRect(x: 0, y: 0, width: 50, height: 50))
            let panels = AnnotationPanels(defaults: defaults, keyDocument: KeyDocumentWindow())
            // Wide and high enough for all the panels.
            let host = NSHostingView(rootView: HStack(spacing: 0) {
                PDFKitView(model: model)
                AnnotationDock(model: model, isIconColumn: false, panels: panels)
            }.defaultAppStorage(defaults))
            let window = NSWindow(contentRect: CGRect(x: 0, y: 0, width: 700, height: 900),
                                  styleMask: [.titled], backing: .buffered, defer: false)
            window.isReleasedWhenClosed = false
            window.contentView = host
            host.addSubview(thumbnails)
            defer { window.close() }
            wait { model.pdfView != nil }
            let pdfView = try XCTUnwrap(model.pdfView)

            setScreenReader(true)
            defer { setScreenReader(false) }
            // Seven headings with a button to float each, six colors, and what the mode can use.
            let fewestButtons = 20 + 6
            wait { Self.buttons(in: host).count >= fewestButtons }
            var pressed: [String] = []
            for (id, name) in Self.buttons(in: host).map({ ($0.id, $0.name) }) {
                // Looked up again, as a press draws the panels again.
                func press() throws {
                    var button: NSObject?
                    wait {
                        button = Self.buttons(in: host).first { $0.id == id }?.element
                        return button != nil
                    }
                    Self.press(try XCTUnwrap(button, name))
                }
                var pagesHaveKeys: Bool { (window.firstResponder as? NSView)?.isDescendant(of: pdfView) == true }
                window.makeFirstResponder(thumbnails)
                try press()
                wait { pagesHaveKeys }
                XCTAssertTrue(pagesHaveKeys, "\(mode) \(name)")
                // A panel folded by its heading is opened again, for the buttons in it.
                if defaults.string(forKey: AnnotationDock.foldedPanelsKey)?.isEmpty == false { try press() }
                // One that floats is put back, for the same reason.
                for category in panels.arrangement.floating.keys { panels.returnToDock(category) }
                pressed.append(name)
            }
            XCTAssertGreaterThanOrEqual(pressed.count, fewestButtons, "\(mode) \(pressed)")
        }
    }
}
