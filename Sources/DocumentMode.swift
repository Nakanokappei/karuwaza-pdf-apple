import PDFKit
import SwiftUI

// The document's mode, chosen in the status bar (on an iPhone in the page menu), as Word's
// Viewing, Reviewing and Editing. The modes are roles, not steps of more and more rights:
//
// - Viewing is for whoever the document is for: reading, selecting, copying and finding, filling
//   in its form, Clear Form, marks (FillMark.swift), text on one line (OneLineText.swift) or
//   in boxes (TextInBoxes.swift) and signing it with Add Signature or Add Stamp. No other annotation or page changes.
// - Reviewing is for marking it up: annotations (notes, markup, shapes, drawings) only.
// - Editing is for changing the document itself: pages, Black Out, Page Numbers & Watermark,
//   Recognize Text, the table of contents, Document Info, Password Protection, the shapes and texts of
//   the vertical toolbar (PageObjectTools.swift), and annotations too.
//
// Neither Reviewing nor Editing fills in the form. A document opens in Viewing. A mode the file's
// permissions do not allow cannot be chosen.
//
// What each mode allows is decided here only: the menus, buttons and keys ask `canFillForms`,
// `canAnnotate`, `canEditDocument` and `fillInPlacement`, and the edits themselves ask the same
// before they change anything, so that a key or a drag the menus do not see is refused as well.
// The bookmarks a reader puts on pages belong to no mode: they can be added and deleted in all
// three (BookmarkEditing.swift).
// Undo and Redo are never refused: a change made in another mode can still be taken back.

/// Viewing, Reviewing or Editing: what may be done to the document in its window.
enum DocumentMode: String, CaseIterable, Identifiable {
    case viewing = "Viewing"
    case reviewing = "Reviewing"
    case editing = "Editing"

    var id: Self { self }
    var title: LocalizedStringKey { LocalizedStringKey(rawValue) }

    var systemImage: String {
        switch self {
        case .viewing: "eye"
        case .reviewing: "text.bubble"
        case .editing: "pencil"
        }
    }

    /// What the mode is for, under its name in the mode menu.
    var explanation: LocalizedStringKey {
        switch self {
        case .viewing: "Read, fill in forms, mark and sign"
        case .reviewing: "Add and change annotations"
        case .editing: "Change pages and the document"
        }
    }

    /// Typing into form fields and Clear Form.
    var allowsFillingForms: Bool { self == .viewing }
    /// Marks, text, Add Signature and Add Stamp, and moving, resizing or deleting what they placed (FillIn.swift).
    var allowsFillingIn: Bool { self == .viewing }
    /// Adding, changing and deleting annotations.
    var allowsAnnotating: Bool { self != .viewing }
    /// Changes to pages and to the document's own properties.
    var allowsEditingDocument: Bool { self == .editing }
}

extension ViewerModel {
    /// Whether the file's permissions let this mode be chosen. Viewing always can; Reviewing needs
    /// comments allowed, and Editing what Password Protection counts as editing (changes, page
    /// assembly and comments). The permissions password, given in Password Protection, lifts it.
    func permits(_ mode: DocumentMode) -> Bool {
        _ = revision
        switch mode {
        case .viewing: return true
        case .reviewing: return !isLocked && document.allowsCommenting
        case .editing: return !isLocked && PasswordSettings(permissionsOf: document).allowsEditing
        }
    }

    /// Switches to a mode the permissions allow; any other is ignored.
    func choose(_ mode: DocumentMode) {
        guard permits(mode), mode != documentMode else { return }
        documentMode = mode
    }

    /// Ends what the mode left no longer allows: a drawing tool, a selected annotation, Black
    /// Out under way, and typing in a form field. Called as the mode changes.
    func leaveWhatModeDisallows() {
        if !documentMode.allowsFillingIn {
            if annotationTool.isFillIn { endAnnotationTool() }
            fillInTextEntry = nil
        }
        if !documentMode.allowsAnnotating {
            if !annotationTool.isForReading || pageObjectTool != nil { endAnnotationTool() }
            editingComment = nil
            proofreadingEntry = nil
        }
        if !documentMode.allowsEditingDocument {
            if isMarkingBlackOut { cancelBlackOut() }
            if pageObjectTool?.needsEditing == true { endAnnotationTool() }
            pageObjectTextEntry = nil
        }
        if !documentMode.allowsFillingForms { endFormFieldTyping() }
    }

