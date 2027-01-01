#if os(iOS)
import SwiftUI
import UIKit

/// Opens the PDF another app sends with Open With (Files: touch and hold, Open With, Karuwaza PDF)
/// while Karuwaza PDF is already running, when no new window is made for it.
///
/// SwiftUI's `DocumentGroup` opens such a file when it starts the app, and on an iPad, where the
/// file gets a window of its own. On an iPhone there is only the one window, and there SwiftUI
/// drops the file (seen on iOS 26.2, also in an app with nothing but a `DocumentGroup`): the app
/// comes to the front still showing the old document or the document list. SwiftUI passes the
/// event on to the app's own scene delegate, so this one hands the file to the document list's
/// delegate, which is what a tap on the file in the list does.
///
/// On an iPad a file comes to a window that is already there only when that window asked for it
/// (OpenWithWindowChoice). It normally still shows the file, and nothing needs doing. iPadOS also
/// remembers the choice after the app quit, when the window is back at the document list; the file
/// is then opened there as on an iPhone.
final class OpenWithAppDelegate: NSObject, UIApplicationDelegate {
    func application(_ application: UIApplication, configurationForConnecting session: UISceneSession,
                     options: UIScene.ConnectionOptions) -> UISceneConfiguration {
        let configuration = UISceneConfiguration(name: nil, sessionRole: session.role)
        configuration.delegateClass = OpenWithSceneDelegate.self
        return configuration
    }
}

final class OpenWithSceneDelegate: NSObject, UIWindowSceneDelegate {
    /// The app is started from the menu of its icon.
    func scene(_ scene: UIScene, willConnectTo session: UISceneSession, options: UIScene.ConnectionOptions) {
        guard #available(iOS 18.0, *), let item = options.shortcutItem, let scene = scene as? UIWindowScene else { return }
        Task { await AppIconMenu.open(item, in: scene) }
    }

    /// A document is chosen in that menu while the app is running.
    func windowScene(_ scene: UIWindowScene, performActionFor item: UIApplicationShortcutItem) async -> Bool {
        guard #available(iOS 18.0, *) else { return false }
        await AppIconMenu.open(item, in: scene)
        return true
    }

    func sceneWillResignActive(_ scene: UIScene) { AppIconMenu.update() }

    /// Makes the window's start screen one for opening files. Not earlier: SwiftUI puts its own
    /// Create Document on it after the window enters the foreground (seen on iOS 26.2).
    func sceneDidBecomeActive(_ scene: UIScene) {
        if let scene = scene as? UIWindowScene { StartScreen.setUp(in: scene) }
    }

    func scene(_ scene: UIScene, openURLContexts contexts: Set<UIOpenURLContext>) {
        // Before iOS 18 the document list is built differently; SwiftUI is left to itself there.
        guard #available(iOS 18.0, *) else { return }
        // One window shows one document, so of several files only one can open.
        guard let url = contexts.first(where: { $0.url.isFileURL })?.url,
              let scene = scene as? UIWindowScene,
              let documentScreen = DocumentWindowSwitch.documentScreen(in: scene) else { return }
        Task { await DocumentWindowSwitch.open(url, in: documentScreen) }
    }
}

