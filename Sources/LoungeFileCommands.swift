import SwiftUI

// What the Lounge does with files that a row, a shelf or the selection asks for, and how it is taken back.

extension LoungeView {
    /// What the menus do with files that takes the whole Lounge.
    var commands: LoungeFileCommands { commands(remove: remove, stopKeeping: stopKeeping) }

    /// The same with other ways to remove files from the history, and folders.
    func commands(remove: @escaping ([OpenedFile]) -> Void, stopKeeping: @escaping (Set<OpenedFolder>) -> Void) -> LoungeFileCommands {
        var commands = LoungeFileCommands(
            preview: preview, showInfo: { fileToTellOf = $0 }, share: share, remove: remove, stopKeeping: stopKeeping,
            takeOffContinueReading: takeOffContinueReading, chooseAgain: chooseAgain, rename: startRenaming, move: move,
            duplicate: duplicate, combine: combine, putInTrash: putInTrash,
            writeMemo: startWritingMemo, removeMemo: removeMemo)
        #if os(macOS)
        commands.openAll = openAll
        commands.openAllInNewWindow = openAllInNewWindow
        #endif
        return commands
    }

    /// Combines files into one PDF in Organize & Combine Pages, in the order they have in the Lounge.
    private func combine(_ files: [OpenedFile]) {
        #if os(macOS)
        OrganizePagesWindow.show(for: files)
        #else
        filesToCombine = FilesToCombine(files: files)
        #endif
    }

    /// Where the files are now. When none is there, the person is told so.
    func locations(of files: [OpenedFile]) -> [URL] { found(files).map(\.url) }

    /// The files that are there, each with where it is now. When none is, the person is told so.
    private func found(_ files: [OpenedFile]) -> [(file: OpenedFile, url: URL)] {
        let found = files.compactMap { file in OpenHistory.location(of: file).map { (file: file, url: $0) } }
        if found.isEmpty {
            notFoundFile = files.first
            Task { await history.followMovedFiles() }
        }
        return found
    }

    /// Does the work for one file after the other. One it fails for does not stop the rest: the reason
    /// is kept for the person. What the work returns is kept too, but for a file it had nothing to do for.
    private func inTurn<Done>(_ found: [(file: OpenedFile, url: URL)],
                              _ work: (OpenedFile, URL) async throws -> Done?) async -> (done: [Done], reasons: [String]) {
        var done: [Done] = [], reasons: [String] = []
        for (file, url) in found {
            do {
                if let result = try await work(file, url) { done.append(result) }
            } catch {
                reasons.append(error.localizedDescription)
            }
        }
        return (done, reasons)
    }

    /// Shows files in Quick Look without opening them, as the space bar does in the Finder.
    func preview(_ files: [OpenedFile]) {
        noteSearch()
        endPreview()
        previewedURLs = locations(of: files)
        // Kept until the preview goes away.
        accessedURLs = previewedURLs.filter { $0.startAccessingSecurityScopedResource() }
        previewedURL = previewedURLs.first
    }

    func endPreview() {
        accessedURLs.forEach { $0.stopAccessingSecurityScopedResource() }
        (previewedURLs, accessedURLs) = ([], [])
    }

    /// Hands files to AirDrop, a mail or another app without opening them, with the system's own
    /// choice of where to.
    func share(_ files: [OpenedFile]) {
        let urls = locations(of: files)
        guard !urls.isEmpty else { return }
        #if os(macOS)
        LoungeSharing.shared.share(urls)
        #else
        sharedFiles = SharedFiles(urls: urls)
        #endif
    }

    /// Removes files from the history so that they can be put back: on macOS with Undo, as any
    /// change there; on iOS, where Undo is hard to find, with a button that shows for a while.
    func remove(_ files: [OpenedFile]) {
        // Nothing is left to remove when all were found again while the question was open.
        let files = files.filter(\.isInHistory)
        guard !files.isEmpty else { return }
        #if os(macOS)
        history.remove(files, undoManager: undoManager)
        #else
        let removal = history.remove(files)
        withAnimation {
            lastChange = LoungeChange(words: "Removed \(removal.files.count) Files from the History") { history.putBack(removal) }
        }
        #endif
    }

    /// Keeps nothing of the files in these folders any more, with the same ways to take it back, and later the
    /// list's options.
    func stopKeeping(_ folders: Set<OpenedFolder>) {
        #if os(macOS)
        history.stopKeeping(folders, undoManager: undoManager)
        RecentDocuments.shared.removeNotKept()
        #else
        let removal = history.stopKeeping(folders)
        withAnimation {
            lastChange = LoungeChange(words: folders.count == 1 ? "“\(folders.first?.name ?? "")” Is Not Kept in the History"
                                      : "\(folders.count) Folders Are Not Kept in the History") {
                history.keepAgain(folders)
                history.putBack(removal)
            }
        }
        #endif
    }

