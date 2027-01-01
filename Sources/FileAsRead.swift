import Foundation
import PDFKit

/// The file a document was read from, and whether Save can keep it: written again as it is, or with
/// changed Document Info, annotations, bookmarks, pages and form fields added to it
/// (AppendedSave.swift). Every other change is still written by PDFKit, which writes the whole file
/// anew and leaves out what it does not know.
///
/// It belongs to the `PDFDocument`, as that is what is edited: Keep My Changes puts the window's
/// document into another `PDFFileDocument`, and the bytes read for that one are not this document's.
/// Touched only on the main thread, like the document.
final class FileAsRead {
    private let contents: Data
    /// The bytes of the file itself. `contents` differs from them where page objects were lifted out of the
    /// pages (PageObjectFile.swift).
    private let original: Data
    /// True once anything was changed that is not added to the file. It stays true when that is undone: PDFKit
    /// does not always put everything back as it was.
    private(set) var hasOtherChanges = false

    /// Whether the file may be written anew where it is: Karuwaza PDF wrote it that way itself, when the document
    /// was saved under another name. Any other file is left as it was (`PDFFileDocument.isOnlyWrittenAnew`).
    var mayBeWrittenAnew = false

    #if os(macOS)
    /// Whether the file was found to have no layers that can be listed, so that it is not read for them again.
    var hasNoPDFLayers = false

    /// The layers of the PDF itself (PDFLayers.swift).
    func pdfLayers() -> PDFLayers? {
        PDFStructure(contents, password: password).flatMap { PDFLayers(file: $0, password: password) }
    }
    #endif

    /// The password the document was opened with, to read the file again and to encrypt what is added to
    /// it. Empty when it opened without one. It stays in memory only.
    private(set) var password = ""

    /// The annotations each page had when it was read, for the pages where some were changed since.
    private var annotationsAsRead: [ObjectIdentifier: (page: PDFPage, annotations: [PDFAnnotation])] = [:]
    /// The annotations that were changed where they are.
    private var changedAnnotations: Set<ObjectIdentifier> = []

    /// The bookmarks as they were read, by their paths, once some were changed. Holding them keeps their
    /// identifiers their own.
    private var bookmarksAsRead: [[Int]: PDFOutline]?
    /// The pages as they were read, in their order, once some were changed.
    private var pagesAsRead: [PDFPage]?
    /// The place in the file of those pages, and of each page drawn again for one of them.
    private var pagePlaces: [ObjectIdentifier: (page: PDFPage, place: Int)] = [:]

    init(contents: Data, original: Data? = nil) {
        self.contents = contents
        self.original = original ?? contents
    }

