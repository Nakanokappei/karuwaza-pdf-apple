import PDFKit
import SwiftUI

// The document's mode, chosen in the status bar (on an iPhone in the page menu), as Word's
// Viewing, Reviewing and Editing, and Organizing besides. The modes are roles, not steps of more and more rights:
//
// - Viewing is for whoever the document is for: reading, selecting, copying and finding, filling
//   in its form, Clear Form, marks (FillMark.swift), text on one line (OneLineText.swift) or
//   in boxes (TextInBoxes.swift) and signing it with Add Signature or Add Seal. No other annotation or page changes.
// - Reviewing is for marking it up: annotations (notes, markup, shapes, drawings) only.
// - Editing is for changing what is on the pages and the document itself: Black Out, Page Numbers &
//   Watermark, Recognize Text, the table of contents, Document Info, Password Protection, and
//   annotations too.
// - Organizing is for the pages as sheets, whatever is on them: inserting, moving, rotating and
//   deleting them. The window shows them all as thumbnails in place of the page view (`showsPageGrid`).
//   No other mode changes pages this way, so that there is one place for it; Editing offers the
//   same commands, and asks to change to Organizing first (`inOrganizing`).
//
// Only Viewing fills in the form. A document opens in Viewing. A mode the file's
// permissions do not allow cannot be chosen.
//
// What each mode allows is decided here only: the menus, buttons and keys ask `canFillForms`,
// `canAnnotate`, `canEditDocument`, `canOrganizePages` and `fillInPlacement`, and the edits themselves ask the same
// before they change anything, so that a key or a drag the menus do not see is refused as well.
// The bookmarks a reader puts on pages belong to no mode: they can be added and deleted in all
// of them (BookmarkEditing.swift).
// Undo and Redo are never refused: a change made in another mode can still be taken back.

/// Viewing, Reviewing, Editing or Organizing: what may be done to the document in its window.
enum DocumentMode: String, CaseIterable, Identifiable {
    case viewing = "Viewing"
    case reviewing = "Reviewing"
    case editing = "Editing"
    case organizing = "Organizing"

    var id: Self { self }
    var title: LocalizedStringKey { LocalizedStringKey(rawValue) }

    var systemImage: String {
        switch self {
        case .viewing: "eye"
        case .reviewing: "text.bubble"
        case .editing: "pencil"
        case .organizing: "square.grid.2x2"
        }
    }

    /// What the mode is for, under its name in the mode menu.
    var explanation: LocalizedStringKey {
        switch self {
        case .viewing: "Read, fill in forms, mark and sign"
        case .reviewing: "Add and change annotations"
        case .editing: "Change what is on the pages, and the document"
        case .organizing: "Insert, move, rotate and delete pages"
        }
    }

    /// Typing into form fields and Clear Form.
    var allowsFillingForms: Bool { self == .viewing }
    /// Marks, text, Add Signature and Add Seal, and moving, resizing or deleting what they placed (FillIn.swift).
    var allowsFillingIn: Bool { self == .viewing }
    /// Adding, changing and deleting annotations.
    var allowsAnnotating: Bool { self == .reviewing || self == .editing }
    /// Changes to what is on the pages and to the document's own properties.
    var allowsEditingDocument: Bool { self == .editing }
    /// Inserting, moving, rotating and deleting pages.
    var allowsOrganizingPages: Bool { self == .organizing }
}

extension ViewerModel {
    /// Whether the file's permissions let this mode be chosen. Viewing always can; Reviewing needs
    /// comments allowed, and Editing what Password Protection counts as editing (changes, page
    /// assembly and comments). Organizing needs page assembly alone, which is that very permission. The permissions password, given in Password Protection, lifts it.
    func permits(_ mode: DocumentMode) -> Bool {
        _ = revision
        switch mode {
        case .viewing: return true
        case .reviewing: return !isLocked && document.allowsCommenting
        case .editing: return !isLocked && PasswordSettings(permissionsOf: document).allowsEditing
        case .organizing: return !isLocked && document.allowsDocumentAssembly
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
            if annotationTool.isFillIn { annotationTool = .selectText }
            fillInTextEntry = nil
        }
        if !documentMode.allowsAnnotating {
            annotationTool = .selectText
            editingComment = nil
            proofreadingEntry = nil
        }
        if !documentMode.allowsEditingDocument, isMarkingBlackOut { cancelBlackOut() }
        if !documentMode.allowsFillingForms { endFormFieldTyping() }
    }

