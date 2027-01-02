import SwiftUI

// The folders of the files listed in the Lounge, the folders inside them, and the PDFs in a folder that are not
// in the history.

extension LoungeView {
    /// The folders in the Lounge now: a few, or all once they are asked for. The chosen one stays with the few when
    /// others come before it, or it would close as the last file opened from it is moved elsewhere.
    var listedFolders: [OpenedFolder] {
        let all = history.folders
        guard !showsAllFolders else { return all }
        return all.prefix(fewFoldersCount) + all.dropFirst(fewFoldersCount).filter { $0 == chosenFolder }
    }
    /// The pinned folders are always listed.
    private var fewFoldersCount: Int { max(5, history.folders.count(where: history.isPinned)) }

    /// The chosen folder while it is among those listed. One that is not, as its files went missing,
    /// could not be put away again, so the list of files must be back.
    var shownFolder: OpenedFolder? { listedFolders.first { $0 == chosenFolder } }

    /// The folder whose files are shown: the chosen one, or the one inside it that the person went into.
    var currentFolder: OpenedFolder? {
        shownFolder.map { chosen in folderInside.flatMap { chosen.contains($0.path) ? $0 : nil } ?? chosen }
    }

    /// The folders of the files below. They come first because the files can be hundreds; so that
    /// they do not push those away in turn, only a few are shown until all are asked for. Choosing a
    /// folder lists the files opened from it right below it, and choosing it again puts them away. They are the files of the list, in its order. The folders inside it
    /// come before them, and the other PDFs that it has after them. Going into a folder inside puts its
    /// files in the place of these, with the way back above them, so that the list stays as narrow however
    /// deep it is.
    var folders: some View {
        Section("Folders of Recently Opened Files") {
            ForEach(listedFolders) { folder in
                let isChosen = folder == shownFolder
                // A row alone, so that only the folder has its place in the list and not what is shown in it.
                ForEach([folder], id: Self.folderRowID(inside: nil)) { row(of: $0, isChosen: isChosen) }
                if isChosen, let shown = currentFolder {
                    let files = listedFiles.filter { $0.folder == shown }
                    if shown != folder {
                        LoungeFolderPath(folders: way(from: folder, to: shown)) { goTo($0) }
                            .padding(.leading, Self.rowIndentPt)
                            .selectionDisabled()
                    }
                    foldersInside(shown)
                    if showsPictures {
                        pictures(of: files, namingFolders: [])
                    } else {
                        ForEach(files, id: \.[rowIn: shown.path]) { file in
                            row(of: file, in: shown.path, showsFolder: false)
                                .padding(.leading, indentPt)
                        }
                    }
                    otherPDFs(in: shown, hasOthers: !files.isEmpty)
                }
            }
            if showsAllFolders ? history.folders.count > fewFoldersCount : history.folders.count > listedFolders.count {
                showAllFolders(count: history.folders.count, showsAll: $showsAllFolders)
            }
        }
    }

    private func row(of folder: OpenedFolder, isChosen: Bool) -> some View {
        let isPinned = history.isPinned(folder)
        let pinButton = Button(isPinned ? "Unpin" : "Pin", systemImage: isPinned ? "pin.slash" : "pin") {
            history.togglePin(folder)
        }
        let shownWords = isChosen ? Text("Expanded") : Text("Collapsed")
        return row(of: folder, inside: nil) {
            Button { choose(folder) } label: {
                LoungeFolderLabel(folder: folder, isChosen: isChosen, isPinned: isPinned)
            }
            .buttonStyle(.plain)
            // Not as selected, which is said of the files below it while some are being chosen.
            .accessibilityValue(isPinned ? shownWords + Text(verbatim: ", ") + Text("Pinned") : shownWords)
        }
        .contextMenu {
            pinButton
            #if os(macOS)
            Divider()
            PlaceButtons(location: folder.url)
            #endif
        }
        #if os(iOS)
        .swipeActions(edge: .trailing, allowsFullSwipe: false) { pinButton.tint(.accentColor) }
        #endif
    }

