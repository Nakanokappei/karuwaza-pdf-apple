import SwiftUI

// The list of the Lounge: its heading with its options, and the rows of the files.

extension LoungeView {
    /// Brings the activity history into sight once it is shown again: it comes back above the list, which
    /// stays where it is.
    func goToActivityHistory(_ scroll: ScrollViewProxy) {
        guard showsActivityHistory else { return }
        // After the list has made its row.
        DispatchQueue.main.async {
            withAnimation { scroll.scrollTo(LoungeActivityHistory.topID, anchor: .top) }
        }
    }

    /// The list's name with its filter beside it, then the shelves and the list. The filter is here
    /// and not in a bar of the window because it is the list's alone: the activity history
    /// shows everything that was opened. What has a heading of its own comes after
    /// it, in `sectionsUnderList`.
    @ViewBuilder
    func listOfFiles(now: Date) -> some View {
        // Larger text may not have room for all of it on one line.
        ViewThatFits(in: .horizontal) {
            HStack {
                listName
                Spacer()
                starredOnlyToggle
                listOptions
            }
            VStack(alignment: .leading) {
                HStack {
                    listName
                    Spacer()
                    listOptions
                }
                starredOnlyToggle
            }
        }
        .listRowSeparator(.hidden)
        // One row together with what is under the field: iOS 17 makes a section whose rows change anew,
        // and the field would lose the keyboard.
        VStack(alignment: .leading, spacing: 10) {
            searchFieldInItsFrame
            if isSearching {
                conditionsAndResult
            } else if showsRecentSearches {
                recentSearchList
            }
        }
        .id(Self.searchFieldID)
        .listRowSeparator(.hidden)
        if showsFoundByText || isSearching && !shownOtherPDFs.isEmpty {
            rows(now: now)
        } else if listedFiles.isEmpty && searchedWords.areInDocuments && textSearch.foundWords != searchedWords {
            // For a moment the documents are not looked into yet, and it is too soon to say anything.
        } else if listedFiles.isEmpty && (hasConditions || (isSearching || listedDay != nil) && showsStarredOnly) {
            ContentUnavailableView {
                Label("No Files Match the Conditions", systemImage: "line.3.horizontal.decrease.circle")
            } actions: {
                Button("Clear Conditions") {
                    clearConditions()
                    showsStarredOnly = false
                }
            }
            .frame(maxWidth: .infinity)
        } else if listedFiles.isEmpty && !files(includingMissing: true, words: searchedWords.all, in: searchedFolder).isEmpty {
            // There are some, but none of them is found.
            ContentUnavailableView("No Files Found", systemImage: "questionmark.folder",
                                   description: Text("Files that are not found are not shown."))
                .frame(maxWidth: .infinity)
        } else if listedFiles.isEmpty && isSearching {
            ContentUnavailableView.search(text: searchText)
                .frame(maxWidth: .infinity)
        } else if listedFiles.isEmpty && listedDay != nil {
            ContentUnavailableView("No documents were opened on this day.", systemImage: "calendar")
                .frame(maxWidth: .infinity)
        } else if listedFiles.isEmpty {
            // Only the filter can have emptied the list.
            ContentUnavailableView("No Starred Documents", systemImage: "star",
                                   description: Text("Documents you star are listed here."))
                .frame(maxWidth: .infinity)
        } else if isNarrowedDown || isSearching {
            // The shelves stand aside, and what is left needs no heading.
            rows(now: now)
        } else {
            shelfRows(now: now)
        }
    }

    /// Where the folders are that share their name with another one.
    var folderPlaces: [String: String] {
        // A search also finds PDFs in folders inside those of the history.
        let found = isSearching ? shownOtherPDFs.map(\.folder) : []
        return OpenedFolder.placesTellingApart(Array(Set(history.folders + found)))
    }

    /// What comes under the list's name and shelves with a heading of its own. A section inside another
    /// would lose its heading's looks on iOS.
    @ViewBuilder
    func sectionsUnderList(now: Date) -> some View {
        if isSearching {
            if !shownOtherPDFs.isEmpty || otherPDFsFoundAreIncomplete {
                Section("Other PDFs in Your Folders") {
                    otherPDFRows(in: Self.otherPDFsPlace)
                    if otherPDFsFoundAreIncomplete {
                        Text("Your folders have too many files to look into all of them.")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .selectionDisabled()
                    }
                }
            }
            if showsFoundByText { foundByText }
        } else if showsFolders {
            if !history.folders.isEmpty { folders }
            // The files of a chosen folder take the list's place, or they would be shown twice.
            // Nothing is left for it while the shelves have all files.
            if shownFolder == nil, !filesBelowShelves(now: now).isEmpty {
                Section("Recently Opened Files") { rows(now: now) }
            }
        }
    }

