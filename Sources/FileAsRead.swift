import Foundation
import PDFKit

/// The file a document was read from, and whether Save can keep it: written again as it is, or with
/// changed Document Info and annotations added to it (AppendedSave.swift). Every other change is still
/// written by PDFKit, which writes the whole file anew and leaves out what it does not know.
///
/// It belongs to the `PDFDocument`, as that is what is edited: Keep My Changes puts the window's
/// document into another `PDFFileDocument`, and the bytes read for that one are not this document's.
/// Touched only on the main thread, like the document.
final class FileAsRead {
    private let contents: Data
    /// True once anything but Document Info and annotations was changed. It stays true when that is undone: PDFKit
    /// does not always put everything back as it was.
    private(set) var hasOtherChanges = false

    /// The password the document was opened with, to read the file again and to encrypt what is added to
    /// it. Empty when it opened without one. It stays in memory only.
    private var password = ""

    /// The annotations each page had when it was read, for the pages where some were changed since.
    private var annotationsAsRead: [ObjectIdentifier: (page: PDFPage, annotations: [PDFAnnotation])] = [:]
    /// The annotations that were changed where they are.
    private var changedAnnotations: Set<ObjectIdentifier> = []

    init(contents: Data) { self.contents = contents }

    /// The document was opened with this password.
    func wasUnlocked(with password: String) {
        self.password = password
        // What was found out about the locked file does not hold any more.
        info = readInfo()
        knownToBeAddedTo = nil
        knownToTakeAnnotations = nil
    }

    func otherChangeWasMade() { hasOtherChanges = true }

    /// Annotations are about to be added to or removed from these pages, or `changed` where they are.
    func annotationsWillChange(on pages: [PDFPage], changed: [PDFAnnotation]) {
        for page in pages where annotationsAsRead[ObjectIdentifier(page)] == nil {
            annotationsAsRead[ObjectIdentifier(page)] = (page, page.annotations)
        }
        // An annotation read from the file is kept alive above, so its identifier stays its own; one that
        // was added is written as a whole anyway.
        changedAnnotations.formUnion(changed.map(ObjectIdentifier.init))
    }

    /// The PDF in a version of the file, opened. Nil when the password does not do that.
    private func opened(_ contents: Data) -> PDFDocument? {
        guard let document = PDFFileDocument.parsedPDF(from: contents),
              !document.isLocked || document.unlock(withPassword: password) else { return nil }
        return document
    }

    private func readInfo() -> DocumentInfo? {
        opened(contents).map { DocumentInfo(attributes: $0.documentAttributes ?? [:]) }
    }

    /// The Document Info the file was read with.
    private lazy var info = readInfo()

    private var knownToBeAddedTo: Bool?
    /// Whether the file can be added to, found out by doing it once.
    private var canBeAddedTo: Bool {
        if let knownToBeAddedTo { return knownToBeAddedTo }
        let canBe = info.map { added($0) != nil } ?? false
        knownToBeAddedTo = canBe
        return canBe
    }

    private var knownToTakeAnnotations: Bool?
    /// Whether changed annotations can be added to the file. False once Save writes it anew for another reason.
    var takesAnnotations: Bool {
        if hasOtherChanges { return false }
        if let knownToTakeAnnotations { return knownToTakeAnnotations }
        var takes = false
        if canBeAddedTo, let original = opened(contents), let file = PDFStructure(contents, password: password) {
            takes = AppendedAnnotations.canBeAdded(to: file, readAs: original)
        }
        knownToTakeAnnotations = takes
        return takes
    }

    /// True when a document whose Document Info becomes `new` is saved with the file kept.
    func isKept(with new: DocumentInfo) -> Bool {
        guard !hasOtherChanges, let info else { return false }
        // As it will be stored: without spaces around it, and so on.
        let stored = DocumentInfo(attributes: new.applied(to: [:]))
        return stored == info || !stored.empties(info) && canBeAddedTo
    }