    /// The row takes files that are dragged onto it. On iOS it also shows whether the keys are at it.
    private func row(of folder: OpenedFolder, inside outer: OpenedFolder?, @ViewBuilder button: () -> some View) -> some View {
        let row = folder[rowInside: outer]
        let setTarget = { (isTarget: Bool) in
            // The next one may have been entered before.
            if isTarget { folderDropTarget = row } else if folderDropTarget == row { folderDropTarget = nil }
        }
        #if os(macOS)
        return button()
            .background(LoungeDropMark(isShown: folderDropTarget == row))
            .onDrop(of: [.fileURL], delegate: LoungeFolderDrop(folder: folder, setTarget: setTarget, move: moveDropped, elsewhere: dropOnLounge))
            .help(folder.path)
        #else
        return LoungeFolderDrop(setTarget: setTarget) { moveDropped($0, to: folder) } content: { button() }
        .background(LoungeDropMark(isShown: folderDropTarget == row))
        .help(folder.path)
        // The list does not see the name in there, where the line between the rows begins.
        .alignmentGuide(.listRowSeparatorLeading) { $0[.leading] + LoungeFolderLabel.nameLeadingPt }
        .modifier(KeysMark(isAtKeys: keyRows.contains(row)))
        #endif
    }

    private func showAllFolders(count: Int, showsAll: Binding<Bool>) -> some View {
        #if os(macOS)
        LoungeShowAllFolders(count: count, showsAll: showsAll, elsewhere: dropOnLounge)
        #else
        LoungeShowAllFolders(count: count, showsAll: showsAll)
        #endif
    }

    /// How far what is in a folder stands in from it.
    private static let rowIndentPt: CGFloat = 24
    /// The same for its files: pictures begin at the edge.
    private var indentPt: CGFloat { showsPictures ? 0 : Self.rowIndentPt }

    // MARK: The folders inside a folder

    /// The folders on the way from one to another that is inside it, with both.
    func way(from outer: OpenedFolder, to inner: OpenedFolder) -> [OpenedFolder] {
        let names = inner.path.dropFirst(outer.path.count).split(separator: "/")
        return names.reduce(into: [outer]) { way, name in way.append(OpenedFolder(path: way.last!.path + "/" + name)) }
    }

    /// The folders inside the one shown, a few until all are asked for, as a folder can have more of them than
    /// files. They are there once the app has access to it.
    @ViewBuilder
    private func foldersInside(_ folder: OpenedFolder) -> some View {
        if let otherPDFs, otherPDFs.folders == [folder] {
            let inside = otherPDFs.foldersInside
            ForEach(shownFoldersInside, id: Self.folderRowID(inside: folder)) { inner in
                row(of: inner, inside: folder) {
                    Button { goTo(inner) } label: { LoungeFolderLabel(folder: inner, isInside: true) }
                        .buttonStyle(.plain)
                }
                #if os(macOS)
                .contextMenu { PlaceButtons(location: inner.url) }
                #endif
                .padding(.leading, Self.rowIndentPt)
            }
            if inside.count > Self.fewFoldersInsideCount {
                showAllFolders(count: inside.count, showsAll: $showsAllFoldersInside)
                    .padding(.leading, Self.rowIndentPt)
            }
        }
    }

    private static let fewFoldersInsideCount = 5

    /// The folders inside the one shown, as many as are listed.
    var shownFoldersInside: [OpenedFolder] {
        guard let otherPDFs, let currentFolder, otherPDFs.folders == [currentFolder] else { return [] }
        let inside = otherPDFs.foldersInside
        return showsAllFoldersInside ? inside : Array(inside.prefix(Self.fewFoldersInsideCount))
    }

    #if os(macOS)
    /// What the list knows the row of a folder by, so that the keys stop at it.
    private static func folderRowID(inside outer: OpenedFolder?) -> KeyPath<OpenedFolder, LoungeRowID> { \.[rowInside: outer] }
    #else
    /// By its path, which is none of what the list selects: only files are chosen there.
    private static func folderRowID(inside outer: OpenedFolder?) -> KeyPath<OpenedFolder, String> { \.path }
    #endif

    /// Lists the files of a folder below it, or puts them away when they are listed already.
    func choose(_ folder: OpenedFolder) { (chosenFolder, folderInside) = (folder == shownFolder ? nil : folder, nil) }

