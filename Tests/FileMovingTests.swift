import XCTest
@testable import KaruwazaPDF

/// Moving files to another folder and into the Trash from the Lounge, and the documents in the menu of the
/// app's icon.
@MainActor
final class FileMovingTests: XCTestCase {
    private let time = Date(timeIntervalSinceReferenceDate: 0)
    private var folder = URL.temporaryDirectory
    private var otherFolder: URL { folder.appending(path: "Other", directoryHint: .isDirectory) }

    override func setUp() async throws {
        folder = URL.temporaryDirectory.resolvingSymlinksInPath().appending(path: UUID().uuidString, directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: otherFolder, withIntermediateDirectories: true)
    }

    override func tearDown() async throws {
        try FileManager.default.removeItem(at: folder)
    }

    private func makeFile(_ name: String, in folder: URL? = nil) throws -> URL {
        let url = (folder ?? self.folder).appending(path: name)
        try Data(name.utf8).write(to: url)
        return url
    }

    private func makeHistory() -> OpenHistory { OpenHistory(fileURL: folder.appending(path: "Lounge/OpenHistory.plist")) }

    private func exists(_ url: URL) -> Bool { FileManager.default.fileExists(atPath: url.path) }

    func testDestination() throws {
        let report = try makeFile("Report.pdf")
        XCTAssertNil(try FileMoving.destination(of: report, in: folder))
        XCTAssertEqual(try FileMoving.destination(of: report, in: otherFolder)?.path, otherFolder.appending(path: "Report.pdf").path)
        _ = try makeFile("Report.pdf", in: otherFolder)
        XCTAssertThrowsError(try FileMoving.destination(of: report, in: otherFolder)) {
            XCTAssertEqual($0 as? FileMoving.Failure, .nameTaken("Report", folder: "Other"))
        }
    }

    /// The entry goes along with all that is known of it, there and back.
    func testMoving() async throws {
        let history = makeHistory()
        let report = try makeFile("Report.pdf")
        history.fileOpened(report, at: time)
        history.filePageChanged(report, to: 3, of: 9)
        let id = try XCTUnwrap(history.files.first).id
        history.setMemo("Send back", of: id)
        let file = try XCTUnwrap(history.files.first)
        let found = try FileMoving.destination(of: report, in: otherFolder)
        let destination = try XCTUnwrap(found)
        let move = FileMoving.Move(file: file, from: report, to: destination)
        try await FileMoving.move(move, in: history)
        XCTAssertFalse(exists(report))
        XCTAssertTrue(exists(destination))
        XCTAssertEqual(history.files.map(\.folder.path), [otherFolder.path])
        XCTAssertEqual(history.files.first?.memo, "Send back")
        XCTAssertEqual(history.files.first?.lastPageIndex, 3)
        XCTAssertEqual(history.files.first?.openedTimes, [time])

        let change = FileChange([move], in: history)
        try await change.run(takingBack: true)
        XCTAssertTrue(exists(report))
        XCTAssertEqual(history.files.map(\.path), [report.path])
        try await change.run(takingBack: false)
        XCTAssertTrue(exists(destination))
        XCTAssertEqual(history.files.map(\.id), [id])
    }

    /// Copies stand beside the file under names that are free, and are taken back into the Trash.
    func testDuplicating() async throws {
        let history = makeHistory()
        let report = try makeFile("Report.pdf")
        history.fileOpened(report, at: time)
        let first = try await FileMoving.duplicate(report)
        let second = try await FileMoving.duplicate(report)
        let names = [first, second].map(\.lastPathComponent)
        XCTAssertEqual(names, [String(localized: "\("Report") copy") + ".pdf", String(localized: "\("Report") copy \(2)") + ".pdf"])
        XCTAssertEqual(first.deletingLastPathComponent().path, folder.path)
        XCTAssertEqual(try Data(contentsOf: second), try Data(contentsOf: report))
        XCTAssertEqual(history.files.map(\.name), ["Report"], "a copy was not opened")

        let change = FileChange(copies: [first, second], in: history)
        try await change.run(takingBack: true)
        XCTAssertEqual([report, first, second].map(exists), [true, false, false])
        try await change.run(takingBack: false)
        XCTAssertEqual([report, first, second].map(exists), [true, true, true])
        try await change.run(takingBack: true)
        XCTAssertFalse(exists(first))
    }

