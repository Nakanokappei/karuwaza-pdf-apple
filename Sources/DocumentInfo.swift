import PDFKit
import SwiftUI

/// The parts of Document Info a person can edit: what the PDF's Info dictionary says the
/// document is called, who wrote it, what it is about and which keywords find it.
struct DocumentInfo: Equatable {
    var title = ""
    var author = ""
    var subject = ""
    /// Keywords as typed, separated by commas. PDFKit writes them as one comma-joined string
    /// and splits that string at the commas when it reads it back, so they show again joined
    /// by ", ".
    var keywords = ""

    /// Reads the editable fields from PDFKit's document attributes.
    init(attributes: [AnyHashable: Any]) {
        title = attributes[PDFDocumentAttribute.titleAttribute] as? String ?? ""
        author = attributes[PDFDocumentAttribute.authorAttribute] as? String ?? ""
        subject = attributes[PDFDocumentAttribute.subjectAttribute] as? String ?? ""
        // PDFKit hands keywords back as an array, but a single string is accepted too.
        switch attributes[PDFDocumentAttribute.keywordsAttribute] {
        case let list as [String]: keywords = list.joined(separator: ", ")
        case let text as String: keywords = text
        default: keywords = ""
        }
    }

    /// The attributes with the editable fields replaced; an empty field removes its entry,
    /// so a cleared title is gone from the file rather than written as an empty string.
    /// Entries PDFKit does not know are left out: given back to it, they make it write none of the
    /// attributes at all, the title just typed included (seen on macOS 26.6). It never writes them anyway.
    func applied(to attributes: [AnyHashable: Any]) -> [AnyHashable: Any] {
        var result = attributes.filter { key, _ in Self.knownAttributes.contains(key) }
        result[PDFDocumentAttribute.titleAttribute] = Self.entry(title)
        result[PDFDocumentAttribute.authorAttribute] = Self.entry(author)
        result[PDFDocumentAttribute.subjectAttribute] = Self.entry(subject)
        // Japanese input gives full-width commas (、 or ，), which separate keywords as well.
        let keywordList = keywords.split(whereSeparator: { ",、，".contains($0) })
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
        result[PDFDocumentAttribute.keywordsAttribute] = keywordList.isEmpty ? nil : keywordList
        return result
    }

    private static var knownAttributes: Set<AnyHashable> { [
        PDFDocumentAttribute.titleAttribute, PDFDocumentAttribute.authorAttribute,
        PDFDocumentAttribute.subjectAttribute, PDFDocumentAttribute.keywordsAttribute,
        PDFDocumentAttribute.creatorAttribute, PDFDocumentAttribute.producerAttribute,
        PDFDocumentAttribute.creationDateAttribute, PDFDocumentAttribute.modificationDateAttribute,
    ] }

    /// The value to store for a typed field: nil for one left blank.
    private static func entry(_ text: String) -> String? {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }
}

extension ViewerModel {
    /// The editable Document Info as the document holds it now.
    var documentInfo: DocumentInfo {
        _ = revision
        return DocumentInfo(attributes: document.documentAttributes ?? [:])
    }

    /// Writes the edited Document Info into the document as one undoable step; the change is
    /// saved with the file. Nothing happens when nothing was changed.
    func setDocumentInfo(_ info: DocumentInfo) {
        let previous = documentInfo
        guard !isLocked, modePermitsEditingDocument(), info != previous else { return }
        document.documentAttributes = info.applied(to: document.documentAttributes ?? [:])
        // Undo writes the previous fields back, and its own undo (Redo) writes these again.
        registerUndo(actionName: String(localized: "Document Info"), isAddedToFile: true) {
            $0.setDocumentInfo(previous)
        }
    }

    /// True when saving with this Document Info writes the whole file anew, which leaves out what
    /// PDFKit does not know. False when nothing was changed, and for a new document, which has no
    /// file to lose anything from.
    func savingRewritesFile(with info: DocumentInfo) -> Bool {
        guard info != documentInfo, let file = document.fileAsRead else { return false }
        return passwordProtection != .unchanged || !file.isKept(document, with: info)
    }

    /// A read-only attribute as text, or nil when the document does not say.
    func documentAttributeText(_ key: PDFDocumentAttribute) -> String? {
        _ = revision
        guard let text = document.documentAttributes?[key] as? String, !text.isEmpty else { return nil }
        return text
    }

    /// A date attribute (Created, Modified), or nil when the document does not say.
    func documentAttributeDate(_ key: PDFDocumentAttribute) -> Date? {
        _ = revision
        return document.documentAttributes?[key] as? Date
    }