/// Puts another document in a window in place of the one it shows, as a tap on the file in the
/// document list would. Open With uses it on an iPhone, and the Lounge on both an iPhone and an iPad.
///
/// iOS offers no way to do this. The document window of iOS 18 and later (`UIDocumentViewController`)
/// keeps the document list it came from, and that list's delegate, which SwiftUI provides, opens a
/// document when it is told that one was picked. Everything that relies on that is in here, so
/// that a later iOS that works differently breaks one place; it then says so, and the person opens
/// the document from the document list.
@available(iOS 18.0, *)
@MainActor
enum DocumentWindowSwitch {
    /// Opens `url` in the window of `documentScreen`, or brings up the window that has it open
    /// already (iPad). Says so when it could not.
    static func open(_ url: URL, in documentScreen: UIDocumentViewController) async {
        // The document that is open already stays as it is, with its page and its undo steps.
        if isSameFile(documentScreen.document?.fileURL, url) { return }
        // Two windows on one file would each write over what the other saved.
        if let otherWindow = sceneShowing(url) {
            UIApplication.shared.requestSceneSessionActivation(otherWindow.session, userActivity: nil, options: nil)
            return
        }
        // The delegate is SwiftUI's; without one there is nobody to open the document.
        let documentList = documentScreen.launchOptions.browserViewController
        guard let documentListDelegate = documentList.delegate,
              documentListDelegate.responds(to: #selector(UIDocumentBrowserViewControllerDelegate.documentBrowser(_:didPickDocumentsAt:)))
        else {
            tellNotOpened(url, because: .noDocumentList, over: documentScreen)
            return
        }
        // A document that could not be saved or closed keeps the window, so no edit is lost.
        do throws(NotOpened) {
            try await closeDocument(in: documentScreen)
        } catch .keptOpen {
            return
        } catch {
            tellNotOpened(url, because: error, over: documentScreen)
            return
        }
        documentListDelegate.documentBrowser?(documentList, didPickDocumentsAt: [url])
    }

    /// The screen that shows the document list or the open document in a window.
    static func documentScreen(in scene: UIWindowScene) -> UIDocumentViewController? {
        let root = (scene.keyWindow ?? scene.windows.first)?.rootViewController
        return root.flatMap(documentViewController(in:))
    }

    /// Why the document did not open.
    private enum NotOpened: Error {
        /// The open document has changes that could not be saved.
        case openDocumentNotSaved
        /// The open document was still closing when the wait was over.
        case openDocumentNotClosed
        /// The person chose to stay in the open document.
        case keptOpen
        /// The window has no document list to open it with.
        case noDocumentList
    }

    /// Says that the document did not open and why; otherwise the window would go on showing the
    /// old document as if nothing had been asked for.
    private static func tellNotOpened(_ url: URL, because reason: NotOpened, over documentScreen: UIDocumentViewController) {
        let message = switch reason {
        case .openDocumentNotSaved:
            String(localized: "The changes to the document that is open could not be saved, so it was kept open.")
        case .openDocumentNotClosed:
            String(localized: "The document that was open took too long to close. Open this one from the document list.")
        case .noDocumentList, .keptOpen:
            String(localized: "Open it from the document list.")
        }
        let name = url.deletingPathExtension().lastPathComponent
        tell(String(localized: "“\(name)” could not be opened"), message, over: documentScreen)
    }

    /// Says that a document chosen outside the Lounge is not where it was.
    static func tellNotFound(_ name: String, over documentScreen: UIDocumentViewController) {
        tell(String(localized: "“\(name)” was not found"),
             String(localized: "It may have been deleted, or the disk it is on may not be connected."), over: documentScreen)
    }

    private static func tell(_ title: String, _ message: String, over documentScreen: UIDocumentViewController) {
        let alert = UIAlertController(title: title, message: message, preferredStyle: .alert)
        alert.addAction(UIAlertAction(title: String(localized: "OK"), style: .default))
        // An open sheet covers the document, so the alert goes over whatever is on top.
        var top: UIViewController = documentScreen
        while let presented = top.presentedViewController { top = presented }
        top.present(alert, animated: true)
    }

    /// Saves the open document and goes back to the document list, the way the Back button does.
    /// Opening the new document straight over the old one looks right, but SwiftUI then no longer
    /// saves what is edited in it.
    /// Once this returns, the window is free for another document.
    private static func closeDocument(in documentScreen: UIDocumentViewController) async throws(NotOpened) {
        guard let document = documentScreen.document else {
            await dismissSheet(over: documentScreen)
            return
        }

        // Saved here rather than left to the closing, which would not say that it failed.
        await documentScreen.finishTyping()
        guard await documentScreen.mayClose(documentScreen.document) else { throw .keptOpen }
        if document.hasUnsavedChanges {
            guard await document.autosave() else { throw .openDocumentNotSaved }
        }

        // A sheet on the document goes first; the document list cannot come up under it.
        await dismissSheet(over: documentScreen)
        documentScreen.navigationItem.backAction?.performWithSender(nil, target: nil)

        // A document opened before the list is back on screen comes up as an empty page.
        // UIKit tells nobody when that is, so this looks every 50 ms, for 10 seconds at most.
        for _ in 0..<200 {
            if documentScreen.document == nil, document.documentState.contains(.closed),
               documentScreen.transitionCoordinator == nil { return }
            try? await Task.sleep(for: .milliseconds(50))
        }
        throw .openDocumentNotClosed
    }

    /// Takes away the sheet over a document or over the start screen (the Lounge, Open File), which would
    /// stay in front of the document that opens. The document list stays: on the start screen it is itself
    /// presented. A sheet that is going already is left to itself, as nobody would tell when it is gone.
    private static func dismissSheet(over documentScreen: UIDocumentViewController) async {
        guard let sheet = documentScreen.presentedViewController, !sheet.isBeingDismissed,
              sheet !== documentScreen.launchOptions.browserViewController else { return }
        await withCheckedContinuation { dismissed in
            documentScreen.dismiss(animated: false) { dismissed.resume() }
        }
    }

    /// The other window that shows this file, if one does (iPad).
    private static func sceneShowing(_ url: URL) -> UIWindowScene? {
        UIApplication.shared.connectedScenes.lazy
            .compactMap { $0 as? UIWindowScene }
            .first { isSameFile(documentScreen(in: $0)?.document?.fileURL, url) }
    }

    /// iOS gives the same file's path both with and without "/private" in front.
    private static func isSameFile(_ one: URL?, _ other: URL) -> Bool {
        one?.resolvingSymlinksInPath().path == other.resolvingSymlinksInPath().path
    }

    /// Finds the screen that shows the document list or the open document.
    private static func documentViewController(in controller: UIViewController) -> UIDocumentViewController? {
        if let found = controller as? UIDocumentViewController { return found }
        return controller.children.lazy.compactMap { documentViewController(in: $0) }.first
    }
}

@available(iOS 18.0, *)
extension UIDocumentViewController {
    /// Shows a document's pages again after SwiftUI took them away although it is still open.
    /// To be called when the content of a document left the screen.
    ///
    /// When another app's file starts this one, SwiftUI opens the document and, if that is not
    /// done in about a second, brings up the document list meanwhile. A document that opens while
    /// the list is still sliding in is shown, but once the list is up SwiftUI drops its content
    /// with the list: the window stayed blank, with only the title and the Back button (seen on
    /// iOS 26.2; a large file or a slow first start takes that long). A document that closes is
    /// no longer the screen's document by the time its content goes, which tells the two apart.
    func showAgainIfDropped(_ shownDocument: UIDocument) {
        Task { [weak self] in
            // Made while the list is still on screen, the content often gets two Find fields. As in
            // `DocumentWindowSwitch.closeDocument`, nobody tells when the list is gone, so this
            // looks every 50 ms, for 10 seconds at most.
            for _ in 0..<200 {
                // SwiftUI is still taking the content away at first, so one wait comes before all.
                try? await Task.sleep(for: .milliseconds(50))
                // The document was closed, or the window went away with it.
                guard let self, document === shownDocument, viewIfLoaded?.window != nil,
                      !shownDocument.documentState.contains(.closed) else { return }
                if launchOptions.browserViewController.viewIfLoaded?.window == nil, transitionCoordinator == nil { break }
            }
            // UIKit's own call for "the document is open, show it", which SwiftUI answers by making
            // the content. The document is the same one, so editing and saving go on.
            self?.documentDidOpen()
        }
    }
}

/// Makes the document that is open in this window, when another app sends it again, come to this
/// window instead of a second one (iPad). Two windows on one file would each write over what the
/// other saved. UIKit chooses the window for a sent file by the conditions set on each; SwiftUI's
/// own `handlesExternalEvents` sets none for a document window (seen on iPadOS 26.2).
struct OpenWithWindowChoice: UIViewRepresentable {
    let fileURL: URL?

