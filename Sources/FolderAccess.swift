import SwiftUI

/// The folders the person gave access to, so that files in them can be renamed (macOS) and the Lounge can
/// show the PDFs that are in them. It lasts after Quit.
///
/// The sandbox of either system opens a file to the app when the person chooses it, but not the folder
/// around it. The app's own folder on iOS needs no asking.
@MainActor
final class FolderAccess {
    static let shared = FolderAccess()

    /// The folders given in earlier launches are opened to the app when the first one is needed, and
    /// stay so until it quits: a document in one of them is read and saved there later.
    private lazy var bookmarks: [Data] = {
        let kept = UserDefaults.standard.array(forKey: Self.key) as? [Data] ?? []
        for bookmark in kept { _ = OpenHistory.resolve(bookmark)?.url.startAccessingSecurityScopedResource() }
        return kept
    }()
    private static let key = "foldersGivenAccessTo"

    /// Whether the app can see what is in a folder now, without asking.
    func canRead(_ folder: URL) -> Bool {
        // Has those of earlier launches opened to the app.
        _ = bookmarks
        return FileManager.default.isReadableFile(atPath: folder.path)
    }

    /// Keeps a folder that the person chose when asked for `folder`, or one around it.
    func keep(_ given: URL, for folder: URL) throws(FileRenaming.Failure) {
        // Not given back, as with those of earlier launches.
        _ = (bookmarks, given.startAccessingSecurityScopedResource())
        // Another folder may have been chosen.
        guard canRead(folder), Self.contains(given, folder) else { throw .folderNotAllowed(OpenedFolder(path: folder.path).name) }
        guard let bookmark = OpenHistory.bookmark(for: given) else { return }
        bookmarks.append(bookmark)
        UserDefaults.standard.set(bookmarks, forKey: Self.key)
    }

    /// Whether a folder is the other one or around it.
    nonisolated static func contains(_ outer: URL, _ folder: URL) -> Bool {
        var relationship = FileManager.URLRelationship.other
        try? FileManager.default.getRelationship(&relationship, ofDirectoryAt: outer, toItemAt: folder)
        return relationship != .other
    }

    /// Whether the app can change what is in a folder now, without asking.
    func canChange(_ folder: URL) -> Bool { canRead(folder) && FileManager.default.isWritableFile(atPath: folder.path) }

    #if os(macOS)
    /// Whether the app can change what is in a folder, as to rename a file there, after asking the person for it
    /// if need be. `message` tells what for, with the folder's name. False when they cancel.
    func isGiven(to folder: URL, message: (_ folderName: String) -> String) throws -> Bool {
        if canChange(folder) { return true }
        let folderName = OpenedFolder(path: folder.path).name
        guard try ask(for: folder, message: message(folderName)) else { return false }
        // The disk may be one that cannot be written to.
        guard FileManager.default.isWritableFile(atPath: folder.path) else { throw FileRenaming.Failure.folderNotAllowed(folderName) }
        return true
    }

    /// Asks the person for a folder. False when they cancel.
    func ask(for folder: URL, message: String) throws(FileRenaming.Failure) -> Bool {
        let panel = NSOpenPanel()
        (panel.canChooseFiles, panel.canChooseDirectories) = (false, true)
        panel.directoryURL = folder
        panel.message = message
        panel.prompt = String(localized: "Give Access")
        guard panel.runModal() == .OK, let given = panel.url else { return false }
        try keep(given, for: folder)
        return true
    }
    #endif

    /// What is right in a folder.
    struct Contents: Equatable {
        /// The PDFs that are not in the history.
        var otherPDFs: [OpenedFile] = []
        var folders: [OpenedFolder] = []
        /// How many files and folders of any kind were looked at for it.
        var entryCount = 0
    }

    /// The PDFs in a folder that are not at the places given, and the folders in it. Nil when there are PDFs but
    /// the app has no access to them: in iCloud Drive macOS tells the names in a folder that was not given.
    nonisolated static func contents(of folder: OpenedFolder, besides paths: Set<String>) -> Contents? {
        let read = pdfsAndFolders(in: folder.url)
        // Put together from the folder's own path: a folder read through a link (/private/var) tells others.
        let others = read.pdfs
            .map { OpenedFile(notInHistoryAt: folder.url.appending(path: $0.lastPathComponent, directoryHint: .notDirectory)) }
            .filter { !paths.contains($0.path) }
        let readable = others.filter { FileManager.default.isReadableFile(atPath: $0.path) }
        if readable.isEmpty && !others.isEmpty { return nil }
        let folders = read.folders.map { OpenedFolder(path: folder.url.appending(path: $0.lastPathComponent).path) }
        return Contents(otherPDFs: readable, folders: folders, entryCount: read.entryCount)
    }

    /// What is in folders and in all those inside them, the nearest first. Once so many files and folders were
    /// looked at, no more folders inside are, and `isComplete` is false. Those given always are looked into.
    nonisolated static func contentsOfAll(_ folders: [OpenedFolder], besides paths: Set<String>, entryLimit: Int) -> (contents: [Contents], isComplete: Bool) {
        // One may be inside another.
        var toRead = folders, known = Set(folders), contents: [Contents] = []
        var entryCount = 0, index = 0
        while index < toRead.count, !Task.isCancelled, index < folders.count || entryCount < entryLimit {
            if let read = Self.contents(of: toRead[index], besides: paths) {
                contents.append(read)
                entryCount += read.entryCount
                toRead += read.folders.filter { known.insert($0).inserted }
            }
            index += 1
        }
        return (contents, index == toRead.count)
    }

    /// Those of the files that have every word in their name or in that of their folder, at least one in
    /// their own, and none of the words to leave out. A folder's name alone would find all that is in it.
    nonisolated static func find(_ words: SearchedWords, in files: [OpenedFile], folderNames: [String: String]) -> [OpenedFile] {
        files.filter { file in
            let name = file.name, folder = file.folder
            // Only the folders of the history can have a name of the system's own.
            let folderName = folderNames[folder.path] ?? folder.url.lastPathComponent
            func isMentioned(_ word: String) -> Bool { name.localizedStandardContains(word) || folderName.localizedStandardContains(word) }
            return words.all.contains(where: name.localizedStandardContains) && words.all.allSatisfy(isMentioned)
                && !words.toLeaveOut.contains(where: isMentioned)
        }
    }

    /// The PDFs and the folders right in a folder, each by their names as the Finder and the Files app sort them.
    /// None when it cannot be read. An app or another package is a file to the person, and no folder.
    nonisolated static func pdfsAndFolders(in folder: URL) -> (pdfs: [URL], folders: [URL], entryCount: Int) {
        let keys: [URLResourceKey] = [.contentTypeKey, .isDirectoryKey, .isPackageKey]
        let contents = (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: keys, options: .skipsHiddenFiles)) ?? []
        var pdfs: [URL] = [], folders: [URL] = []
        for url in contents {
            guard let values = try? url.resourceValues(forKeys: Set(keys)) else { continue }
            if values.isDirectory == true {
                if values.isPackage != true { folders.append(url) }
            } else if values.contentType?.conforms(to: .pdf) == true {
                pdfs.append(url)
            }
        }
        func sorted(_ urls: [URL]) -> [URL] {
            urls.sorted { $0.lastPathComponent.localizedStandardCompare($1.lastPathComponent) == .orderedAscending }
        }
        return (sorted(pdfs), sorted(folders), contents.count)
    }
}
