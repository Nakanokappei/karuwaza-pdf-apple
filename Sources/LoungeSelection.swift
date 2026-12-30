import SwiftUI

// The files selected in the Lounge, with the pointer, the keys or a finger, and what is done with all of them.

extension LoungeView {
    static let activityHistoryPlace = "Activity History"
    static let listPlace = "List"
    static let textPlace = "Text"
    static let otherPDFsPlace = "Other PDFs"

    #if os(macOS)
    var listSelection: Binding<Set<LoungeRowID>> { $selection }

    /// The rows the keys are at, which are those selected.
    var keyRows: Set<LoungeRowID> {
        get { selection }
        nonmutating set { selection = newValue }
    }

    /// The rows selected, and the pictures as if they were rows.
    var selectedRows: Set<LoungeRowID> {
        selection.union(pictureSelection.files.map { LoungeRowID(place: picturesPlace, file: $0) })
    }
    #else
    /// The rows of the files chosen. A file with two rows is chosen, or not, in both.
    var selection: Set<LoungeRowID> {
        Set(shownRows.filter { chosenFileIDs.contains($0.file.id) }.map(\.id))
    }

    /// A tap opens a file except while files are being chosen, so the list must not take it then.
    var listSelection: Binding<Set<LoungeRowID>> {
        guard isSelecting else { return .constant([]) }
        // The pictures are none of the list's rows: what it says of the rows must not take them away.
        let before = showsPictures ? selection.filter { $0.place == Self.activityHistoryPlace } : selection
        return Binding(get: { before }, set: { rows in
            chosenFileIDs.subtract(before.subtracting(rows).map(\.file))
            chosenFileIDs.formUnion(rows.subtracting(before).map(\.file))
        })
    }
    #endif

    /// The rows of files there are now, from top to bottom, each with its file.
    var shownRows: [(id: LoungeRowID, file: OpenedFile)] {
        func rows(_ files: [OpenedFile], in place: String) -> [(id: LoungeRowID, file: OpenedFile)] {
            files.map { ($0[rowIn: place], $0) }
        }
        let ofDay = isSearching || !showsActivityHistory ? [] : chosenDay.map { rows(history.files(openedOn: $0), in: Self.activityHistoryPlace) } ?? []
        // The same places as in `listOfFiles`.
        if let folder = currentFolder, !showsStarredOnly, !isSearching {
            return ofDay + rows(listedFiles.filter { $0.folder == folder } + shownOtherPDFs, in: folder.path)
        }
        return ofDay + rows(listedFiles, in: Self.listPlace) + rows(isSearching ? shownOtherPDFs : [], in: Self.otherPDFsPlace) + rows(filesFoundByText, in: Self.textPlace)
    }

    /// The first row under the search field.
    var firstListedRow: LoungeRowID? {
        shownRows.first { $0.id.place != Self.activityHistoryPlace }?.id
    }

    /// The files selected, from top to bottom. One selected in two places is there once, and one
    /// that the search or a filter has hidden since is not: nothing is done to a file unseen. On iOS a
    /// file that only gave way to those of an open folder still is, as the number of files tells.
    var selectedFiles: [OpenedFile] {
        #if os(macOS)
        let rows = selectedRows
        if let shelfSelection {
            // As with a row, not one that is no longer on its shelf.
            return shelves(now: .now).first { $0.shelf == shelfSelection.shelf }?.files.filter { $0.id == shelfSelection.file } ?? []
        }
        guard !rows.isEmpty else { return [] }
        let selected = shownRows.filter { rows.contains($0.id) }.map(\.file)
        #else
        guard !chosenFileIDs.isEmpty else { return [] }
        let selected = (shownRows.map(\.file) + listedFiles).filter { chosenFileIDs.contains($0.id) }
        #endif
        var known: Set<OpenedFile.ID> = []
        return selected.filter { known.insert($0.id).inserted }
    }

    #if os(macOS)
    /// More than this many files are opened only when the person says so once more.
    private static let filesOpenedUnasked = 10

    /// Files waiting for the person to say that so many are to be opened.
    struct ManyFiles {
        let count: Int
        let open: @MainActor () -> Void
    }

    /// Opens files, each as a tab of its own.
    func openAll(_ files: [OpenedFile]) {
        askIfMany(files.count) { files.forEach { open($0) } }
    }

    /// Opens files as the tabs of one new window.
    func openAllInNewWindow(_ files: [OpenedFile]) {
        askIfMany(files.count) { openInNewWindow(files.compactMap { locationToOpen($0) }) }
    }

    var dropOnLounge: LoungeDrop { LoungeDrop(isTarget: $isDropTarget, open: openDropped) }

    /// Opens files dropped on the Lounge, at their first page as when they are opened in the Finder.
    func openDropped(_ urls: [URL]) {
        askIfMany(urls.count) { urls.forEach(openDocument) }
    }

    private func askIfMany(_ count: Int, open: @escaping @MainActor () -> Void) {
        if count > Self.filesOpenedUnasked {
            filesToOpen = ManyFiles(count: count, open: open)
        } else {
            open()
        }
    }

    /// Takes the selection away, in the list's table itself. Once the person has selected rows with
    /// ⌘A, SwiftUI no longer passes a selection set from here on to the table (seen on macOS 26.6):
    /// the rows stayed blue, a later ⌘A changed nothing in the table and so was not told of, and
    /// Return and Delete worked on one file though all looked selected.
    func clearSelection() {
        listTable?.deselectAll(nil)
        selection = []
        pictureSelection = PictureSelection()
        shelfSelection = nil
    }

