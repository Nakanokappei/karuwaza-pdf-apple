import PDFKit

/// Bookmark editing: adding and deleting a page's bookmark (its top right corner, or the Page menu),
/// and in the sidebar's list Rename, Delete, reordering, Indent and Outdent, done on the document's
/// PDFOutline tree so that Save writes the edited bookmarks. A bookmark is found by its path,
/// the child positions from the outline root down (`BookmarkItem.path`).
///
/// A PDF has one outline for both its table of contents and the reader's own bookmarks, and
/// nothing in it tells them apart. So the bookmarks added to pages are kept together under a
/// top-level heading named "Bookmarks" (`PDFDocument.bookmarksHeading`). Only those are marked on
/// the pages, and deleting a page's bookmark never touches the table of contents.
extension ViewerModel {
    /// The name a new bookmark gets: the page it points at, such as "Page 3".
    func defaultBookmarkTitle(forPageAt pageIndex: Int) -> String {
        String(localized: "Page \(pageIndex + 1)")
    }

    /// The path of the heading the pages' bookmarks are kept under, or nil when there is none.
    var bookmarksHeadingPath: [Int]? {
        // Reading the observed list lets views follow the heading as it comes and goes.
        _ = bookmarks
        return document.bookmarksHeading.flatMap { path(of: $0) }
    }

    /// The paths of the page's own bookmarks: those under the Bookmarks heading that lead to it,
    /// at any depth, as Indent may have nested one. A bookmark comes before those nested in it.
    private func bookmarkPaths(forPageAt pageIndex: Int) -> [[Int]] {
        // The list does not change when pages move, but the edit counter does.
        _ = revision
        guard let headingPath = bookmarksHeadingPath, let page = document.page(at: pageIndex),
              let heading = bookmarks.first(where: { $0.path == headingPath }) else { return [] }
        func paths(in items: [BookmarkItem]) -> [[Int]] {
            items.flatMap { item in
                (item.destination?.page === page ? [item.path] : []) + paths(in: item.children ?? [])
            }
        }
        return paths(in: heading.children ?? [])
    }

    /// Whether the page has a bookmark of its own; a table of contents entry does not count.
    func isBookmarked(pageAt pageIndex: Int) -> Bool {
        !bookmarkPaths(forPageAt: pageIndex).isEmpty
    }

    /// Adds the page's bookmark, or deletes it when the page has one: a click on the top right
    /// corner of the page or its thumbnail.
    func toggleBookmark(forPageAt pageIndex: Int) {
        if isBookmarked(pageAt: pageIndex) {
            deleteBookmarks(forPagesAt: [pageIndex])
        } else {
            addBookmarks(forPagesAt: [pageIndex])
        }
    }

    /// Adds a bookmark to each of the pages that has none yet. Called from one click or menu
    /// choice, so the window's undo manager groups them into one step.
    func addBookmarks(forPagesAt pageIndices: [Int]) {
        guard canChangePageBookmarks else { return }
        let unmarked = pageIndices.filter { !isBookmarked(pageAt: $0) }
        for pageIndex in unmarked { addBookmark(forPageAt: pageIndex) }
        // Name the step after what it did, so the Edit menu reads "Undo Add Bookmarks".
        if unmarked.count > 1 { undoManager?.setActionName(String(localized: "Add Bookmarks")) }
    }

    /// Adds the page's bookmark under the Bookmarks heading, in page order.
    private func addBookmark(forPageAt pageIndex: Int) {
        guard !isLocked, let page = document.page(at: pageIndex) else { return }
        // The first bookmark of a document needs an outline root to hang from.
        if document.outlineRoot == nil { document.outlineRoot = PDFOutline() }
        let bookmark = PDFOutline()
        bookmark.label = defaultBookmarkTitle(forPageAt: pageIndex)
        bookmark.destination = PDFDestination(topOf: page)

        let actionName = String(localized: "Add Bookmark")
        if let headingPath = bookmarksHeadingPath, let heading = outline(at: headingPath) {
            // In front of the first bookmark that leads to a later page.
            let index = (0..<heading.numberOfChildren).first { childIndex in
                guard let laterPage = heading.child(at: childIndex)?.destination?.page else { return false }
                return document.index(for: laterPage) > pageIndex
            } ?? heading.numberOfChildren
            applyBookmarkEdit(.insert(bookmark, parentPath: headingPath, index: index), actionName: actionName)
        } else {
            // The heading comes with its first bookmark in one edit, so one Undo takes both back.
            // It goes last, below a table of contents.
            let heading = PDFOutline()
            heading.label = String(localized: "Bookmarks")
            heading.isOpen = true
            heading.insertChild(bookmark, at: 0)
            applyBookmarkEdit(.insert(heading, parentPath: [], index: document.outlineRoot?.numberOfChildren ?? 0),
                              actionName: actionName)
        }
    }

