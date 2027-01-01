import QuickLook
import SwiftUI
import UniformTypeIdentifiers

// The Lounge: the way back to the documents opened before. It lists documents only. On macOS it is
// a tab, like a browser's new tab page: each window can have one beside its documents' tabs, and a
// document chosen in it opens as another tab of that window. On iOS, where the document list is
// what is there, it is a sheet that the document window's Lounge button brings up, and it goes
// away when a document opens.

/// The documents opened before, on one screen: the activity history of the last weeks across the
/// width, and below it the list, with two shelves of the ones opened most above it. Choosing a
/// document opens it.
///
/// A heading above them greets the person. The activity history is above the list
/// and not beside it so that a wider window always shows more of the past. On macOS the Lounge fills
/// its tab; on iOS it is a sheet over the document.
struct LoungeView: View {
    let history = OpenHistory.shared
    /// Opens the document at a location that came out of the history.
    let openDocument: (URL) -> Void
    #if os(macOS)
    /// Opens documents in a window of their own, to have them beside those of this one.
    let openInNewWindow: ([URL]) -> Void
    #endif
    /// Where Find (⌘F) asks for the cursor in the list's search field.
    let search: LoungeSearch
    #if os(macOS)
    /// Takes back removing files from the history (Edit › Undo).
    let undoManager: UndoManager
    @FocusState var isSearchFieldFocused: Bool
    @FocusState var isListFocused: Bool
    /// The files about to be opened at once, while the person is asked because they are many.
    @State var filesToOpen: ManyFiles?
    /// Whether files are held over the Lounge that would open if dropped.
    @State var isDropTarget = false
    #else
    /// The document under the sheet, which is there already when it is chosen.
    let shownFileURL: URL?
    /// Whether files are being chosen to do something with all of them. On macOS they can be at any
    /// time, with the arrow keys or with ⌘ or ⇧ held.
    @State var isSelecting = false
    #endif
    /// The row of the folder that files dragged from the Lounge are held over.
    @State var folderDropTarget: LoungeRowID?
    /// The file that Quick Look shows, and all it can go through.
    @State var previewedURL: URL?
    @State var previewedURLs: [URL] = []
    @State var accessedURLs: [URL] = []
    #if os(macOS)
    /// The rows selected. Use `selectedFiles`: a row selected may no longer be shown.
    @State var selection: Set<LoungeRowID> = []
    /// The file selected on a shelf, while nothing is selected in the list.
    @State var shelfSelection: ShelfSelection?
    #else
    /// The files chosen while `isSelecting`. Files and not rows: opening a folder takes the list's
    /// rows away, and the files chosen in it must stay chosen.
    @State var chosenFileIDs: Set<OpenedFile.ID> = []
    /// The row that the keys of a keyboard are at: a file's or a folder's.
    @State var keyRows: Set<LoungeRowID> = []
    #endif
    /// The files selected while the list shows pictures, which are not rows, or on iOS the one that the keys are
    /// at. Only this or the rows have any.
    @State var pictureSelection = PictureSelection()
    /// A file to scroll to once.
    @State var fileToShow: OpenedFile?
    /// The file that was chosen but is not there, while the person is told.
    @State var notFoundFile: OpenedFile?
    /// The file not found that the person is showing the place of, in the system's own panel.
    @State var fileToChooseAgain: OpenedFile?
    @State var isChoosingFile = false
    /// The file whose new name is asked for, the name typed so far, and why it could not be given.
    @State var fileToRename: OpenedFile?
    @State var newName = ""
    @State var renamingFailure: String?
    /// Why files could not be moved or put in the Trash.
    @State var movingFailure: FileMovingFailure?
    /// The file whose information is shown.
    @State var fileToTellOf: OpenedFile?
    /// The file whose memo is being written, and what is typed so far.
    @State var fileToWriteMemoOf: OpenedFile?
    @State var newMemo = ""
    #if os(iOS)
    /// The files about to be combined into one PDF, and where that was saved, until it opens.
    @State var filesToCombine: FilesToCombine?
    @State var savedOnePDF: URL?
    #endif
    @State var showsStarredOnly = false
    /// What is typed in the list's search field.
    @State var searchField = ""
    /// The folder and the time that narrow down what the search lists. They go when the search ends:
    /// the list would leave files out with nothing on screen that tells why.
    @State var searchedFolder: OpenedFolder?
    @State var searchedPeriod = SearchedPeriod.anyTime
    let recentSearches = RecentSearches.shared
    /// The search in the documents themselves, with the same text.
    @State var textSearch = DocumentTextSearch()
    /// The files under which every place is listed where the text searched for was found.
    @State var filesShowingAllPlaces: Set<OpenedFile.ID> = []
    /// Whether the list has the files that are not found. Kept for the app; off until it is chosen.
    @AppStorage("showsFilesNotFound") var showsFilesNotFound = false
    /// What the list goes by, also below a chosen folder. Kept for the app.
    @AppStorage("listOrder") var listOrder = ListOrder.lastOpened
    /// Whether the list, also that of a chosen folder, shows rows or pictures. Kept for the app.
    @AppStorage("listLook") var listLook = ListLook.rows
    /// How many pictures are side by side: as many as fit the width of the Lounge.
    @State var pictureColumnCount = 1
    /// Kept for the app.
    @AppStorage("pictureSize") var pictureSize = PictureSize.medium
    /// How much larger than usual the names of the pictures are.
    @ScaledMetric(relativeTo: .caption) private var textScale: CGFloat = 1
    var pictureWidthPt: CGFloat { pictureSize.widthPt(textScale: textScale) }
    /// Chosen in the activity history. "This Week" in the list is the same week.
    @AppStorage("weekStart") var weekStart = WeekStart.monday
    /// The files not found that are about to be removed from the history, while the person is asked.
    @State var filesToRemove: [OpenedFile]?
    @State var showsAllFolders = false
    /// The folder whose files are shown below it. None at first.
    @State var chosenFolder: OpenedFolder?
    /// The folder inside that one, at any depth, that the person went into, whose files are shown in its place.
    @State var folderInside: OpenedFolder?
    @State var showsAllFoldersInside = false
    /// The PDFs that are in that folder besides, or while there is a search, in all folders the app
    /// can read and those inside them.
    @State var otherPDFs: OtherPDFs?
    /// Those of them with the words searched for in their names.
    @State var otherPDFsFound: [OpenedFile] = []
    @State var showsAllOtherPDFs = false
    /// The day chosen in the activity history. None at first. Use `listedDay` for what the list shows.
    @State var chosenDay: Date?
    /// How many weeks the activity history shows: as many as fit the width of the Lounge.
    @State var weekCount = 1
    /// How many weeks before this one the activity history ends, for the person who looks further back.
    @State var weeksBack = 0
    /// Whether the activity history is shown above the list, and which shelves are. Kept for the app; all
    /// of them until the person puts one away.
    @AppStorage("showsActivityHistory") var showsActivityHistory = true
    @AppStorage("showsContinueReading") var showsContinueReading = true
    @AppStorage("showsOftenOpenedAtThisTime") var showsOftenOpenedAtThisTime = true
    @AppStorage("showsOftenOpenedLately") var showsOftenOpenedLately = true
    /// Whether what comes from GitHub is shown below the documents. What is not shown is not read either.
    @AppStorage("showsReleaseNotes") var showsReleaseNotes = true
    @AppStorage("showsDiscussions") var showsDiscussions = true
    #if os(iOS)
    /// What was just done to files, while the way to take it back is on screen.
    @State var lastChange: LoungeChange?
    /// The files being moved, with where they are, while the person chooses the folder.
    @State var filesToMove: [(file: OpenedFile, url: URL)] = []
    @State var isChoosingFolder = false
    /// The files being shared, while the system's share sheet is up.
    @State var sharedFiles: SharedFiles?
    @Environment(\.dismiss) var dismiss
    @Environment(\.dynamicTypeSize) var dynamicTypeSize
    /// Compact where the screen is low: on an iPhone on its side.
    @Environment(\.verticalSizeClass) private var verticalSizeClass
    /// Compact where the screen is narrow: on an iPhone upright, or in a narrow window on an iPad.
    @Environment(\.horizontalSizeClass) var horizontalSizeClass
    /// At the largest text sizes, and on an iPhone on its side, the heading takes too much of the
    /// screen, so there it is the list's first row, which scrolls away.
    private var isHeadingInList: Bool {
        (dynamicTypeSize.isAccessibilitySize || verticalSizeClass == .compact) && !history.files.isEmpty
    }
    /// The name of the file chosen where the system cannot open it from here (before iOS 18), while the person
    /// is told where to open it instead.
    @State var documentListFileName: String?
    /// The folder the person is asked to give access to, in the panel that otherwise is for a file not found:
    /// of two such panels in one view, only the outer one ever opens (seen on iOS 26.2).
    @State var folderToAskFor: OpenedFolder?
    /// What waits for that folder.
    @State var whenFolderGiven: () -> Void = {}
    /// The same before that panel, while the person is told what the folder is needed for.
    @State var folderNeeded: NeededFolder?
    #endif

