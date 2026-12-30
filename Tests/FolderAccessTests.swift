import XCTest
@testable import KaruwazaPDF

/// The PDFs of a folder that the Lounge shows beside those opened from it, and the list by file size.
@MainActor
final class FolderAccessTests: XCTestCase {
    private var folder = URL.temporaryDirectory

    override func setUp() async throws {
        folder = URL.temporaryDirectory.resolvingSymlinksInPath().appending(path: UUID().uuidString, directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    }

    override func tearDown() async throws {
        try FileManager.default.removeItem(at: folder)
    }

    private func makeFile(_ name: String, sizeBytes: Int = 1) throws -> URL {
        let url = folder.appending(path: name)
        try Data(count: sizeBytes).write(to: url)
        return url
    }

    private func makeFolder(_ name: String) throws {
        try FileManager.default.createDirectory(at: folder.appending(path: name, directoryHint: .isDirectory), withIntermediateDirectories: true)
    }

    func testPDFsInAFolder() throws {
        // Chapter 10 comes after Chapter 2, as in the Finder.
        for name in ["Chapter 10.pdf", "Chapter 2.PDF", "Notes.txt", ".hidden.pdf"] { _ = try makeFile(name) }
        // A folder is none, whatever its name, and what is inside it is not looked into.
        let inside = folder.appending(path: "Papers.pdf", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: inside, withIntermediateDirectories: true)
        _ = try makeFile("Papers.pdf/Inside.pdf")
        XCTAssertEqual(FolderAccess.pdfsAndFolders(in: folder).pdfs.map(\.lastPathComponent), ["Chapter 2.PDF", "Chapter 10.pdf"])
    }

    func testPDFsInAFolderThatIsNotThere() {
        let gone = FolderAccess.pdfsAndFolders(in: folder.appending(path: "Gone"))
        XCTAssertEqual(gone.pdfs + gone.folders, [])
    }

    func testOtherPDFsAreThoseNotInTheHistory() throws {
        let opened = try makeFile("Opened.pdf")
        for name in ["Second.pdf", "First.pdf"] { _ = try makeFile(name) }
        let openedFolder = OpenedFolder(path: folder.path)
        let others = try XCTUnwrap(FolderAccess.contents(of: openedFolder, besides: [opened.path])).otherPDFs
        XCTAssertEqual(others.map(\.name), ["First", "Second"])
        XCTAssertEqual(others.map(\.folder), [openedFolder, openedFolder])
        XCTAssertFalse(others.contains(where: \.isInHistory))
        // One selected stays so when the folder is read again.
        XCTAssertEqual(FolderAccess.contents(of: openedFolder, besides: [opened.path])?.otherPDFs, others)
        XCTAssertNotEqual(others[0].id, others[1].id)
        XCTAssertEqual(FolderAccess.contents(of: OpenedFolder(path: folder.path + "/Gone"), besides: []), .init())
    }

    func testFoldersInAFolder() throws {
        for name in ["Part 10", "Part 2", ".hidden", "Tool.app"] { try makeFolder(name) }
        _ = try makeFile("Notes.txt")
        let contents = FolderAccess.contents(of: OpenedFolder(path: folder.path), besides: [])
        // An app is no folder to the person.
        XCTAssertEqual(contents?.folders.map(\.path), [folder.path + "/Part 2", folder.path + "/Part 10"])
    }

    func testPDFsInFoldersInside() throws {
        for name in ["A/Deep", "B"] { try makeFolder(name) }
        for name in ["Top.pdf", "A/One.pdf", "A/Deep/Two.pdf", "B/Three.pdf"] { _ = try makeFile(name) }
        // A link back to the folder around it must not send the search round and round.
        try FileManager.default.createSymbolicLink(at: folder.appending(path: "B/Back"), withDestinationURL: folder)
        let top = OpenedFolder(path: folder.path), a = OpenedFolder(path: folder.path + "/A")
        func read(_ folders: [OpenedFolder], entryLimit: Int) -> (names: [String], isComplete: Bool) {
            let read = FolderAccess.contentsOfAll(folders, besides: [folder.path + "/B/Three.pdf"], entryLimit: entryLimit)
            return (read.contents.flatMap(\.otherPDFs).map(\.name), read.isComplete)
        }
        // The nearest first, and each once though A was given as well.
        XCTAssertEqual(read([top], entryLimit: 100).names, ["Top", "One", "Two"])
        XCTAssertEqual(read([top, a], entryLimit: 100).names, ["Top", "One", "Two"])
        XCTAssertTrue(read([top], entryLimit: 100).isComplete)
        // Those given are read whatever the limit.
        XCTAssertEqual(read([top, a], entryLimit: 0).names, ["Top", "One"])
        XCTAssertFalse(read([top, a], entryLimit: 0).isComplete)
    }

    func testFolderContainsWhatIsInsideIt() {
        let work = OpenedFolder(path: "/Work")
        XCTAssertTrue(work.contains("/Work/2026/Plan.pdf"))
        XCTAssertFalse(work.contains("/Work 2/Plan.pdf"))
        XCTAssertFalse(work.contains("/Work"))
    }

    /// iCloud Drive tells the names in a folder that the app has no access to.
    func testOtherPDFsThatCannotBeOpened() throws {
        let opened = try makeFile("Opened.pdf"), closed = try makeFile("Closed.pdf")
        try FileManager.default.setAttributes([.posixPermissions: 0], ofItemAtPath: closed.path)
        let openedFolder = OpenedFolder(path: folder.path)
        XCTAssertNil(FolderAccess.contents(of: openedFolder, besides: [opened.path]))
        XCTAssertEqual(FolderAccess.contents(of: openedFolder, besides: [])?.otherPDFs.map(\.name), ["Opened"])
        XCTAssertEqual(FolderAccess.contents(of: openedFolder, besides: [opened.path, closed.path])?.otherPDFs, [])
    }

    func testFolderGivenIsTheOneAskedForOrAroundIt() throws {
        let inside = folder.appending(path: "Inside", directoryHint: .isDirectory), beside = folder.appending(path: "Beside", directoryHint: .isDirectory)
        for made in [inside, beside] { try FileManager.default.createDirectory(at: made, withIntermediateDirectories: true) }
        XCTAssertTrue(FolderAccess.contains(inside, inside))
        XCTAssertTrue(FolderAccess.contains(folder, inside))
        XCTAssertFalse(FolderAccess.contains(beside, inside))
        XCTAssertFalse(FolderAccess.contains(inside, folder))
    }

    func testPlaceOfAPDFNotInTheHistory() throws {
        let file = OpenedFile(notInHistoryAt: try makeFile("Other.pdf"))
        XCTAssertEqual(OpenHistory.location(of: file)?.path, file.path)
        try FileManager.default.removeItem(atPath: file.path)
        XCTAssertNil(OpenHistory.location(of: file))
    }

    func testFindOtherPDFsByName() {
        let files = ["/Work/Report May.pdf", "/Work/Invoice.pdf", "/Home/Report June.pdf"].map { OpenedFile(notInHistoryAt: URL(filePath: $0)) }
        func found(_ words: String) -> [String] {
            FolderAccess.find(SearchedWords(words), in: files, folderNames: ["/Work": "Work", "/Home": "Home"]).map(\.name)
        }
        XCTAssertEqual(found("report"), ["Report May", "Report June"])
        XCTAssertEqual(found("report work"), ["Report May"])
        XCTAssertEqual(found("report -june"), ["Report May"])
        XCTAssertEqual(found("report -home"), ["Report May"])
        // The name of a folder alone would find everything in it.
        XCTAssertEqual(found("work"), [])
    }

    /// The history keeps nothing of them: neither a mark nor the file itself by a change to one.
    func testMarksAndANewNameLeaveOtherPDFsOutOfTheHistory() async throws {
        let history = OpenHistory(fileURL: folder.appending(path: "Lounge/OpenHistory.plist"))
        history.fileOpened(try makeFile("Opened.pdf"))
        let other = OpenedFile(notInHistoryAt: try makeFile("Other.pdf"))
        history.toggleMark(\.isStarred, on: [other])
        let moved = folder.appending(path: "Moved.pdf")
        try await FileMoving.move(.init(file: other, from: URL(filePath: other.path), to: moved), in: history)
        XCTAssertTrue(FileManager.default.fileExists(atPath: moved.path))
        XCTAssertEqual(history.files.map(\.name), ["Opened"])
        XCTAssertFalse(history.files[0].isStarred)
        // By which the Lounge knows to read the folder again.
        XCTAssertEqual(history.lastRename?.to, moved)
        let before = history.timesFollowed
        _ = try await FileMoving.putInTrash(OpenedFile(notInHistoryAt: moved), at: moved, in: history)
        XCTAssertGreaterThan(history.timesFollowed, before)
    }

    func testMenuForOtherPDFs() throws {
        let commands = LoungeFileCommands(openAll: { _ in }, openAllInNewWindow: { _ in }, preview: { _ in }, showInfo: { _ in }, share: { _ in },
                                          remove: { _ in }, stopKeeping: { _ in }, takeOffContinueReading: { _ in }, chooseAgain: { _ in }, rename: { _ in }, move: { _ in }, duplicate: { _ in },
                                          combine: { _ in }, putInTrash: { _ in }, writeMemo: { _ in }, removeMemo: { _ in })
        let other = OpenedFile(notInHistoryAt: URL(filePath: "/Work/Other.pdf"))
        let opened = OpenedFile(bookmark: Data(), path: "/Work/Opened.pdf", openedTimes: [.now], isStarred: true)
        let alone = LoungeFileActions(files: [other], commands: commands)
        XCTAssertFalse(alone.isAnyInHistory)
        XCTAssertNil(alone.writeMemo)
        XCTAssertNotNil(alone.rename)
        XCTAssertTrue(alone.share.isEnabled)
        // Together with one of the history, the marks are for that one.
        let both = LoungeFileActions(files: [other, opened], commands: commands)
        XCTAssertEqual(String(localized: both.star.title), String(localized: "Remove Star"))
        XCTAssertEqual(String(localized: both.remove.title), String(localized: "Remove from History"))
        XCTAssertEqual(String(localized: both.putInTrash.title), String(localized: "Move \(2) Files to Trash"))
    }

    func testListByFileSize() async throws {
        let history = OpenHistory(fileURL: folder.appending(path: "Lounge/OpenHistory.plist"))
        let small = try makeFile("Small.pdf", sizeBytes: 10)
        let large = try makeFile("Large.pdf", sizeBytes: 3000)
        let gone = try makeFile("Gone.pdf", sizeBytes: 9000)
        for url in [large, gone, small] { history.fileOpened(url) }
        func listed() -> [String] {
            history.listedFiles(starredOnly: false, includingMissing: true, order: .size).map(\.name)
        }
        XCTAssertEqual(listed(), ["Gone", "Large", "Small"])
        // One that grew outside the app is looked at again, and one that is gone has no size.
        try Data(count: 5000).write(to: small)
        try FileManager.default.removeItem(at: gone)
        await history.followMovedFiles()
        XCTAssertEqual(listed(), ["Small", "Large", "Gone"])
    }
}