    /// Deletes the pages' own bookmarks, as one undo step like `addBookmarks(forPagesAt:)`.
    /// Bookmarks nested in one of them that lead elsewhere are kept, in its place.
    func deleteBookmarks(forPagesAt pageIndices: [Int]) {
        // Asked before the loop below, which waits for each nested bookmark to have moved out and
        // would never end if the moves were refused.
        guard canChangePageBookmarks else { return }
        let paths = pageIndices.flatMap { bookmarkPaths(forPageAt: $0) }
        guard !paths.isEmpty else { return }
        // From the back, so the paths still to come stay right and nested ones go first.
        for path in paths.sorted(by: { $1.lexicographicallyPrecedes($0) }) {
            // Each nested bookmark left moves out to just below, the last one first.
            while let nested = outline(at: path)?.numberOfChildren, nested > 0 {
                outdentBookmark(at: path + [nested - 1])
            }
            deleteBookmark(at: path)
        }
        undoManager?.setActionName(paths.count > 1 ? String(localized: "Delete Bookmarks")
                                                   : String(localized: "Delete Bookmark"))
    }

    /// Gives the bookmark a new name; a blank name, or the same one, changes nothing.
    func renameBookmark(at path: [Int], to title: String) {
        let trimmed = title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, let bookmark = outline(at: path), bookmark.label != trimmed else { return }
        applyBookmarkEdit(.rename(path: path, title: trimmed), actionName: String(localized: "Rename Bookmark"))
    }

    /// Deletes the bookmark together with the bookmarks nested in it. The last one under the
    /// Bookmarks heading takes the heading with it, so no empty heading is left in the file.
    func deleteBookmark(at path: [Int]) {
        let parentPath = Array(path.dropLast())
        if parentPath == bookmarksHeadingPath, outline(at: parentPath)?.numberOfChildren == 1, path.last == 0 {
            return deleteBookmark(at: parentPath)
        }
        guard let index = path.last, outline(at: path) != nil else { return }
        applyBookmarkEdit(.remove(parentPath: parentPath, index: index),
                          actionName: String(localized: "Delete Bookmark"))
    }

    /// Moves a bookmark among its siblings so that it ends up at `destination` (both are
    /// positions under the same parent). Bookmarks stay under the parent they had.
    func moveBookmark(under parentPath: [Int], from source: Int, to destination: Int) {
        guard source != destination, let parent = outline(at: parentPath),
              (0..<parent.numberOfChildren).contains(source),
              (0..<parent.numberOfChildren).contains(destination) else { return }
        applyBookmarkEdit(.move(path: parentPath + [source], parentPath: parentPath, index: destination),
                          actionName: String(localized: "Move Bookmark"))
    }

    /// Moves a bookmark, with what is nested in it, under another parent (the empty path is the
    /// top level), at `index` among that parent's bookmarks as they are without it. A bookmark
    /// cannot go into itself or a bookmark nested in it; such a move changes nothing.
    func moveBookmark(at path: [Int], toParentAt parentPath: [Int], index: Int) {
        // A parent path that starts with the bookmark's own path is the bookmark or inside it.
        guard !path.isEmpty, !parentPath.starts(with: path),
              outline(at: path) != nil, let parent = outline(at: parentPath) else { return }
        // Under the same parent the bookmark is not counted, so the last position is one less.
        let isSameParent = Array(path.dropLast()) == parentPath
        let count = parent.numberOfChildren - (isSameParent ? 1 : 0)
        guard (0...count).contains(index), !(isSameParent && path.last == index) else { return }
        applyBookmarkEdit(.move(path: path, parentPath: parentPath, index: index),
                          actionName: String(localized: "Move Bookmark"))
    }

    /// Indent: makes the bookmark the last one nested in the bookmark just above it.
    /// - Returns: The path of the bookmark it went into, so the list can expand it; nil when
    ///   there is none above it. That path is unchanged by the move, as it comes before.
    @discardableResult
    func indentBookmark(at path: [Int]) -> [Int]? {
        guard let previousPath = previousSiblingPath(of: path), let previous = outline(at: previousPath) else { return nil }
        moveBookmark(at: path, toParentAt: previousPath, index: previous.numberOfChildren)
        return previousPath
    }

