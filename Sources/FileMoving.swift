import SwiftUI

/// Moves files of the history to another folder, puts them in the Trash or makes copies of them, from the
/// Lounge, and takes it back. Their entries go along, with the star, the pin, the memo, the page and the openings. One
/// in the Trash is listed as not found, as when it is put there in the Finder or the Files app.
///
/// Unlike a new name (`FileRenaming`) and a copy, neither of the first two needs access to the folder a file is in: the sandbox of
/// macOS lets go of a file the person opened, and takes it back at the same place (seen on macOS 26.6).
@MainActor
enum FileMoving {
    enum Failure: LocalizedError, Equatable {
        case nameTaken(String, folder: String)
        case isOpen(String)

        var errorDescription: String? {
            switch self {
            case let .nameTaken(name, folder): String(localized: "There is already a file named “\(name)” in the folder “\(folder)”.")
            case let .isOpen(name): String(localized: "“\(name)” is open. Close it first.")
            }
        }
    }

    /// Where a file was and where it is since.
    struct Move: Equatable {
        let file: OpenedFile
        let from: URL
        let to: URL

        var back: Move { Move(file: file, from: to, to: from) }
    }

    /// Where a file goes in another folder. Nil when it is in that folder already.
    nonisolated static func destination(of url: URL, in folder: URL) throws(Failure) -> URL? {
        guard url.deletingLastPathComponent().resolvingSymlinksInPath().path != folder.resolvingSymlinksInPath().path else { return nil }
        let destination = folder.appending(path: url.lastPathComponent, directoryHint: .notDirectory)
        try checkIsFree(destination)
        return destination
    }

    /// What the system did when it moved files itself, as on iOS. It tells where they are now, in an order of
    /// its own, so each is found by its bookmark, which follows it. The name decides only for one that the
    /// bookmark did not follow, as onto another disk.
    nonisolated static func moves(of files: [(file: OpenedFile, url: URL)], to urls: [URL]) -> [Move] {
        var remaining = urls
        func take(_ isIt: (URL) -> Bool) -> URL? { remaining.firstIndex(where: isIt).map { remaining.remove(at: $0) } }
        var places: [OpenedFile.ID: URL] = [:]
        for (file, _) in files {
            guard let path = OpenHistory.location(of: file)?.resolvingSymlinksInPath().path else { continue }
            places[file.id] = take { $0.resolvingSymlinksInPath().path == path }
        }
        for (file, url) in files where places[file.id] == nil {
            places[file.id] = take { $0.lastPathComponent == url.lastPathComponent }
        }
        return files.compactMap { file, url in
            places[file.id].flatMap { $0 == url ? nil : Move(file: file, from: url, to: $0) }
        }
    }

    private nonisolated static func checkIsFree(_ url: URL) throws(Failure) {
        guard FileManager.default.fileExists(atPath: url.path) else { return }
        throw .nameTaken(url.deletingPathExtension().lastPathComponent, folder: url.deletingLastPathComponent().lastPathComponent)
    }

    /// Moves a file to a place where there is none. One that is open stays open there.
    static func move(_ move: Move, in history: OpenHistory = .shared) async throws {
        try checkIsFree(move.to)
        try await move.from.withSecurityScopedAccess { try await FileRenaming.moveOnDisk(from: move.from, to: move.to) }
        history.fileRenamed(move.file, from: move.from, to: move.to)
    }

    /// Puts a file in the Trash, or on iOS in Recently Deleted, and returns where it is there. Not one that
    /// is open: its window would go on with a file the person has thrown away, or lose what was not saved.
    static func putInTrash(_ file: OpenedFile, at url: URL, in history: OpenHistory = .shared) async throws -> URL {
        let paths = Set(OpenDocuments.shared.paths.map { URL(filePath: $0).resolvingSymlinksInPath().path })
        guard !paths.contains(url.resolvingSymlinksInPath().path) else { throw Failure.isOpen(file.name) }
        return try await url.withSecurityScopedAccess {
            // Not on the main thread, as it waits for others that use the file.
            let trashedURL = try await Task.detached { try trashOnDisk(url) }.value
            await history.followMovedFiles()
            return trashedURL
        }
    }

    private nonisolated static func trashOnDisk(_ url: URL) throws -> URL {
        try NSFileCoordinator.outcome { refusal, finish in
            NSFileCoordinator().coordinate(writingItemAt: url, options: .forDeleting, error: refusal) { url in
                finish {
                    var trashedURL: NSURL?
                    try FileManager.default.trashItem(at: url, resultingItemURL: &trashedURL)
                    return trashedURL as URL? ?? url
                }
            }
        }
    }

    /// Makes a copy of a file beside it, named as the Finder does, and returns where it is. It needs access to
    /// the folder.
    static func duplicate(_ url: URL) async throws -> URL {
        try await url.withSecurityScopedAccess {
            // Not on the main thread, which an open document needs to save its changes first.
            try await Task.detached { try duplicateOnDisk(url) }.value
        }
    }