    /// True while a form field can be typed into and Clear Form used.
    var canFillForms: Bool { !isLocked && documentMode.allowsFillingForms }
    /// True while annotations can be added and changed.
    var canAnnotate: Bool { !isLocked && pageCount > 0 && documentMode.allowsAnnotating }
    /// True while what is on the pages and the document's properties can be changed.
    var canEditDocument: Bool { !isLocked && documentMode.allowsEditingDocument }
    /// True while pages can be inserted, moved, rotated and deleted.
    var canOrganizePages: Bool { !isLocked && documentMode.allowsOrganizingPages }
    /// True while the window shows the thumbnails of all pages in place of the page view.
    var showsPageGrid: Bool { canOrganizePages && pageCount > 0 }

    /// Whether the commands that insert, move, rotate and delete pages can be chosen: in
    /// Organizing, and in Editing, where they ask to change to Organizing first.
    var canChoosePageCommands: Bool {
        canOrganizePages || documentMode == .editing && permits(.organizing)
    }

    /// Runs a command that inserts, moves, rotates or deletes pages. In Editing the person is asked
    /// to change to Organizing first (`OrganizingQuestion`); in the other modes nothing happens.
    func inOrganizing(_ command: @escaping @MainActor () -> Void) {
        if canOrganizePages {
            command()
        } else if canChoosePageCommands {
            pageCommandToAskAbout = command
        }
    }

    /// True while Undo or Redo is running, which every mode lets through.
    var isUndoingOrRedoing: Bool {
        undoManager?.isUndoing == true || undoManager?.isRedoing == true
    }

    /// Whether this annotation may be moved, resized, recolored, rewritten or deleted now: any
    /// annotation while annotating, and a mark, text, signature or seal while filling in.
    func canChange(_ annotation: PDFAnnotation) -> Bool {
        if canAnnotate { return true }
        return !isLocked && documentMode.allowsFillingIn && FillInStamp.isFillIn(annotation)
    }

    /// Whether the mode lets this annotation edit through.
    func modePermits(_ edit: AnnotationEdit) -> Bool {
        isUndoingOrRedoing || edit.annotations.allSatisfy(canChange)
    }

    /// Whether the mode lets a change to what is on the pages or the document's properties through.
    func modePermitsEditingDocument() -> Bool {
        isUndoingOrRedoing || canEditDocument
    }

    /// Whether the mode lets this page edit through: pages drawn again, with something new on
    /// them, are Editing's, and every other page edit is Organizing's.
    func modePermits(_ edit: PageEdit) -> Bool {
        if case .replace = edit { return modePermitsEditingDocument() }
        return isUndoingOrRedoing || canOrganizePages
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
        case let .setBounds(annotation, _), let .setColor(annotation, _): [annotation]
        case let .swap(changes): changes.flatMap { [$0.old.annotation, $0.new.annotation] }
        }
    }
}

/// The mode menu: the modes with what each is for; one the permissions forbid is dimmed.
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

/// Asks whether to change to Organizing for a page command chosen in Editing. Given to the view that
/// is on top (`isOnTop`), as the window's panels are.
struct OrganizingQuestion: ViewModifier {
    let model: ViewerModel
    let isOnTop: Bool
    /// Changes to Organizing and runs the command; the person agreed.
    let change: (_ command: @escaping @MainActor () -> Void) -> Void

    func body(content: Content) -> some View {
        content.background {
            Color.clear.alert("Change to Organizing?",
                              isPresented: Binding(get: { isOnTop && model.pageCommandToAskAbout != nil },
                                                   set: { if !$0 { model.pageCommandToAskAbout = nil } }),
                              presenting: model.pageCommandToAskAbout) { command in
                Button("Change and Continue") { change(command) }
                Button("Cancel", role: .cancel) {}
            } message: { _ in
                Text("Pages can be inserted, moved, rotated and deleted only in Organizing.")
            }
        }
    }
}