    var body: some View {
        screen
            .onChange(of: searchText) { (filesShowingAllPlaces, showsAllOtherPDFs) = ([], false) }
            .onChange(of: isSearching) { if !isSearching { clearConditions() } }
            // Whoever narrows a search down has made use of it.
            .onChange(of: searchedFolder) { if hasConditions { noteSearch() } }
            .onChange(of: searchedPeriod) { if hasConditions { noteSearch() } }
            .task(id: searchedWords) {
                // While typing goes on, each letter starts this anew.
                do { try await Task.sleep(for: .milliseconds(200)) } catch { return }
                await textSearch.find(searchedWords)
            }
            .task(id: filesToSearch.map(\.bookmark)) {
                if filesToSearch.isEmpty { textSearch.end() } else { await textSearch.read(filesToSearch) }
            }
            .task(id: foldersToRead) { await readOtherPDFs() }
            .task(id: otherPDFsToFind) { await findOtherPDFs() }
            .sheet(item: $fileToTellOf) { LoungeFileInfo(file: $0) }
            #if os(iOS)
            .sheet(item: $filesToCombine, onDismiss: openOnePDF) { OrganizePagesSheet(files: $0.files) { savedOnePDF = $0 } }
            #endif
            .quickLookPreview($previewedURL, in: previewedURLs)
            .onChange(of: previewedURL) { _, url in
                if url == nil { endPreview() }
            }
            .fileImporter(isPresented: $isChoosingFile, allowedContentTypes: typesToChoose) { result in
                guard case let .success(url) = result else { return }
                #if os(iOS)
                if let folderToAskFor {
                    accessGiven(to: url, for: folderToAskFor)
                    return
                }
                #endif
                if let fileToChooseAgain { history.fileChosenAgain(fileToChooseAgain, at: url) }
            }
            #if os(iOS)
            .fileDialogDefaultDirectory(folderToAskFor?.url)
            #endif
            .fileDialogMessage(Text("Choose the file “\(fileToChooseAgain?.name ?? "")”"))
            .modifier(FileRenamingAlerts(file: $fileToRename, newName: $newName, failure: $renamingFailure) { rename($0, to: $1) })
            .modifier(LoungeMemoAlert(file: $fileToWriteMemoOf, newMemo: $newMemo, write: writeMemo))
            .alert(Text(movingFailure?.title ?? ""), isPresented: Binding(presenting: $movingFailure), presenting: movingFailure) { _ in
                Button("OK") {}
            } message: { Text(verbatim: $0.reasons.joined(separator: "\n")) }
            #if os(iOS)
            .fileMover(isPresented: $isChoosingFolder, files: filesToMove.map(\.url), onCompletion: filesMoved, onCancellation: endMoving)
            .alert(Text(folderNeeded?.title ?? ""), isPresented: Binding(presenting: $folderNeeded), presenting: folderNeeded) { needed in
                Button("Choose Folder…") { choose(accessTo: needed.folder, whenGiven: needed.goOn) }
                Button("Cancel", role: .cancel) {}
            } message: { Text($0.words) }
            .sheet(item: $sharedFiles) { files in
                ShareSheet(files: files) { sharedFiles = nil }
                    .presentationDetents([.medium, .large])
            }
            #endif
    }

