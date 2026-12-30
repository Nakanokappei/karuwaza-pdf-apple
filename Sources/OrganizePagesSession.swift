import PDFKit
import SwiftUI

/// What is being done in Organize & Combine Pages: the files taken up and their pages, laid out in
/// one order. Nothing here touches the files or the open document. At the end the pages are saved as
/// a new PDF, or applied to the open document they came from.
///
/// The pages are copies in a document of their own with a `ViewerModel` of its own, so that the
/// thumbnails, their tools and every page edit with its Undo are the ones of the document window. Which file a
/// page came from is kept beside it, and the list of files is read from the order of the pages:
/// the two cannot disagree, whatever is undone.
@MainActor
@Observable
final class OrganizePagesSession {
    /// The pages as they are laid out.
    let model: ViewerModel
    let undoManager = UndoManager()
    /// Every file taken up so far, also when its pages are gone, which Undo may bring back.
    private var files: [TakenFile] = []
    /// The file each page came from. Pages inserted between two thumbnails came from none.
    @ObservationIgnored private var fileOfPage: [ObjectIdentifier: TakenFile.ID] = [:]
    /// The edits counted when the pages were last as in the files, saved or applied.
    private var revisionKept = 0
    /// Something the person has to be told, shown in an alert.
    var notice: String?
    /// True while the person is asked whether to change to Editing to apply the pages.
    var isAskingToEdit = false
    /// True while files of the Lounge are read.
    private(set) var isReading = false

    /// A file or open document whose pages were taken.
    private struct TakenFile: Identifiable {
        let id = UUID()
        let name: String
        /// The copies of its pages, in the order of the file.
        let pages: [PDFPage]
        /// The document they were copied from or drawn in, which they may still need: it lives as
        /// long as they may be written.
        let holder: PDFDocument
        var bookmarks: [KeptBookmark] = []
        var links: [KeptLink] = []
        /// The open document they were copied from, which they can be applied to.
        var original: Original?
    }

    /// The open document pages were copied from, and how its pages were then.
    private struct Original {
        let document: OpenDocument
        let arrangement: PageArrangement
    }

    /// A bookmark of a file with the copy it leads to. It is not left to an outline, whose
    /// destinations PDFKit clears as soon as their page is moved.
    private struct KeptBookmark {
        let label: String?
        let isOpen: Bool
        let page: PDFPage?
        let point: CGPoint
        /// What it does when it leads to no page, such as opening a web page.
        let action: PDFAction?
        let children: [KeptBookmark]
    }

    /// A link on one of the copies to another, kept for the same reason.
    private struct KeptLink {
        let page: PDFPage
        /// Its place among the annotations of the page, the same on a copy of that.
        let annotationIndex: Int
        let target: PDFPage
        let point: CGPoint
    }

    init() {
        model = ViewerModel(document: PDFDocument())
        model.undoManager = undoManager
        model.hasPageBookmarks = false
    }

    // MARK: - Taking up files

    /// Takes up a document open in a window.
    func add(_ open: OpenDocument) {
        let document = open.model.document
        add([taken(document, name: open.name,
                   original: Original(document: open, arrangement: PageArrangement(of: document)))])
    }

    /// Takes up PDFs and images after the pages there are, or into a gap between them. What is neither, or needs a password, is named
    /// in an alert; the rest is taken.
    func add(files contents: [(name: String, data: Data)], inGap gap: Int? = nil) {
        var taken: [TakenFile] = [], unreadable: [String] = []
        for file in contents {
            let name = (file.name as NSString).deletingPathExtension
            // PDFs first: ImageIO would also open a PDF, as a picture of its first page alone.
            if let document = PDFDocument(data: file.data) {
                if document.isLocked { unreadable.append(file.name) } else { taken.append(self.taken(document, name: name)) }
            } else if let made = NewPages.pages(from: NewPages.pageImages(from: file.data)) {
                taken.append(TakenFile(name: name, pages: made.pages, holder: made.holder))
            } else {
                unreadable.append(file.name)
            }
        }
        if !unreadable.isEmpty {
            notice = String(localized: "These files could not be read as PDFs or images: \(unreadable.joined(separator: ", "))")
        }
        add(taken, inGap: gap)
    }

