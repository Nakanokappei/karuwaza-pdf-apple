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
/// button and Open With (OpenWith.swift) both close a document this way.
extension UIDocumentViewController {
    private static let finishTypingIdentifier = UIAction.Identifier("KaruwazaPDF.finishTypingBeforeBack")

    /// Puts text still being typed into a form field into the document.
    func finishTyping() async { await viewIfLoaded?.finishTyping() }

    /// Makes the Back button finish the typing before it closes the document. By itself it closes
    /// first; the typed text then counts as a change to a closed document, which was saved only
    /// up to 15 seconds later, and the document opened again before that showed the old text.
    func finishTypingBeforeBack() {
        // The document's content can be made again while it stays open; once is enough.
        guard let back = navigationItem.backAction, back.identifier != Self.finishTypingIdentifier else { return }
        navigationItem.backAction = UIAction(title: back.title, image: back.image,
                                             identifier: Self.finishTypingIdentifier) { [weak self] _ in
            Task {
                await self?.finishTyping()
                back.performWithSender(nil, target: nil)
            }
        }
    }
}
#endif
