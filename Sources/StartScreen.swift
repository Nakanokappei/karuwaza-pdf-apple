#if os(iOS)
import SwiftUI
import UIKit
import UniformTypeIdentifiers

/// The start screen of an iPhone and an iPad: a card with the app's name and two buttons, over the
/// document list.
///
/// It is for opening files. Making a new PDF is not what a phone or a tablet is normally used
/// for, so the Create Document that `DocumentGroup` puts on the card and in the
/// document list is taken away. Pages from other PDFs, images and photos go into a document that is
/// open. On the Mac, New stays.
///
/// UIKit's own properties are set, and not `DocumentGroupLaunchScene`: only they can take Create
/// Document out of the list, and a button set here knows which of an iPad's windows it is in.
@MainActor
enum StartScreen {
    /// Makes the start screen in a window one for opening files. Can be called again at any time.
    static func setUp(in scene: UIWindowScene) {
        if #available(iOS 18.0, *) {
            guard let screen = DocumentWindowSwitch.documentScreen(in: scene) else { return }
            screen.launchOptions.browserViewController.allowsDocumentCreation = false
            // Without a button of the app's own, the card would get Create Document back.
            screen.launchOptions.primaryAction = UIAction(title: String(localized: "Open File")) { [weak screen] _ in
                if let screen { FileChoice.present(over: screen) }
            }
            screen.launchOptions.secondaryAction = UIAction(title: String(localized: "Lounge")) { [weak screen] _ in
                if let screen { presentLounge(over: screen) }
            }
        } else {
            // Before iOS 18 there is no card: the document list is the whole start screen.
            let root = (scene.keyWindow ?? scene.windows.first)?.rootViewController
            root.flatMap(documentList(in:))?.allowsDocumentCreation = false
        }
    }

    /// Shows the Lounge over the start screen. The document chosen in it opens in this window.
    @available(iOS 18.0, *)
    private static func presentLounge(over screen: UIDocumentViewController) {
        let lounge = LoungeView(openDocument: { [weak screen] url in
            guard let screen else { return }
            // Only once the sheet is gone: a document does not open under one.
            screen.dismiss(animated: true) {
                Task { await DocumentWindowSwitch.open(url, in: screen) }
            }
        }, search: LoungeSearch(), shownFileURL: nil)
        let sheet = UIHostingController(rootView: lounge)
        // As large on an iPad as over a document (see `loungeSheetSize`).
        sheet.modalPresentationStyle = .pageSheet
        present(sheet, over: screen)
    }

    /// Presents over whatever is on top: the document list is itself presented over the card.
    @available(iOS 18.0, *)
    fileprivate static func present(_ sheet: UIViewController, over screen: UIDocumentViewController) {
        var top: UIViewController = screen
        while let presented = top.presentedViewController { top = presented }
        top.present(sheet, animated: true)
    }

    private static func documentList(in controller: UIViewController) -> UIDocumentBrowserViewController? {
        if let found = controller as? UIDocumentBrowserViewController { return found }
        return controller.children.lazy.compactMap { documentList(in: $0) }.first
    }
}

/// Open File on the start screen: the system's file picker, whose choice opens in this window.
@available(iOS 18.0, *)
private final class FileChoice: NSObject, UIDocumentPickerDelegate {
    private weak var screen: UIDocumentViewController?
    /// The picker holds its delegate weakly, so the choice under way is kept here.
    private static var current: FileChoice?

    static func present(over screen: UIDocumentViewController) {
        let choice = FileChoice()
        choice.screen = screen
        current = choice
        let picker = UIDocumentPickerViewController(forOpeningContentTypes: PDFFileDocument.readableContentTypes)
        picker.delegate = choice
        StartScreen.present(picker, over: screen)
    }

    func documentPicker(_ controller: UIDocumentPickerViewController, didPickDocumentsAt urls: [URL]) {
        guard let url = urls.first, let screen else { return }
        Task { await DocumentWindowSwitch.open(url, in: screen) }
    }
}
#endif
