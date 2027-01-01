#if os(iOS)
import UIKit
typealias PlatformView = UIView
#else
import AppKit
import PDFKit
typealias PlatformView = NSView
#endif

extension PlatformView {
    /// Puts text still being typed into a form field into the document. PDFKit does that only
    /// when the field ends editing (on iOS; on the Mac, when a Japanese conversion is still
    /// open), and the undo step it makes marks the document as changed a moment later, so this
    /// waits for the mark.
    func finishTyping() async {
        #if os(iOS)
        window?.endEditing(true)
        #else
        (window?.firstResponder as? NSTextView)?.acceptTextBeingConverted()
        window?.makeFirstResponder(nil)
        #endif
        try? await Task.sleep(for: .milliseconds(100))
    }
}

#if os(macOS)
extension NSTextView {
    /// Whether this is where a form field on a page is typed into.
    var isInPageView: Bool {
        sequence(first: self as NSView, next: \.superview).contains { $0 is PDFView }
    }

    /// Takes the text of an open Japanese conversion as it stands, the way the input method does
    /// when it is accepted. A form field left without this shows the text but drops it.
    func acceptTextBeingConverted() {
        guard hasMarkedText() else { return }
        let range = markedRange()
        insertText((string as NSString).substring(with: range), replacementRange: range)
        // The input method must not go on with a conversion that is over.
        inputContext?.discardMarkedText()
    }
}
#endif

#if os(iOS)
/// Closing the open document on iOS without leaving behind what is still being typed. The Back
/// button and Open With (OpenWith.swift) both close a document this way. The screen of a document is a
/// `UIDocumentViewController` from iOS 18 on, and one of SwiftUI's own before.
extension UIViewController {
    private static let finishTypingIdentifier = UIAction.Identifier("KaruwazaPDF.finishTypingBeforeBack")

    /// Puts text still being typed into a form field into the document.
    func finishTyping() async { await viewIfLoaded?.finishTyping() }

    /// Makes the Back button finish the typing before it closes the document. By itself it closes
    /// first; the typed text then counts as a change to a closed document, which was saved only
    /// up to 15 seconds later, and the document opened again before that showed the old text.
    /// Then it asks where to save what cannot be added to the file (`mayClose`).
    func finishTypingBeforeBack(closing document: @escaping () -> UIDocument?) {
        // The document's content can be made again while it stays open; once is enough.
        guard let back = navigationItem.backAction, back.identifier != Self.finishTypingIdentifier else { return }
        navigationItem.backAction = UIAction(title: back.title, image: back.image,
                                             identifier: Self.finishTypingIdentifier) { [weak self] _ in
            Task {
                await self?.finishTyping()
                guard await self?.mayClose(document()) ?? true else { return }
                back.performWithSender(nil, target: nil)
            }
        }
    }

    /// Whether the document may close. Changes that cannot be added to the file were not saved by themselves:
    /// the person saves them under another name, lets them go, or keeps the document open.
    func mayClose(_ document: UIDocument?) async -> Bool {
        guard let document, let file = document.openFile, file.unsavedChanges.hasChangedSinceSave, file.isOnlyWrittenAnew else { return true }
        let name = document.fileURL.deletingPathExtension().lastPathComponent
        switch await askAboutNewFile(for: name, protection: file.passwordProtection.noticeForNewFile) {
        case .cancel: return false
        case .saveAs:
            do {
                guard try await saveAsNewFile(file, name: String(localized: "\(name) copy")) else { return false }
            } catch {
                await tell(String(localized: "The PDF could not be saved."), error.localizedDescription)
                return false
            }
        case .letGo: break
        }
        // Nothing is left to be saved in the original as it closes.
        file.unsavedChanges = UnsavedChanges()
        document.updateChangeCount(.cleared)
        return true
    }

    private enum NewFileAnswer { case saveAs, letGo, cancel }

    private func askAboutNewFile(for name: String, protection: String?) async -> NewFileAnswer {
        await withCheckedContinuation { answer in
            let message = [String(localized: "These changes cannot be added to “\(name)”. The original file stays as it is."), protection]
            let alert = UIAlertController(title: String(localized: "This PDF can only be saved under another name."),
                                          message: message.compactMap { $0 }.joined(separator: "\n\n"), preferredStyle: .alert)
            alert.addAction(UIAlertAction(title: String(localized: "Save As…"), style: .default) { _ in answer.resume(returning: .saveAs) })
            alert.addAction(UIAlertAction(title: String(localized: "Don’t Save"), style: .destructive) { _ in answer.resume(returning: .letGo) })
            alert.addAction(UIAlertAction(title: String(localized: "Cancel"), style: .cancel) { _ in answer.resume(returning: .cancel) })
            topController.present(alert, animated: true)
        }
    }

    private func tell(_ title: String, _ message: String) async {
        await withCheckedContinuation { done in
            let alert = UIAlertController(title: title, message: message, preferredStyle: .alert)
            alert.addAction(UIAlertAction(title: String(localized: "OK"), style: .default) { _ in done.resume() })
            topController.present(alert, animated: true)
        }
    }

    /// Lets the person choose a place and a name for the document. Returns whether it was saved there.
    private func saveAsNewFile(_ file: PDFFileDocument, name: String) async throws -> Bool {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let url = folder.appendingPathComponent(name).appendingPathExtension("pdf")
        let unsavedChanges = file.unsavedChanges
        // They are not saved until the person has chosen the place.
        defer { file.unsavedChanges = unsavedChanges }
        try file.savedData(keepingFile: false).write(to: url)
        let choice = NewFileChoice()
        return await choice.present(url, over: topController)
    }

    /// An open sheet covers the document, so what is asked goes over whatever is on top.
    private var topController: UIViewController {
        var top: UIViewController = self
        while let presented = top.presentedViewController, !presented.isBeingDismissed { top = presented }
        return top
    }
}

/// The system's panel for the place of a new file, and whether the person chose one.
private final class NewFileChoice: NSObject, UIDocumentPickerDelegate {
    private var answer: CheckedContinuation<Bool, Never>?

    func present(_ url: URL, over controller: UIViewController) async -> Bool {
        let picker = UIDocumentPickerViewController(forExporting: [url], asCopy: true)
        picker.delegate = self
        return await withCheckedContinuation { answer in
            self.answer = answer
            controller.present(picker, animated: true)
        }
    }

    func documentPicker(_ controller: UIDocumentPickerViewController, didPickDocumentsAt urls: [URL]) { finish(!urls.isEmpty) }
    func documentPickerWasCancelled(_ controller: UIDocumentPickerViewController) { finish(false) }

    private func finish(_ isSaved: Bool) {
        answer?.resume(returning: isSaved)
        answer = nil
    }
}

@MainActor
extension UIDocument {
    /// What each open document's window shows and saves. SwiftUI keeps it to itself, so the window tells it.
    private static let openFiles = NSMapTable<UIDocument, PDFFileDocument>.weakToWeakObjects()

    var openFile: PDFFileDocument? {
        get { Self.openFiles.object(forKey: self) }
        set { Self.openFiles.setObject(newValue, forKey: self) }
    }
}
#endif
