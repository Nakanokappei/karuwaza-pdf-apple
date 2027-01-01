import CryptoKit
import Foundation
import SwiftUI

/// A document opened before: how to reach it again, and when it was opened.
struct OpenedFile: Codable, Equatable, Identifiable {
    var id = UUID()
    /// Reaches the file again after the app quit, also when it was renamed or moved meanwhile.
    var bookmark: Data
    /// Where the file was when last seen, for its name and to recognize it when it is opened again.
    var path: String
    /// Every time the file was opened, oldest first. Never empty for a file of the history.
    var openedTimes: [Date]
    /// Marked as important. The Lounge can list the starred files alone.
    var isStarred = false
    /// Listed above all others. Not the same as a star, which leaves the file in its place.
    var isPinned = false
    /// The page last read, counted from zero, to go on from. Nil until the person left the page the
    /// document opened at.
    var lastPageIndex: Int?
    /// How many pages the document had when that page was noted, to show how far it was read.
    var pageCount: Int?
    /// Taken off the shelf "Continue Reading" by the person, until they read on.
    var isOffContinueReading = false
    /// What the person wrote about the file, on one line. It is kept here and not in the document. Empty
    /// for none.
    var memo = ""

    /// Whether the document was left neither at the first page nor at the last. One from before the
    /// number of pages was kept is not known to be.
    var isReadInPart: Bool {
        guard let lastPageIndex, let pageCount else { return false }
        return lastPageIndex > 0 && lastPageIndex < pageCount - 1
    }
    /// How much of the document was read, up to 1 at its last page. None for one left at its beginning,
    /// and for one from before the number of pages was kept.
    var readFraction: Double? {
        guard let lastPageIndex, let pageCount, lastPageIndex > 0 else { return nil }
        // Fewer pages than when it was read: some were removed since.
        return min(1, Double(lastPageIndex + 1) / Double(max(pageCount, 1)))
    }
    /// Whether it belongs on the shelf "Continue Reading".
    var isToContinue: Bool { isReadInPart && !isOffContinueReading }

    /// The file's name as the Lounge lists it, without the extension.
    var name: String { URL(fileURLWithPath: path).deletingPathExtension().lastPathComponent }
    var lastOpened: Date { openedTimes.last ?? .distantPast }
    /// The folder the file is in.
    var folder: OpenedFolder { OpenedFolder(path: URL(filePath: path).deletingLastPathComponent().path) }

    /// Whether a word is in the file's name, in its memo or in the name of the folder it is in, in upper or
    /// lower case, with or without accents. The folders further up do not count: a row shows only the one
    /// the file is in, and would not tell why it was found.
    @MainActor func mentions(_ word: String) -> Bool {
        [name, memo, folder.name].contains { $0.localizedStandardContains(word) }
    }
}

extension OpenedFile {
    /// A PDF in a folder of the Lounge that is not in the history. It is listed, selected and dragged like one
    /// that is, but was never opened as far as the history knows, and nothing is kept of it. Its ID is made
    /// from its place, so that it stays the same each time the folder is read.
    init(notInHistoryAt url: URL) {
        self.init(id: ID(ofPlace: url.path), bookmark: Data(), path: url.path, openedTimes: [])
    }

    var isInHistory: Bool { !openedTimes.isEmpty }
}

extension UUID {
    /// The same one each time for the same path.
    init(ofPlace path: String) {
        let digest = Array(SHA256.hash(data: Data(path.utf8)))
        self = digest.withUnsafeBytes { UUID(uuid: $0.loadUnaligned(as: uuid_t.self)) }
    }
}

/// A folder with documents opened before. It is made from the files and not kept by itself.
struct OpenedFolder: Hashable, Identifiable {
    let path: String

    var id: String { path }
    var url: URL { URL(filePath: path, directoryHint: .isDirectory) }

    /// Whether something is in this folder or in one inside it, by its path.
    func contains(_ path: String) -> Bool { path.hasPrefix(self.path + "/") }

    /// The folder's name as the Files app and the Finder show it, where the one on disk is the
    /// system's own word.
    @MainActor var name: String {
        #if os(iOS)
        // Compared by its last parts, as a file's path may go through a link (/private/var).
        if path.hasSuffix(URL.documentsDirectory.pathComponents.suffix(2).joined(separator: "/")) {
            return Bundle.main.object(forInfoDictionaryKey: "CFBundleDisplayName") as? String ?? "Karuwaza PDF"
        }
        // Where the files are that belong to no app.
        if path.hasSuffix("/File Provider Storage") {
            return UIDevice.current.userInterfaceIdiom == .pad ? String(localized: "On My iPad") : String(localized: "On My iPhone")
        }
        #endif
        let name = URL(filePath: path).lastPathComponent
        return name == "com~apple~CloudDocs" ? "iCloud Drive" : name
    }

    /// The folder this one is in. None where the way up leaves what the person knows: above the
    /// folders that the system names in its own words, and above those of an app, which are in one
    /// with a number for its name.
    @MainActor private var parent: OpenedFolder? {
        let url = URL(filePath: path)
        guard name == url.lastPathComponent else { return nil }
        let above = url.deletingLastPathComponent()
        let nameAbove = above.lastPathComponent
        guard nameAbove != "/", !nameAbove.hasPrefix("iCloud~"), UUID(uuidString: nameAbove) == nil else { return nil }
        return OpenedFolder(path: above.path)
    }

    /// Where the folders are whose name another one of them has too, by their paths: the name of the
    /// folder around it, or as many as it takes to tell them apart ("Work/2025"). A folder that nothing
    /// known tells apart has all that is known, and is left out where that is nothing.
    @MainActor static func placesTellingApart(_ folders: [OpenedFolder]) -> [String: String] {
        var places: [String: String] = [:]
        for sharingAName in Dictionary(grouping: folders, by: \.name).values where sharingAName.count > 1 {
            // The names on the way up from each, the nearest first.
            let namesAbove = sharingAName.map { folder in
                sequence(first: folder, next: \.parent).dropFirst().map(\.name)
            }
            for (index, names) in namesAbove.enumerated() where !names.isEmpty {
                let others = namesAbove.indices.filter { $0 != index }.map { namesAbove[$0] }
                let count = (1...names.count).first { count in
                    !others.contains { $0.prefix(count) == names.prefix(count) }
                }
                places[sharingAName[index].path] = names.prefix(count ?? names.count).reversed().joined(separator: "/")
            }
        }
        return places
    }
}

extension OpenedFile {
    /// Written out because a history from before stars, pins, pages and the like has none of them, and must stay
    /// readable.
    init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        id = try values.decode(UUID.self, forKey: .id)
        bookmark = try values.decode(Data.self, forKey: .bookmark)
        path = try values.decode(String.self, forKey: .path)
        openedTimes = try values.decode([Date].self, forKey: .openedTimes)
        isStarred = try values.decodeIfPresent(Bool.self, forKey: .isStarred) ?? false
        isPinned = try values.decodeIfPresent(Bool.self, forKey: .isPinned) ?? false
        lastPageIndex = try values.decodeIfPresent(Int.self, forKey: .lastPageIndex)
        pageCount = try values.decodeIfPresent(Int.self, forKey: .pageCount)
        isOffContinueReading = try values.decodeIfPresent(Bool.self, forKey: .isOffContinueReading) ?? false
        memo = try values.decodeIfPresent(String.self, forKey: .memo) ?? ""
    }
}