    /// What the system's panel lets the person choose.
    private var typesToChoose: [UTType] {
        #if os(iOS)
        if folderToAskFor != nil { return [.folder] }
        #endif
        return PDFFileDocument.readableContentTypes
    }

    /// The Lounge for its platform, which counts the weeks and the pictures that fit side by side in it.
    private var screen: some View {
        platformScreen
            .onGeometryChange(for: Int.self) { LoungeActivityHistory.weekCount(fitting: $0.size.width) } action: { weekCount = $0 }
            .onGeometryChange(for: Int.self) { [pictureWidthPt] in
                LoungeFilePicture.columnCount(fitting: $0.size.width, pictureWidthPt: pictureWidthPt)
            } action: { pictureColumnCount = $0 }
            .modifier(LoungeUpkeep(notFoundFile: $notFoundFile, chooseAgain: chooseAgain))
            .modifier(ShownAction(action: readNews))
            .onChange(of: [showsReleaseNotes, showsDiscussions]) { readNews() }
    }

    @ViewBuilder
    private var platformScreen: some View {
        #if os(macOS)
        VStack(spacing: 0) {
            heading
            Divider()
            listAndActivityHistory
            Divider()
            HStack {
                // At the bottom left, where the person can read off which version they have. Selectable, to
                // be copied into a report.
                if let appVersion = Bundle.main.appVersion {
                    Text("Version \(appVersion)")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                        .textSelection(.enabled)
                }
                Spacer()
                Button("Open…") { NSDocumentController.shared.openDocument(nil) }
            }
            .padding()
        }
        .frame(minWidth: 380, minHeight: 240)
        .overlay {
            if isDropTarget {
                Rectangle().strokeBorder(Color.accentColor, lineWidth: 3).allowsHitTesting(false)
            }
        }
        .onDrop(of: [.fileURL], delegate: dropOnLounge)
        .alert("Open \(filesToOpen?.count ?? 0) Files?", isPresented: Binding(presenting: $filesToOpen), presenting: filesToOpen) { files in
            Button("Open") {
                // While the question is up, the window keeps to its tab and takes no new ones.
                (search.view?.window?.windowController as? TabbedWindowController)?.afterSheet(files.open)
            }
            Button("Cancel", role: .cancel) {}
        }
        #else
        NavigationStack {
            VStack(spacing: 0) {
                if !isHeadingInList && !isSearching { heading }
                listAndActivityHistory
            }
            .navigationTitle("Lounge")
            .navigationBarTitleDisplayMode(.inline)
            .safeAreaInset(edge: .bottom) {
                VStack(spacing: 0) {
                    if let lastChange {
                        LoungeChangeNotice(change: lastChange) {
                            lastChange.takeBack()
                            withAnimation { self.lastChange = nil }
                        } dismiss: {
                            withAnimation { self.lastChange = nil }
                        }
                    }
                    if #unavailable(iOS 26), isSelecting { selectionCapsule }
                }
            }
            // The document window's back button leaks into the sheet and does nothing there.
            .navigationBarBackButtonHidden()
            // So does its kind of toolbar, which has the title at the left on an iPad.
            .toolbarRole(.navigationStack)
            .toolbar {
                // In the place of the title, which has no room for a picture.
                ToolbarItem(placement: .principal) { name.font(.headline) }
                ToolbarItem(placement: .topBarLeading) { showInLounge }
                ToolbarItem(placement: .confirmationAction) {
                    // Ends the selecting first, as in the Files app.
                    Button("Done") { if isSelecting { endSelecting() } else { dismiss() } }
                }
                if #available(iOS 26, *), isSelecting {
                    ToolbarItemGroup(placement: .bottomBar) {
                        // Only at the ends, so that the bar lays one capsule around the tools, in its middle.
                        Spacer()
                        selectionTools
                        Spacer()
                    }
                }
            }
        }
        .alert("Open “\(documentListFileName ?? "")” from the document list", isPresented: Binding(presenting: $documentListFileName)) {
            Button("OK") {}
        } message: {
            Text("This version of iOS cannot open another document from the Lounge.")
        }
        #endif
    }

    /// The name, followed by the bookshelf that the tab and the button that lead here also show, so
    /// that the person sees they are in the same place. Only the name is bold: the bookshelf keeps
    /// the regular weight it has there.
    var name: some View {
        HStack(spacing: 8) {
            Text("Lounge")
                .accessibilityAddTraits(.isHeader)
            Image(systemName: "books.vertical")
                .fontWeight(.regular)
                .accessibilityHidden(true)
        }
    }

    /// Which parts the Lounge shows. Beside its name and not among the list's options, as it is about the whole
    /// Lounge; so it is also there before any document was opened.
    private var showInLounge: some View {
        Menu("Show in Lounge", systemImage: "slider.horizontal.3") {
            Toggle("Activity History", isOn: $showsActivityHistory)
            Divider()
            Toggle("Continue Reading", isOn: $showsContinueReading)
            Toggle("Often Opened at This Time", isOn: $showsOftenOpenedAtThisTime)
            Toggle("Often Opened Lately", isOn: $showsOftenOpenedLately)
            Divider()
            Toggle("Release Notes", isOn: $showsReleaseNotes)
            Toggle("Discussions", isOn: $showsDiscussions)
        }
    }

    /// The Lounge's name, which the tab on macOS and the button on iOS that lead here show only a
    /// symbol for, and a greeting.
    private var heading: some View {
        VStack(alignment: .leading, spacing: 4) {
            #if os(macOS)
            // On iOS the sheet's bar has the name, as its title.
            HStack {
                name
                    .font(.title.bold())
                Spacer()
                showInLounge
                    .fixedSize()
            }
            #endif
            if !isSearching {
                LoungeGreeting()
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding()
    }

    /// The list and the activity history together, or what is said in their place while nothing
    /// was opened.
    @ViewBuilder
    private var listAndActivityHistory: some View {
        if history.files.isEmpty {
            List {
                ContentUnavailableView {
                    Label("No Recent Documents", systemImage: "clock")
                } description: {
                    Text("Documents you open are listed here.")
                } actions: {
                    // The list's options, which have it otherwise, are not there without a list.
                    foldersNotKept.fixedSize()
                }
                    .frame(maxWidth: .infinity)
                    .listRowSeparator(.hidden)
                    .listRowBackground(Color.clear)
                communitySections
            }
        } else {
            // Worked out again every few minutes, as the time of day moves on while the Lounge is
            // open, and the day with it. Around the whole list, since a section inside it would no
            // longer be one.
            TimelineView(.periodic(from: .now, by: 5 * 60)) { timeline in
                #if os(macOS)
                ScrollViewReader { scroll in
                    list(now: timeline.date)
                        .focused($isListFocused)
                        .onAppear {
                            // The list was gone while the history was empty, and the keys with it. After
                            // Undo it is back with its files still selected, so they get the keys again.
                            guard !selectedFiles.isEmpty else { return }
                            DispatchQueue.main.async { isListFocused = true }
                        }
                        .onChange(of: search.fieldFocusRequests) { goToSearchField(scroll) }
                        .onChange(of: showsActivityHistory) { goToActivityHistory(scroll) }
                        // The search field is in the list as well, and keeps its own keys.
                        .onKeyPress(.return) {
                            guard !isSearchFieldFocused else { return .ignored }
                            if selectedFiles.isEmpty { return openSelectedFolder() ? .handled : .ignored }
                            openAll(selectedFiles)
                            return .handled
                        }
                        .onKeyPress(.space) {
                            guard !isSearchFieldFocused, !selectedFiles.isEmpty else { return .ignored }
                            preview(selectedFiles)
                            return .handled
                        }
                        .onKeyPress(keys: arrowKeys) { press in
                            if goThroughFolders(press.key, press.modifiers) == .handled { return .handled }
                            return showsPictures ? goToPicture(press.key, press.modifiers, scroll) : .ignored
                        }
                        .onReceive(NotificationCenter.default.publisher(for: NSMenu.didSendActionNotification)) {
                            selectAllFiles(chosenIn: $0)
                        }
                        .onChange(of: selection) {
                            if !selection.isEmpty { (pictureSelection, shelfSelection) = (PictureSelection(), nil) }
                        }
                        .onChange(of: pictureSelection) {
                            if !pictureSelection.files.isEmpty { shelfSelection = nil }
                        }
                        .onChange(of: listLook) { clearSelection() }
                        .onChange(of: fileToShow) { showFile(scroll) }
                        .onDeleteCommand(perform: selectedFiles.isEmpty ? nil : { remove(selectedFiles) })
                        .onChange(of: isSearchFieldFocused) { _, isFocused in
                            // Only one of them shows where the keys go.
                            if isFocused { clearSelection() }
                        }
                        // What comes back above the list as a search ends would push the field out of
                        // sight, or leave the list scrolled to its far end.
                        .onChange(of: isSearching) {
                            guard !isSearching else { return }
                            DispatchQueue.main.async { scroll.scrollTo(Self.searchFieldID, anchor: .center) }
                        }
                        .environment(\.goFromSearchToList) { goToList(scroll) }
                }
                #else
                ScrollViewReader { scroll in
                    list(now: timeline.date)
                        .background {
                            // Not while the search field or Quick Look has them.
                            LoungeKeyView(takesKeys: !isSelecting && !search.isFieldInUse && previewedURL == nil) { keyPressed($0, scroll) }
                                .accessibilityHidden(true)
                        }
                        .environment(\.goFromSearchToList) { goToList(scroll) }
                        .onChange(of: listLook) { clearKeys() }
                        .onChange(of: fileToShow) { showFile(scroll) }
                        .onChange(of: search.fieldFocusRequests) { goToSearchField(scroll) }
                        .onChange(of: showsActivityHistory) { goToActivityHistory(scroll) }
                        .onChange(of: showsRecentSearches) {
                            // The keyboard would cover the recent searches under the field.
                            guard showsRecentSearches else { return }
                            // After a search what is above the list has to come back first.
                            DispatchQueue.main.async {
                                withAnimation { scroll.scrollTo(Self.searchFieldID, anchor: .top) }
                            }
                        }
                        .onChange(of: isSelecting) {
                            // The files can be out of sight below the activity history and the shelves.
                            clearKeys()
                            guard isSelecting, let first = firstListedRow else { return }
                            withAnimation {
                                if showsPictures { scroll.scrollTo(first.file, anchor: .top) } else { scroll.scrollTo(first, anchor: .top) }
                            }
                        }
                }
                #endif
            }
        }
    }

    private func list(now: Date) -> some View {
        List(selection: listSelection) {
            #if os(iOS)
            if isHeadingInList && !isSearching {
                // A section of its own, or the activity history would lose its round corners.
                Section {
                    heading
                        .listRowInsets(EdgeInsets())
                        .listRowBackground(Color.clear)
                }
            }
            #endif
            // What is above the list makes room while there is a search: on an iPhone, nothing of
            // what is found would be in sight below it, least of all with the keyboard up.
            if showsActivityHistory && !isSearching {
                #if os(iOS)
                // A section of its own: iOS 17 makes a section whose rows change anew, and the search
                // field below would lose the keyboard at the first letter.
                Section { activityHistory(now: now) }
                #else
                activityHistory(now: now)
                #endif
            }
            #if os(iOS)
            Section { listOfFiles(now: now) }
            #else
            listOfFiles(now: now)
            #endif
            sectionsUnderList(now: now)
            communitySections
        }
        // Worked out once for all the rows.
        .environment(\.folderPlaces, folderPlaces)
        .environment(\.loungeNow, now)
        .environment(\.openPaths, OpenDocuments.shared.paths)
        .environment(\.shownFileSizes, listOrder == .size ? history.fileSizes : [:])
        #if os(iOS)
        .environment(\.editMode, .constant(isSelecting ? .active : .inactive))
        #endif
        .alert("Remove \(filesToRemove?.count ?? 0) Files Not Found from the History?",
               isPresented: Binding(presenting: $filesToRemove), presenting: filesToRemove) { files in
            Button("Remove", role: .destructive) {
                // One that was found again while the question was open stays.
                remove(files.filter { history.missingFiles.contains($0.id) })
            }
            Button("Cancel", role: .cancel) {}
        } message: { files in
            let marked = files.count { $0.isStarred || $0.isPinned }
            let explanation = Text("They also go from the activity history. Files on a disk that is not connected count as not found too. The files themselves are not deleted.")
            // A mark was set to find the file again, so the person should know that it goes too.
            if marked > 0 {
                Text("\(marked) of them have a star or a pin.") + Text(verbatim: "\n") + explanation
            } else {
                explanation
            }
        }
    }

    private func activityHistory(now: Date) -> some View {
        LoungeActivityHistory(now: now, weekCount: weekCount, weeksBack: $weeksBack, chosenDay: $chosenDay)
    }

    /// Opens a document as the Open panel would, as a tab beside the Lounge on macOS and in place of
    /// the document on iOS, at a place found in its text or else where it was last read.
    func open(_ file: OpenedFile, at match: SearchableText.Match? = nil) {
        if let url = locationToOpen(file, at: match) { openDocument(url) }
    }

    /// Where a file about to be opened is, after noting where in it to begin. A file listed as missing
    /// is looked for once more, as its disk may be back. Nil when it cannot be opened, which the person
    /// is told.
    func locationToOpen(_ file: OpenedFile, at match: SearchableText.Match? = nil) -> URL? {
        noteSearch()
        guard let url = OpenHistory.location(of: file) else {
            notFoundFile = file
            Task { await history.followMovedFiles() }
            return nil
        }
        #if os(iOS)
        // Before iOS 18 the document window is built differently, and no way into it was found.
        // The document under the sheet needs none.
        let isShown = shownFileURL?.resolvingSymlinksInPath().path == url.resolvingSymlinksInPath().path
        if #unavailable(iOS 18.0), !isShown {
            documentListFileName = file.name
            return nil
        }
        #else
        let isShown = false
        #endif
        // One found by its text opens where the text is, also from the menu or with Return.
        let isFoundByText = filesFoundByText.contains { $0.id == file.id }
        if let match = match ?? (isFoundByText ? textSearch.found[file.id]?.places.first : nil) {
            history.startReading(url, at: .init(pageIndex: match.pageIndex, foundText: match.word, foundTextIndex: match.indexOnPage))
        } else if !isShown {
            history.goOnReading(file, at: url)
        }
        return url
    }
}