    /// The day that the list is narrowed down to: the one chosen in the activity history, while that is there
    /// to show it. A search looks through the files of every day.
    var listedDay: Date? { showsActivityHistory && !isSearching ? chosenDay : nil }

    /// Whether the list has only the starred files or those of a day. The shelves and the folders stand aside then.
    var isNarrowedDown: Bool { showsStarredOnly || listedDay != nil }

    /// Whether the list has the folders, and not only what a search or a filter left of the files.
    var showsFolders: Bool { !isSearching && !listedFiles.isEmpty && !isNarrowedDown }

    private var showsFoundByText: Bool { isSearching && (!filesFoundByText.isEmpty || isReadingDocuments) }

    private var listName: some View {
        Text("List")
            .font(.headline)
            .accessibilityAddTraits(.isHeader)
    }

    private var starredOnlyToggle: some View {
        Toggle("Starred Only", systemImage: "star", isOn: $showsStarredOnly)
            .toggleStyle(.button)
            .labelStyle(.titleAndIcon)
    }

    private var listOptions: some View {
        Menu("List Options", systemImage: "ellipsis.circle") {
            Picker("Sort List", selection: $listOrder) {
                Text("By Date Opened").tag(ListOrder.lastOpened)
                Text("By Name").tag(ListOrder.name)
                Text("Most Often Opened First").tag(ListOrder.openings)
                Text("Largest First").tag(ListOrder.size)
            }
            .pickerStyle(.inline)
            Divider()
            Picker("Look of List", selection: $listLook) {
                Text("Show as Rows").tag(ListLook.rows)
                Text("Show as Pictures").tag(ListLook.pictures)
            }
            .pickerStyle(.inline)
            Picker("Picture Size", selection: $pictureSize) {
                Text("Small").tag(PictureSize.small)
                Text("Medium").tag(PictureSize.medium)
                Text("Large").tag(PictureSize.large)
            }
            .pickerStyle(.menu)
            .disabled(listLook == .rows)
            Divider()
            #if os(iOS)
            Button("Select Files", systemImage: "checkmark.circle") { withAnimation { isSelecting = true } }
                // The checkmark in the symbol has it read out as chosen already (seen on iOS 26.2).
                .accessibilityRemoveTraits(.isSelected)
            #endif
            Toggle("Show Files Not Found", isOn: $showsFilesNotFound)
            Button("Remove Files Not Found from History…", role: .destructive, action: askToRemoveFilesNotFound)
                .disabled(history.missingFiles.isEmpty)
            foldersNotKept
        }
        .labelStyle(.iconOnly)
        .menuIndicator(.hidden)
        .fixedSize()
    }

    /// The folders not kept in the history, to be kept again. A menu of its own: their names are not for everyone
    /// to see. Not there while there is no such folder.
    @ViewBuilder
    var foldersNotKept: some View {
        if !history.foldersNotKept.isEmpty {
            Menu("Folders Not Kept in History") {
                ForEach(history.foldersNotKept) { folder in
                    Button("Keep “\(folder.name)” in History Again") { history.keepAgain([folder]) }
                }
            }
        }
    }

    var listedFiles: [OpenedFile] { files(words: searchedWords.all, in: searchedFolder) }

    /// The files with the words in their names, without those that the filters or the words to leave out
    /// take away. A word to leave out that is in a document takes its file away once it was read.
    func files(includingMissing: Bool? = nil, words: [String], in folder: OpenedFolder?) -> [OpenedFile] {
        history.listedFiles(starredOnly: showsStarredOnly, includingMissing: includingMissing ?? showsFilesNotFound,
                            words: words, wordsToLeaveOut: searchedWords.toLeaveOut, folder: folder,
                            openedSince: searchedPeriod.start(now: .now, calendar: .current), openedOn: listedDay, order: listOrder)
            .filter { textSearch.found[$0.id]?.hasWordToLeaveOut != true }
    }