    func add(files urls: [URL]) {
        add(files: urls.map(\.namedContents))
    }

    /// Takes up files of the Lounge, in their order.
    func add(_ files: [OpenedFile]) async {
        isReading = true
        defer { isReading = false }
        // Not on the main thread, which an open document needs to save its changes meanwhile.
        add(files: await Task.detached { files.map(Self.contents) }.value)
    }

    /// Reads a file in turn with whoever else has it open, so that a document open here saves its
    /// changes first and they are in what is read. One that is not there has no data.
    private nonisolated static func contents(of file: OpenedFile) -> (name: String, data: Data) {
        var data = Data()
        if let url = OpenHistory.location(of: file) {
            url.withSecurityScopedAccess {
                NSFileCoordinator().coordinate(readingItemAt: url, error: nil) { data = (try? Data(contentsOf: $0)) ?? Data() }
            }
        }
        return (file.name, data)
    }

    private func add(_ taken: [TakenFile], inGap gap: Int? = nil) {
        let taken = taken.filter { !$0.pages.isEmpty }
        guard !taken.isEmpty else { return }
        let isFirst = !hasPages
        // Files put into an empty list start afresh.
        if isFirst { (files, fileOfPage) = ([], [:]) }
        for file in taken {
            files.append(file)
            for page in file.pages { fileOfPage[ObjectIdentifier(page)] = file.id }
        }
        model.insert(taken.flatMap(\.pages), inGap: gap ?? model.pageCount, actionName: String(localized: "Add Files"))
        if isFirst {
            // The files as they are: nothing to undo or to lose yet.
            undoManager.removeAllActions()
            markKept()
            model.goToPage(index: 0)
        }
    }

    /// Copies the pages of a document, and notes where its bookmarks and links lead among them.
    private func taken(_ document: PDFDocument, name: String, original: Original? = nil) -> TakenFile {
        let pages = document.pageCopies
        func copied(_ page: PDFPage?) -> PDFPage? {
            guard let page, page.document === document else { return nil }
            let index = document.index(for: page)
            return pages.indices.contains(index) ? pages[index] : nil
        }
        func kept(_ outline: PDFOutline) -> [KeptBookmark] {
            (0..<outline.numberOfChildren).compactMap(outline.child).map { child in
                KeptBookmark(label: child.label, isOpen: child.isOpen, page: copied(child.place?.page),
                             point: child.place?.point ?? .zero,
                             action: child.place == nil ? child.action : nil, children: kept(child))
            }
        }
        let links = zip((0..<document.pageCount).compactMap(document.page), pages).flatMap { page, copy in
            page.annotations.enumerated().compactMap { index, annotation -> KeptLink? in
                guard annotation.type == "Link", let place = annotation.place, let target = copied(place.page) else { return nil }
                return KeptLink(page: copy, annotationIndex: index, target: target, point: place.point)
            }
        }
        return TakenFile(name: name, pages: pages, holder: document, bookmarks: document.outlineRoot.map(kept) ?? [],
                         links: links, original: original)
    }

    // MARK: - The list of files

    /// A file of the list with how many pages it has among those laid out.
    struct ListedFile: Identifiable, Equatable {
        /// The file, or `insertedPages`.
        let id: UUID
        let name: String
        var pageCount: Int
        let firstPageIndex: Int
        /// Whether the pages can be applied to it.
        let isTarget: Bool
    }

    /// Stands for the pages inserted from elsewhere, which are of no file.
    private static let insertedPages = UUID()