    /// Shows a folder inside the chosen one, or that one again, in the place of the folder shown now. It is read
    /// first: the list would be short for a moment without its files, and jump to its end. A row is selected once
    /// it is there, for the keys to go on from.
    func goTo(_ folder: OpenedFolder, thenSelecting row: (@MainActor () -> LoungeRowID?)? = nil) {
        let before = (chosenFolder, folderInside)
        let paths = foldersToRead.pathsInHistory
        Task {
            guard let read = await read([folder], besides: paths, entryLimit: 0), (chosenFolder, folderInside) == before else { return }
            (folderInside, otherPDFs) = (folder, read)
            (showsAllOtherPDFs, showsAllFoldersInside) = (false, false)
            guard let row else { return }
            // After the list has made its rows.
            DispatchQueue.main.async { keyRows = Set([row()].compactMap { $0 }) }
        }
    }

    /// Shows copies that were just made, in the folder they are in, which is opened for that. While there is a
    /// search or a filter, that is left alone.
    func showCopies(_ copies: [URL], in folder: OpenedFolder) async {
        guard showsFolders, folder == currentFolder || history.folders.contains(folder),
              let read = await read([folder], besides: pathsInHistory, entryLimit: 0), read.canRead else {
            await history.followMovedFiles()
            return
        }
        if folder != currentFolder {
            if !listedFolders.contains(folder) { showsAllFolders = true }
            (chosenFolder, folderInside, showsAllOtherPDFs, showsAllFoldersInside) = (folder, nil, false, false)
        }
        otherPDFs = read
        // The same places can be written in different ways.
        let names = Set(copies.map(\.lastPathComponent))
        let files = read.files.filter { names.contains(URL(filePath: $0.path).lastPathComponent) }
        if !files.allSatisfy(shownOtherPDFs.contains) { showsAllOtherPDFs = true }
        #if os(macOS)
        // After the list has made its rows.
        DispatchQueue.main.async {
            clearSelection()
            if showsPictures { files.forEach { pictureSelection.toggle($0.id) } } else { selection = Set(files.map(\.[rowIn: folder.path])) }
            giveListTheKeys()
        }
        #endif
        fileToShow = files.first
    }

    // MARK: The other PDFs in a folder

