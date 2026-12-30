#if os(macOS)
import AppKit

/// How many files can be open at once in all windows together, a new document counting as one.
///
/// The number is Adobe Acrobat's, found by trying: of 60 files opened together, Acrobat 26 on the Mac
/// opened 50 and told once that it could open no more. With this many tabs in one window the Show Tabs
/// menu of the tab bar still lists them all on a 2560 × 1440 screen without scrolling.
@MainActor
enum OpenFileLimit {
    static let maximum = 50
    /// Set while the windows come back after Quit (`withoutLimit`).
    private static var isLifted = false
    /// The documents read so far, for as long as they are there. AppKit reads several files opened
    /// together before it lists the first among its documents, so its list alone counts too few.
    private static let documentsRead = NSHashTable<NSDocument>.weakObjects()
    /// Whether the person is about to be told or has the alert before them, so that they are told once
    /// for all the files opened together, also those refused only while the alert is up.
    private static var isTelling = false
    /// Tells the person that the limit is reached. Replaced in tests, which cannot answer an alert.
    static var tell: @MainActor () -> Void = showAlert

    /// Whether a document may read its file: always one that is open already and is read again.
    static func allowsReading(_ document: NSDocument) -> Bool {
        if NSDocumentController.shared.documents.contains(document) { return true }
        guard allowsOneMore() else { return false }
        documentsRead.add(document)
        return true
    }

    /// A document closed, which may still be there for a while after.
    static func closed(_ document: NSDocument) {
        documentsRead.remove(document)
    }

    /// Whether one more file may be opened; if not, the person is told.
    ///
    /// The caller then stops as if the person had cancelled (`CocoaError.userCancelled`), for which
    /// AppKit shows no alert of its own: it would show one for each file.
    static func allowsOneMore() -> Bool {
        let documents = NSDocumentController.shared.documents
        // Browse All Versions reads each older version as a document of its own.
        let openCount = Set((documents + documentsRead.allObjects).map(ObjectIdentifier.init)).count
        if isLifted || openCount < maximum || documents.contains(where: \.isBrowsingVersions) { return true }
        if !isTelling {
            isTelling = true
            // Once the files opened together have all been tried.
            DispatchQueue.main.async {
                tell()
                isTelling = false
            }
        }
        return false
    }

    /// Opens files without regard to the limit.
    static func withoutLimit<Result>(_ open: () -> Result) -> Result {
        isLifted = true
        defer { isLifted = false }
        return open()
    }

    private static func showAlert() {
        let alert = NSAlert()
        alert.messageText = String(localized: "No more than \(maximum) files can be open at once")
        alert.informativeText = String(localized: "Close some of the open files, then open the others.")
        alert.runModal()
    }
}
#endif