    /// The files in the order of their first pages.
    var listedFiles: [ListedFile] {
        var listed: [ListedFile] = [], place: [UUID: Int] = [:]
        for (index, page) in laidOutPages.enumerated() {
            let id = fileOfPage[ObjectIdentifier(page)] ?? Self.insertedPages
            if let at = place[id] {
                listed[at].pageCount += 1
            } else {
                place[id] = listed.count
                let file = files.first { $0.id == id }
                listed.append(ListedFile(id: id, name: file?.name ?? String(localized: "Inserted Pages"), pageCount: 1,
                                         firstPageIndex: index, isTarget: file != nil && file?.id == targetFile?.id))
            }
        }
        return listed
    }

    private var laidOutPages: [PDFPage] {
        (0..<model.pageCount).compactMap(model.document.page)
    }

    private func pageIndices(of ids: Set<UUID>) -> [Int] {
        laidOutPages.enumerated().filter { ids.contains(fileOfPage[ObjectIdentifier($0.element)] ?? Self.insertedPages) }.map(\.offset)
    }

    /// Moves files within the list. All their pages go along, together again if they were apart.
    func moveFiles(from source: IndexSet, to destination: Int) {
        let listed = listedFiles
        let moved = Set(source.map { listed[$0].id })
        // They go before the pages of the file that comes after them now.
        let next = listed.dropFirst(destination).first { !moved.contains($0.id) }
        model.movePages(at: pageIndices(of: moved), toGap: next?.firstPageIndex ?? model.pageCount)
    }

    /// Takes a file off the list with its pages. Unlike in a document, no page has to stay.
    func remove(_ file: ListedFile) {
        let indices = pageIndices(of: [file.id])
        guard !indices.isEmpty else { return }
        model.apply(.remove(pageIndices: indices), actionName: String(localized: "Remove from List"))
    }

    // MARK: - What becomes of the pages

    var hasPages: Bool { model.pageCount > 0 }
    /// Whether anything done to the pages would be lost with them.
    var hasUnkeptChanges: Bool { hasPages && model.revision != revisionKept }

    func markKept() { revisionKept = model.revision }

    /// The open document all this began with, as long as any of its pages is there.
    private var targetFile: TakenFile? {
        guard let first = files.first, first.original != nil,
              laidOutPages.contains(where: { fileOfPage[ObjectIdentifier($0)] == first.id }) else { return nil }
        return first
    }

    var targetName: String? { targetFile?.name }

    /// The pages as a PDF of its own, for the save panel. With several files each gets a bookmark
    /// with its name, and the bookmarks it had are nested in that.
    func newPDF() -> ExportedFile? {
        let copies = zip(laidOutPages, model.document.pageCopies).map { ($0, $1) }
        let copyOf = Dictionary(uniqueKeysWithValues: copies.map { (ObjectIdentifier($0), $1) })
        let made = PDFDocument()
        for (_, copy) in copies { made.insert(copy, at: made.pageCount) }
        restoreLinks { copyOf[ObjectIdentifier($0)] }
        let listed = listedFiles, root = PDFOutline()
        for listedFile in listed {
            guard let file = files.first(where: { $0.id == listedFile.id }) else { continue }
            var parent = root
            if listed.count > 1, let first = made.page(at: listedFile.firstPageIndex) {
                parent = PDFOutline()
                parent.label = file.name
                parent.destination = PDFDestination(topOf: first)
                root.insertChild(parent, at: root.numberOfChildren)
            }
            add(file.bookmarks, to: parent) { copyOf[ObjectIdentifier($0)] }
            // Closed, so that the files are seen at a glance.
            if parent !== root { parent.isOpen = false }
        }
        if root.numberOfChildren > 0 { made.outlineRoot = root }
        guard made.pageCount > 0, let data = made.dataRepresentation() else {
            notice = ShortcutsActions.Failure.notWritten.localizedDescription
            return nil
        }
        return ExportedFile(data: data, name: suggestedName(listed), contentType: .pdf)
    }

    /// Not the name of one of the files, which the new PDF would then be saved over.
    private func suggestedName(_ listed: [ListedFile]) -> String {
        let name = listed.first?.name ?? ""
        return listed.count > 1 ? String(localized: "\(name) and \(listed.count - 1) More") : String(localized: "\(name) Organized")
    }

