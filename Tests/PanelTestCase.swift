import PDFKit
import SwiftUI
import XCTest
@testable import KaruwazaPDF

/// What the tests of the panels share.
@MainActor
class PanelTestCase: XCTestCase {
    func model(mode: DocumentMode) -> ViewerModel {
        Fixtures.model(for: Fixtures.document(pages: [{ Fixtures.drawText("Text", in: $0) }]), mode: mode).0
    }

    /// Empty defaults that only the running test reads and writes. With one fixed name, two test runs
    /// at the same time folded and opened the panels under each other, and a button was gone when its
    /// turn came. They are kept in the temporary folder, as the preferences folder would keep an empty
    /// file for each.
    func defaultsOfItsOwn() throws -> UserDefaults {
        let suite = FileManager.default.temporaryDirectory
            .appendingPathComponent("PanelTests-\(UUID().uuidString)").path
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        addTeardownBlock {
            UserDefaults.standard.removePersistentDomain(forName: suite)
            try? FileManager.default.removeItem(atPath: suite + ".plist")
        }
        return defaults
    }

    /// Lets the run loop turn until something has come true, at most five seconds. The keys are given
    /// back on a later turn of the main queue, and SwiftUI draws the panels later too: a fixed short
    /// wait was over before that whenever the main thread was busy for longer.
    func wait(until isTrue: () -> Bool) {
        let end = Date(timeIntervalSinceNow: 5)
        repeat { RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.05)) } while !isTrue() && Date() < end
    }

    /// SwiftUI builds its elements once something reads the screen.
    func setScreenReader(_ isReading: Bool) {
        NSApp.perform(NSSelectorFromString("accessibilitySetValue:forAttribute:"), with: isReading,
                      with: "AXEnhancedUserInterface")
    }

    /// The buttons and toggles that can be pressed under an element, in order, with their names; with the dimmed
    /// ones too if asked.
    /// SwiftUI's elements answer the accessibility methods without declaring the protocol, so they
    /// are asked by name.
    static func buttons(in element: NSObject, withDimmed: Bool = false) -> [(id: String, name: String, element: NSObject)] {
        guard !(element is PDFView), element.responds(to: NSSelectorFromString("accessibilityRole")) else { return [] }
        let role = element.value(forKey: "accessibilityRole") as? String
        let children = element.value(forKey: "accessibilityChildren") as? [NSObject] ?? []
        guard let role, [NSAccessibility.Role.button, .checkBox].map(\.rawValue).contains(role) else {
            return children.flatMap { buttons(in: $0, withDimmed: withDimmed) }
        }
        guard withDimmed || element.value(forKey: "accessibilityEnabled") as? Bool == true else { return [] }
        let name = element.value(forKey: "accessibilityLabel") as? String ?? ""
        // A panel and a tool in it may have the same name (Note), but are of different kinds.
        return [("\(role) \(name)", name, element)]
    }

    static func press(_ button: NSObject) {
        _ = button.perform(NSSelectorFromString("accessibilityPerformPress"))
    }
}