    /// What Save writes for the document with the file kept, or nil when PDFKit has to write it.
    func savedData(of document: PDFDocument) -> Data? {
        guard !hasOtherChanges, let info, let original = opened(contents), Self.formAndPagesAreAlike(document, original),
              let changes = annotationChanges(in: document, since: original) else { return nil }
        let new = DocumentInfo(attributes: document.documentAttributes ?? [:])
        guard !new.empties(info) else { return nil }
        if changes.isEmpty { return new == info ? contents : added(new) }
        return added(new, changes, of: document, original)
    }

    /// The file with the Document Info added, and the annotations, once it was found to read back as it should.
    private func added(_ new: DocumentInfo, _ changes: [PageAnnotationChanges] = [], of document: PDFDocument? = nil,
                       _ original: PDFDocument? = nil) -> Data? {
        guard let info, let file = PDFStructure(contents, password: password) else { return nil }
        var save = AppendedSave(to: file)
        if let document, let original {
            // PDFKit writes the annotations, as they are now and as they were read, and what differs is taken over.
            guard let now = Self.writtenByPDFKit(document), let before = Self.pagesBefore(changes, in: original),
                  AppendedAnnotations.add(changes, from: now, before: before, to: &save) else { return nil }
            // Edits that were all taken back leave nothing to add.
            if save.isEmpty, new == info { return contents }
        }
        guard save.setInformation(new.entries(changedFrom: info)), let data = save.data(),
              let written = opened(data), written.pageCount == file.pages()?.count,
              DocumentInfo(attributes: written.documentAttributes ?? [:]) == new,
              changes.allSatisfy({ $0.areIn(written) }) else { return nil }
        return data
    }

    /// The pages with annotations changed in place, as they were read, each as PDFKit writes it. The other pages
    /// are taken out of `original` first, which spares writing them, unless its permissions keep them in.
    private static func pagesBefore(_ changes: [PageAnnotationChanges], in original: PDFDocument) -> [Int: AppendedAnnotations.WrittenPage]? {
        let indices = changes.filter { !$0.changed.isEmpty }.map(\.pageIndex)
        if indices.isEmpty { return [:] }
        let pages = indices.compactMap(original.page(at:))
        let needed = Set(indices)
        for index in (0..<original.pageCount).reversed() where !needed.contains(index) { original.removePage(at: index) }
        guard let written = writtenByPDFKit(original), let references = written.structure.pages(),
              references.count == original.pageCount, pages.count == indices.count else { return nil }
        return Dictionary(uniqueKeysWithValues: zip(indices, pages).map { index, page in
            (index, AppendedAnnotations.WrittenPage(structure: written.structure, page: references[original.index(for: page)]))
        })
    }

    /// The whole document as PDFKit writes it, to be read here and never saved. An encrypted one gets a password
    /// for this alone: PDFKit cannot write each kind of encryption with the password the document was opened with.
    private static func writtenByPDFKit(_ document: PDFDocument) -> (structure: PDFStructure, document: PDFDocument)? {
        var password = ""
        var options: [PDFDocumentWriteOption: Any] = [:]
        if document.isEncrypted {
            password = UUID().uuidString
            options = [.ownerPasswordOption: password, .userPasswordOption: password]
        }
        guard let data = document.dataRepresentation(options: options), let structure = PDFStructure(data, password: password),
              let written = PDFDocument(data: data), !written.isLocked || written.unlock(withPassword: password) else { return nil }
        return (structure, written)
    }

