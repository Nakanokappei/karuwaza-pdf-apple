import SwiftUI

// The search in the Lounge: its field, what narrows it down, the searches made before, and the places found in the
// documents themselves.

extension LoungeView {
    static let searchFieldID = "Search Field"

    #if os(macOS)
    /// Puts the cursor in the search field with its text selected, so that typing replaces the
    /// search. The field is a row of the list, and goes to the top of it: it may be scrolled away, or
    /// at the bottom of a low window with no room for what is found.
    func goToSearchField(_ scroll: ScrollViewProxy) {
        if isSearchFieldFocused {
            NSApp.sendAction(#selector(NSText.selectAll(_:)), to: nil, from: nil)
            return
        }
        scroll.scrollTo(Self.searchFieldID, anchor: .top)
        Task {
            // The list makes the row, if it was scrolled away, only some time after this.
            for _ in 1...10 where search.field == nil {
                try? await Task.sleep(for: .milliseconds(50))
            }
            // The field itself takes the keys, with its text selected. Setting `isSearchFieldFocused`
            // stopped working once the list had made the row anew a few times, as it does while a
            // document's tab is shown (seen on macOS 26.6): Find then did nothing from there on.
            guard let field = search.field else { return }
            field.window?.makeFirstResponder(field)
        }
    }
    #else
    /// The same as on macOS, for an iPad with a keyboard.
    func goToSearchField(_ scroll: ScrollViewProxy) {
        scroll.scrollTo(Self.searchFieldID, anchor: .top)
        Task {
            // The list makes the row, if it was scrolled away, only some time after this.
            for _ in 1...10 where search.field?.window == nil {
                try? await Task.sleep(for: .milliseconds(50))
            }
            guard let field = search.field, field.window != nil else { return }
            field.becomeFirstResponder()
            field.selectAll(nil)
        }
    }
    #endif

    var searchFieldInItsFrame: some View {
        searchFieldRow
            .padding(.vertical, 6)
            #if os(macOS)
            // In a list the text being edited has a background of its own, so the whole field takes
            // it while it has the cursor, with a line around it.
            .background(isSearchFieldFocused ? AnyShapeStyle(Color(nsColor: .textBackgroundColor))
                                             : AnyShapeStyle(.quaternary.opacity(0.6)),
                        in: RoundedRectangle(cornerRadius: 8))
            .overlay {
                if isSearchFieldFocused {
                    RoundedRectangle(cornerRadius: 8).strokeBorder(Color.accentColor, lineWidth: 2)
                }
            }
            .focused($isSearchFieldFocused)
            .onSubmit(noteSearch)
            // Esc ends the search, as in a document's Find field.
            .onExitCommand {
                searchField = ""
                isSearchFieldFocused = false
            }
            #else
            .background(.quaternary.opacity(0.6), in: RoundedRectangle(cornerRadius: 8))
            #endif
    }

    /// Those listed now: more may come while documents are read, which is told below them.
    private var foundFileCount: Int { listedFiles.count + listedOtherPDFs.count + filesFoundByText.count }

    /// What a search has come to, which is told anew when any of it changes.
    private struct SearchResult: Equatable {
        let words: String
        let count: Int
        /// Whether nothing more is going to be found.
        let isComplete: Bool
    }

    private var searchResult: SearchResult {
        SearchResult(words: searchText, count: foundFileCount,
                     isComplete: !isReadingDocuments && (!searchedWords.areInDocuments || textSearch.foundWords == searchedWords))
    }

    /// The conditions, and how many files were found read out once the search has come to rest: VoiceOver stays in
    /// the search field while the list changes below it.
    var conditionsAndResult: some View {
        conditions.task(id: searchResult) {
            // Not over the letters being typed, which VoiceOver reads out as well.
            guard searchResult.isComplete, (try? await Task.sleep(for: .seconds(1))) != nil else { return }
            let count = foundFileCount
            AccessibilityNotification.Announcement(count > 0 ? String(localized: "\(count) Files Found") : String(localized: "No Files Found")).post()
        }
    }

    var hasConditions: Bool { searchedFolder != nil || searchedPeriod != .anyTime }

    func clearConditions() { (searchedFolder, searchedPeriod) = (nil, .anyTime) }

    /// What narrows a search down, under the search field while there is one. The star's filter is
    /// above the field already.
    private var conditions: some View {
        // Those with something in them, and the one chosen, which has to stay to be put away. One from a
        // recent search may not be in the history any more.
        let found = Set((files(words: searchedWords.all, in: nil) + filesFoundByText(in: nil)).map(\.folder))
        let gone = searchedFolder.flatMap { history.folders.contains($0) ? nil : $0 }
        // The other PDFs count for the folders around them as well.
        let folders = history.folders.filter { folder in
            found.contains(folder) || folder == searchedFolder || otherPDFsFound.contains { folder.contains($0.path) }
        } + (gone.map { [$0] } ?? [])
        let places = folderPlaces
        func words(for folder: OpenedFolder) -> String { folderWords(folder.name, place: places[folder.path]) }
        let folderMenu = condition("Folder", isSet: searchedFolder != nil, chosen: Text(verbatim: searchedFolder.map(words) ?? ""),
                                   symbol: "folder") {
            Picker("Folder", selection: $searchedFolder) {
                Text("All Folders").tag(OpenedFolder?.none)
                ForEach(folders) { Text(verbatim: words(for: $0)).tag(OpenedFolder?.some($0)) }
            }
        }
        let periodMenu = condition("Last Opened", isSet: searchedPeriod != .anyTime, chosen: Text(searchedPeriod.name),
                                   symbol: "calendar") {
            Picker("Last Opened", selection: $searchedPeriod) {
                ForEach(SearchedPeriod.allCases, id: \.self) { Text($0.name).tag($0) }
            }
        }
        let clearButton = Button("Clear Conditions", action: clearConditions)
            .buttonStyle(.borderless)
        let count = foundFileCount
        let countFound = Text("\(count) Files Found")
            .foregroundStyle(.secondary)
            .monospacedDigit()
        // A stack shares its width out evenly, the spacer included, and would break a name that has room.
        // These are only on one line where all of it fits, so they keep their own width there.
        @ViewBuilder var menus: some View {
            folderMenu.fixedSize()
            periodMenu.fixedSize()
        }
        @ViewBuilder var clearButtonAndCount: some View {
            if hasConditions { clearButton.fixedSize() }
            Spacer(minLength: 0)
            if count > 0 { countFound.fixedSize() }
        }
        // A phone, a long name or larger text may not have room for all of it on one line.
        return ViewThatFits(in: .horizontal) {
            HStack(spacing: 16) {
                menus
                clearButtonAndCount
            }
            VStack(alignment: .leading, spacing: 10) {
                HStack(spacing: 16) { menus }
                HStack { clearButtonAndCount }
            }
            VStack(alignment: .leading, spacing: 10) {
                folderMenu
                periodMenu
                ViewThatFits(in: .horizontal) {
                    HStack { clearButtonAndCount }
                    VStack(alignment: .leading, spacing: 10) {
                        if hasConditions { clearButton }
                        if count > 0 { countFound }
                    }
                }
            }
        }
        .font(.subheadline)
    }

    /// A menu that shows what is chosen in it, and otherwise what it is for.
    private func condition(_ title: LocalizedStringKey, isSet: Bool, chosen: Text, symbol: String,
                           @ViewBuilder choices: () -> some View) -> some View {
        Menu {
            choices()
                .pickerStyle(.inline)
                .labelsHidden()
        } label: {
            Label { isSet ? chosen : Text(title) } icon: { Image(systemName: symbol) }
                .labelStyle(.titleAndIcon)
                // The name of a folder can be long, and so is everything in the largest text.
                .lineLimit(2)
                .multilineTextAlignment(.leading)
        }
        .menuStyle(.button)
        .buttonStyle(.borderless)
        .tint(isSet ? Color.accentColor : .secondary)
        .accessibilityLabel(Text(title))
        .accessibilityValue(isSet ? chosen : Text(verbatim: ""))
    }

    /// While the cursor is in the empty search field.
    var showsRecentSearches: Bool {
        #if os(macOS)
        isSearchFieldFocused && !isSearching
        #else
        search.isFieldInUse && !isSearching
        #endif
    }

    /// What was searched for before, each to be searched for again at a press.
    var recentSearchList: some View {
        VStack(alignment: .leading, spacing: 8) {
            if !recentSearches.searches.isEmpty {
                HStack {
                    Text("Recent Searches")
                        .font(.subheadline.bold())
                        .foregroundStyle(.secondary)
                        .accessibilityAddTraits(.isHeader)
                    Spacer()
                    Button("Clear Recent Searches") { recentSearches.removeAll() }
                        .font(.subheadline)
                        .buttonStyle(.borderless)
                }
                ForEach(recentSearches.searches) { recent in
                    HStack {
                        Button { searchAgain(recent) } label: {
                            Label {
                                VStack(alignment: .leading) {
                                    Text(verbatim: recent.words)
                                    if let conditions = conditions(of: recent) {
                                        conditions
                                            .font(.caption)
                                            .foregroundStyle(.secondary)
                                    }
                                }
                            } icon: { Image(systemName: "clock.arrow.circlepath") }
                                .labelStyle(.titleAndIcon)
                                .lineLimit(2)
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        Button("Remove “\(recent.words)” from Recent Searches", systemImage: "xmark") { recentSearches.remove(recent) }
                            .labelStyle(.iconOnly)
                            .buttonStyle(.borderless)
                            .foregroundStyle(.secondary)
                    }
                    .frame(minHeight: recentSearchHeight)
                }
            }
            Text("Type a minus sign before a word to leave out the files that have it.")
                .font(.caption)
                .foregroundStyle(.secondary)
        }
    }

    /// High enough for a finger on iOS.
    private var recentSearchHeight: CGFloat {
        #if os(macOS)
        20
        #else
        36
        #endif
    }

    /// The folder and the time that a search was narrowed down by.
    func conditions(of recent: RecentSearch) -> Text? {
        let period = recent.period == .anyTime ? nil : Text(recent.period.name)
        guard let folder = recent.folder.map({ Text(verbatim: folderWords($0.name, place: folderPlaces[$0.path])) }) else { return period }
        guard let period else { return folder }
        return folder + Text(verbatim: " · ") + period
    }

    /// Searches once more, narrowed down as before. A folder that has no files in the history any more
    /// still counts, or more would be found than the row says.
    private func searchAgain(_ recent: RecentSearch) {
        searchedFolder = recent.folder.map { folder in
            history.folders.first { $0.path == folder.path } ?? history.folders.first { $0.name == folder.name }
                ?? OpenedFolder(path: folder.path)
        }
        searchedPeriod = recent.period
        searchField = recent.words
    }

    /// Notes the search when it was of use: a file found was opened or looked into, it was narrowed
    /// down, or Return was pressed. Not everything typed on the way there.
    func noteSearch() {
        guard isSearching else { return }
        recentSearches.note(RecentSearch(words: searchText, folder: searchedFolder.map { .init(path: $0.path, name: $0.name) },
                                         period: searchedPeriod))
    }

    /// The files that have some of the words searched for in their text and the others in their names.
    /// Those with all of them in their names are listed already.
    var filesFoundByText: [OpenedFile] { filesFoundByText(in: searchedFolder) }

    func filesFoundByText(in folder: OpenedFolder?) -> [OpenedFile] {
        guard searchedWords.areInDocuments, !textSearch.found.isEmpty else { return [] }
        let listed = Set(files(words: searchedWords.all, in: folder).map(\.id))
        // By the words the texts were searched for, or what is found would go for a moment with each
        // letter typed.
        let words = textSearch.foundWords.all
        return files(words: [], in: folder)
            .filter { file in
                guard let found = textSearch.found[file.id], !found.places.isEmpty, !listed.contains(file.id) else { return false }
                return words.allSatisfy { found.words.contains($0) || file.mentions($0) }
            }
    }

    var searchedWords: SearchedWords { SearchedWords(searchField) }

    /// The files to read for the search: all of the history, so that nothing is read again when a
    /// filter changes, and none while there is no search.
    var filesToSearch: [OpenedFile] { searchedWords.areInDocuments ? history.files : [] }

    /// What the list is searched for: nothing while there are only spaces.
    var searchText: String { searchField.trimmingCharacters(in: .whitespaces) }

    var isSearching: Bool { !searchText.isEmpty }

    /// Whether more may still be found.
    var isReadingDocuments: Bool { textSearch.unreadCount > 0 || textSearch.scannedPageCount > 0 }

    /// The files with the text searched for in them, below those with it in their name, and how many
    /// are still to be read.
    @ViewBuilder
    var foundByText: some View {
        if !filesFoundByText.isEmpty {
            Section("Found in the Documents") {
                ForEach(filesFoundByText) { file in
                    let places = textSearch.found[file.id]?.places ?? []
                    rowAlone(of: file, in: Self.textPlace, textMatch: places.first)
                        .listRowSeparator(places.count > 1 ? .hidden : .automatic, edges: .bottom)
                    // The first place is on the file's own row.
                    foundPlaces(Array(places.dropFirst()), in: file, are: places.count < SearchableText.placesLimit ? .all : .some) {
                        "More Places: \($0)"
                    }
                }
            }
        }
        if isReadingDocuments {
            HStack(spacing: 8) {
                ProgressView().controlSize(.small)
                Group {
                    if textSearch.unreadCount > 0 {
                        Text("Searching \(textSearch.unreadCount) More Files…")
                    } else {
                        Text("Reading the Text on \(textSearch.scannedPageCount) Scanned Pages…")
                    }
                }
                .foregroundStyle(.secondary)
            }
            .accessibilityElement(children: .combine)
            .listRowSeparator(.hidden)
        }
    }

    /// Whether places are all that there are, or only as many as are looked for.
    enum PlacesCounted { case all, some }

    /// How many places of the text searched for a file has, and the places themselves once that is
    /// pressed. Choosing one opens the document there.
    @ViewBuilder
    func foundPlaces(_ places: [SearchableText.Match], in file: OpenedFile, are counted: PlacesCounted,
                             title: (String) -> LocalizedStringKey) -> some View {
        if !places.isEmpty {
            let isOpen = filesShowingAllPlaces.contains(file.id)
            Button {
                if isOpen { filesShowingAllPlaces.remove(file.id) } else { filesShowingAllPlaces.insert(file.id) }
            } label: {
                HStack(spacing: 6) {
                    Text(title(places.count.formatted() + (counted == .all ? "" : "+")))
                    Image(systemName: isOpen ? "chevron.down" : "chevron.forward")
                        .frame(minWidth: 14)
                        .accessibilityHidden(true)
                    Spacer()
                }
                .font(.caption)
                .foregroundStyle(Color.accentColor)
                .modifier(UnderFileName())
            }
            .buttonStyle(.plain)
            .accessibilityValue(isOpen ? Text("Expanded") : Text("Collapsed"))
            .selectionDisabled()
            // No line within what belongs to one file.
            .listRowSeparator(.hidden, edges: isOpen ? .all : .top)
            if isOpen {
                ForEach(places.indices, id: \.self) { index in
                    Button { open(file, at: places[index]) } label: {
                        LoungePlaceFound(match: places[index], words: textSearch.foundWords)
                            .modifier(UnderFileName())
                    }
                    .buttonStyle(.plain)
                    .selectionDisabled()
                    .listRowSeparator(.hidden, edges: index == places.count - 1 ? .top : .all)
                }
            }
        }
    }

    private var searchFieldRow: LoungeSearchField {
        #if os(macOS)
        LoungeSearchField(text: $searchField)
        #else
        LoungeSearchField(text: $searchField, search: search, submit: noteSearch)
        #endif
    }
}

extension SearchedPeriod {
    var name: LocalizedStringKey {
        switch self {
        case .anyTime: "Any Time"
        case .today: "Today"
        case .past7Days: "Past 7 Days"
        case .past30Days: "Past 30 Days"
        case .pastYear: "Past Year"
        }
    }
}

/// Carries Find (⌘F) from the menu to the Lounge of one window.
@MainActor
@Observable
final class LoungeSearch {
    /// Goes up each time the cursor is asked for in the search field.
    var fieldFocusRequests = 0
    #if os(macOS)
    /// The Lounge's view.
    @ObservationIgnored weak var view: NSView?
    /// The search field, while the list has made it: the only field in the Lounge.
    var field: NSTextField? { view.flatMap(Self.field(in:)) }

    private static func field(in view: NSView) -> NSTextField? {
        if let field = view as? NSTextField, field.isEditable { return field }
        return view.subviews.lazy.compactMap(field(in:)).first
    }
    #else
    /// Whether the cursor is in the search field.
    var isFieldInUse = false
    /// The search field, while the list has made it.
    @ObservationIgnored weak var field: UISearchTextField?
    #endif
}

/// The field that searches the list by file or folder name and by text. It is in the list and not the system's own search
/// field in a bar, which would seem to search the activity history as well.
#if os(iOS)
/// UIKit's field, because a SwiftUI text field keeps showing its text when the text is cleared from
/// outside while it is being edited; this one clears itself.
private struct LoungeSearchField: UIViewRepresentable {
    @Binding var text: String
    let search: LoungeSearch
    /// Return was pressed.
    let submit: () -> Void
    @Environment(\.goFromSearchToList) private var goToList

    func makeUIView(context: Context) -> UISearchTextField {
        let field = Field()
        search.field = field
        // Its own background is a raised one on iOS 26, whose shadow the row would cut off.
        field.borderStyle = .none
        field.placeholder = String(localized: "Search by Name, Folder, Memo, or Text")
        // The placeholder is gone once something is typed.
        field.accessibilityLabel = String(localized: "Find")
        field.font = .preferredFont(forTextStyle: .body)
        field.adjustsFontForContentSizeCategory = true
        field.autocorrectionType = .no
        field.autocapitalizationType = .none
        field.returnKeyType = .done
        field.delegate = context.coordinator
        field.addTarget(context.coordinator, action: #selector(Coordinator.textChanged), for: .editingChanged)
        // As wide as the row, however long the text is.
        field.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        field.setContentHuggingPriority(.required, for: .vertical)
        return field
    }

    func updateUIView(_ field: UISearchTextField, context: Context) {
        (context.coordinator.text, context.coordinator.submit) = ($text, submit)
        (field as? Field)?.goToList = goToList
        // A recent search was chosen. While typing, the field is ahead or the same.
        if field.text != text, field.markedTextRange == nil { field.text = text }
    }

    func makeCoordinator() -> Coordinator { Coordinator(text: $text, search: search, submit: submit) }

    /// Goes down to the list with ↓ of a keyboard, as on macOS.
    private final class Field: UISearchTextField {
        var goToList: () -> Void = {}

        override var keyCommands: [UIKeyCommand]? {
            // While Japanese and the like is being converted, the key is the input method's.
            guard markedTextRange == nil else { return super.keyCommands }
            let down = UIKeyCommand(input: UIKeyCommand.inputDownArrow, modifierFlags: [], action: #selector(goDown))
            down.wantsPriorityOverSystemBehavior = true
            return (super.keyCommands ?? []) + [down]
        }

        @objc private func goDown() {
            resignFirstResponder()
            goToList()
        }
    }

    @MainActor
    final class Coordinator: NSObject, UITextFieldDelegate {
        var text: Binding<String>
        var submit: () -> Void
        private let search: LoungeSearch

        init(text: Binding<String>, search: LoungeSearch, submit: @escaping () -> Void) {
            (self.text, self.search, self.submit) = (text, search, submit)
        }

        func textFieldDidBeginEditing(_ field: UITextField) { search.isFieldInUse = true }

        func textFieldDidEndEditing(_ field: UITextField) { search.isFieldInUse = false }

        @objc func textChanged(_ field: UISearchTextField) {
            text.wrappedValue = field.text ?? ""
        }

        /// Done puts the keyboard away; the list is already searched while typing.
        func textFieldShouldReturn(_ field: UITextField) -> Bool {
            submit()
            field.resignFirstResponder()
            return false
        }
    }
}
#else
private struct LoungeSearchField: View {
    @Binding var text: String
    @Environment(\.goFromSearchToList) private var goToList

    var body: some View {
        HStack(spacing: 6) {
            Image(systemName: "magnifyingglass")
                .foregroundStyle(.secondary)
                .accessibilityHidden(true)
            TextField("Search by Name, Folder, Memo, or Text", text: $text)
                // In a list the words in the empty field do not name it, and are gone once something is typed.
                .accessibilityLabel(Text("Find"))
                .textFieldStyle(.plain)
                .autocorrectionDisabled()
                // Not `onMoveCommand`, which never comes from a text field (seen on macOS 26).
                .onKeyPress(.downArrow) {
                    // While Japanese and the like is being converted, the key is the input method's.
                    let fieldEditor = NSApp.keyWindow?.firstResponder as? NSTextView
                    guard fieldEditor?.hasMarkedText() != true else { return .ignored }
                    goToList()
                    return .handled
                }
            if !text.isEmpty {
                Button("Clear Search", systemImage: "xmark.circle.fill") {
                    // After the click is dealt with. While another app reads the window through
                    // accessibility, as VoiceOver does, emptying the field during the click makes SwiftUI
                    // ask for the list's accessibility while it is laying the list out, and the app hangs
                    // (seen on macOS 26).
                    DispatchQueue.main.async { text = "" }
                }
                    .labelStyle(.iconOnly)
                    .buttonStyle(.plain)
                    .foregroundStyle(.secondary)
            }
        }
        // The other field has these margins of its own.
        .padding(.horizontal, 8)
    }
}
#endif