    /// The list's own table: the one that has the keys, or the one that the search field is a row of. The
    /// field alone would not do, as it is not there while it is scrolled away.
    private var listTable: NSTableView? {
        search.view?.window?.firstResponder as? NSTableView
            ?? search.field?.enclosingScrollView?.documentView as? NSTableView
    }

    /// Has the list take the keys after something that was not done in it. With `isListFocused` alone → and ←
    /// worked, but not ↑ and ↓, which are the table's own (seen on macOS 26.6).
    func giveListTheKeys() {
        if let listTable { listTable.window?.makeFirstResponder(listTable) } else { isListFocused = true }
    }

    /// Select All in the Edit menu, or ⌘A. The list's table takes the command before any view here can, and
    /// selects all of its rows: the folders too, with which nothing is done that is done to files, but not the
    /// pictures. So the files alone are selected in their place once the menu has sent it.
    func selectAllFiles(chosenIn menu: Notification) {
        guard (menu.userInfo?["MenuItem"] as? NSMenuItem)?.action == #selector(NSResponder.selectAll(_:)),
              showsPictures || showsFolders, let window = search.view?.window, window.isKeyWindow,
              window.firstResponder is NSTableView else { return }
        clearSelection()
        guard !showsPictures else {
            pictureSelection = PictureSelection(allOf: pictureLines)
            return
        }
        // After the table has let go of the rows, or it would keep those of the folders.
        DispatchQueue.main.async { selection = Set(shownRows.map(\.id)) }
    }

    /// Selects a picture that was clicked, as the list does with a row.
    func selectPicture(_ file: OpenedFile, _ click: LoungeClick) {
        var selected = pictureSelection
        switch click {
        case .alone: selected = PictureSelection(file.id)
        case .toggling: selected.toggle(file.id)
        case .extending: selected.extend(to: file.id, in: pictureLines)
        }
        clearSelection()
        pictureSelection = selected
        // For the keys that do something with what is selected.
        isListFocused = true
    }

    /// Selects a file that was clicked on a shelf. It is selected alone: the shelves are ways to one document,
    /// and what is done with several is done in the list.
    func selectOnShelf(_ file: OpenedFile, _ shelf: Shelf, _ click: LoungeClick) {
        let selected = ShelfSelection(shelf: shelf, file: file.id)
        let isTakenOut = click == .toggling && shelfSelection == selected
        clearSelection()
        shelfSelection = isTakenOut ? nil : selected
        giveListTheKeys()
    }

    /// The keys the folders and the pictures take from the list. None while the search field is in use: even
    /// with the key ignored, the field would no longer hear of ↓, which goes down from it (seen on macOS 26).
    var arrowKeys: Set<KeyEquivalent> {
        if isSearchFieldFocused { return [] }
        return showsPictures ? [.leftArrow, .rightArrow, .upArrow, .downArrow] : [.leftArrow, .rightArrow]
    }

    /// From the search field down to the first file listed under it, as ↓ does in a menu.
    func goToList(_ scroll: ScrollViewProxy) {
        guard let first = firstListedRow else { return }
        isSearchFieldFocused = false
        isListFocused = true
        // After the field has let go of the keys, which takes the selection away.
        DispatchQueue.main.async {
            if showsPictures {
                pictureSelection = PictureSelection(first.file)
                scroll.scrollTo(first.file)
            } else {
                selection = [first]
                scroll.scrollTo(first)
            }
        }
    }
    #else
    func endSelecting() {
        withAnimation { isSelecting = false }
        chosenFileIDs = []
    }

    /// What can be done with the files selected. Opening is not among it: the window shows one
    /// document.
    @ViewBuilder
    var selectionTools: some View {
        let files = selectedFiles
        let actions = LoungeFileActions(files: files, commands: commands(remove: { removed in
            remove(removed)
            endSelecting()
        }, stopKeeping: { folders in
            stopKeeping(folders)
            endSelecting()
        }))
        Group {
            actions.star
            actions.pin
            actions.share
            Text("\(files.count) Files Selected")
                .font(.subheadline)
                .fixedSize()
            Menu {
                actions.move
                actions.duplicate
                actions.combine
                Divider()
                actions.remove
                actions.stopKeeping
                actions.putInTrash
            } label: {
                Label("More Actions", systemImage: "ellipsis.circle")
            }
        }
        // The bar of iOS 26 gives them at least the same room by itself.
        .labelStyle(TouchTargetIconLabelStyle())
        // A narrow screen is hardly wider than the tools, which would not fit with larger text.
        .dynamicTypeSize(...(horizontalSizeClass == .compact ? DynamicTypeSize.large : .accessibility5))
        .disabled(files.isEmpty)
    }

    /// The same tools in a capsule of their own, for the systems before iOS 26: the bottom bar there lays
    /// nothing around them, and puts them closer together than a finger needs.
    var selectionCapsule: some View {
        HStack(spacing: 0) { selectionTools }
            .padding(.horizontal, 8)
            // The shadow is that of the capsule alone: with one on the tools too, More Actions was not drawn
            // while disabled (seen on iOS 17.5).
            .background { Capsule().fill(.regularMaterial).shadow(color: .black.opacity(0.2), radius: 3, y: 1) }
            .padding(.bottom, 8)
    }
    #endif
}