    /// Outdent: takes the bookmark out of its parent, to just below that parent, one level up.
    func outdentBookmark(at path: [Int]) {
        guard path.count >= 2 else { return }
        let parentPath = Array(path.dropLast())
        moveBookmark(at: path, toParentAt: Array(parentPath.dropLast()), index: parentPath.last! + 1)
    }

    /// Indent needs a bookmark above it under the same parent to go into. The Bookmarks heading
    /// stays at the top level, where the pages' bookmarks are looked for.
    func canIndentBookmark(at path: [Int]) -> Bool {
        previousSiblingPath(of: path) != nil && path != bookmarksHeadingPath
    }

    /// The Bookmarks heading keeps its name, by which the pages' bookmarks are found.
    func canRenameBookmark(at path: [Int]) -> Bool {
        path != bookmarksHeadingPath
    }

    /// Outdent needs a parent bookmark to come out of; top-level bookmarks have none. Out of the
    /// Bookmarks heading a page's bookmark would join the table of contents, which is Editing's.
    func canOutdentBookmark(at path: [Int]) -> Bool {
        path.count >= 2 && canChangeBookmarks(under: Array(path.dropLast(2)))
    }

    /// Whether the pages' own bookmarks can be added, renamed, moved and deleted: in every mode,
    /// as a reader marks the pages while reading, unless
    /// the file's permissions forbid changing the document.
    var canChangePageBookmarks: Bool { hasPageBookmarks && permits(.editing) }

    /// Whether the bookmark at this path can be changed now: any bookmark in Editing, and in the
    /// other modes those under the Bookmarks heading and the heading itself, but not the table
    /// of contents, which belongs to the document.
    func canChangeBookmark(at path: [Int]) -> Bool {
        canEditDocument || canChangePageBookmarks && bookmarksHeadingPath.map { path.starts(with: $0) } == true
    }

    /// Whether bookmarks can be put under, moved among and taken from this parent now.
    func canChangeBookmarks(under parentPath: [Int]) -> Bool { canChangeBookmark(at: parentPath) }

    /// Whether the mode lets this edit through, by the bookmarks it touches.
    private func modePermits(_ edit: BookmarkEdit) -> Bool {
        if modePermitsEditingDocument() { return true }
        switch edit {
        case let .insert(bookmark, parentPath, _):
            // The heading itself comes with the first bookmark added to a page.
            return canChangeBookmarks(under: parentPath)
                || canChangePageBookmarks && parentPath.isEmpty && bookmark.isBookmarksHeading
        case let .remove(parentPath, index): return canChangeBookmark(at: parentPath + [index])
        case let .rename(path, _): return canChangeBookmark(at: path)
        case let .move(path, parentPath, _):
            return canChangeBookmarks(under: Array(path.dropLast())) && canChangeBookmarks(under: parentPath)
        }
    }

    /// The path of the bookmark just above under the same parent, or nil for the first one.
    private func previousSiblingPath(of path: [Int]) -> [Int]? {
        guard let index = path.last, index > 0 else { return nil }
        return Array(path.dropLast()) + [index - 1]
    }

    /// The path of an outline item in the document's tree, found by walking up its parents.
    func path(of outline: PDFOutline) -> [Int]? {
        var path: [Int] = []
        var node = outline
        // Each step up records the position the item has among its parent's children.
        while let parent = node.parent {
            guard let index = (0..<parent.numberOfChildren).first(where: { parent.child(at: $0) === node })
            else { return nil }
            path.insert(index, at: 0)
            node = parent
        }
        // The walk must end at this document's outline root, not at a detached tree.
        return node === document.outlineRoot ? path : nil
    }

    /// The outline item at a path; the empty path is the outline root.
    func outline(at path: [Int]) -> PDFOutline? {
        var current = document.outlineRoot
        // Walk down one level per position; a position past the end finds nothing.
        for index in path {
            guard let node = current, index >= 0, index < node.numberOfChildren else { return nil }
            current = node.child(at: index)
        }
        return current
    }

    /// Applies a bookmark edit and registers its inverse, so Undo and Redo walk back and forth,
    /// then reads the bookmarks again for the list.
    func applyBookmarkEdit(_ edit: BookmarkEdit, actionName: String) {
        guard modePermits(edit) else { return }
        document.fileAsRead?.bookmarksWillChange(in: document)
        guard let inverse = edit.apply(to: self) else { return }
        showSavingNoticeIfNeeded { $0.takesBookmarks ? nil : .structure }
        registerUndo(actionName: actionName, isAddedToFile: true) { $0.applyBookmarkEdit(inverse, actionName: actionName) }
        loadBookmarks()
    }
}