    /// What was done to the annotations of each page, or nil when it is not known.
    private func annotationChanges(in document: PDFDocument, since original: PDFDocument) -> [PageAnnotationChanges]? {
        var changes: [PageAnnotationChanges] = []
        for index in 0..<document.pageCount {
            guard let page = document.page(at: index), let originalPage = original.page(at: index) else { return nil }
            let now = page.annotations, before = originalPage.annotations
            let asRead = annotationsAsRead[ObjectIdentifier(page)]?.annotations ?? now
            // Every annotation as read has its place in the file.
            guard asRead.count == before.count, zip(asRead, before).allSatisfy({ $0.type == $1.type }) else { return nil }
            let places = Dictionary(uniqueKeysWithValues: asRead.enumerated().map { (ObjectIdentifier($1), $0) })
            let kept = Set(now.map(ObjectIdentifier.init))
            // The form as a whole knows of its fields, so one cannot only be taken off its page.
            guard asRead.allSatisfy({ $0.type != "Widget" || kept.contains(ObjectIdentifier($0)) }) else { return nil }
            // PDFKit changes the text of a pop-up along with its note's, so the texts are compared too. Form
            // fields are not looked at here: they were found alike.
            let changed = asRead.enumerated().filter { place, annotation in
                kept.contains(ObjectIdentifier(annotation)) && annotation.type != "Widget"
                    && (changedAnnotations.contains(ObjectIdentifier(annotation)) || annotation.contents != before[place].contents)
            }
            let placesNow = Dictionary(uniqueKeysWithValues: now.enumerated().map { (ObjectIdentifier($1), $0) })
            let change = PageAnnotationChanges(
                pageIndex: index, corner: originalPage.bounds(for: .mediaBox).origin, now: now.map { places[ObjectIdentifier($0)] }, changed: Set(changed.map(\.offset)),
                removed: Set(asRead.indices.filter { !kept.contains(ObjectIdentifier(asRead[$0])) }),
                kinds: now.map { $0.type ?? "" }, contents: now.map { $0.contents ?? "" },
                popups: now.map { $0.popup.flatMap { placesNow[ObjectIdentifier($0)] } })
            if !change.isEmpty { changes.append(change) }
        }
        return changes
    }

    /// Whether the forms are filled in alike. PDFKit puts what is typed into a field into the document
    /// by itself, and `ViewerModel.registerUndo` does not hear of it. The pages are compared as well, so
    /// that a change to them that was not registered is not left out of the file.
    private static func formAndPagesAreAlike(_ document: PDFDocument, _ original: PDFDocument) -> Bool {
        guard document.pageCount == original.pageCount else { return false }
        return (0..<document.pageCount).allSatisfy { index in
            guard let page = document.page(at: index), let originalPage = original.page(at: index),
                  page.rotation == originalPage.rotation else { return false }
            let fields = page.annotations.filter { $0.type == "Widget" }
            let originalFields = originalPage.annotations.filter { $0.type == "Widget" }
            return fields.count == originalFields.count && zip(fields, originalFields).allSatisfy {
                $0.widgetStringValue == $1.widgetStringValue && $0.buttonWidgetState == $1.buttonWidgetState
            }
        }
    }
}

extension DocumentInfo {
    /// True when a field that `old` has is empty here. What was removed must be gone from the file, and
    /// adding to the file would leave it there.
    fileprivate func empties(_ old: DocumentInfo) -> Bool {
        Self.fields.contains { self[keyPath: $0.value].isEmpty && !old[keyPath: $0.value].isEmpty }
    }

    /// The entries of the information dictionary that differ from `old`, by their names in the file.
    fileprivate func entries(changedFrom old: DocumentInfo) -> [String: String] {
        Self.fields.mapValues { self[keyPath: $0] }.filter { key, text in text != old[keyPath: Self.fields[key]!] }
    }

    private static var fields: [String: KeyPath<DocumentInfo, String>] {
        ["Title": \.title, "Author": \.author, "Subject": \.subject, "Keywords": \.keywords]
    }
}

extension PDFDocument {
    nonisolated(unsafe) private static var fileAsReadKey: UInt8 = 0

    /// The file this document was read from; nil for a new one.
    var fileAsRead: FileAsRead? {
        get { objc_getAssociatedObject(self, &Self.fileAsReadKey) as? FileAsRead }
        set { objc_setAssociatedObject(self, &Self.fileAsReadKey, newValue, .OBJC_ASSOCIATION_RETAIN_NONATOMIC) }
    }
}
