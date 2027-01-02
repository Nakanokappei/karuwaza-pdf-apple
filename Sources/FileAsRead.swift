import Foundation
import PDFKit

/// The file a document was read from, and whether Save can keep it: written again as it is, or with
/// changed Document Info, annotations, bookmarks, pages and form fields added to it
/// (AppendedSave.swift). Where something has to be gone from the file, or its protection changes, the changes are added
/// in memory and the whole file is written anew from that (`writtenAnew`). Only a file that cannot be read to the end
/// is left to PDFKit, which leaves out what it does not know.
///
/// It belongs to the `PDFDocument`, as that is what is edited: Keep My Changes puts the window's
/// document into another `PDFFileDocument`, and the bytes read for that one are not this document's.
/// Touched only on the main thread, like the document.
final class FileAsRead {
    private let contents: Data
    /// The bytes of the file itself. `contents` differs from them where page objects were lifted out of the
    /// pages (PageObjectFile.swift).
    private let original: Data
    /// True once anything was changed that cannot be added to the file, and only PDFKit can write. It stays true when that
    /// is undone: PDFKit does not always put everything back as it was. No edit does this at present.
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
    /// The pages drawn again for inserted ones, each with the page that was inserted.
    private var insertedPages: [ObjectIdentifier: (page: PDFPage, inserted: PDFPage)] = [:]
    /// The pages drawn again without something that has to be gone (Black Out), and those drawn for one of them since.
    private var pagesWithContentRemoved: [ObjectIdentifier: PDFPage] = [:]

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

    /// These pages are about to take the place of others, of which something has to be gone from the file.
    func contentWillBeRemoved(by pages: [PDFPage]) {
        for page in pages { pagesWithContentRemoved[ObjectIdentifier(page)] = page }
    }

    private func isContentRemoved(from page: PDFPage) -> Bool { pagesWithContentRemoved[ObjectIdentifier(page)] != nil }