    func makeUIView(context: Context) -> ChoosingView { ChoosingView() }
    func updateUIView(_ view: ChoosingView, context: Context) { view.fileURL = fileURL }

    final class ChoosingView: UIView {
        /// The window's scene, kept to set its conditions back once the document has closed.
        private weak var documentScene: UIScene?
        var fileURL: URL? { didSet { if fileURL != oldValue { chooseWindow() } } }

        override func didMoveToWindow() {
            super.didMoveToWindow()
            // The document closed: the window is the document list again, with no file of its own.
            if window == nil { documentScene?.activationConditions = UISceneActivationConditions() }
            documentScene = window?.windowScene
            chooseWindow()
        }

        /// UIKit compares the conditions with the sent file's URL as text. The end of it is
        /// enough, as iOS gives the same file's path both with and without "/private" in front.
        private func chooseWindow() {
            guard let documentScene, let fileURL else { return }
            // Earlier systems could not open the file in this window should it have quit meanwhile;
            // see OpenWithSceneDelegate. There the file gets a second window, as before.
            guard #available(iOS 18.0, *) else { return }
            var path = fileURL.path(percentEncoded: true)
            if path.hasPrefix("/private/") { path.removeFirst("/private".count) }
            let conditions = UISceneActivationConditions()
            conditions.prefersToActivateForTargetContentIdentifierPredicate =
                NSPredicate(format: "SELF ENDSWITH %@", path)
            documentScene.activationConditions = conditions
        }
    }
}
#endif