    /// The files listed, without those on the shelves. By the date opened they are parted by headings, as the dates on the rows are
    /// hard to go through; what a search found is short and goes without, and so do the files of one day,
    /// whose rows show when they were opened on it.
    @ViewBuilder
    func rows(now: Date) -> some View {
        let files = filesBelowShelves(now: now)
        if isSearching {
            ForEach(files) { file in
                // Found by its name, it opens where it was last read; these are the places in its text.
                let places = textSearch.found[file.id]?.places ?? []
                rowAlone(of: file, in: Self.listPlace)
                    .listRowSeparator(places.isEmpty ? .automatic : .hidden, edges: .bottom)
                foundPlaces(places, in: file, are: places.count < SearchableText.placesLimit ? .all : .some) {
                    "Places in the Text: \($0)"
                }
            }
        } else if listOrder == .lastOpened && listedDay == nil {
            ForEach(OpenHistory.periods(of: files, now: now, calendar: weekStart.calendar), id: \.period) { period, files in
                Text(period.name)
                    .font(.subheadline.bold())
                    .foregroundStyle(.secondary)
                    .accessibilityAddTraits(.isHeader)
                    .padding(.top, 6)
                    .listRowSeparator(.hidden, edges: .top)
                    .selectionDisabled()
                if showsPictures {
                    pictures(of: files, namingFolders: OpenHistory.filesSharingAName(listedFiles))
                } else {
                    ForEach(files, id: \.[rowIn: Self.listPlace]) { row(of: $0, in: Self.listPlace) }
                }
            }
        } else if showsPictures {
            pictures(of: files, namingFolders: OpenHistory.filesSharingAName(listedFiles))
        } else {
            ForEach(files, id: \.[rowIn: Self.listPlace]) { file in
                let timeThatDay = listedDay.flatMap { day in file.openedTimes.last { Calendar.current.isDate($0, inSameDayAs: day) } }
                row(of: file, in: Self.listPlace, shownTime: timeThatDay)
            }
        }
    }

    /// The row of a file that others follow which are not files. Only it has the file's place in the
    /// list, so that it alone is selected.
    func rowAlone(of file: OpenedFile, in place: String, textMatch: SearchableText.Match? = nil) -> some View {
        ForEach([file], id: \.[rowIn: place]) { row(of: $0, in: place, textMatch: textMatch) }
    }

    /// A file's row in one place of the Lounge.
    func row(of file: OpenedFile, in place: String, showsFolder: Bool = true, shownTime: Date? = nil,
                     textMatch: SearchableText.Match? = nil) -> LoungeRow {
        // What is done to a selected row is done to all that are selected, as in the Finder.
        #if os(macOS)
        let files = { selectedRows.contains(file[rowIn: place]) ? selectedFiles : [file] }
        return LoungeRow(file: file, isMissing: history.missingFiles.contains(file.id), showsFolder: showsFolder,
                         shownTime: shownTime, textMatch: textMatch, searchedWords: textSearch.foundWords, open: { open(file, at: textMatch) },
                         files: files, commands: commands)
        #else
        let files = { selection.contains(file[rowIn: place]) ? selectedFiles : [file] }
        return LoungeRow(file: file, isMissing: history.missingFiles.contains(file.id), showsFolder: showsFolder,
                         shownTime: shownTime, textMatch: textMatch, searchedWords: textSearch.foundWords, isSelecting: isSelecting,
                         isAtKeys: keyRows.contains(file[rowIn: place]),
                         open: { open(file, at: textMatch) }, files: files, commands: commands)
        #endif
    }
}

extension OpenHistory.ListPeriod {
    var name: LocalizedStringKey {
        switch self {
        case .pinned: "Pinned"
        case .today: "Today"
        case .yesterday: "Yesterday"
        case .thisWeek: "This Week"
        case .thisMonth: "This Month"
        case .earlier: "Earlier"
        }
    }
}

extension OpenedFile {
    /// Names the file's row in one place of the Lounge. A file found by its name can also be
    /// among those found by their text, and a list on macOS shows rows of the same ID as one and the same row,
    /// with the looks of whichever it made first.
    subscript(rowIn place: String) -> LoungeRowID { LoungeRowID(place: place, file: id) }
}

/// A file's row in one place of the Lounge, or on macOS a folder's. A type of its own, so that the list lets
/// only those be selected: on iOS it knows the folders by a text, as only files are chosen there.
struct LoungeRowID: Hashable {
    let place: String
    let file: OpenedFile.ID
}

extension EnvironmentValues {
    /// Where the folders are that share their name with another one, by their paths.
    @Entry var folderPlaces: [String: String] = [:]
    /// The time that the rows go by when they say "today", the same as the list's headings.
    @Entry var loungeNow = Date.now
    /// How large the files are while the list goes by that, in bytes; otherwise empty.
    @Entry var shownFileSizes: [OpenedFile.ID: Int64] = [:]
    /// Where the files are that are open now.
    @Entry var openPaths: Set<String> = []
}

/// A folder's name, and where it is when another folder has the same name ("Papers — Work").
func folderWords(_ name: String, place: String?) -> String {
    place.map { "\(name) — \($0)" } ?? name
}

extension EnvironmentValues {
    /// Moves the keys from the search field to the first file listed.
    @Entry var goFromSearchToList: @MainActor () -> Void = {}
}