    /// Takes files off the shelf "Continue Reading", with the same ways to put them back.
    func takeOffContinueReading(_ files: [OpenedFile]) {
        let ids = Set(files.map(\.id))
        #if os(macOS)
        history.takeOffContinueReading(ids, undoManager: undoManager)
        #else
        withAnimation {
            history.setOffContinueReading(true, ids)
            lastChange = LoungeChange(words: "Removed \(ids.count) Files from Continue Reading") {
                history.setOffContinueReading(false, ids)
            }
        }
        #endif
    }

    /// Lets the person show where a file is that was not found.
    func chooseAgain(_ file: OpenedFile) {
        fileToChooseAgain = file
        #if os(iOS)
        folderToAskFor = nil
        #endif
        isChoosingFile = true
    }

    /// Asks for a file's new name, beginning with the one it has.
    func startRenaming(_ file: OpenedFile) {
        newName = file.name
        fileToRename = file
    }

    /// Renames a file on disk so that it can be given its old name back: on macOS with Undo, on iOS with a
    /// button that shows for a while, unless that is what is being done.
    func rename(_ file: OpenedFile, to name: String, canBeTakenBack: Bool = true) {
        guard let url = locations(of: [file]).first else { return }
        Task {
            do {
                let newURL = try await FileRenaming.rename(file, at: url, to: name)
                #if os(macOS)
                if let newURL, !file.isInHistory {
                    FileChange([.init(file: file, from: url, to: newURL)]).register(in: undoManager, actionName: String(localized: "Rename File"))
                } else if let newURL {
                    history.registerRenaming(of: file.id, backTo: url.deletingPathExtension().lastPathComponent,
                                             from: newURL.deletingPathExtension().lastPathComponent, undoManager: undoManager)
                }
                #else
                guard let newURL, canBeTakenBack else { return }
                let (oldName, newName) = (url.deletingPathExtension().lastPathComponent, newURL.deletingPathExtension().lastPathComponent)
                withAnimation {
                    lastChange = LoungeChange(words: "Renamed to “\(newName)”") {
                        // As the history has it now, with the way to its new place.
                        let renamed = history.files.first { $0.path == newURL.path } ?? OpenedFile(notInHistoryAt: newURL)
                        rename(renamed, to: oldName, canBeTakenBack: false)
                    }
                }
                #endif
            } catch {
                renamingFailure = error.localizedDescription
            }
        }
    }

    /// Moves files to a folder the person chooses. What was moved can be taken back in the ways of a new name.
    func move(_ files: [OpenedFile]) {
        let found = found(files)
        guard let first = found.first else { return }
        #if os(macOS)
        let panel = NSOpenPanel()
        (panel.canChooseFiles, panel.canChooseDirectories, panel.canCreateDirectories) = (false, true, true)
        panel.directoryURL = first.url.deletingLastPathComponent()
        panel.message = found.count > 1 ? String(localized: "Choose the folder to move \(found.count) files to.")
            : String(localized: "Choose the folder to move “\(first.file.name)” to.")
        panel.prompt = String(localized: "Move")
        guard panel.runModal() == .OK, let folder = panel.url else { return }
        move(found, to: folder)
        #else
        // Kept until the folder is chosen: the system moves the files itself.
        filesToMove = found
        accessedURLs = found.map(\.url).filter { $0.startAccessingSecurityScopedResource() }
        isChoosingFolder = true
        #endif
    }

    /// Moves files that were dropped on a folder of the Lounge, which the app may first need access to.
    func moveDropped(_ files: [OpenedFile], to folder: OpenedFolder) {
        #if os(iOS)
        let files = files.filter { $0.folder != folder }
        guard !files.isEmpty else { return }
        #endif
        let found = found(files)
        guard let first = found.first else { return }
        #if os(macOS)
        do {
            guard try FolderAccess.shared.isGiven(to: folder.url, message: { folderName in
                String(localized: "To move “\(first.file.name)”, Karuwaza PDF needs access to the folder “\(folderName)”. You are asked only once for each folder.")
            }) else { return }
            move(found, to: folder.url)
        } catch {
            movingFailure = FileMovingFailure(title: "\(found.count) Files Could Not Be Moved", reasons: [error.localizedDescription])
        }
        #else
        // A file is taken out of its folder too, and iOS is not known to allow that with the file alone, as macOS does.
        for (file, needed) in [(first.file, folder)] + found.map({ ($0.file, OpenedFolder(path: $0.url.deletingLastPathComponent().path)) })
        where !FolderAccess.shared.canChange(needed.url) {
            folderNeeded = NeededFolder(title: "Move", words: "To move “\(file.name)”, Karuwaza PDF needs access to the folder “\(needed.name)”. You are asked only once for each folder.",
                                        folder: needed) { moveDropped(files, to: folder) }
            return
        }
        move(found, to: folder.url)
        #endif
    }