    /// True while a form field can be typed into and Clear Form used.
    var canFillForms: Bool { !isLocked && documentMode.allowsFillingForms }
    /// True while annotations can be added and changed.
    var canAnnotate: Bool { !isLocked && pageCount > 0 && documentMode.allowsAnnotating }
    /// True while the pages and the document's properties can be changed.
    var canEditDocument: Bool { !isLocked && documentMode.allowsEditingDocument }

    /// True while Undo or Redo is running, which every mode lets through.
    var isUndoingOrRedoing: Bool {
        undoManager?.isUndoing == true || undoManager?.isRedoing == true
    }

    /// Whether this annotation may be moved, resized, recolored, rewritten or deleted now: any
    /// annotation while annotating, and a mark, text, signature or seal while filling in. One that is
    /// locked, in the file or here, never.
    func canChange(_ annotation: PDFAnnotation) -> Bool {
        // Read so that views ask again when something is locked here.
        _ = layerStateCount
        if annotation.isLockedInFile || annotation.isLockedHere { return false }
        // Page objects become part of the page, which only Editing changes.
        if annotation.isPageObject { return canEditDocument }
        if canAnnotate { return true }
        return !isLocked && documentMode.allowsFillingIn && FillInStamp.isFillIn(annotation)
    }

    /// Whether the lock the file has on this annotation can be taken off. A form field's is a setting of the form,
    /// and a link cannot be changed here anyway.
    func canUnlockInFile(_ annotation: PDFAnnotation) -> Bool {
        annotation.isLockedInFile && !annotation.isFieldOrLink
            && (annotation.isPageObject ? canEditDocument : canAnnotate)
    }

    /// Whether the mode lets this annotation edit through.
    func modePermits(_ edit: AnnotationEdit) -> Bool {
        if isUndoingOrRedoing { return true }
        // The order is the page's: filling in does not change what others put there.
        if case .arrange = edit, !canAnnotate { return false }
        // What is locked in the file is what this is for.
        if case let .setFlags(changes) = edit { return changes.allSatisfy { canUnlockInFile($0.annotation) } }
        return edit.annotations.allSatisfy(canChange)
    }

    /// Whether the mode lets a change to the pages or the document's properties through.
    func modePermitsEditingDocument() -> Bool {
        isUndoingOrRedoing || canEditDocument
    }

    /// Takes the keyboard out of a form field being typed in, so the typing ends.
    private func endFormFieldTyping() {
        guard let pdfView else { return }
        #if os(macOS)
        if let window = pdfView.window, (window.firstResponder as? NSView)?.isDescendant(of: pdfView) == true {
            window.makeFirstResponder(pdfView)
        }
        #else
        pdfView.endEditing(true)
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

/// The mode menu: the three modes with what each is for; one the permissions forbid is dimmed.
/// Shared by the status bar, the View menu and the iPhone's page menu.
struct DocumentModeOptions: View {
    let model: ViewerModel

    var body: some View {
        // One toggle per mode rather than a `Picker`: an iOS menu draws a picker's items enabled
        // even when they are disabled, so a mode the permissions forbid looked choosable and did
        // nothing. A menu draws a toggle's check mark and its disabled state on both platforms.
        ForEach(DocumentMode.allCases) { mode in
            Toggle(isOn: Binding(get: { model.documentMode == mode }, set: { isOn in
                if isOn { model.choose(mode) }
            })) {
                // Not a `Label`: a menu shows only the first text of one and drops the explanation.
                Image(systemName: mode.systemImage)
                Text(mode.title)
                Text(mode.explanation)
            }
            .disabled(!model.permits(mode))
        }
    }
}

extension PDFAnnotation {
    /// Whether it is one that is not changed here: a form field belongs to its form, and a link shows nothing by itself.
    var isFieldOrLink: Bool { ["Widget", "Link"].contains(type) }
}