/// What the Lounge does in the background on either system: look up where the files are now, also
/// on the way back from another app, where they may have been renamed, deleted or brought back;
/// and tell the person when a file chosen is not there.
private struct LoungeUpkeep: ViewModifier {
    @Binding var notFoundFile: OpenedFile?
    let chooseAgain: (OpenedFile) -> Void

    func body(content: Content) -> some View {
        content
            .task { await OpenHistory.shared.followMovedFiles() }
            .onReceive(NotificationCenter.default.publisher(for: Self.becameActive)) { _ in
                Task { await OpenHistory.shared.followMovedFiles() }
            }
            .alert("“\(notFoundFile?.name ?? "")” was not found", isPresented: Binding(presenting: $notFoundFile),
                   presenting: notFoundFile) { file in
                // Of one that is not in the history nothing would be kept at its new place.
                if file.isInHistory { Button("Choose File Again…") { chooseAgain(file) } }
                Button("OK", role: .cancel) {}
            } message: { _ in
                Text("It may have been deleted, or the disk it is on may not be connected.")
            }
    }

    #if os(macOS)
    static let becameActive = NSApplication.didBecomeActiveNotification
    #else
    static let becameActive = UIApplication.didBecomeActiveNotification
    #endif
}

#if os(iOS)
extension View {
    /// The Lounge's sheet on an iPad: as large as a page sheet from iOS 18, where the system offers
    /// that size, and otherwise the system's own. An iPhone's sheet is the whole screen either way.
    @ViewBuilder
    func loungeSheetSize() -> some View {
        if #available(iOS 18.0, *) {
            presentationSizing(.page)
        } else {
            self
        }
    }
}
#endif
