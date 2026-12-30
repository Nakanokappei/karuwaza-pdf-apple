#if os(iOS)
import ObjectiveC
import UIKit

/// Gives PDFKit's text selection a usable caret place where PDFKit answers with none
/// (check round A3).
///
/// Text selection on iOS is UIKit's text interaction working on PDFKit's document view, which
/// answers UIKit's `UITextInput` questions. On iOS 26.2 that view returns a rect of NaN from
/// `caretRect(for:)` for every place on a page with a note (a text annotation), and on the
/// Table and Grid check PDFs once PDFKit has put their letters in another order, although
/// `firstRect(for:)` and the selection rects of the same text are right. Right after a long
/// press selects a word, UIKit scrolls to show the selection's caret; with NaN the pages jumped
/// to the end of the document, and UIKit then stretched the selection to the place now under
/// the finger, so the selection ran from the pressed word to the last page. Apple's Preview
/// in the same simulator does the same.
///
/// There is no public way to change the document view's answer: PDFKit makes the view and its
/// class is private. So the method is replaced on the class of the view PDFKit actually made,
/// found through the public `PDFView.documentView`, without naming the class. The replacement
/// asks PDFKit first and changes only a NaN answer, building the caret from the rect of the
/// character next to the place, which PDFKit gets right. If a later PDFKit answers correctly,
/// nothing changes.
@MainActor
enum CaretRectFix {
    /// The classes already changed, so each is changed once however many windows open.
    private static var fixedClasses: Set<ObjectIdentifier> = []

    /// Replaces `caretRect(for:)` on the class of the given document view, once per class.
    static func install(on documentView: UIView) {
        // Only a view that answers text questions has a caret to fix.
        guard documentView is UITextInput else { return }
        let viewClass: AnyClass = type(of: documentView)
        guard !fixedClasses.contains(ObjectIdentifier(viewClass)) else { return }
        let selector = #selector(UITextInput.caretRect(for:))
        guard let method = class_getInstanceMethod(viewClass, selector) else { return }
        fixedClasses.insert(ObjectIdentifier(viewClass))

        // The original is kept and called first, so a right answer passes through untouched.
        typealias CaretRect = @convention(c) (AnyObject, Selector, UITextPosition) -> CGRect
        let original = unsafeBitCast(method_getImplementation(method), to: CaretRect.self)
        let replacement: @convention(block) (AnyObject, UITextPosition) -> CGRect = { view, position in
            let answer = original(view, selector, position)
            guard answer.origin.x.isNaN || answer.origin.y.isNaN || answer.size.height.isNaN,
                  let textInput = view as? UITextInput else { return answer }
            // UIKit asks for the caret on the main thread, as for every text interaction.
            return MainActor.assumeIsolated { caretRect(at: position, in: textInput) } ?? answer
        }
        // Replacing the implementation on this class only; if PDFKit's class inherits the method,
        // class_getInstanceMethod returned the superclass's, so it is added to this class instead.
        let block = imp_implementationWithBlock(replacement)
        if !class_addMethod(viewClass, selector, block, method_getTypeEncoding(method)) {
            method_setImplementation(method, block)
        }
    }

    /// A thin caret at the place, built from the character after it, or at the end of the one
    /// before it when nothing follows (the end of the document).
    private static func caretRect(at position: UITextPosition, in textInput: UITextInput) -> CGRect? {
        // The leading edge of the next character is where the caret stands.
        if let next = textInput.position(from: position, offset: 1),
           let range = textInput.textRange(from: position, to: next),
           let rect = usableRect(textInput.firstRect(for: range)) {
            return CGRect(x: rect.minX, y: rect.minY, width: 2, height: rect.height)
        }
        // At the very end, the trailing edge of the last character.
        if let previous = textInput.position(from: position, offset: -1),
           let range = textInput.textRange(from: previous, to: position),
           let rect = usableRect(textInput.firstRect(for: range)) {
            return CGRect(x: rect.maxX, y: rect.minY, width: 2, height: rect.height)
        }
        return nil
    }

    /// The rect, unless it is NaN, infinite or the null rect, none of which places a caret.
    private static func usableRect(_ rect: CGRect) -> CGRect? {
        guard !rect.isNull, !rect.isInfinite,
              rect.origin.x.isFinite, rect.origin.y.isFinite, rect.height.isFinite else { return nil }
        return rect
    }
}
#endif
