import SwiftUI

/// Renames a file of the history on disk, from the Lounge. Its entry goes along, with the star, the pin,
/// the page and the openings, and a document that is open stays open under the new name.
///
/// On macOS the sandbox lets the app write a file the person opened, but not rename it: that changes the
/// folder (seen on macOS 26.6 with every way there is, `NSDocument.move(to:)` included). So the person is
/// asked for each folder once (`FolderAccess`). On iOS the system's document browser renames it.
@MainActor
enum FileRenaming {
    enum Failure: LocalizedError, Equatable {
        case nameNotAllowed
        case nameTaken(String)
        case folderNotAllowed(String)

        var errorDescription: String? {
            switch self {
            case .nameNotAllowed: String(localized: "A name cannot be empty, begin with a period, or contain “/” or “:”.")
            case let .nameTaken(name): String(localized: "There is already a file named “\(name)” in this folder.")
            case let .folderNotAllowed(name): String(localized: "Karuwaza PDF was not given access to the folder “\(name)”.")
            }
        }
    }

    /// Where a file goes when it is given a name typed by the person, who sees names without their
    /// extension but may type it. Nil when that is the name it has.
    nonisolated static func destination(of url: URL, named typedName: String) throws(Failure) -> URL? {
        var name = typedName.trimmingCharacters(in: .whitespacesAndNewlines)
        let ending = url.pathExtension.isEmpty ? "" : "." + url.pathExtension
        if !ending.isEmpty, name.lowercased().hasSuffix(ending.lowercased()) { name.removeLast(ending.count) }
        guard !name.isEmpty, !name.hasPrefix("."), !name.contains(where: { "/:".contains($0) }) else { throw .nameNotAllowed }
        let destination = url.deletingLastPathComponent().appending(path: name + ending, directoryHint: .notDirectory)
        guard destination.lastPathComponent != url.lastPathComponent else { return nil }
        // Where upper and lower case are alike, a file is itself in the way of a change of case only.
        if FileManager.default.fileExists(atPath: destination.path), !isSameFile(destination, url) { throw .nameTaken(name) }
        return destination
    }

    private nonisolated static func isSameFile(_ one: URL, _ other: URL) -> Bool {
        func identifier(_ url: URL) -> (any NSObjectProtocol)? {
            try? url.resourceValues(forKeys: [.fileResourceIdentifierKey]).fileResourceIdentifier
        }
        guard let first = identifier(one), let second = identifier(other) else { return false }
        return first.isEqual(second)
    }

    /// Renames the file at `url`. Returns where it is then; nil when it has that name already, or the
    /// person did not want to give access to its folder.
    static func rename(_ file: OpenedFile, at url: URL, to name: String, in history: OpenHistory = .shared) async throws -> URL? {
        try await url.withSecurityScopedAccess { () async throws -> URL? in
            guard let destination = try destination(of: url, named: name) else { return nil }
            #if os(macOS)
            guard try FolderAccess.shared.isGiven(to: url.deletingLastPathComponent(), message: { folderName in
                String(localized: "To rename “\(file.name)”, Karuwaza PDF needs access to the folder “\(folderName)”. You are asked only once for each folder.")
            }) else { return nil }
            try await moveOnDisk(from: url, to: destination)
            let newURL = destination
            #else
            let newURL = try await renameInBrowser(url, to: destination.deletingPathExtension().lastPathComponent)
            #endif
            history.fileRenamed(file, from: url, to: newURL)
            return newURL
        }
    }

    #if os(iOS)
    /// Has the system's document browser rename a file. It adds the extension itself, and tells a document that
    /// is open. For about a second after it renamed a file it does not find it at its new place, and says that
    /// it could not be opened (seen on iOS 26.2), as when the person takes a new name back at once. So a file
    /// that is there is tried again for a while before the person is told.
    private static func renameInBrowser(_ url: URL, to name: String) async throws -> URL {
        let lastTry = ContinuousClock.now + .seconds(3)
        while true {
            do {
                let browser = UIDocumentBrowserViewController(forOpening: PDFFileDocument.readableContentTypes)
                return try await browser.renameDocument(at: url, proposedName: name)
            } catch CocoaError.fileReadUnknown where ContinuousClock.now < lastTry && FileManager.default.fileExists(atPath: url.path) {
                try await Task.sleep(for: .milliseconds(200))
            }
        }
    }
    #endif

    /// Moves a file, also one that is open here.
    static func moveOnDisk(from url: URL, to destination: URL) async throws {
        #if os(macOS)
        if let document = NSDocumentController.shared.document(for: url) {
            // It has to know, or it would save to the old place.
            try await document.move(to: destination)
            return
        }
        #endif
        // Not on the main thread, as it waits for others that use the file, such as iCloud Drive.
        try await Task.detached { try move(url, to: destination) }.value
    }

    /// Moves a file so that other apps that have it open are told.
    private nonisolated static func move(_ url: URL, to destination: URL) throws {
        let coordinator = NSFileCoordinator()
        try NSFileCoordinator.outcome { refusal, finish in
            coordinator.coordinate(writingItemAt: url, options: .forMoving, writingItemAt: destination, options: [], error: refusal) { old, new in
                finish {
                    coordinator.item(at: old, willMoveTo: new)
                    try FileManager.default.moveItem(at: old, to: new)
                    coordinator.item(at: old, didMoveTo: new)
                }
            }
        }
    }
}

/// Asks for a file's new name, and says why it could not be given.
struct FileRenamingAlerts: ViewModifier {
    /// The file whose name is asked for; nil while nothing is.
    @Binding var file: OpenedFile?
    @Binding var newName: String
    @Binding var failure: String?
    let rename: (OpenedFile, String) -> Void

    func body(content: Content) -> some View {
        content
            #if os(iOS)
            .selectsWholeName(whileRenaming: file != nil)
            #endif
            .alert("Rename File", isPresented: Binding(presenting: $file), presenting: file) { file in
                TextField("Name", text: $newName)
                Button("Cancel", role: .cancel) {}
                Button("Rename") { rename(file, newName) }
            }
            .alert("The File Could Not Be Renamed", isPresented: Binding(presenting: $failure), presenting: failure) { _ in
                Button("OK") {}
            } message: { Text(verbatim: $0) }
    }
}