    /// The PDFs in the chosen folder that are not in the history, so that the next one can be opened without
    /// going to the Finder. They are not called unopened: one removed from the history is among them. They
    /// are rows or pictures as the files above them, and are selected and dragged with them.
    @ViewBuilder
    private func otherPDFs(in folder: OpenedFolder, hasOthers: Bool) -> some View {
        if let otherPDFs, otherPDFs.folders == [folder] {
            if otherPDFs.canRead {
                if otherPDFs.files.isEmpty {
                    // Said rather than left out: it may be all that giving access to the folder brought.
                    Text(hasOthers ? "There are no other PDFs in this folder." : "There are no PDFs in this folder.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .padding(.leading, indentPt)
                        .selectionDisabled()
                } else {
                    Text("Other PDFs in This Folder")
                        .font(.subheadline.bold())
                        .foregroundStyle(.secondary)
                        .accessibilityAddTraits(.isHeader)
                        .padding(.leading, indentPt)
                        .padding(.top, 6)
                        .listRowSeparator(.hidden, edges: .top)
                        .selectionDisabled()
                    otherPDFRows(in: folder.path)
                }
            } else {
                VStack(alignment: .leading, spacing: 2) {
                    Button("Show Other PDFs in This Folder…") { askForAccess(to: folder) }
                        .buttonStyle(.borderless)
                    Text("You give access to the folder once.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                .padding(.leading, Self.rowIndentPt)
                .selectionDisabled()
            }
        }
    }

    /// The other PDFs shown, a few until all are asked for: below their folder, or those a search found.
    @ViewBuilder
    func otherPDFRows(in place: String) -> some View {
        let isBelowFolder = place != Self.otherPDFsPlace
        if showsPictures {
            pictures(of: shownOtherPDFs, namingFolders: [])
        } else {
            ForEach(shownOtherPDFs, id: \.[rowIn: place]) { file in
                row(of: file, in: place, showsFolder: !isBelowFolder)
                    .padding(.leading, isBelowFolder ? Self.rowIndentPt : 0)
            }
        }
        if listedOtherPDFs.count > Self.fewOtherPDFsCount {
            Button(showsAllOtherPDFs ? "Show Fewer PDFs" : "Show All \(listedOtherPDFs.count) PDFs") { showsAllOtherPDFs.toggle() }
                .buttonStyle(.borderless)
                .padding(.leading, isBelowFolder ? Self.rowIndentPt : 0)
                .selectionDisabled()
        }
    }

    /// A folder can have hundreds, which would push the other folders away.
    private static let fewOtherPDFsCount = 20

    /// The other PDFs in the chosen folder, or all that a search found. None has a star or a time it was
    /// opened at, so a filter for either leaves them out.
    var listedOtherPDFs: [OpenedFile] {
        if isSearching {
            guard !showsStarredOnly, searchedPeriod == .anyTime else { return [] }
            return searchedFolder.map { folder in otherPDFsFound.filter { folder.contains($0.path) } } ?? otherPDFsFound
        }
        guard let otherPDFs, let currentFolder, otherPDFs.folders == [currentFolder] else { return [] }
        return otherPDFs.files
    }

    var shownOtherPDFs: [OpenedFile] {
        showsAllOtherPDFs ? listedOtherPDFs : Array(listedOtherPDFs.prefix(Self.fewOtherPDFsCount))
    }

    /// What makes it necessary to look into folders: others are needed, or the files in them changed, here or
    /// in another app meanwhile.
    struct FoldersToRead: Equatable {
        let folders: [OpenedFolder]
        /// Where the files of the history are, which are not among the others.
        let pathsInHistory: Set<String>
        let timesFollowed: Int
        let lastRename: OpenHistory.Rename?
    }

    /// The folder shown, or all of them while there is a search.
    var foldersToRead: FoldersToRead {
        let folders = isSearching ? history.folders : currentFolder.map { [$0] } ?? []
        return FoldersToRead(folders: folders, pathsInHistory: folders.isEmpty ? [] : pathsInHistory, timesFollowed: history.timesFollowed, lastRename: history.lastRename)
    }

    /// One not found is not among them: when a file is there with its name, it is another one.
    private var pathsInHistory: Set<String> {
        Set(history.files.filter { !history.missingFiles.contains($0.id) }.map(\.path))
    }

    func readOtherPDFs() async {
        let toRead = foldersToRead
        let (folders, paths) = (toRead.folders, toRead.pathsInHistory)
        guard !folders.isEmpty else {
            otherPDFs = nil
            return
        }
        if otherPDFs?.folders != folders { (showsAllOtherPDFs, showsAllFoldersInside) = (false, false) }
        // A search looks into the folders inside as well, once those right at hand are there to be found.
        for entryLimit in isSearching ? [0, Self.searchedEntryLimit] : [0] {
            guard let read = await read(folders, besides: paths, entryLimit: entryLimit) else { return }
            otherPDFs = read
        }
    }

    /// Nil when it is not needed any more.
    private func read(_ folders: [OpenedFolder], besides paths: Set<String>, entryLimit: Int) async -> OtherPDFs? {
        let readable = folders.filter { FolderAccess.shared.canRead($0.url) }
        // Not on the main thread: a folder on another disk or a server can take its time.
        let reading = Task.detached { FolderAccess.contentsOfAll(readable, besides: paths, entryLimit: entryLimit) }
        let found = await withTaskCancellationHandler { await reading.value } onCancel: { reading.cancel() }
        guard !Task.isCancelled else { return nil }
        return OtherPDFs(folders: folders, files: found.contents.flatMap(\.otherPDFs), foldersInside: found.contents.first?.folders ?? [],
                         canRead: !found.contents.isEmpty, isIncomplete: entryLimit > 0 && !found.isComplete)
    }

    /// How many files and folders a search looks at before it goes into no more folders.
    private static let searchedEntryLimit = 50_000

    /// Whether a search may have missed PDFs, as there was too much to look into.
    var otherPDFsFoundAreIncomplete: Bool {
        otherPDFsToFind != nil && !showsStarredOnly && searchedPeriod == .anyTime && otherPDFs?.isIncomplete == true
    }

    /// What the names of the other PDFs are searched for.
    struct OtherPDFsToFind: Equatable {
        let words: SearchedWords
        let files: [OpenedFile]
    }

    var otherPDFsToFind: OtherPDFsToFind? {
        isSearching && !searchedWords.all.isEmpty ? OtherPDFsToFind(words: searchedWords, files: otherPDFs?.files ?? []) : nil
    }

    /// Finds the other PDFs with all of the words in their names. The documents themselves are not looked
    /// into: a folder can have hundreds, which take a minute to read and far longer where they are scans, and
    /// the text of a document the person never opened would be kept.
    func findOtherPDFs() async {
        guard let sought = otherPDFsToFind else {
            otherPDFsFound = []
            return
        }
        let names = Dictionary(history.folders.map { ($0.path, $0.name) }) { first, _ in first }
        let found = await Task.detached { FolderAccess.find(sought.words, in: sought.files, folderNames: names) }.value
        if !Task.isCancelled { otherPDFsFound = found }
    }

    /// Lets the person give access to the folder, in the system's own panel.
    private func askForAccess(to folder: OpenedFolder) {
        #if os(macOS)
        do {
            guard try FolderAccess.shared.ask(for: folder.url, message: String(localized: "To show the other PDFs in the folder “\(folder.name)”, Karuwaza PDF needs access to it. You are asked only once for each folder.")) else { return }
            Task { await readOtherPDFs() }
        } catch {
            folderNotGiven(error)
        }
        #else
        choose(accessTo: folder) { Task { await readOtherPDFs() } }
        #endif
    }

    #if os(iOS)
    /// Goes on with `whenGiven` once the person chose the folder in the system's own panel.
    func choose(accessTo folder: OpenedFolder, whenGiven: @escaping () -> Void) {
        (folderToAskFor, self.whenFolderGiven) = (folder, whenGiven)
        isChoosingFile = true
    }

    /// The person chose a folder in that panel.
    func accessGiven(to given: URL, for folder: OpenedFolder) {
        do {
            try FolderAccess.shared.keep(given, for: folder.url)
            whenFolderGiven()
        } catch {
            folderNotGiven(error)
        }
    }
    #endif

    private func folderNotGiven(_ error: any Error) {
        movingFailure = FileMovingFailure(title: "The Folder Could Not Be Shown", reasons: [error.localizedDescription])
    }
}

/// The PDFs found in folders of the Lounge that are not in the history.
struct OtherPDFs {
    /// The folders looked into.
    let folders: [OpenedFolder]
    /// Those of each folder together, by their names.
    let files: [OpenedFile]
    /// The folders right in the first of them, for when it is the only one.
    let foldersInside: [OpenedFolder]
    /// Whether the app has access to any of the folders.
    let canRead: Bool
    /// Whether there was too much in them for a search to look into all of it.
    let isIncomplete: Bool
}

/// The way from the chosen folder to the one shown, with a button for each folder on it but the last. Where it
/// does not fit, the last two are left, and a button for the one before.
private struct LoungeFolderPath: View {
    let folders: [OpenedFolder]
    let goTo: (OpenedFolder) -> Void

    var body: some View {
        ViewThatFits(in: .horizontal) {
            way(leavingOut: 0).fixedSize()
            way(leavingOut: max(0, folders.count - 2))
        }
        .font(.subheadline)
        .accessibilityElement(children: .contain)
    }

    private func way(leavingOut count: Int) -> some View {
        HStack(spacing: 6) {
            if count > 0 {
                let folder = folders[count - 1]
                Button("…") { goTo(folder) }
                    .accessibilityLabel(Text(verbatim: folder.name))
                separator
            }
            ForEach(folders.dropFirst(count)) { folder in
                if folder == folders.last {
                    Text(verbatim: folder.name)
                        .bold()
                        .accessibilityAddTraits(.isHeader)
                } else {
                    Button { goTo(folder) } label: { Text(verbatim: folder.name) }
                    separator
                }
            }
        }
        .buttonStyle(.borderless)
        .lineLimit(1)
        .truncationMode(.middle)
    }

    private var separator: some View {
        Image(systemName: "chevron.forward")
            .font(.caption2)
            .foregroundStyle(.secondary)
            .accessibilityHidden(true)
    }
}

/// Shows that a row would take the files held over it, or is about to open for them.
private struct LoungeDropMark: View {
    let isShown: Bool

    var body: some View { RoundedRectangle(cornerRadius: 6).fill(isShown ? Color.accentColor.opacity(0.25) : .clear) }
}

/// Lists all the folders, or a few again. Files held over it for a moment list them all as well, so that they can
/// be dropped on one of them; they do not take the folders away again.
private struct LoungeShowAllFolders: View {
    let count: Int
    @Binding var showsAll: Bool
    #if os(macOS)
    /// Takes what comes from the Finder.
    let elsewhere: LoungeDrop
    #endif
    /// Whether files are held over it that would list the folders.
    @State private var isTarget = false

    /// As long as the system takes for what it opens under a drag, about.
    private static let holdSeconds = 0.8

    var body: some View {
        // Not `springLoadingBehavior`: a row dragged from the same list never opens it (seen on iOS 26.2 and macOS 26.6).
        takingDrags
            .background(LoungeDropMark(isShown: isTarget))
            .task(id: isTarget) {
                guard isTarget, (try? await Task.sleep(for: .seconds(Self.holdSeconds))) != nil else { return }
                (showsAll, isTarget) = (true, false)
            }
            .selectionDisabled()
    }

    @ViewBuilder
    private var takingDrags: some View {
        let setTarget = { (isOver: Bool) in isTarget = isOver && !showsAll }
        let button = Button(showsAll ? "Show Fewer Folders" : "Show All \(count) Folders") { showsAll.toggle() }
            .buttonStyle(.borderless)
            .frame(maxWidth: .infinity, alignment: .leading)
        #if os(macOS)
        // The whole of the row, not only its words.
        button.contentShape(.rect).onDrop(of: [.fileURL], delegate: LoungeFolderDrop(folder: nil, setTarget: setTarget, elsewhere: elsewhere))
        #else
        LoungeFolderDrop(setTarget: setTarget) { button }
        #endif
    }
}

/// A folder in the Lounge: its name and, on macOS, where it is. A path on iOS is the system's own
/// and tells a person nothing, so there only a folder with the name of another one says where it is.
private struct LoungeFolderLabel: View {
    let folder: OpenedFolder
    /// Whether its files are shown below it.
    var isChosen = false
    var isPinned = false
    /// Whether it is inside the one shown, which says where it is.
    var isInside = false
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    #if os(iOS)
    @Environment(\.folderPlaces) private var folderPlaces
    #endif
    /// Increased while the row is selected, when the accent colour is behind it.
    @Environment(\.backgroundProminence) private var backgroundProminence
    private var symbolColor: Color { backgroundProminence == .increased ? .white : .accentColor }

    private static let symbolWidthPt: CGFloat = 34, spacingPt: CGFloat = 10
    /// Where the name begins, but for the largest text, whose symbols are wider.
    static let nameLeadingPt = symbolWidthPt + spacingPt

    var body: some View {
        HStack(spacing: Self.spacingPt) {
            Image(systemName: isChosen ? "folder.fill" : "folder")
                .foregroundStyle(symbolColor)
                // As wide as the files' pictures; the symbol grows wider than that with the text, and
                // the name must not take the room it then needs.
                .frame(minWidth: Self.symbolWidthPt)
                .fixedSize()
                // Those of the history are under a heading that says what they are. One inside another is
                // among files.
                .accessibilityLabel(Text("Folder"))
                .accessibilityHidden(!isInside)
            VStack(alignment: .leading, spacing: 2) {
                Text(verbatim: folder.name)
                    .accessibilitySortPriority(1)
                #if os(iOS)
                if !isInside, let place = folderPlaces[folder.path] {
                    Text(verbatim: place)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                #endif
            }
            .lineLimit(dynamicTypeSize.isAccessibilitySize ? 3 : 1)
            .truncationMode(.middle)
            .layoutPriority(1)
            if isPinned {
                Image(systemName: "pin.fill")
                    .font(.footnote)
                    .foregroundStyle(symbolColor)
                    .accessibilityHidden(true)
            }
            Spacer()
            #if os(macOS)
            if !isInside {
                Text(verbatim: folder.path)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .truncationMode(.middle)
            }
            #endif
            FoldingChevron(isOpen: isChosen)
        }
        .padding(.vertical, 4)
        // The empty space between the two belongs to the button as well.
        .contentShape(Rectangle())
    }
}

/// Shows at the end of a row whether what belongs to it is open below.
struct FoldingChevron: View {
    let isOpen: Bool

    var body: some View {
        Image(systemName: isOpen ? "chevron.down" : "chevron.forward")
            .font(.footnote)
            .foregroundStyle(.secondary)
            // Both are as wide as the wider one, or what is beside it would move when the row is opened.
            .frame(minWidth: 14)
            .accessibilityHidden(true)
    }
}