    /// Pages are about to be changed, some of them `replaced` by ones drawn again.
    func pagesWillChange(in document: PDFDocument, replaced: [PageReplacement]) {
        if pagesAsRead == nil {
            let pages = (0..<document.pageCount).compactMap(document.page)
            pagesAsRead = pages
            for (place, page) in pages.enumerated() { pagePlaces[ObjectIdentifier(page)] = (page, place) }
        }
        // Taking a step back, the new page is one that is known.
        for replacement in replaced {
            let (old, new) = (ObjectIdentifier(replacement.old), ObjectIdentifier(replacement.new))
            guard pagePlaces[new] == nil, insertedPages[new] == nil, !insertedPages.values.contains(where: { $0.inserted === replacement.new }) else { continue }
            if let place = pagePlaces[old]?.place {
                pagePlaces[new] = (replacement.new, place)
            } else {
                insertedPages[new] = (replacement.new, insertedPages[old]?.inserted ?? replacement.old)
            }
            if isContentRemoved(from: replacement.new) {
                // Its annotations went with the rest.
                let asRead = annotationsAsRead[old]?.annotations ?? replacement.old.annotations
                annotationsAsRead[old] = (replacement.old, asRead)
                annotationsAsRead[new] = (replacement.new, asRead)
                continue
            }
            if isContentRemoved(from: replacement.old) { contentWillBeRemoved(by: [replacement.new]) }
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

    /// The pages of the document with their places in the file.
    private func pages(of document: PDFDocument) -> [AppendedPages.Page] {
        (0..<document.pageCount).compactMap(document.page).enumerated().map { index, page in
            guard let pagesAsRead else { return .init(page: page, placeInFile: index, original: page) }
            if let place = pagePlaces[ObjectIdentifier(page)]?.place { return .init(page: page, placeInFile: place, original: pagesAsRead[place]) }
            let inserted = insertedPages[ObjectIdentifier(page)]?.inserted ?? page
            var result = AppendedPages.Page(page: page, placeInFile: nil, original: inserted)
            if isContentRemoved(from: page) { return result }
            // Only those that are known again on the page now can be copied.
            let asRead = annotationsAsRead[ObjectIdentifier(page)]?.annotations ?? (page === inserted ? page.annotations : nil)
            if let asRead, let brought = inserted.source.flatMap(InsertedPage.annotations), brought.map(\.read.type) == asRead.map(\.type) { result.annotationsBrought = brought }
            return result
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
    private struct FieldContent {
        let isButton: Bool
        let text: String
        let state: PDFWidgetCellState

        init(_ field: PDFAnnotation) {
            isButton = field.widgetFieldType == .button
            (text, state) = (field.widgetStringValue ?? "", field.buttonWidgetState)
        }

        /// Whether both hold the same. The text PDFKit gives for a button says nothing.
        func holdsTheSame(as other: FieldContent) -> Bool { isButton ? state == other.state : text == other.text }
    }

    /// The form fields that hold something else than in the file, or nil when they cannot be told apart.
    private func fieldChanges(on pages: [AppendedPages.Page]) -> [(change: FormFieldChange, isEmptied: Bool)]? {
        var changes: [(FormFieldChange, Bool)] = []
        for page in pages {
            guard !isContentRemoved(from: page.page) else { continue }
            guard let place = page.placeInFile else {
                // The fields of an inserted page come along as they were in its file.
                let now = page.page.annotations.filter { $0.type == "Widget" }.map(FieldContent.init)
                let brought = page.annotationsBrought?.map(\.read).filter { $0.type == "Widget" }.map(FieldContent.init) ?? []
                guard now.count == brought.count, zip(now, brought).allSatisfy({ $0.holdsTheSame(as: $1) }) else { return nil }
                continue
            }
            let annotations = page.page.annotations, fields = annotations.filter { $0.type == "Widget" }
            guard place < fieldsAsRead.count, fields.count == fieldsAsRead[place].count else { return nil }
            let asRead = annotationsAsRead[ObjectIdentifier(page.page)]?.annotations ?? annotations
            for (field, before) in zip(fields, fieldsAsRead[place]) {
                let now = FieldContent(field)
                // The other buttons of a choice are told of the change, but do not look otherwise.
                guard !now.holdsTheSame(as: before) else { continue }
                guard let placeInFile = asRead.firstIndex(where: { $0 === field }) else { return nil }
                changes.append((.init(pageInFile: place, placeInFile: placeInFile, content: now.isButton ? .button(isOn: now.state == .onState) : .text(now.text),
                                      look: FormFieldLook(of: field)), !now.isButton && now.text.isEmpty))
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

    /// The whole file anew with this protection, and with nothing in it of what was removed. Nil when only PDFKit can
    /// write it.
    func writtenAnew(for document: PDFDocument, protection: PasswordProtection) -> Data? {
        guard let (added, removal, changes, new) = addedInMemory(for: document),
              let data = AppendedSave.writtenAnew(added, password: password, protection: protection, removal: {
                  var removal = removal
                  return removal.apply(to: &$0)
              }) else { return nil }
        let newPassword = switch protection {
        case .unchanged: password
        case .removed: ""
        case let .protected(settings): settings.openPassword
        }
        // The page objects are annotations again when the file is opened here.
        guard let written = PDFFileDocument.parsedPDF(from: newPassword.isEmpty ? PageObjectFile.liftedOut(data) : data),
              !written.isLocked || written.unlock(withPassword: newPassword) else { return nil }
        return isAlike(written, new, changes, isWithPageObjects: newPassword.isEmpty) ? data : nil
    }

    /// The objects of the document as it is now, without what was removed, and the numbers of its pages.
    func objects(of document: PDFDocument) -> (objects: PDFObjects, pages: [Int])? {
        guard let (added, removal, _, _) = addedInMemory(for: document), var objects = PDFStructure(added, password: password).flatMap(PDFObjects.init) else { return nil }
        var removing = removal
        return removing.apply(to: &objects) ? (objects, removal.pages) : nil
    }

    /// The file with the changes added, which still has all that was removed, and what takes that out.
    private func addedInMemory(for document: PDFDocument) -> (Data, ContentRemoval, Changes, DocumentInfo)? {
        let pages = pages(of: document), new = DocumentInfo(attributes: document.documentAttributes ?? [:])
        guard !hasOtherChanges, let info, let original = opened(contents), let fields = fieldChanges(on: pages),
              let annotations = annotationChanges(on: pages, since: original), let file = PDFStructure(contents, password: password),
              let before = PDFObjects(file), let pagesBefore = file.pages() else { return nil }
        let changes = Changes(document: document, original: original, pages: pages, annotations: annotations, fields: fields.map(\.change))
        var save = AppendedSave(to: file)
        guard let references = add(changes, isWrittenAnew: true, to: &save), save.raiseVersionForTextMarkup(),
              save.setInformation(new.entries(changedFrom: info)), let added = save.data() else { return nil }
        var emptied: Set<Int> = []
        for (change, isEmptied) in fields where isEmptied {
            let list = before.resolve(before[pagesBefore[change.pageInFile].number]?["Annots"])?.array
            guard let list, change.placeInFile < list.count, let field = list[change.placeInFile].reference else { return nil }
            emptied.insert(field)
        }
        let removal = ContentRemoval(
            before: before, pagesBefore: pagesBefore.map(\.number), pages: references.map(\.number),
            blackedOutPages: Set(zip(pages, references).filter { isContentRemoved(from: $0.0.page) }.map(\.1.number)),
            emptiedFields: emptied, isInformationEmptied: new.empties(info), isFormChanged: !fields.isEmpty)
        // Page objects become part of their pages, and the version before that goes with the others.
        return (PageObjectFile.drawnIntoPages(added, password: password), removal, changes, new)
    }

    /// Whether what was written reads back as it should.
    private func isAlike(_ written: PDFDocument, _ info: DocumentInfo, _ changes: Changes, isWithPageObjects: Bool = true) -> Bool {
        DocumentInfo(attributes: written.documentAttributes ?? [:]) == info && AppendedPages.areAlike(changes.document, written)
            && changes.annotations.allSatisfy { change in
                // Where they stay drawn into the page, they are not among its annotations.
                !isWithPageObjects && change.annotations.contains(where: \.isPageObject) || change.areIn(written)
            }
            && (changes.fields.isEmpty || Self.fieldsAreAlike(changes.document, written))
            && (bookmarksAsRead == nil || AppendedBookmarks.areAlike(changes.document, written))
    }

    private func keptData(of document: PDFDocument) -> Data? {
        let pages = pages(of: document)
        guard !hasOtherChanges, !pages.contains(where: { isContentRemoved(from: $0.page) }), let info, let original = opened(contents),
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
            guard add(changes, to: &save) != nil, save.raiseVersionForTextMarkup() else { return nil }
            // Edits that were all taken back leave nothing to add.
            if save.isEmpty, new == info { return contents }
        }
        guard save.setInformation(new.entries(changedFrom: info)), let data = save.data(),
              let written = opened(data) else { return nil }
        guard let changes else {
            return DocumentInfo(attributes: written.documentAttributes ?? [:]) == new && written.pageCount == file.pages()?.count ? data : nil
        }
        return isAlike(written, new, changes) ? data : nil
    }

    /// Adds the changes, and returns the reference of each page of the document. Nil when they cannot be added.
    private func add(_ changes: Changes, isWrittenAnew: Bool = false, to save: inout AppendedSave) -> [PDFStructure.Reference]? {
        let document = changes.document
        guard let pages = AppendedPages.add(changes.pages, original: changes.original, to: &save) else { return nil }
        func leading(_ destination: PDFDestination) -> Data? {
            guard let page = destination.page, page.document === document else { return nil }
            return destination.written(to: pages[document.index(for: page)])
        }
        if let bookmarksAsRead {
            let paths = Dictionary(uniqueKeysWithValues: bookmarksAsRead.map { (ObjectIdentifier($1), $0) })
            guard AppendedBookmarks.add(document, asRead: paths, original: changes.original, leading: leading, to: &save) else { return nil }
        }
        guard AppendedAnnotations.add(changes.annotations, pages: pages, leading: leading, to: &save),
              changes.fields.isEmpty || AppendedForms.add(changes.fields, isWrittenAnew: isWrittenAnew, to: &save) else { return nil }
        return pages
    }

    /// What was done to the annotations of each page, or nil when it is not known.
    private func annotationChanges(on pages: [AppendedPages.Page], since original: PDFDocument) -> [PageAnnotationChanges]? {
        var changes: [PageAnnotationChanges] = []
        for (index, entry) in pages.enumerated() {
            let page = entry.page, now = page.annotations
            var asRead = annotationsAsRead[ObjectIdentifier(page)]?.annotations ?? now
            let before: [PDFAnnotation]
            if let place = entry.placeInFile {
                guard let originalPage = original.page(at: place) else { return nil }
                before = originalPage.annotations
            } else {
                // An inserted page is added with its annotations as they were in its file, and then these are changed.
                before = entry.annotationsBrought?.map(\.read) ?? []
                if entry.annotationsBrought == nil { asRead = [] }
            }
            // Every annotation as read has its place in the file.
            guard asRead.count == before.count, zip(asRead, before).allSatisfy({ $0.type == $1.type }) else { return nil }
            let places = Dictionary(uniqueKeysWithValues: asRead.enumerated().map { (ObjectIdentifier($1), $0) })
            let kept = Set(now.map(ObjectIdentifier.init))
            // The form as a whole knows of its fields, so one cannot only be taken off its page.
            guard isContentRemoved(from: page) || asRead.allSatisfy({ $0.type != "Widget" || kept.contains(ObjectIdentifier($0)) }) else { return nil }
            // PDFKit changes the text of a pop-up along with its note's, so the texts are compared too. Form
            // fields are not looked at here: they were found alike.
            let changed = asRead.enumerated().filter { place, annotation in
                kept.contains(ObjectIdentifier(annotation)) && annotation.type != "Widget"
                    && (changedAnnotations.contains(ObjectIdentifier(annotation)) || annotation.contents != before[place].contents)
            }
            let placesNow = Dictionary(uniqueKeysWithValues: now.enumerated().map { (ObjectIdentifier($1), $0) })
            let change = PageAnnotationChanges(
                pageIndex: index, annotations: now, now: now.map { places[ObjectIdentifier($0)] }, changed: Set(changed.map(\.offset)),
                removed: Set(asRead.indices.filter { !kept.contains(ObjectIdentifier(asRead[$0])) }), before: before,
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
            return fields[0].count == fields[1].count && zip(fields[0], fields[1]).allSatisfy { $0.holdsTheSame(as: $1) }
        }
    }
}

extension PDFDestination {
    /// The place as it is written in a file where its page is `page`.
    fileprivate func written(to page: PDFStructure.Reference) -> Data {
        func number(_ value: CGFloat) -> String { value == kPDFDestinationUnspecifiedValue ? "null" : PDFScanner.number(value) }
        return Data("[".utf8) + page.written + Data(" /XYZ \(number(point.x)) \(number(point.y)) null]".utf8)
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