    /// The PDF version from the file's header, such as "1.7".
    var pdfVersion: String { "\(document.majorVersion).\(document.minorVersion)" }

    /// The size of the file on disk, or nil for a new document that has not been saved.
    var fileSize: Int64? { fileURL?.fileSizeBytes }
}

/// The Document Info sheet: the editable title, author, subject and keywords, and what the
/// document says about itself that cannot be edited here.
struct DocumentInfoSheet: View {
    let model: ViewerModel
    @State private var info: DocumentInfo
    @Environment(\.dismiss) private var dismiss

    init(model: ViewerModel) {
        self.model = model
        _info = State(initialValue: model.documentInfo)
    }

    var body: some View {
        SheetFrame("Document Info", confirm: "Done", minimumSize: CGSize(width: 420, height: 480),
                   isConfirmDisabled: model.isLocked) {
            model.setDocumentInfo(info)
            dismiss()
        } content: {
            Form {
                // A locked document cannot be read or changed, so it shows only that it is locked.
                if model.isLocked {
                    Text("This document is protected by a password.")
                } else {
                    Section {
                        editableRow("Title", $info.title)
                        editableRow("Author", $info.author)
                        editableRow("Subject", $info.subject)
                        editableRow("Keywords", $info.keywords, prompt: "Separated by commas")
                    } footer: {
                        // Said before Done, while the change can still be left out.
                        if model.savingRewritesFile(with: info) {
                            Text("Saving this change writes the whole file anew. Page labels, attachments, layers and other information may be lost.")
                        }
                    }
                    Section {
                        readOnlyRow("Creator", model.documentAttributeText(.creatorAttribute))
                        readOnlyRow("Producer", model.documentAttributeText(.producerAttribute))
                        dateRow("Created", model.documentAttributeDate(.creationDateAttribute))
                        dateRow("Modified", model.documentAttributeDate(.modificationDateAttribute))
                    }
                    Section {
                        LabeledContent("Pages", value: "\(model.pageCount)")
                        // A new document has no file yet, so its size is not shown.
                        if let size = model.fileSize {
                            LabeledContent("File Size") {
                                Text(size, format: .byteCount(style: .file))
                            }
                        }
                        LabeledContent("PDF Version", value: model.pdfVersion)
                        LabeledContent("Encrypted") {
                            Text(model.document.isEncrypted ? "Yes" : "No")
                        }
                    }
                }
            }
            .formStyle(.grouped)
        }
    }

    /// A field the person can edit, with its name beside it. iOS forms otherwise show a text
    /// field's name only while it is empty, so a filled-in title would lose its label.
    private func editableRow(_ label: LocalizedStringKey, _ text: Binding<String>,
                             prompt: LocalizedStringKey? = nil) -> some View {
        LabeledContent(label) {
            TextField(label, text: text, prompt: prompt.map { Text($0) })
                .labelsHidden()
                .multilineTextAlignment(.trailing)
        }
    }

    /// A row the person can read but not edit; a missing value shows as a dash.
    private func readOnlyRow(_ label: LocalizedStringKey, _ value: String?) -> some View {
        LabeledContent(label) {
            Text(value ?? "—")
                .textSelection(.enabled)
        }
    }

    /// A date row; a missing date shows as a dash.
    private func dateRow(_ label: LocalizedStringKey, _ date: Date?) -> some View {
        LabeledContent(label) {
            if let date {
                Text(date, format: .dateTime)
            } else {
                Text(verbatim: "—")
            }
        }
    }
}

/// The Document Info command, shared by the File menu and the iOS page menu.
struct DocumentInfoButton: View {
    let model: ViewerModel

    var body: some View {
        Button("Document Info…", systemImage: "info.circle") { model.isShowingDocumentInfo = true }
            .disabled(model.isLocked)
    }
}

/// Adds Document Info and Password Protection to the File menu of the focused window.
struct DocumentInfoCommands: Commands {
    @MenuViewerModel private var model

    var body: some Commands {
        CommandGroup(after: .saveItem) {
            Divider()
            // Without a focused document there is nothing to describe.
            if let model {
                DocumentInfoButton(model: model)
                    .keyboardShortcut("i", modifiers: .command)
                // Password Protection describes the file too, so it sits beside Document Info.
                PasswordProtectionButton(model: model)
            } else {
                Button("Document Info…") {}.disabled(true)
                Button("Password Protection…") {}.disabled(true)
            }
        }
    }
}