    /// The document was opened with this password.
    func wasUnlocked(with password: String) {
        self.password = password
        // What was found out about the locked file does not hold any more.
        info = readInfo()
        fieldsAsRead = readFields()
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

    /// Bookmarks are about to be added, removed, moved or renamed.
    func bookmarksWillChange(in document: PDFDocument) {
        if bookmarksAsRead == nil { bookmarksAsRead = AppendedBookmarks.bookmarks(of: document) }
    }

    /// Pages are about to be changed, some of them `replaced` by ones drawn again.
    func pagesWillChange(in document: PDFDocument, replaced: [PageReplacement]) {
        if pagesAsRead == nil {
            let pages = (0..<document.pageCount).compactMap(document.page)
            pagesAsRead = pages
            for (place, page) in pages.enumerated() { pagePlaces[ObjectIdentifier(page)] = (page, place) }
        }
        // Taking a step back, the new page is one that is known.
        for replacement in replaced where pagePlaces[ObjectIdentifier(replacement.new)] == nil {
            guard let place = pagePlaces[ObjectIdentifier(replacement.old)]?.place else { continue }
            pagePlaces[ObjectIdentifier(replacement.new)] = (replacement.new, place)
            annotationsAreCopied(from: replacement.old, to: replacement.new)
        }
    }

    /// The annotations of a page drawn again are copies, which stand for those in the file.
    private func annotationsAreCopied(from old: PDFPage, to new: PDFPage) {
        let onOld = old.annotations.filter { $0.type != "Popup" }, onNew = new.annotations.filter { $0.type != "Popup" }
        // When they do not match, those in the file count as removed and these as added.
        guard onOld.count == onNew.count, zip(onOld, onNew).allSatisfy({ $0.type == $1.type }) else { return }
        var copies: [ObjectIdentifier: PDFAnnotation] = [:]
        for (annotation, copy) in zip(onOld, onNew) {
            copies[ObjectIdentifier(annotation)] = copy
            // PDFKit makes the copy of a note a pop-up of its own.
            if let popup = annotation.popup, let newPopup = copy.popup, new.annotations.contains(where: { $0 === newPopup }) {
                copies[ObjectIdentifier(popup)] = newPopup
            }
        }
        let asRead = annotationsAsRead[ObjectIdentifier(old)]?.annotations ?? old.annotations
        annotationsAsRead[ObjectIdentifier(old)] = (old, asRead)
        // One that was deleted before stays in the list and is on no page.
        annotationsAsRead[ObjectIdentifier(new)] = (new, asRead.map { copies[ObjectIdentifier($0)] ?? $0 })
        changedAnnotations.formUnion(copies.filter { changedAnnotations.contains($0.key) }.values.map(ObjectIdentifier.init))
    }

    /// The pages of the document with their places in the file, or nil when that is not known.
    private func pages(of document: PDFDocument) -> [AppendedPages.Page]? {
        guard let pagesAsRead else {
            return (0..<document.pageCount).compactMap { index in
                document.page(at: index).map { .init(page: $0, placeInFile: index, isDrawnAgain: false) }
            }
        }
        return (0..<document.pageCount).compactMap(document.page).map { page in
            let place = pagePlaces[ObjectIdentifier(page)]?.place
            return .init(page: page, placeInFile: place, isDrawnAgain: place.map { pagesAsRead[$0] !== page } ?? false)
        }
    }

    /// What the form fields of each page held when the file was read, in the order of the page's annotations.
    private lazy var fieldsAsRead = readFields()

    private func readFields() -> [[FieldContent]] {
        guard let original = opened(contents) else { return [] }
        return (0..<original.pageCount).map { original.page(at: $0)?.annotations.filter { $0.type == "Widget" }.map(FieldContent.init) ?? [] }
    }

    /// What one form field holds. PDFKit puts what is typed into a field into the document by itself, and
    /// `ViewerModel.registerUndo` does not hear of it, so the fields are compared with the file.
    private struct FieldContent: Equatable {
        let isButton: Bool
        let text: String
        let state: PDFWidgetCellState

        init(_ field: PDFAnnotation) {
            isButton = field.widgetFieldType == .button
            (text, state) = (field.widgetStringValue ?? "", field.buttonWidgetState)
        }
    }

    /// The form fields that hold something else than in the file, or nil when they cannot be told apart.
    private func fieldChanges(on pages: [AppendedPages.Page]) -> [(change: FormFieldChange, isEmptied: Bool)]? {
        var changes: [(FormFieldChange, Bool)] = []
        for (index, page) in pages.enumerated() {
            guard let place = page.placeInFile else { continue }
            let annotations = page.page.annotations, fields = annotations.filter { $0.type == "Widget" }
            guard place < fieldsAsRead.count, fields.count == fieldsAsRead[place].count else { return nil }
            let asRead = annotationsAsRead[ObjectIdentifier(page.page)]?.annotations ?? annotations
            for (field, before) in zip(fields, fieldsAsRead[place]) {
                let now = FieldContent(field)
                // The other buttons of a choice are told of the change, but do not look otherwise.
                guard now.isButton ? now.state != before.state : now.text != before.text else { continue }
                guard let nowPlace = annotations.firstIndex(where: { $0 === field }),
                      let placeInFile = asRead.firstIndex(where: { $0 === field }) else { return nil }
                changes.append((.init(pageIndex: index, pageInFile: place, place: nowPlace, placeInFile: placeInFile,
                                      content: now.isButton ? .button(isOn: now.state == .onState) : .text(now.text)), !now.isButton && now.text.isEmpty))
            }
        }
        return changes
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

    /// Whether Save can keep the file for the document as it is now. Found out by doing it.
    func canBeKept(for document: PDFDocument) -> Bool { keptData(of: document) != nil }

    /// What Save writes for the document with the file kept, or nil when PDFKit has to write it.
    func savedData(of document: PDFDocument) -> Data? {
        let kept = keptData(of: document)
        // Unchanged, the file stays as it was before its page objects were lifted out.
        return kept == contents ? original : kept
    }

    private func keptData(of document: PDFDocument) -> Data? {
        guard !hasOtherChanges, let info, let original = opened(contents), let pages = pages(of: document),
              Set(pages.compactMap(\.placeInFile)) == Set(0..<original.pageCount), let fields = fieldChanges(on: pages), !fields.contains(where: \.isEmptied),
              let changes = annotationChanges(on: pages, since: original) else { return nil }
        let new = DocumentInfo(attributes: document.documentAttributes ?? [:])
        guard !new.empties(info) else { return nil }
        if changes.isEmpty, fields.isEmpty, bookmarksAsRead == nil, pagesAsRead == nil, AppendedPages.areAlike(document, original) {
            return new == info ? contents : added(new)
        }
        return added(new, .init(document: document, original: original, pages: pages, annotations: changes, fields: fields.map(\.change)))
    }

    /// What was changed besides Document Info.
    private struct Changes {
        let document: PDFDocument
        /// The document as it was read, once more.
        let original: PDFDocument
        let pages: [AppendedPages.Page]
        let annotations: [PageAnnotationChanges]
        let fields: [FormFieldChange]
    }

    /// The file with the Document Info and the other changes added, once it was found to read back as it should.
    private func added(_ new: DocumentInfo, _ changes: Changes? = nil) -> Data? {
        guard let info, let file = PDFStructure(contents, password: password) else { return nil }
        var save = AppendedSave(to: file)
        if let changes {
            guard add(changes, to: &save), save.raiseVersionForTextMarkup() else { return nil }
            // Edits that were all taken back leave nothing to add.
            if save.isEmpty, new == info { return contents }
        }
        guard save.setInformation(new.entries(changedFrom: info)), let data = save.data(),
              let written = opened(data), DocumentInfo(attributes: written.documentAttributes ?? [:]) == new else { return nil }
        guard let changes else { return written.pageCount == file.pages()?.count ? data : nil }
        guard AppendedPages.areAlike(changes.document, written), changes.annotations.allSatisfy({ $0.areIn(written) }),
              changes.fields.isEmpty || Self.fieldsAreAlike(changes.document, written),
              bookmarksAsRead == nil || AppendedBookmarks.areAlike(changes.document, written) else { return nil }
        return data
    }

    private func add(_ changes: Changes, to save: inout AppendedSave) -> Bool {
        let document = changes.document
        // PDFKit writes the annotations, the fields and the pages, as they are now and as they were read, and what differs is
        // taken over, but for the looks made here (AnnotationLook.swift, QuartzLook.swift). That takes the time of writing the whole
        // document, so it is done only for these.
        var now: (structure: PDFStructure, document: PDFDocument)?
        if !changes.annotations.isEmpty || !changes.fields.isEmpty || changes.pages.contains(where: { $0.placeInFile == nil || $0.isDrawnAgain }) {
            now = Self.writtenByPDFKit(document)
            guard now != nil else { return false }
        }
        var copier = now.map { ObjectCopier(source: $0.structure) }
        guard let pages = AppendedPages.add(changes.pages, original: changes.original, from: now?.document, with: &copier, to: &save) else { return false }

        // The bookmarks before the annotations, as comparing those takes pages out of `original`.
        if let bookmarksAsRead {
            let paths = Dictionary(uniqueKeysWithValues: bookmarksAsRead.map { (ObjectIdentifier($1), $0) })
            func leading(_ destination: PDFDestination) -> Data? {
                guard let page = destination.page, page.document === document else { return nil }
                let index = document.index(for: page)
                // PDFKit puts the corner of an inserted page at zero.
                let corner = changes.pages[index].placeInFile == nil ? page.bounds(for: .mediaBox).origin : .zero
                return destination.written(to: pages[index], corner: corner)
            }
            guard AppendedBookmarks.add(document, asRead: paths, original: changes.original, leading: leading, to: &save) else { return false }
        }
        if let now, var source = copier {
            if !changes.annotations.isEmpty {
                guard let before = Self.pagesBefore(changes.annotations, in: changes.original),
                      AppendedAnnotations.add(changes.annotations, from: now, before: before, pages: pages, with: &source, to: &save) else { return false }
            }
            if !changes.fields.isEmpty {
                guard AppendedForms.add(changes.fields, from: now.structure, with: &source, to: &save) else { return false }
            }
            guard source.finish(&save) else { return false }
        }
        return true
    }

    /// The pages with annotations changed in place, as they were read, each as PDFKit writes it. The other pages
    /// are taken out of `original` first, which spares writing them, unless its permissions keep them in.
    private static func pagesBefore(_ changes: [PageAnnotationChanges], in original: PDFDocument) -> [Int: AppendedAnnotations.WrittenPage]? {
        let changed = changes.filter { !$0.changed.isEmpty }
        if changed.isEmpty { return [:] }
        let pages = changed.compactMap { original.page(at: $0.placeInFile) }
        let needed = Set(changed.map(\.placeInFile))
        for index in (0..<original.pageCount).reversed() where !needed.contains(index) { original.removePage(at: index) }
        guard let written = writtenByPDFKit(original), let references = written.structure.pages(),
              references.count == original.pageCount, pages.count == changed.count else { return nil }
        return Dictionary(uniqueKeysWithValues: zip(changed, pages).map { change, page in
            (change.pageIndex, AppendedAnnotations.WrittenPage(structure: written.structure, page: references[original.index(for: page)]))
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
    private func annotationChanges(on pages: [AppendedPages.Page], since original: PDFDocument) -> [PageAnnotationChanges]? {
        var changes: [PageAnnotationChanges] = []
        // An inserted page is added with all that is on it.
        for (index, (page, place)) in pages.map({ ($0.page, $0.placeInFile) }).enumerated() {
            guard let place else { continue }
            guard let originalPage = original.page(at: place) else { return nil }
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
                pageIndex: index, placeInFile: place, corner: originalPage.bounds(for: .mediaBox).origin, now: now.map { places[ObjectIdentifier($0)] }, changed: Set(changed.map(\.offset)),
                removed: Set(asRead.indices.filter { !kept.contains(ObjectIdentifier(asRead[$0])) }),
                kinds: now.map { $0.type ?? "" }, contents: now.map { $0.contents ?? "" },
                popups: now.map { $0.popup.flatMap { placesNow[ObjectIdentifier($0)] } },
                looks: now.map { annotation in
                    guard let place = places[ObjectIdentifier(annotation)] else { return .init(of: annotation, before: nil) }
                    return changed.contains { $0.offset == place } ? .init(of: annotation, before: before[place]) : .asInFile
                })
            if !change.isEmpty { changes.append(change) }
        }
        return changes
    }

    /// Whether all form fields of the written document hold what these do.
    private static func fieldsAreAlike(_ document: PDFDocument, _ written: PDFDocument) -> Bool {
        (0..<document.pageCount).allSatisfy { index in
            let fields = [document, written].map { $0.page(at: index)?.annotations.filter { $0.type == "Widget" }.map(FieldContent.init) ?? [] }
            return fields[0].count == fields[1].count && zip(fields[0], fields[1]).allSatisfy { $0.isButton ? $0.state == $1.state : $0.text == $1.text }
        }
    }
}

extension PDFDestination {
    /// The place as it is written in a file where its page is `page`, which counts from this corner.
    fileprivate func written(to page: PDFStructure.Reference, corner: CGPoint) -> Data {
        func number(_ value: CGFloat, from corner: CGFloat) -> String {
            value == kPDFDestinationUnspecifiedValue ? "null" : PDFScanner.number(value - corner)
        }
        return Data("[".utf8) + page.written + Data(" /XYZ \(number(point.x, from: corner.x)) \(number(point.y, from: corner.y)) null]".utf8)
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