    /// The system tells the new places in another order than the files were given.
    func testMovedBySystem() throws {
        let history = makeHistory()
        let from = try ["Contract.pdf", "Report.pdf", "Invoice.pdf"].map { try makeFile($0) }
        from.forEach { history.fileOpened($0, at: time) }
        let files = try from.map { url in (file: try XCTUnwrap(history.files.first { $0.path == url.path }), url: url) }
        let to = ["Contract.pdf", "Report 2.pdf", "Invoice.pdf"].map { otherFolder.appending(path: $0) }
        for (from, to) in zip(from, to) { try FileManager.default.moveItem(at: from, to: to) }
        let moves = FileMoving.moves(of: files, to: [to[1], to[2], to[0]])
        XCTAssertEqual(moves.map(\.file.name), ["Contract", "Report", "Invoice"])
        XCTAssertEqual(moves.map(\.from), from)
        XCTAssertEqual(moves.map(\.to), to)
        // A copy on another disk is not where the bookmark leads: its name tells.
        let copy = folder.appending(path: "Disk/Invoice.pdf")
        XCTAssertEqual(FileMoving.moves(of: [files[2]], to: [copy]).map(\.to), [copy])
    }

    /// Another file at the old place is not written over.
    func testPlaceTakenMeanwhile() async throws {
        let history = makeHistory()
        let report = try makeFile("Report.pdf"), destination = otherFolder.appending(path: "Report.pdf")
        history.fileOpened(report, at: time)
        let move = FileMoving.Move(file: try XCTUnwrap(history.files.first), from: report, to: destination)
        try await FileMoving.move(move, in: history)
        try Data("another".utf8).write(to: report)
        do {
            try await FileChange([move], in: history).run(takingBack: true)
            XCTFail("Moved over another file")
        } catch {
            XCTAssertEqual(error as? FileMoving.Failure, .nameTaken("Report", folder: folder.lastPathComponent))
        }
        let contents = try Data(contentsOf: report)
        XCTAssertEqual(contents, Data("another".utf8))
        XCTAssertTrue(exists(destination))
    }

    /// Into the Trash and out of it, twice, which leaves nothing there. The entry stays, as not found.
    func testTrash() async throws {
        let history = makeHistory()
        let url = try makeFile("Karuwaza test \(UUID().uuidString).pdf")
        history.fileOpened(url, at: time)
        let file = try XCTUnwrap(history.files.first)
        let trashedURL = try await FileMoving.putInTrash(file, at: url, in: history)
        XCTAssertFalse(exists(url))
        XCTAssertTrue(OpenHistory.isInTrash(trashedURL))
        XCTAssertEqual(history.missingFiles, [file.id])
        XCTAssertEqual(history.files.map(\.path), [url.path])

        let change = FileChange(trashed: [.init(file: file, from: url, to: trashedURL)], in: history)
        try await change.run(takingBack: true)
        XCTAssertTrue(exists(url))
        XCTAssertTrue(history.missingFiles.isEmpty)
        try await change.run(takingBack: false)
        XCTAssertFalse(exists(url))
        try await change.run(takingBack: true)
        XCTAssertTrue(exists(url))
        XCTAssertEqual(OpenHistory.location(of: try XCTUnwrap(history.files.first))?.path, url.path)
    }

    func testFilesInIconMenu() {
        func file(_ name: String) -> OpenedFile { OpenedFile(bookmark: Data(), path: "/\(name).pdf", openedTimes: [time]) }
        let begun = ["a", "b", "c", "d", "e"].map(file), pinned = ["p", "q", "r"].map(file)
        func names(_ toContinue: [OpenedFile], _ pinned: [OpenedFile]) -> [String] {
            AppIconMenu.files(toContinue: toContinue, pinned: pinned, limit: 4).map(\.name)
        }
        XCTAssertEqual(names(begun, pinned), ["a", "b", "p", "q"])
        XCTAssertEqual(names(begun, []), ["a", "b", "c", "d"])
        XCTAssertEqual(names(begun, [pinned[0]]), ["a", "b", "c", "p"])
        XCTAssertEqual(names([begun[0]], pinned), ["a", "p", "q", "r"])
        XCTAssertEqual(names([], pinned), ["p", "q", "r"])
        // One that is both is there once.
        XCTAssertEqual(names([begun[0]], [begun[0], pinned[0]]), ["a", "p"])
    }
}