    /// Moves files to a folder that the app has access to.
    private func move(_ found: [(file: OpenedFile, url: URL)], to folder: URL) {
        Task {
            let (moves, reasons) = await inTurn(found) { file, url -> FileMoving.Move? in
                guard let destination = try FileMoving.destination(of: url, in: folder) else { return nil }
                let move = FileMoving.Move(file: file, from: url, to: destination)
                try await FileMoving.move(move)
                return move
            }
            if !moves.isEmpty {
                #if os(macOS)
                FileChange(moves).register(in: undoManager, actionName: String(localized: "Move Files"))
                #else
                showMoved(moves)
                #endif
            }
            if !reasons.isEmpty { movingFailure = FileMovingFailure(title: "\(reasons.count) Files Could Not Be Moved", reasons: reasons) }
        }
    }

    /// Makes a copy of each file in the folder it is in, and shows the copies there. The app needs access to the
    /// folder for that: the one a file came with is for the file alone.
    func duplicate(_ files: [OpenedFile]) {
        let found = found(files)
        guard !found.isEmpty else { return }
        for (file, url) in found {
            let folder = url.deletingLastPathComponent()
            #if os(macOS)
            do {
                guard try FolderAccess.shared.isGiven(to: folder, message: { folderName in
                    String(localized: "To duplicate “\(file.name)”, Karuwaza PDF needs access to the folder “\(folderName)”. You are asked only once for each folder.")
                }) else { return }
            } catch {
                duplicatingFailed([error.localizedDescription])
                return
            }
            #else
            guard FolderAccess.shared.canChange(folder) else {
                let needed = OpenedFolder(path: folder.path)
                folderNeeded = NeededFolder(title: "Duplicate", words: "To duplicate “\(file.name)”, Karuwaza PDF needs access to the folder “\(needed.name)”. You are asked only once for each folder.",
                                            folder: needed) { duplicate(files) }
                return
            }
            #endif
        }
        Task {
            let (copies, reasons) = await inTurn(found) { file, url in
                (url: try await FileMoving.duplicate(url), folder: file.folder)
            }
            if let folder = copies.first?.folder {
                let change = FileChange(copies: copies.map(\.url))
                #if os(macOS)
                change.register(in: undoManager, actionName: String(localized: "Duplicate"))
                #else
                show(change, words: "Duplicated \(copies.count) Files", failureTitle: "The Copies Could Not Be Deleted")
                #endif
                await showCopies(copies.filter { $0.folder == folder }.map(\.url), in: folder)
            }
            if !reasons.isEmpty { duplicatingFailed(reasons) }
        }
    }

    private func duplicatingFailed(_ reasons: [String]) {
        movingFailure = FileMovingFailure(title: "\(reasons.count) Files Could Not Be Duplicated", reasons: reasons)
    }

    #if os(iOS)
    /// A folder that something needs access to first, and why, for the person.
    struct NeededFolder: Sendable {
        let title: LocalizedStringResource
        let words: LocalizedStringResource
        let folder: OpenedFolder
        /// Begins anew once the folder was given, and asks for the next one then.
        let goOn: @MainActor @Sendable () -> Void
    }

    func endMoving() {
        accessedURLs.forEach { $0.stopAccessingSecurityScopedResource() }
        (filesToMove, accessedURLs) = ([], [])
    }

    /// The system moved the files being moved, or could not.
    func filesMoved(_ result: Result<[URL], any Error>) {
        defer { endMoving() }
        switch result {
        case let .success(urls):
            let moves = FileMoving.moves(of: filesToMove, to: urls)
            guard !moves.isEmpty else { return }
            moves.forEach { OpenHistory.shared.fileRenamed($0.file, from: $0.from, to: $0.to) }
            showMoved(moves)
        case let .failure(error):
            movingFailure = FileMovingFailure(title: "\(filesToMove.count) Files Could Not Be Moved", reasons: [error.localizedDescription])
        }
    }