/// One change to the bookmarks. Applying it returns the change that undoes it, or nil when the
/// bookmark it names is no longer there.
enum BookmarkEdit {
    /// Puts the bookmark (with what is nested in it) at this position under the parent.
    case insert(PDFOutline, parentPath: [Int], index: Int)
    case remove(parentPath: [Int], index: Int)
    case rename(path: [Int], title: String)
    /// Takes the bookmark at `path` out and puts it at `index` under the parent at `parentPath`;
    /// both paths name items as they are before the move, and `index` counts the parent's
    /// bookmarks without the moved one.
    case move(path: [Int], parentPath: [Int], index: Int)

    @MainActor
    func apply(to model: ViewerModel) -> BookmarkEdit? {
        switch self {
        case let .insert(bookmark, parentPath, index):
            guard let parent = model.outline(at: parentPath), index <= parent.numberOfChildren else { return nil }
            parent.insertChild(bookmark, at: index)
            return .remove(parentPath: parentPath, index: index)
        case let .remove(parentPath, index):
            // Keep the removed bookmark so the inverse can put the same one back.
            guard let bookmark = model.outline(at: parentPath + [index]) else { return nil }
            bookmark.removeFromParent()
            return .insert(bookmark, parentPath: parentPath, index: index)
        case let .rename(path, title):
            guard let bookmark = model.outline(at: path) else { return nil }
            let previous = bookmark.label ?? ""
            bookmark.label = title
            return .rename(path: path, title: previous)
        case let .move(path, parentPath, index):
            // Hold on to the items themselves: taking the bookmark out can shift the paths. A
            // parent inside the bookmark would leave with it, so that move is refused.
            guard !parentPath.starts(with: path), let bookmark = model.outline(at: path), let oldParent = bookmark.parent,
                  let oldIndex = path.last, let newParent = model.outline(at: parentPath) else { return nil }
            bookmark.removeFromParent()
            guard index <= newParent.numberOfChildren else {
                // Put it back where it was rather than lose it.
                oldParent.insertChild(bookmark, at: oldIndex)
                return nil
            }
            newParent.insertChild(bookmark, at: index)
            // The way back is from where it is now to its old parent, read after the move.
            guard let newPath = model.path(of: bookmark), let oldParentPath = model.path(of: oldParent)
            else { return nil }
            return .move(path: newPath, parentPath: oldParentPath, index: oldIndex)
        }
    }
}

extension PDFDocument {
    /// The top-level heading the pages' own bookmarks are kept under. A table of contents entry
    /// that happens to have the same name leads somewhere, which the heading does not.
    var bookmarksHeading: PDFOutline? {
        guard let root = outlineRoot else { return nil }
        return (0..<root.numberOfChildren).lazy.compactMap { root.child(at: $0) }.first(where: \.isBookmarksHeading)
    }
}

extension PDFOutline {
    /// A copy with all that is nested in it, for a document made of copies of the pages. `copied` gives the
    /// same place on the copy of a page.
    func copy(leadingTo copied: (PDFDestination?) -> PDFDestination?) -> PDFOutline {
        let bookmark = PDFOutline()
        bookmark.label = label
        bookmark.isOpen = isOpen
        bookmark.destination = copied(destination)
        // A Go To action is pointed at the copied page; other actions (web links) carry over.
        if let goTo = action as? PDFActionGoTo {
            bookmark.action = copied(goTo.destination).map(PDFActionGoTo.init(destination:))
        } else {
            bookmark.action = action
        }
        for index in 0..<numberOfChildren {
            guard let child = child(at: index) else { continue }
            bookmark.insertChild(child.copy(leadingTo: copied), at: bookmark.numberOfChildren)
        }
        return bookmark
    }
}

extension PDFDestination {
    /// The top left of a page as it is shown (its crop box), not its middle.
    convenience init(topOf page: PDFPage) {
        let box = page.bounds(for: .cropBox)
        self.init(page: page, at: CGPoint(x: box.minX, y: box.maxY))
    }
}

private extension PDFOutline {
    /// Whether this is the heading of the pages' own bookmarks, by its name and leading nowhere.
    var isBookmarksHeading: Bool {
        Self.bookmarksHeadingNames.contains(label ?? "") && destination == nil && action == nil
    }

    /// The heading's name in every language of the app: a file bookmarked in Japanese keeps its
    /// marks when it is opened in English.
    private static let bookmarksHeadingNames: Set<String> = Set(
        Bundle.main.localizations.compactMap { language in
            Bundle.main.path(forResource: language, ofType: "lproj").flatMap(Bundle.init(path:))?
                .localizedString(forKey: "Bookmarks", value: nil, table: nil)
        } + ["Bookmarks"])
}