    private nonisolated static func duplicateOnDisk(_ url: URL) throws -> URL {
        // In turn with whoever else has it open, so that what was changed there is in the copy.
        try NSFileCoordinator.outcome { refusal, finish in
            NSFileCoordinator().coordinate(readingItemAt: url, error: refusal) { url in
                finish {
                    let copy = placeForCopy(of: url)
                    try FileManager.default.copyItem(at: url, to: copy)
                    return copy
                }
            }
        }
    }

    /// "Report copy", or "Report copy 2" and so on while there are such already.
    nonisolated static func placeForCopy(of url: URL) -> URL {
        let name = url.deletingPathExtension().lastPathComponent
        func place(_ copyName: String) -> URL {
            url.deletingLastPathComponent().appending(path: copyName, directoryHint: .notDirectory).appendingPathExtension(url.pathExtension)
        }
        var copy = place(String(localized: "\(name) copy")), number = 2
        while FileManager.default.fileExists(atPath: copy.path) {
            copy = place(String(localized: "\(name) copy \(number)"))
            number += 1
        }
        return copy
    }

    /// Takes a file out of the Trash to where it was.
    static func takeOutOfTrash(_ trashedURL: URL, to url: URL, in history: OpenHistory = .shared) async throws {
        try checkIsFree(url)
        try await trashedURL.withSecurityScopedAccess { try await FileRenaming.moveOnDisk(from: trashedURL, to: url) }
        await history.followMovedFiles()
    }
}

extension NSFileCoordinator {
    /// What came of work done in turn with others that use a file. `coordinate` calls the coordinator with
    /// the place for its refusal, and hands the work to `finish` when the turn has come. Throws the refusal,
    /// or the error of the work.
    static func outcome<Value>(_ coordinate: (_ refusal: NSErrorPointer, _ finish: (() throws -> Value) -> Void) -> Void) throws -> Value {
        var refusal: NSError?
        var result = Result<Value, any Error>.failure(CocoaError(.fileNoSuchFile))
        coordinate(&refusal) { work in result = Result(catching: work) }
        if let refusal { throw refusal }
        return try result.get()
    }
}

/// Something done to files on disk that can be taken back, and then done again.
@MainActor
final class FileChange {
    private let takeBack: @MainActor () async throws -> Void
    private let doAgain: @MainActor () async throws -> Void
    /// What is under way: each step waits for the one before, however fast the person goes.
    private var step: Task<Void, any Error>?

    init(takeBack: @escaping @MainActor () async throws -> Void, doAgain: @escaping @MainActor () async throws -> Void) {
        (self.takeBack, self.doAgain) = (takeBack, doAgain)
    }

    /// Files that were moved.
    convenience init(_ moves: [FileMoving.Move], in history: OpenHistory = .shared) {
        self.init {
            for move in moves.reversed() { try await FileMoving.move(move.back, in: history) }
        } doAgain: {
            for move in moves { try await FileMoving.move(move, in: history) }
        }
    }

    /// Files that were put in the Trash, each with where it was and where it is there.
    convenience init(trashed files: [FileMoving.Move], in history: OpenHistory = .shared) {
        var files = files
        self.init {
            for file in files.reversed() { try await FileMoving.takeOutOfTrash(file.to, to: file.from, in: history) }
        } doAgain: {
            for index in files.indices {
                let (file, url) = (files[index].file, files[index].from)
                // It can have another name there than the time before.
                files[index] = .init(file: file, from: url, to: try await FileMoving.putInTrash(file, at: url, in: history))
            }
        }
    }

    /// Copies that were made. They go to the Trash, as they may have been changed since.
    convenience init(copies: [URL], in history: OpenHistory = .shared) {
        let trashing = FileChange(trashed: copies.map { .init(file: OpenedFile(notInHistoryAt: $0), from: $0, to: $0) }, in: history)
        self.init(takeBack: trashing.doAgain, doAgain: trashing.takeBack)
    }

    /// Takes it back, or does it again.
    func run(takingBack: Bool) async throws {
        let before = step, next = takingBack ? takeBack : doAgain
        let step = Task {
            _ = await before?.result
            try await next()
        }
        self.step = step
        try await step.value
    }

    #if os(macOS)
    /// Has Undo take it back and Redo do it again. Either is done while the app goes on, and says so when it
    /// was not possible.
    func register(in undoManager: UndoManager, actionName: String, isDone: Bool = true) {
        // Undo managers do not keep their targets; the closure does.
        undoManager.registerUndo(withTarget: OpenHistory.shared) { _ in
            // The undo manager runs undos on the main thread, where the menu is chosen.
            MainActor.assumeIsolated {
                self.register(in: undoManager, actionName: actionName, isDone: !isDone)
                Task {
                    do { try await self.run(takingBack: isDone) } catch { NSApp.presentError(error) }
                }
            }
        }
        undoManager.setActionName(actionName)
    }
    #endif
}

/// Why files could not be moved or put in the Trash, for the person.
struct FileMovingFailure {
    let title: LocalizedStringResource
    /// Each reason on a line of its own.
    let reasons: [String]
}