/// What the Lounge's list goes by.
enum ListOrder: String {
    /// Most recent first.
    case lastOpened
    case name
    /// Most openings first, over all the time the history holds. The shelf "Often Opened Lately"
    /// is there for the last weeks alone.
    case openings
    /// Largest first, to find what takes up the disk.
    case size
}

/// How the Lounge's list shows its files.
enum ListLook: String {
    /// One under the other, with everything that is known of each.
    case rows
    /// Side by side, as larger pictures of their first pages.
    case pictures
}

/// How large the pictures of the Lounge's list are.
enum PictureSize: String, CaseIterable {
    case small, medium, large

    /// The room of the first page, in the proportions of a sheet of paper with a little to spare. Two
    /// large ones are side by side on an iPhone.
    var page: CGSize {
        switch self {
        case .small: CGSize(width: 62, height: 81)
        case .medium: CGSize(width: 86, height: 112)
        case .large: CGSize(width: 138, height: 180)
        }
    }

    /// The width of the picture with its name. With larger text (`textScale`) it is wider, or nothing
    /// would be left of the name; a large picture has room for some of that already.
    func widthPt(textScale: CGFloat) -> CGFloat {
        let widthPt = page.width + 10
        return max(widthPt, min(widthPt, Self.medium.page.width + 10) * textScale)
    }
}

/// Files side by side in the Lounge's list, while it shows them as pictures.
struct PictureLine: Identifiable {
    /// At least one.
    let files: [OpenedFile]
    /// The first file's. It is not of the type that the list selects rows by: the files are selected and
    /// not the line.
    var id: OpenedFile.ID { files[0].id }

    static func lines(of files: [OpenedFile], columnCount: Int) -> [PictureLine] {
        stride(from: 0, to: files.count, by: columnCount).map { start in
            PictureLine(files: Array(files[start..<min(start + columnCount, files.count)]))
        }
    }
}

/// The files selected among the pictures of the Lounge's list, on macOS. The list selects whole rows
/// only, so what ⌘, ⇧ and the arrow keys do in it is done here for the pictures.
struct PictureSelection: Equatable {
    enum Step { case left, right, up, down }

    private(set) var files: Set<OpenedFile.ID> = []
    /// Where a selection made with ⇧ begins, and where it ends for now.
    private var anchor: OpenedFile.ID?
    private var end: OpenedFile.ID?

    init() {}

    init(_ file: OpenedFile.ID) { (files, anchor, end) = ([file], file, file) }

    /// ⌘A. The selection then goes from the first picture to the last.
    init(allOf lines: [PictureLine]) {
        let order = lines.flatMap(\.files).map(\.id)
        (files, anchor, end) = (Set(order), order.first, order.last)
    }

    /// A click with ⌘.
    mutating func toggle(_ file: OpenedFile.ID) {
        if files.remove(file) == nil { files.insert(file) }
        (anchor, end) = (file, file)
    }

    /// A click with ⇧: everything from where the selection began.
    mutating func extend(to file: OpenedFile.ID, in lines: [PictureLine]) {
        let order = lines.flatMap(\.files).map(\.id)
        guard let to = order.firstIndex(of: file) else { return }
        guard let from = anchor.flatMap(order.firstIndex) else {
            self = PictureSelection(file)
            return
        }
        files = Set(order[min(from, to)...max(from, to)])
        end = file
    }

    /// An arrow key, with ⇧ to select what it passes as well. Returns the file it came to; none when
    /// there is no other that way.
    mutating func move(_ step: Step, extending: Bool, in lines: [PictureLine]) -> OpenedFile.ID? {
        guard let first = lines.first?.files.first else { return nil }
        guard let end, let line = lines.firstIndex(where: { $0.files.contains { $0.id == end } }),
              let column = lines[line].files.firstIndex(where: { $0.id == end }) else {
            self = PictureSelection(first.id)
            return first.id
        }
        let reached: OpenedFile.ID?
        switch step {
        case .left, .right:
            let order = lines.flatMap(\.files).map(\.id)
            let index = order.firstIndex(of: end)! + (step == .left ? -1 : 1)
            reached = order.indices.contains(index) ? order[index] : nil
        case .up, .down:
            let next = line + (step == .up ? -1 : 1)
            // A shorter line has nothing right below: its last file is the nearest.
            reached = lines.indices.contains(next) ? lines[next].files[min(column, lines[next].files.count - 1)].id : nil
        }
        guard let reached else { return nil }
        if extending { extend(to: reached, in: lines) } else { self = PictureSelection(reached) }
        return reached
    }
}

/// Which way to go from the day chosen in the Lounge's activity history.
enum DayDirection { case earlier, later }

/// How long ago the files searched in the Lounge were last opened, at most.
enum SearchedPeriod: String, Codable, CaseIterable {
    case anyTime, today, past7Days, past30Days, pastYear

    /// The first day of the period; none for any time. Whole days, today being one of them.
    func start(now: Date, calendar: Calendar) -> Date? {
        let today = calendar.startOfDay(for: now)
        return switch self {
        case .anyTime: nil
        case .today: today
        case .past7Days: calendar.date(byAdding: .day, value: -6, to: today)
        case .past30Days: calendar.date(byAdding: .day, value: -29, to: today)
        case .pastYear: calendar.date(byAdding: .year, value: -1, to: today)
        }
    }
}

/// A search made in the Lounge, with what narrowed it down.
struct RecentSearch: Codable, Equatable, Identifiable {
    /// A folder is known again by its name when its path is another one: on iOS, that of the app's own
    /// folder changes when the app is updated.
    struct Folder: Codable, Equatable {
        let path: String
        let name: String
    }

    let words: String
    var folder: Folder?
    var period = SearchedPeriod.anyTime

    /// The words are there once, whatever narrowed them down.
    var id: String { words }
}

/// What the person searched for in the Lounge before, latest first, to search for it again. Kept on
/// this device only, as the history is.
@MainActor
@Observable
final class RecentSearches {
    static let shared = RecentSearches()
    /// More than this are not looked through; typing the words again is quicker.
    static let limit = 8

    private(set) var searches: [RecentSearch]
    @ObservationIgnored private let defaults: UserDefaults
    private static let key = "recentSearches"

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        // At first only the words were kept.
        searches = defaults.data(forKey: Self.key).flatMap { try? JSONDecoder().decode([RecentSearch].self, from: $0) }
            ?? defaults.stringArray(forKey: Self.key)?.map { RecentSearch(words: $0) } ?? []
    }

    /// Notes a search that was made use of. The same words again move to the top, as they are now typed
    /// and narrowed down.
    func note(_ search: RecentSearch) {
        guard !search.words.isEmpty else { return }
        let others = searches.filter { $0.words.compare(search.words, options: [.caseInsensitive, .widthInsensitive]) != .orderedSame }
        set(Array(([search] + others).prefix(Self.limit)))
    }

    func remove(_ search: RecentSearch) { set(searches.filter { $0.id != search.id }) }

    func removeAll() { set([]) }

    private func set(_ searches: [RecentSearch]) {
        self.searches = searches
        // Strings, a path and a word of ours: this cannot fail.
        defaults.set(try? JSONEncoder().encode(searches), forKey: Self.key)
    }
}