    private func showMoved(_ moves: [FileMoving.Move]) {
        show(FileChange(moves), words: "Moved \(moves.count) Files", failureTitle: "The Files Could Not Be Put Back")
    }

    /// Says what was done to files on disk, with a button that takes it back.
    func show(_ change: FileChange, words: LocalizedStringResource, failureTitle: LocalizedStringResource) {
        withAnimation {
            lastChange = LoungeChange(words: words) {
                Task {
                    do { try await change.run(takingBack: true) } catch {
                        movingFailure = FileMovingFailure(title: failureTitle, reasons: [error.localizedDescription])
                    }
                }
            }
        }
    }
    #endif

    /// Puts files in the Trash, without asking: they can be taken back out, as in the Finder.
    func putInTrash(_ files: [OpenedFile]) {
        let found = found(files)
        guard !found.isEmpty else { return }
        Task {
            let (trashed, reasons) = await inTurn(found) { file, url in
                FileMoving.Move(file: file, from: url, to: try await FileMoving.putInTrash(file, at: url))
            }
            if !trashed.isEmpty {
                #if os(macOS)
                FileChange(trashed: trashed).register(in: undoManager, actionName: String(localized: "Move to Trash"))
                #else
                show(FileChange(trashed: trashed), words: "Deleted \(trashed.count) Files", failureTitle: "The Files Could Not Be Put Back")
                #endif
            }
            guard !reasons.isEmpty else { return }
            #if os(macOS)
            movingFailure = FileMovingFailure(title: "\(reasons.count) Files Could Not Be Moved to Trash", reasons: reasons)
            #else
            movingFailure = FileMovingFailure(title: "\(reasons.count) Files Could Not Be Deleted", reasons: reasons)
            #endif
        }
    }

    /// Asks for a file's memo, beginning with the one it has.
    func startWritingMemo(_ file: OpenedFile) {
        newMemo = file.memo
        fileToWriteMemoOf = file
    }

    /// Writes a file's memo. Undo brings back the one before; on iOS, one that was removed can be put back.
    func writeMemo(_ memo: String, of file: OpenedFile) {
        #if os(macOS)
        history.setMemo(memo, of: file.id, undoManager: undoManager)
        #else
        history.setMemo(memo, of: file.id)
        guard !file.memo.isEmpty, history.files.first(where: { $0.id == file.id })?.memo == "" else { return }
        withAnimation {
            lastChange = LoungeChange(words: "Removed the Memo") { history.setMemo(file.memo, of: file.id) }
        }
        #endif
    }

    func removeMemo(_ file: OpenedFile) { writeMemo("", of: file) }

    /// Asks whether to remove every file not found from the history. They are looked for once more
    /// first, as a disk may be back since the last time; if all are found, there is nothing to ask.
    func askToRemoveFilesNotFound() {
        Task {
            await history.followMovedFiles()
            let missing = history.files.filter { history.missingFiles.contains($0.id) }
            filesToRemove = missing.isEmpty ? nil : missing
        }
    }
}

#if os(iOS)
/// Something just done to files in the Lounge, and the way to take it back.
struct LoungeChange: Identifiable {
    let id = UUID()
    let words: LocalizedStringResource
    let takeBack: () -> Void
}

/// Says what was just done, with a button that takes it back. It goes away by itself after a while.
struct LoungeChangeNotice: View {
    let change: LoungeChange
    let takeBack: () -> Void
    let dismiss: () -> Void

    var body: some View {
        // Larger text may not have room for both on one line.
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 16) {
                words.fixedSize()
                Spacer(minLength: 0)
                button
            }
            VStack(alignment: .leading, spacing: 8) {
                words
                button
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding()
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 16))
        .overlay { RoundedRectangle(cornerRadius: 16).strokeBorder(.separator) }
        .padding(.horizontal)
        .padding(.bottom, 8)
        .transition(.move(edge: .bottom).combined(with: .opacity))
        // Starts anew when something else is done while it is there.
        .task(id: change.id) {
            // The notice comes up away from where VoiceOver is.
            AccessibilityNotification.Announcement(String(localized: change.words)).post()
            // Finding the button takes longer without seeing or touching it.
            guard !UIAccessibility.isVoiceOverRunning, !UIAccessibility.isSwitchControlRunning else { return }
            do { try await Task.sleep(for: .seconds(10)) } catch { return }
            dismiss()
        }
    }

    private var words: some View { Text(change.words) }

    private var button: some View { Button("Put Back", action: takeBack).bold() }
}
#endif
