import PDFKit

// What may be done to a document. There are no modes to choose: reading, filling in and signing, annotating,
// and changing pages and the document are all there at once, and the tool that is picked says what a click or
// a drag does. Only the file's permissions take something away, and the permissions password, given in
// Password Protection, lifts them.
//
// It is decided here only: the menus, buttons and keys ask `canFillForms`, `canAnnotate`, `canEditDocument`
// and `fillInPlacement` (FillIn.swift), and the edits themselves ask the same before they change anything, so
// that a key or a drag the menus do not see is refused as well. Undo and Redo are never refused.

extension ViewerModel {
    /// True while a form field can be typed into and Clear Form used.
    var canFillForms: Bool { !isLocked }

    /// True while annotations can be added and changed.
    var canAnnotate: Bool {
        // Giving the permissions password changes the document without SwiftUI seeing it.
        _ = revision
        return !isLocked && pageCount > 0 && document.allowsCommenting
    }

    /// True while the pages, page objects, the bookmarks and the document's properties can be changed: what
    /// Password Protection counts as editing (changes, page assembly and comments).
    var canEditDocument: Bool { !isLocked && !isEditingForbidden }

    /// True when the file's permissions are what keeps an open document from being changed.
    var isEditingForbidden: Bool {
        _ = revision
        return !isLocked && !PasswordSettings(permissionsOf: document).allowsEditing
    }

    /// True while Undo or Redo is running, which is always let through.
    var isUndoingOrRedoing: Bool {
        undoManager?.isUndoing == true || undoManager?.isRedoing == true
    }

    /// Whether this annotation may be moved, resized, recolored, rewritten or deleted now. One that is
    /// locked, in the file or here, never.
    func canChange(_ annotation: PDFAnnotation) -> Bool {
        // Read so that views ask again when something is locked here.
        _ = layerStateCount
        if annotation.isLockedInFile || annotation.isLockedHere { return false }
        // Page objects become part of the page.
        return annotation.isPageObject ? canEditDocument : canAnnotate
    }

    /// Whether the lock the file has on this annotation can be taken off. A form field's is a setting of the form,
    /// and a link cannot be changed here anyway.
    func canUnlockInFile(_ annotation: PDFAnnotation) -> Bool {
        annotation.isLockedInFile && !annotation.isFieldOrLink
            && (annotation.isPageObject ? canEditDocument : canAnnotate)
    }

    /// Whether this annotation edit is let through.
    func permits(_ edit: AnnotationEdit) -> Bool {
        if isUndoingOrRedoing { return true }
        // What is locked in the file is what this is for.
        if case let .setFlags(changes) = edit { return changes.allSatisfy { canUnlockInFile($0.annotation) } }
        return edit.annotations.allSatisfy(canChange)
    }

    /// Whether a change to the pages, the bookmarks or the document's properties is let through.
    var permitsEditingDocument: Bool { isUndoingOrRedoing || canEditDocument }

    /// Ends the typing in a form field, so that its text is in the document. Called before pages are changed
    /// or drawn again: the text would otherwise go to the page that is replaced, and be lost.
    func endFormFieldTyping() {
        guard isTypingInFormField, let pdfView else { return }
        #if os(macOS)
        (pdfView.window?.firstResponder as? NSTextView)?.acceptTextBeingConverted()
        pdfView.window?.makeFirstResponder(pdfView)
        #else
        pdfView.endEditing(true)
        // PDFKit takes its text view off the page only when the page is tapped. Left there, it hides the text of the
        // field once the page is turned (seen on iOS 26.2). It goes with the page view, which is made anew here.
        pdfView.drawPagesAgain()
        #endif
    }
}

extension AnnotationEdit {
    /// The annotations the edit changes.
    var annotations: [PDFAnnotation] {
        switch self {
        case let .add(placed), let .remove(placed): placed.map(\.annotation)
        case let .setContents(texts): texts.map(\.annotation)
        case let .setFlags(changes): changes.map(\.annotation)
        case let .setBounds(annotation, _), let .setColor(annotation, _), let .setName(annotation, _): [annotation]
        case let .swap(changes): changes.flatMap { [$0.old.annotation, $0.new.annotation] }
        case let .arrange(annotation, _, _): [annotation]
        }
    }
}

extension PDFAnnotation {
    /// Whether it is one that is not changed here: a form field belongs to its form, and a link shows nothing by itself.
    var isFieldOrLink: Bool { ["Widget", "Link"].contains(type) }
}