/// Which documents were opened and when, kept on this device only: the Lounge lists them.
///
/// The system's recent items (`NSDocumentController`) are not used for this. They hold about ten
/// files, drop missing ones without a word, and are emptied whenever an app that is signed ad hoc
/// is built again. A security-scoped bookmark per file has none of that, and needs no entitlement
/// beyond the one for files the person chose. The
/// document list's own Recents on iOS keeps no times, stars or pins, so the same history is kept
/// there too.
///
/// The history lives in the app's Application Support folder, as `SignatureStore` does.
@MainActor
@Observable
final class OpenHistory {
    /// The history the app uses; tests make their own in a temporary folder.
    static let shared: OpenHistory = {
        // The unit tests run inside the app, whose Lounge must not touch the person's own history.
        let isRunningTests = ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] != nil
        func loungeFolder(in folder: URL) -> URL {
            (isRunningTests ? URL.temporaryDirectory : folder).appending(path: "Lounge", directoryHint: .isDirectory)
        }
        return OpenHistory(fileURL: loungeFolder(in: .applicationSupportDirectory).appending(path: "OpenHistory.plist"),
                           textFolder: loungeFolder(in: .cachesDirectory).appending(path: "Text", directoryHint: .isDirectory))
    }()

    /// How many openings are kept in all; the oldest are dropped first.
    static let openingLimit = 4000

    /// The files opened, most recent first.
    private(set) var files: [OpenedFile] = []
    /// The files that were not where they are known to be when last looked for: deleted, in the
    /// Trash, or on a disk that is not connected. They stay listed, since a disk may come back.
    private(set) var missingFiles: Set<OpenedFile.ID> = []
    /// How large the files were when last looked at, in bytes. Not written down, as they change outside the app.
    private(set) var fileSizes: [OpenedFile.ID: Int64] = [:]
    /// Where the folders are that are listed above the others. Kept beside the files and not in them:
    /// a folder is only made from its files, and those come and go.
    private var pinnedFolderPaths: Set<String> = []
    /// The folders whose files leave no trace here, nor do those in the folders inside them, by their paths. A path
    /// in the app's own folder begins with "~": on iOS that folder is another one after each update.
    private var pathsOfFoldersNotKept: Set<String> = []
    /// Where the history is written. A binary property list, since bookmarks are raw data.
    @ObservationIgnored private let fileURL: URL
    private var pinnedFoldersURL: URL { fileURL.deletingLastPathComponent().appending(path: "PinnedFolders.plist") }
    private var foldersNotKeptURL: URL { fileURL.deletingLastPathComponent().appending(path: "FoldersNotKept.plist") }

    /// The texts of the files, for the search in them.
    @ObservationIgnored let textStore: DocumentTextStore

    init(fileURL: URL, textFolder: URL? = nil) {
        self.fileURL = fileURL
        textStore = DocumentTextStore(folder: textFolder ?? fileURL.deletingLastPathComponent().appending(path: "Text"))
        // Nothing there yet, or not readable: no folder is pinned, which is quickly done again.
        if let written = try? Data(contentsOf: pinnedFoldersURL) {
            pinnedFolderPaths = (try? PropertyListDecoder().decode(Set<String>.self, from: written)) ?? []
        }
        if let written = try? Data(contentsOf: foldersNotKeptURL) {
            pathsOfFoldersNotKept = (try? PropertyListDecoder().decode(Set<String>.self, from: written)) ?? []
        }
        // Nothing there yet: the history starts empty.
        guard FileManager.default.fileExists(atPath: fileURL.path) else { return }
        do {
            files = try PropertyListDecoder().decode([OpenedFile].self, from: Data(contentsOf: fileURL))
        } catch {
            // It also starts empty when the file cannot be read, but past openings cannot be made
            // again, so the file is set aside before the next opening would write over it.
            let setAside = fileURL.deletingPathExtension().appendingPathExtension("unreadable.plist")
            try? FileManager.default.removeItem(at: setAside)
            try? FileManager.default.moveItem(at: fileURL, to: setAside)
        }
    }

    /// Notes that a document was opened. Call it once for each document window.
    func fileOpened(_ url: URL, at time: Date = .now) {
        guard isKept(url.path) else { return }
        let bookmark = Self.bookmark(for: url)
        if let known = files.firstIndex(where: { $0.path == url.path }) {
            files[known].bookmark = bookmark ?? files[known].bookmark
            files[known].openedTimes.append(time)
        } else if let bookmark {
            files.append(OpenedFile(bookmark: bookmark, path: url.path, openedTimes: [time]))
        } else {
            // Without a bookmark the file could not be opened from the Lounge, so it is not listed.
            return
        }
        tidyAndSave()
        noteSize(of: url)
    }

    /// Looks at how large the file at `url` is, which was just opened or closed.
    private func noteSize(of url: URL) {
        if let id = files.first(where: { $0.path == url.path })?.id { fileSizes[id] = url.fileSizeBytes }
    }

    /// Notes that a document came back after Quit, with the window it was in. That is not an opening:
    /// the times stay as they were, and only the way to the file is kept up to date, also when it was
    /// renamed or moved meanwhile. A file the person took out of the history stays out of it.
    func fileReopened(_ url: URL) {
        guard let known = files.firstIndex(where: { $0.path == url.path })
                ?? files.firstIndex(where: { Self.resolve($0.bookmark)?.url.path == url.path }) else { return }
        updateWay(toFileAt: known, now: url)
    }

    /// Keeps the way to a file of the history up to date.
    private func updateWay(toFileAt index: Int, now url: URL) {
        files[index].path = url.path
        files[index].bookmark = Self.bookmark(for: url) ?? files[index].bookmark
        tidyAndSave()
    }

    /// The document in a window has another location now. Renaming or moving an open file is not
    /// opening it; the first save of a new document and Save As bring a file that is new here.
    func fileChangedLocation(from oldURL: URL?, to url: URL) {
        // Renamed in the Lounge while it was open, which its entry knows already.
        if let lastRename, lastRename.isOf(oldURL),
           lastRename.to.resolvingSymlinksInPath().path == url.resolvingSymlinksInPath().path { return }
        guard let known = files.firstIndex(where: { $0.path == oldURL?.path }),
              Self.resolve(files[known].bookmark)?.url.path == url.path else {
            fileOpened(url)
            return
        }
        updateWay(toFileAt: known, now: url)
    }

    /// Makes the bookmark of a document that closes anew. Each save puts a new file in the place of
    /// the old one, which the bookmark then finds by its path only, and not after a later rename.
    func fileClosed(_ url: URL) {
        guard let known = files.firstIndex(where: { $0.path == url.path }),
              let bookmark = Self.bookmark(for: url) else { return }
        files[known].bookmark = bookmark
        tidyAndSave()
        noteSize(of: url)
        // Words that were blacked out, or are behind a password now, must not stay in what was read.
        let id = files.first { $0.path == url.path }?.id, textStore = textStore
        Task.detached { if let id { textStore.forgetIfChanged(id, at: url) } }
    }

    /// Notes the page a document is being read at, and how many it has.
    func filePageChanged(_ url: URL, to pageIndex: Int, of pageCount: Int) {
        guard let known = files.firstIndex(where: { $0.path == url.path }),
              files[known].lastPageIndex != pageIndex || files[known].pageCount != pageCount else { return }
        files[known].lastPageIndex = pageIndex
        files[known].pageCount = pageCount
        // Reading on puts it on the shelf again.
        files[known].isOffContinueReading = false
        tidyAndSave()
    }

    /// Takes files off the shelf "Continue Reading", or puts them back on it. They stay in the history
    /// either way, and so does the page.
    func setOffContinueReading(_ isOff: Bool, _ ids: Set<OpenedFile.ID>) {
        for index in files.indices where ids.contains(files[index].id) { files[index].isOffContinueReading = isOff }
        tidyAndSave()
    }

    /// Takes files off that shelf so that Undo puts them back, and Redo takes them off again.
    func takeOffContinueReading(_ ids: Set<OpenedFile.ID>, undoManager: UndoManager) {
        setOffContinueReading(true, ids)
        undoManager.registerUndo(withTarget: self) { history in
            // As in `remove`, on the main thread.
            MainActor.assumeIsolated {
                history.setOffContinueReading(false, ids)
                undoManager.registerUndo(withTarget: history) { history in
                    MainActor.assumeIsolated { history.takeOffContinueReading(ids, undoManager: undoManager) }
                }
            }
        }
        undoManager.setActionName(String(localized: "Remove from Continue Reading"))
    }

    /// Where a file was before it was renamed in the Lounge, and where it is since.
    struct Rename: Equatable {
        private let id = UUID()
        let from: URL
        let to: URL

        /// Whether it was the file at `url` that was renamed.
        func isOf(_ url: URL?) -> Bool { from.resolvingSymlinksInPath().path == url?.resolvingSymlinksInPath().path }
    }

    /// The last one, for the window that has the file open.
    private(set) var lastRename: Rename?

    /// A file was renamed in the Lounge. It keeps all that is known of it.
    func fileRenamed(_ file: OpenedFile, from oldURL: URL, to url: URL) {
        lastRename = Rename(from: oldURL, to: url)
        fileChosenAgain(file, at: url)
    }

    /// The person showed where a file is that was not found. It keeps its star, its pin, its page and
    /// its openings; if the file at that place has an entry already, the two become one.
    func fileChosenAgain(_ file: OpenedFile, at url: URL) {
        guard let known = files.firstIndex(where: { $0.id == file.id }),
              let bookmark = url.withSecurityScopedAccess({ Self.bookmark(for: url) }) else { return }
        let oldFolder = files[known].folder
        files[known].path = url.path
        let newFolder = files[known].folder
        // The other entry for this place too: it may be the one that is kept, and be from a file that is
        // gone.
        for index in files.indices where files[index].path == url.path {
            files[index].bookmark = bookmark
            missingFiles.remove(files[index].id)
        }
        tidyAndSave()
        if newFolder != oldFolder { movePins(alongWith: [(oldFolder, newFolder)]) }
    }

    /// The page to offer going on from to a person who opened a document of so many pages at its
    /// beginning. None when it was not begun, or read to the end.
    func pageToOffer(for url: URL, of pageCount: Int) async -> Int? {
        func lastPageIndex() -> Int? { files.first { $0.path == url.path }?.lastPageIndex }
        // A file elsewhere since the last time, as all of the app's own are on iOS after an update, is
        // listed as a new one until its old entry, which has the page, is followed to the new place.
        if lastPageIndex() == nil { await followMovedFiles() }
        guard let page = lastPageIndex(), page > 0, page < pageCount - 1 else { return nil }
        return page
    }

    /// Where in a document to go on from.
    struct Place: Equatable {
        let pageIndex: Int
        /// The text searched for that was found on the page, if that is why it was chosen.
        var foundText: String?
        /// Which of the places of that text on the page it is, counting from 0.
        var foundTextIndex = 0
    }

    /// The places in the documents on their way from the Lounge into a window, by where the files are.
    @ObservationIgnored private var placesToGoOnFrom: [String: Place] = [:]

    /// A file is about to be opened from the Lounge: its window goes on from the page last read. A
    /// document opened in any other way starts at its first page.
    func goOnReading(_ file: OpenedFile, at url: URL) {
        placesToGoOnFrom[url.resolvingSymlinksInPath().path] = file.lastPageIndex.map { Place(pageIndex: $0) }
    }

    /// A place chosen among those where a text was found.
    struct ChosenPlace: Equatable {
        /// Tells a place chosen once more from the time before.
        private let id = UUID()
        let path: String
        let place: Place
    }

    /// The place chosen last. A document that is open already goes there too, while one that is only
    /// gone back to stays where it is.
    private(set) var chosenPlace: ChosenPlace?

    /// A file is about to be opened from the Lounge at the page where a text was found.
    func startReading(_ url: URL, at place: Place) {
        let path = url.resolvingSymlinksInPath().path
        placesToGoOnFrom[path] = place
        chosenPlace = ChosenPlace(path: path, place: place)
    }

    /// The place the window of a document goes on from, given out once.
    func takePlaceToGoOnFrom(of url: URL) -> Place? {
        placesToGoOnFrom.removeValue(forKey: url.resolvingSymlinksInPath().path)
    }

    /// What was removed from the history at one time, kept so that it can be put back.
    struct Removal: Identifiable {
        let id = UUID()
        let files: [OpenedFile]
        /// Those of the files that were known to be missing, so that they come back as such.
        let missingFiles: Set<OpenedFile.ID>
    }

    /// Forgets files and when they were opened. The files themselves are not touched.
    @discardableResult
    func remove(_ removed: [OpenedFile]) -> Removal {
        let ids = Set(removed.map(\.id))
        // As the history has them now: what was passed in may be from before another opening.
        let removal = Removal(files: files.filter { ids.contains($0.id) }, missingFiles: missingFiles.intersection(ids))
        files.removeAll { ids.contains($0.id) }
        missingFiles.subtract(ids)
        textStore.forget(ids)
        tidyAndSave()
        return removal
    }

    /// Puts removed files back with all their openings, stars and pins. A file opened again
    /// meanwhile becomes one with its old entry.
    func putBack(_ removal: Removal) {
        files += removal.files
        tidyAndSave()
        missingFiles.formUnion(removal.missingFiles.intersection(files.map(\.id)))
    }

    // MARK: - Folders not kept in the history

    /// For the menu that takes them back into the history, by their names.
    var foldersNotKept: [OpenedFolder] {
        pathsOfFoldersNotKept.map { path in
            OpenedFolder(path: path.hasPrefix("~") ? Self.ownFolderPath + path.dropFirst() : path)
        }
        .sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    }

    private static let ownFolderPath = withoutPrivate(NSHomeDirectory())

    /// iOS gives the path of a folder in two ways, one of them through a link. Told by the path alone, since the
    /// disk may be a slow one and this is asked for every file of the history.
    private static func withoutPrivate(_ path: String) -> String {
        path.hasPrefix("/private/var/") ? String(path.dropFirst("/private".count)) : path
    }

    private static func pathToKeep(_ path: String) -> String {
        let path = withoutPrivate(path)
        return path == ownFolderPath || path.hasPrefix(ownFolderPath + "/") ? "~" + path.dropFirst(ownFolderPath.count) : path
    }

    /// Whether a file at this place may be in the history.
    func isKept(_ path: String) -> Bool { isKept(OpenedFolder(path: URL(filePath: path).deletingLastPathComponent().path)) }

    func isKept(_ folder: OpenedFolder) -> Bool {
        guard !pathsOfFoldersNotKept.isEmpty else { return true }
        let path = Self.pathToKeep(folder.path) + "/"
        return !pathsOfFoldersNotKept.contains { path.hasPrefix($0 + "/") }
    }

    /// Keeps nothing of the files in these folders from now on, and forgets what is known of them.
    @discardableResult
    func stopKeeping(_ folders: Set<OpenedFolder>) -> Removal {
        pathsOfFoldersNotKept.formUnion(folders.map { Self.pathToKeep($0.path) })
        saveFoldersNotKept()
        // Also the names of the folders: a search narrowed down to one is offered again by it.
        let searches = RecentSearches.shared
        searches.searches.filter { search in search.folder.map { !isKept(OpenedFolder(path: $0.path)) } ?? false }.forEach(searches.remove)
        return remove(files.filter { !isKept($0.path) })
    }

    /// Keeps the files in these folders in the history again, from their next opening on.
    func keepAgain(_ folders: Set<OpenedFolder>) {
        pathsOfFoldersNotKept.subtract(folders.map { Self.pathToKeep($0.path) })
        saveFoldersNotKept()
    }

    private func saveFoldersNotKept() {
        // As with the history, the person goes on when it cannot be written.
        try? FileManager.default.createDirectory(at: fileURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? PropertyListEncoder().encode(pathsOfFoldersNotKept).write(to: foldersNotKeptURL, options: .atomic)
    }

    /// The same so that Undo keeps the folders again and puts their files back, and Redo stops once more.
    func stopKeeping(_ folders: Set<OpenedFolder>, undoManager: UndoManager) {
        let removal = stopKeeping(folders)
        undoManager.registerUndo(withTarget: self) { history in
            // As in `remove`, on the main thread.
            MainActor.assumeIsolated {
                history.keepAgain(folders)
                history.putBack(removal)
                undoManager.registerUndo(withTarget: history) { history in
                    MainActor.assumeIsolated { history.stopKeeping(folders, undoManager: undoManager) }
                }
            }
        }
        undoManager.setActionName(String(localized: "Don’t Keep in History"))
    }

    /// Removes files so that Undo puts them back, and Redo removes them again.
    func remove(_ removed: [OpenedFile], undoManager: UndoManager) {
        let removal = remove(removed)
        undoManager.registerUndo(withTarget: self) { history in
            // The undo manager runs undos on the main thread, where the menu is chosen.
            MainActor.assumeIsolated {
                history.putBack(removal)
                undoManager.registerUndo(withTarget: history) { history in
                    MainActor.assumeIsolated {
                        // By their places: a file opened again meanwhile may have another ID.
                        let paths = Set(removal.files.map(\.path))
                        history.remove(history.files.filter { paths.contains($0.path) }, undoManager: undoManager)
                    }
                }
            }
        }
        undoManager.setActionName(String(localized: "Remove from History"))
    }

    #if os(macOS)
    /// Has Undo give a file that was just renamed its old name back, and Redo the new one again. Either is
    /// done while the app goes on, and says so when it was not possible.
    func registerRenaming(of id: OpenedFile.ID, backTo oldName: String, from newName: String, undoManager: UndoManager) {
        undoManager.registerUndo(withTarget: self) { history in
            // As in `remove`, on the main thread.
            MainActor.assumeIsolated {
                history.registerRenaming(of: id, backTo: newName, from: oldName, undoManager: undoManager)
                Task {
                    guard let file = history.files.first(where: { $0.id == id }), let url = Self.location(of: file) else { return }
                    do {
                        _ = try await FileRenaming.rename(file, at: url, to: oldName, in: history)
                    } catch {
                        NSApp.presentError(error)
                    }
                }
            }
        }
        undoManager.setActionName(String(localized: "Rename File"))
    }
    #endif

    /// Writes a file's memo, or takes it away when nothing is left of it.
    func setMemo(_ memo: String, of id: OpenedFile.ID) {
        guard let known = files.firstIndex(where: { $0.id == id }) else { return }
        // One line, as a row shows it. A text pasted in may have several.
        files[known].memo = memo.components(separatedBy: .newlines)
            .map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }.joined(separator: " ")
        tidyAndSave()
    }

    /// Writes a file's memo so that Undo brings back the one before.
    func setMemo(_ memo: String, of id: OpenedFile.ID, undoManager: UndoManager) {
        guard let old = files.first(where: { $0.id == id })?.memo else { return }
        setMemo(memo, of: id)
        guard files.first(where: { $0.id == id })?.memo != old else { return }
        undoManager.registerUndo(withTarget: self) { history in
            // As in `remove`, on the main thread.
            MainActor.assumeIsolated { history.setMemo(old, of: id, undoManager: undoManager) }
        }
        undoManager.setActionName(String(localized: "Change Memo"))
    }

    func toggleStar(_ file: OpenedFile) { toggleMark(\.isStarred, on: [file]) }

    func togglePin(_ file: OpenedFile) { toggleMark(\.isPinned, on: [file]) }

    /// Takes the star or the pin off the files when all of them have it, and otherwise gives it to
    /// those without.
    func toggleMark(_ mark: WritableKeyPath<OpenedFile, Bool>, on marked: [OpenedFile]) {
        let ids = Set(marked.map(\.id))
        let indices = files.indices.filter { ids.contains(files[$0].id) }
        let isSet = !indices.allSatisfy { files[$0][keyPath: mark] }
        for index in indices { files[index][keyPath: mark] = isSet }
        tidyAndSave()
    }

    /// The files as the Lounge lists them: the pinned ones first, each group in the order
    /// asked for. Files that are alike in it stay most recent first.
    /// Those that are missing are left out unless asked for. With `words`, only the files with
    /// every one of them in their name, their memo or the name of the folder they are in; with
    /// `wordsToLeaveOut`, only those with none of them there. `folder` and `openedSince` narrow the
    /// list down further. With `openedOn`, only the files opened on that day, and by the date opened they
    /// go by their last opening on it.
    func listedFiles(starredOnly: Bool, includingMissing: Bool, words: [String] = [], wordsToLeaveOut: [String] = [],
                     folder: OpenedFolder? = nil, openedSince start: Date? = nil,
                     openedOn day: Date? = nil, calendar: Calendar = .current,
                     order: ListOrder = .lastOpened) -> [OpenedFile] {
        let opened = day.map { Self.files(files, openedOn: $0, calendar: calendar) } ?? files
        let listed = opened.filter { file in
            (!starredOnly || file.isStarred) && (includingMissing || !missingFiles.contains(file.id))
                && (folder == nil || file.folder == folder) && (start.map { file.lastOpened >= $0 } ?? true)
                && words.allSatisfy(file.mentions) && !wordsToLeaveOut.contains(where: file.mentions)
        }
        // The files are most recent first already, and sorting keeps that among those that are alike.
        let ordered = switch order {
        case .lastOpened: listed
        case .name: listed.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
        case .openings: listed.sorted { $0.openedTimes.count > $1.openedTimes.count }
        // One whose size is not known, as it is missing, comes last.
        case .size: listed.sorted { fileSizes[$0.id] ?? -1 > fileSizes[$1.id] ?? -1 }
        }
        return ordered.filter(\.isPinned) + ordered.filter { !$0.isPinned }
    }

    /// The headings of the list while it goes by the date opened.
    enum ListPeriod: Hashable {
        case pinned, today, yesterday, thisWeek, thisMonth, earlier
    }

    /// Files most recent first, the pinned ones before the others, parted by when they were opened. A
    /// day counts to the first period that has it: the week does not name yesterday again. Periods
    /// without files are left out.
    static func periods(of files: [OpenedFile], now: Date, calendar: Calendar) -> [(period: ListPeriod, files: [OpenedFile])] {
        let today = calendar.startOfDay(for: now)
        let starts: [(ListPeriod, Date?)] = [
            (.today, today), (.yesterday, calendar.date(byAdding: .day, value: -1, to: today)),
            (.thisWeek, calendar.dateInterval(of: .weekOfYear, for: now)?.start),
            (.thisMonth, calendar.dateInterval(of: .month, for: now)?.start),
        ]
        func period(of file: OpenedFile) -> ListPeriod {
            if file.isPinned { return .pinned }
            return starts.first { _, start in start.map { file.lastOpened >= $0 } ?? false }?.0 ?? .earlier
        }
        return files.reduce(into: []) { periods, file in
            let period = period(of: file)
            if periods.last?.period == period {
                periods[periods.count - 1].files.append(file)
            } else {
                periods.append((period, [file]))
            }
        }
    }

    /// How the day of an opening is said beside its time: by name where that is shorter and says more, and
    /// with its year only when that is not this one.
    enum DaySaid {
        case today, yesterday, inThisYear, inAnotherYear
    }

    static func daySaid(of time: Date, now: Date, calendar: Calendar) -> DaySaid {
        if calendar.isDate(time, inSameDayAs: now) { return .today }
        if let yesterday = calendar.date(byAdding: .day, value: -1, to: now), calendar.isDate(time, inSameDayAs: yesterday) {
            return .yesterday
        }
        return calendar.isDate(time, equalTo: now, toGranularity: .year) ? .inThisYear : .inAnotherYear
    }

    /// The folders the files are in: the pinned ones first, and in each group the one with the latest
    /// opening first. A missing file adds none,
    /// also while missing files are listed: its folder may be gone with it, and on iOS it can be the
    /// app's own from before a reinstall, which would be listed beside the one of now.
    var folders: [OpenedFolder] {
        var knownPaths: Set<String> = []
        // The files are most recent first, and so are the folders made from them.
        let folders = files
            .filter { !missingFiles.contains($0.id) }
            .map(\.folder)
            .filter { knownPaths.insert($0.path).inserted }
        return folders.filter(isPinned) + folders.filter { !isPinned($0) }
    }

    func isPinned(_ folder: OpenedFolder) -> Bool { pinnedFolderPaths.contains(folder.path) }

    func togglePin(_ folder: OpenedFolder) {
        if pinnedFolderPaths.remove(folder.path) == nil { pinnedFolderPaths.insert(folder.path) }
        savePinnedFolders()
    }

    private func savePinnedFolders() {
        // As with the history, the person goes on when it cannot be written.
        try? FileManager.default.createDirectory(at: fileURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? PropertyListEncoder().encode(pinnedFolderPaths).write(to: pinnedFoldersURL, options: .atomic)
    }

    /// Keeps the pin on a folder that was renamed or moved, which is known only by its files being
    /// elsewhere. While one of them is still found at the old place, only the others were moved.
    private func movePins(alongWith moves: [(from: OpenedFolder, to: OpenedFolder)]) {
        var hasChanged = false
        for move in moves where isPinned(move.from) && !folders.contains(move.from) {
            pinnedFolderPaths.remove(move.from.path)
            pinnedFolderPaths.insert(move.to.path)
            hasChanged = true
        }
        if hasChanged { savePinnedFolders() }
    }

    // MARK: - The shelves

    /// How many documents a shelf of the Lounge holds.
    static let shelfSize = 5

    /// The documents read in part, the one opened last first, without those the person took off this
    /// shelf. Missing files are left out, as on every shelf.
    func filesToContinueReading() -> [OpenedFile] {
        Array(files.filter { $0.isToContinue && !missingFiles.contains($0.id) }.prefix(Self.shelfSize))
    }

    /// The pinned documents, the one opened last first, as many as a shelf holds. No missing ones.
    func pinnedFiles() -> [OpenedFile] {
        Array(files.filter { $0.isPinned && !missingFiles.contains($0.id) }.prefix(Self.shelfSize))
    }

    /// The documents most often opened around this time of day, on any day: within an hour before
    /// or after the clock time of `now`, across midnight. Missing files are left out, as a shelf is
    /// for opening; the list below still shows them. Files in `shownAbove` are left out as well, and the next ones
    /// take their places.
    func oftenOpenedAtThisTime(now: Date = .now, calendar: Calendar = .current, shownAbove: Set<OpenedFile.ID> = []) -> [OpenedFile] {
        Self.oftenOpenedAtThisTime(files.filter { !missingFiles.contains($0.id) && !shownAbove.contains($0.id) }, now: now, calendar: calendar)
    }

    /// The documents most often opened in the last 30 days. Missing files are left out, and those in `shownAbove`.
    func oftenOpenedLately(now: Date = .now, shownAbove: Set<OpenedFile.ID> = []) -> [OpenedFile] {
        Self.oftenOpenedLately(files.filter { !missingFiles.contains($0.id) && !shownAbove.contains($0.id) }, now: now)
    }

    static func oftenOpenedAtThisTime(_ files: [OpenedFile], now: Date, calendar: Calendar) -> [OpenedFile] {
        let minutesInDay = 24 * 60
        func clockMinute(_ date: Date) -> Int {
            let time = calendar.dateComponents([.hour, .minute], from: date)
            return (time.hour ?? 0) * 60 + (time.minute ?? 0)
        }
        let nowMinute = clockMinute(now)
        return mostOften(files) { opened in
            // Measured round the clock face, so that 23:30 and 0:20 are 50 minutes apart.
            let apart = abs(clockMinute(opened) - nowMinute)
            return min(apart, minutesInDay - apart) <= 60
        }
    }

    static func oftenOpenedLately(_ files: [OpenedFile], now: Date) -> [OpenedFile] {
        let start = now.addingTimeInterval(-30 * 24 * 60 * 60)
        return mostOften(files) { $0 >= start && $0 <= now }
    }

    /// The files whose name another file here has too, so that the name alone does not tell which
    /// one it is.
    static func filesSharingAName(_ files: [OpenedFile]) -> Set<OpenedFile.ID> {
        // The same file can be here twice.
        let sharing = Dictionary(grouping: files, by: \.name).values.map { Set($0.map(\.id)) }.filter { $0.count > 1 }
        return sharing.reduce(into: []) { $0.formUnion($1) }
    }

    /// The files with the most openings that count, at most a shelf of them. With as many openings,
    /// the file opened last comes first; a file with none that count is not on the shelf.
    private static func mostOften(_ files: [OpenedFile], counting counts: (Date) -> Bool) -> [OpenedFile] {
        let counted = files.map { file in (file, file.openedTimes.filter(counts).count) }
        return counted
            .filter { $0.1 > 0 }
            .sorted { $0.1 != $1.1 ? $0.1 > $1.1 : $0.0.lastOpened > $1.0.lastOpened }
            .prefix(shelfSize)
            .map(\.0)
    }

    // MARK: - The activity history

    /// How many times documents were opened on each day, by the start of that day in the person's
    /// own calendar. Days with none are not there.
    func openingsPerDay(calendar: Calendar = .current) -> [Date: Int] {
        Self.openingsPerDay(files, calendar: calendar)
    }

    static func openingsPerDay(_ files: [OpenedFile], calendar: Calendar) -> [Date: Int] {
        var openings: [Date: Int] = [:]
        for time in files.flatMap(\.openedTimes) {
            openings[calendar.startOfDay(for: time), default: 0] += 1
        }
        return openings
    }

    /// The documents opened on the day that starts at `day`, the last opened that day first.
    static func files(_ files: [OpenedFile], openedOn day: Date, calendar: Calendar) -> [OpenedFile] {
        // Each file with its last opening on that day; files not opened then are left out.
        let lastThatDay = files.compactMap { file in
            file.openedTimes.last { calendar.isDate($0, inSameDayAs: day) }.map { (file, $0) }
        }
        return lastThatDay.sorted { $0.1 > $1.1 }.map(\.0)
    }

    /// The starts of the days of `count` weeks, oldest first, the last of them `weeksBack` weeks before
    /// this one. Each week has seven places from the first day of the week in `calendar`, with nil for
    /// those after today.
    static func activityHistoryWeeks(_ count: Int, endingWeeksBack weeksBack: Int = 0, now: Date, calendar: Calendar) -> [[Date?]] {
        let today = calendar.startOfDay(for: now)
        let todaysPlace = (calendar.component(.weekday, from: today) - calendar.firstWeekday + 7) % 7
        return (weeksBack..<weeksBack + count).reversed().map { weeksAgo in
            (0..<7).map { place in
                let daysAgo = weeksAgo * 7 + todaysPlace - place
                guard daysAgo >= 0 else { return nil }
                // Counted in days of the calendar, as a day is not always 24 hours. The start is
                // taken again because a day may begin later than midnight where the clocks change.
                return calendar.date(byAdding: .day, value: -daysAgo, to: today).map(calendar.startOfDay)
            }
        }
    }

    /// How many weeks before this one the week of a day is. This week, and any after it, is 0.
    static func weeksBack(to day: Date, now: Date, calendar: Calendar) -> Int {
        func startOfWeek(_ date: Date) -> Date { calendar.dateInterval(of: .weekOfYear, for: date)?.start ?? date }
        return max(0, calendar.dateComponents([.weekOfYear], from: startOfWeek(day), to: startOfWeek(now)).weekOfYear ?? 0)
    }

    /// The nearest day before or after `day` on which documents were opened, of those in `openings`.
    static func dayOpened(_ direction: DayDirection, _ day: Date, in openings: [Date: Int]) -> Date? {
        switch direction {
        case .earlier: openings.keys.filter { $0 < day }.max()
        case .later: openings.keys.filter { $0 > day }.min()
        }
    }

    /// How many weeks before this one the activity history has to end to show `day`. It stays where it
    /// is when the day is shown already; else the day's week comes to the end that leaves the most of
    /// what lies further that way in sight.
    static func weeksBack(showing day: Date, from weeksBack: Int, weekCount: Int, now: Date, calendar: Calendar) -> Int {
        let ofDay = self.weeksBack(to: day, now: now, calendar: calendar)
        if ofDay < weeksBack { return max(0, ofDay - weekCount + 1) }
        return ofDay < weeksBack + weekCount ? weeksBack : ofDay
    }

    /// How dark a day of the activity history is, from 0 (none) to 4. The steps are fixed: matched to the
    /// busiest day instead, one busy day would make all the others pale.
    static func usageLevel(openings: Int) -> Int {
        switch openings {
        case ...0: 0
        case 1...2: 1
        case 3...5: 2
        case 6...9: 3
        default: 4
        }
    }

    /// Goes up each time the files were looked up: what else is in their folders may have changed as well.
    private(set) var timesFollowed = 0

    /// Looks up where the files are now, so that the Lounge shows the names they have today,
    /// which ones are missing, and how large the others are.
    func followMovedFiles() async {
        // Away from the main thread: a disk that does not answer must not hold up the window.
        let bookmarks = files.map { ($0.id, $0.bookmark) }
        let places = await Task.detached {
            bookmarks.map { id, bookmark in
                let place = Self.resolve(bookmark)
                return (id, place, place?.url.fileSizeBytes)
            }
        }.value
        var missing: Set<OpenedFile.ID> = []
        var hasChanged = false
        var folderMoves: [(from: OpenedFolder, to: OpenedFolder)] = []
        var sizes: [OpenedFile.ID: Int64] = [:]
        for (id, place, size) in places {
            // A bookmark follows its file into the Trash; a person who put it there deleted it. Its
            // old place is kept, for the name and in case it is put back.
            guard let place, !Self.isInTrash(place.url) else {
                missing.insert(id)
                continue
            }
            sizes[id] = size
            // The list may have changed while the files were looked up.
            guard let index = files.firstIndex(where: { $0.id == id }) else { continue }
            // macOS marks a bookmark stale when its file moved. iOS does not, even when a renamed or
            // moved file, or the app's own container after a reinstall, is somewhere else now: the
            // place found is compared with the one written down too, links resolved on both sides.
            let isElsewhere = place.url.resolvingSymlinksInPath().path
                != URL(filePath: files[index].path).resolvingSymlinksInPath().path
            guard place.isStale || isElsewhere else { continue }
            // Only a stale bookmark needs making again; a fresh one finds the file as it is.
            if place.isStale {
                guard let bookmark = place.url.withSecurityScopedAccess({ Self.bookmark(for: place.url) }) else { continue }
                files[index].bookmark = bookmark
            }
            let oldFolder = files[index].folder
            files[index].path = place.url.path
            if files[index].folder != oldFolder { folderMoves.append((oldFolder, files[index].folder)) }
            hasChanged = true
        }
        if hasChanged { tidyAndSave() }
        missingFiles = missing.intersection(files.map(\.id))
        // One opened meanwhile was not looked up here.
        fileSizes.merge(sizes) { $1 }
        for id in missing { fileSizes[id] = nil }
        timesFollowed += 1
        movePins(alongWith: folderMoves)
    }

    /// Where a file of the history is now, or nil when it is missing. Opening it needs
    /// `MacAppDelegate.openDocument(at:)` on macOS and `DocumentWindowSwitch` on iOS.
    nonisolated static func location(of file: OpenedFile) -> URL? {
        guard file.isInHistory else {
            // The access to its folder is the access to it.
            return FileManager.default.fileExists(atPath: file.path) ? URL(filePath: file.path) : nil
        }
        guard let url = resolve(file.bookmark)?.url, !isInTrash(url) else { return nil }
        return url
    }

    // MARK: - Keeping the list

    /// Brings the list into order after a change, and writes it.
    private func tidyAndSave() {
        // Renamed or moved into a folder not kept, a file goes as well.
        let gone = Set(files.filter { !isKept($0.path) }.map(\.id))
        if !gone.isEmpty {
            files.removeAll { gone.contains($0.id) }
            missingFiles.subtract(gone)
            textStore.forget(gone)
        }
        files = Self.tidied(files, limit: Self.openingLimit)
        // A history that cannot be written must not get in the way of the document being opened.
        try? FileManager.default.createDirectory(at: fileURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        let encoder = PropertyListEncoder()
        encoder.outputFormat = .binary
        try? encoder.encode(files).write(to: fileURL, options: .atomic)
    }

    /// One entry per file, most recent first, with no more openings in all than the limit.
    static func tidied(_ files: [OpenedFile], limit: Int) -> [OpenedFile] {
        // A file renamed outside the app was listed as a new one until its old entry was followed
        // to the new place: both are the same file. The entry opened last has the better bookmark.
        var merged = Dictionary(grouping: files, by: \.path).values.map { same in
            var file = same.max { $0.lastOpened < $1.lastOpened }!
            file.openedTimes = same.flatMap(\.openedTimes).sorted()
            file.isStarred = same.contains(where: \.isStarred)
            file.isPinned = same.contains(where: \.isPinned)
            // Two memos are both kept, the later file's first: nothing else has what the person wrote.
            var known: Set<String> = [""]
            file.memo = same.sorted { $0.lastOpened > $1.lastOpened }.map(\.memo).filter { known.insert($0).inserted }.joined(separator: " / ")
            // The new entry has no page until the person goes to one, and must not lose the place.
            if file.lastPageIndex == nil,
               let read = same.filter({ $0.lastPageIndex != nil }).max(by: { $0.lastOpened < $1.lastOpened }) {
                (file.lastPageIndex, file.pageCount) = (read.lastPageIndex, read.pageCount)
                file.isOffContinueReading = read.isOffContinueReading
            }
            return file
        }
        // Everything older than the last opening that still fits goes, and files left without any.
        // A file with a star, a pin or a memo is to be found again: it keeps at least its last opening.
        let times = merged.flatMap(\.openedTimes).sorted(by: >)
        if times.count > limit {
            let oldestKept = times[limit - 1]
            for index in merged.indices {
                let isMarked = merged[index].isStarred || merged[index].isPinned || !merged[index].memo.isEmpty
                let last = isMarked ? merged[index].openedTimes.last : nil
                merged[index].openedTimes.removeAll { $0 < oldestKept && $0 != last }
            }
            merged.removeAll { $0.openedTimes.isEmpty }
        }
        return merged.sorted { $0.lastOpened > $1.lastOpened }
    }

    // MARK: - Bookmarks

    /// Shows no dialog and mounts no disk just to find out where a file is. iOS has no
    /// security-scoped bookmarks by that name: a plain bookmark carries the access there.
    #if os(macOS)
    private nonisolated static let resolving: URL.BookmarkResolutionOptions = [.withSecurityScope, .withoutUI, .withoutMounting]
    private nonisolated static let bookmarking: URL.BookmarkCreationOptions = .withSecurityScope
    #else
    private nonisolated static let resolving: URL.BookmarkResolutionOptions = [.withoutUI, .withoutMounting]
    private nonisolated static let bookmarking: URL.BookmarkCreationOptions = []
    #endif

    /// Also kept by a window of tabs on macOS, to open its files again after Quit.
    nonisolated static func bookmark(for url: URL) -> Data? {
        try? url.bookmarkData(options: bookmarking)
    }

    /// Told by the path: the app may not ask about files it has no access to yet. Other disks keep
    /// their Trash in `.Trashes`; on iOS, Files keeps what was deleted in Recently Deleted, which is
    /// a `.Trash` folder too.
    nonisolated static func isInTrash(_ url: URL) -> Bool {
        url.pathComponents.contains { $0 == ".Trash" || $0 == ".Trashes" }
    }

    /// Nil for any file that cannot be found. On iOS a file deleted from Recently Deleted as well
    /// fails with `NSFileProviderErrorDomain` -1005; it is missing like any other.
    nonisolated static func resolve(_ bookmark: Data) -> (url: URL, isStale: Bool)? {
        var isStale = false
        guard let url = try? URL(resolvingBookmarkData: bookmark, options: resolving, bookmarkDataIsStale: &isStale)
        else { return nil }
        return (url, isStale)
    }
}

extension EnvironmentValues {
    /// Whether the document came back with its window after Quit, rather than being opened by the
    /// person (`OpenHistory.fileReopened`).
    @Entry var isReopenedAfterQuit = false
}

/// The files open now, in any tab or window, which the Lounge marks.
@MainActor
@Observable
final class OpenDocuments {
    static let shared = OpenDocuments()

    #if os(macOS)
    /// The windows of tabs. Their tabs are asked and not the documents' views: after Quit a tab is back
    /// before its document is shown.
    var windowControllers: [TabbedWindowController] = []

    var paths: Set<String> {
        Set(windowControllers.flatMap(\.tabs.fileTabs).compactMap { $0.fileURL?.path })
    }
    #else
    /// The file of each window that shows one.
    private var files: [UUID: URL] = [:]

    var paths: Set<String> { Set(files.values.map(\.path)) }

    /// Notes the file a window shows; nil when it shows none any more.
    func setFile(_ url: URL?, ofWindow window: UUID) { files[window] = url }
    #endif
}

/// Keeps the history up to date with the document of one window.
struct OpenHistoryRecorder: ViewModifier {
    /// Nil for a new document that was not saved yet.
    let fileURL: URL?
    let model: ViewerModel
    /// The page the person went to, until it is noted.
    @State private var pageToNote: Int?
    /// Whether the person has been away from the beginning in this window.
    @State private var hasLeftBeginning = false
    #if os(iOS)
    /// Tells this window from the others in `OpenDocuments`.
    @State private var window = UUID()
    #endif
    @Environment(\.isReopenedAfterQuit) private var isReopenedAfterQuit

    func body(content: Content) -> some View {
        content
            .onAppear {
                #if os(iOS)
                OpenDocuments.shared.setFile(fileURL, ofWindow: window)
                #endif
                guard let fileURL else { return }
                if isReopenedAfterQuit {
                    OpenHistory.shared.fileReopened(fileURL)
                } else {
                    OpenHistory.shared.fileOpened(fileURL)
                }
            }
            .onDisappear {
                // The end can be scrolled into sight without another page becoming the current one.
                if pageToNote == nil, hasLeftBeginning, model.isAtEnd { pageToNote = model.pageCount - 1 }
                notePage()
                if let fileURL { OpenHistory.shared.fileClosed(fileURL) }
                #if os(iOS)
                OpenDocuments.shared.setFile(nil, ofWindow: window)
                #endif
            }
            .onChange(of: model.currentPageIndex) { _, index in pageToNote = index }
            // Scrolling passes many pages, and each note writes the history: only a page the person
            // stays at for a moment counts.
            .task(id: pageToNote) {
                do { try await Task.sleep(for: .seconds(1)) } catch { return }
                notePage()
            }
            .onChange(of: fileURL) { oldURL, url in
                #if os(iOS)
                OpenDocuments.shared.setFile(url, ofWindow: window)
                #endif
                if let url { OpenHistory.shared.fileChangedLocation(from: oldURL, to: url) }
            }
    }

    private func notePage() {
        guard let pageToNote, let fileURL else { return }
        self.pageToNote = nil
        let isAtBeginning = model.isAtBeginning
        // A document opens at its beginning: only looking at that must not lose the place.
        guard hasLeftBeginning || !isAtBeginning else { return }
        hasLeftBeginning = true
        let page = isAtBeginning ? 0 : model.isAtEnd ? model.pageCount - 1 : pageToNote
        OpenHistory.shared.filePageChanged(fileURL, to: page, of: model.pageCount)
    }
}