    /// Adds bookmarks that lead to pages, now standing for the copies kept here. One whose page is gone
    /// goes as well, unless others are nested in it.
    private func add(_ bookmarks: [KeptBookmark], to parent: PDFOutline, page: (PDFPage) -> PDFPage?) {
        for kept in bookmarks {
            let bookmark = PDFOutline()
            bookmark.label = kept.label
            let target = kept.page.flatMap(page)
            if let target {
                bookmark.destination = PDFDestination(page: target, at: kept.point)
            } else if let action = kept.action {
                bookmark.action = action
            }
            add(kept.children, to: bookmark, page: page)
            guard target != nil || kept.page == nil || bookmark.numberOfChildren > 0 else { continue }
            bookmark.isOpen = kept.isOpen
            parent.insertChild(bookmark, at: parent.numberOfChildren)
        }
    }

    /// Leads the links on the pages that stand for the copies kept here to one another again.
    private func restoreLinks(page: (PDFPage) -> PDFPage?) {
        for link in files.flatMap(\.links) {
            guard let on = page(link.page), let target = page(link.target),
                  on.annotations.indices.contains(link.annotationIndex) else { continue }
            let annotation = on.annotations[link.annotationIndex]
            guard annotation.type == "Link" else { continue }
            annotation.lead(to: PDFDestination(page: target, at: link.point))
        }
    }

    /// Gives the open document these pages, as one undo step. Its own pages are put in their new
    /// places rather than swapped for copies, so what was done on them since stays, and bookmarks and links still
    /// lead to them.
    /// - Returns: Whether it was done; otherwise the person is told why not, or asked first.
    func applyToDocument() -> Bool {
        guard let file = targetFile, let original = file.original else { return false }
        let target = original.document.model
        guard original.document.isStillOpen(), original.arrangement.isThat(of: target.document) else {
            notice = String(localized: "The document was closed, or its pages were changed in its window. Save these pages as a new PDF instead.")
            return false
        }
        // Only Editing changes pages. A document opens in Viewing, so the person is asked.
        if !target.canEditDocument, target.permits(.editing) {
            isAskingToEdit = true
            return false
        }
        guard target.canEditDocument, target.document.allowsDocumentAssembly else {
            notice = PageEditError.pagesCannotBeChanged.localizedDescription
            return false
        }
        guard !target.isRecognizingText else { return false }

        let ownPage = Dictionary(uniqueKeysWithValues: zip(file.pages, original.arrangement.places).map { (ObjectIdentifier($0), $1.page) })
        // The other pages go in as copies, so that these can be applied or saved once more.
        var newPages: [ObjectIdentifier: PDFPage] = [:]
        for page in laidOutPages where ownPage[ObjectIdentifier(page)] == nil {
            newPages[ObjectIdentifier(page)] = page.copy() as? PDFPage
        }
        restoreLinks { newPages[ObjectIdentifier($0)] }
        let places = laidOutPages.compactMap { page in
            (ownPage[ObjectIdentifier(page)] ?? newPages[ObjectIdentifier(page)]).map {
                PageArrangement.Place(page: $0, rotation: page.rotation)
            }
        }
        if !newPages.isEmpty {
            // Holds what the pages inserted between two thumbnails were drawn in.
            target.document.keepAlive(model.document)
            let used = Set(laidOutPages.compactMap { fileOfPage[ObjectIdentifier($0)] })
            for other in files where used.contains(other.id) && other.holder !== target.document {
                target.document.keepAlive(other.holder)
            }
        }
        target.apply(.arrange(PageArrangement(places: places)), actionName: String(localized: "Organize Pages"))
        markKept()
        return true
    }

    /// Applies the pages after the person agreed to change to Editing.
    func applyInEditing() -> Bool {
        targetFile?.original?.document.model.choose(.editing)
        return applyToDocument()
    }
}
