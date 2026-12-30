import XCTest
@testable import KaruwazaPDF

/// Renaming a file from the Lounge.
@MainActor
final class FileRenamingTests: XCTestCase {
    private let time = Date(timeIntervalSinceReferenceDate: 0)
    private var folder = URL.temporaryDirectory

    override func setUp() async throws {
        folder = URL.temporaryDirectory.resolvingSymlinksInPath().appending(path: UUID().uuidString, directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    }

    override func tearDown() async throws {
        try FileManager.default.removeItem(at: folder)
    }

    private func makeFile(_ name: String) throws -> URL {
        let url = folder.appending(path: name)
        try Data(name.utf8).write(to: url)
        return url
    }

    private func makeHistory() -> OpenHistory { OpenHistory(fileURL: folder.appending(path: "Lounge/OpenHistory.plist")) }

    private var pdfNames: [String] {
        get throws {
            try FileManager.default.contentsOfDirectory(atPath: folder.path).filter { $0.lowercased().hasSuffix(".pdf") }.sorted()
        }
    }

    /// The person sees names without their extension, which stays whatever they type.
    func testDestination() throws {
        let report = try makeFile("Report.pdf")
        _ = try makeFile("Taken.pdf")
        func name(_ typed: String) throws -> String? { try FileRenaming.destination(of: report, named: typed)?.lastPathComponent }
        XCTAssertEqual(try name("Plan"), "Plan.pdf")
        XCTAssertEqual(try name("  Plan.PDF "), "Plan.pdf")
        XCTAssertEqual(try name("Ver. 1.2"), "Ver. 1.2.pdf")
        XCTAssertNil(try name("Report"))
        XCTAssertEqual(try name("REPORT"), "REPORT.pdf")
        for typed in ["", "  ", ".pdf", ".hidden", "a/b", "a:b"] {
            XCTAssertThrowsError(try name(typed), typed) { XCTAssertEqual($0 as? FileRenaming.Failure, .nameNotAllowed) }
        }
        XCTAssertThrowsError(try name("Taken")) { XCTAssertEqual($0 as? FileRenaming.Failure, .nameTaken("Taken")) }
    }

    /// The entry goes along with all that is known of it, and a window that tells of the new place as well
    /// adds no opening.
    func testRenaming() async throws {
        let history = makeHistory()
        let report = try makeFile("Report.pdf")
        history.fileOpened(report, at: time)
        history.filePageChanged(report, to: 3, of: 9)
        history.toggleStar(try XCTUnwrap(history.files.first))
        let before = try XCTUnwrap(history.files.first)

        let renamed = try await FileRenaming.rename(before, at: report, to: "Plan", in: history)
        let newURL = try XCTUnwrap(renamed)
        history.fileChangedLocation(from: report, to: newURL)
        let names = try pdfNames
        XCTAssertEqual(names, ["Plan.pdf"])
        XCTAssertEqual(history.files.count, 1)
        let after = try XCTUnwrap(history.files.first)
        XCTAssertEqual(after.id, before.id)
        XCTAssertEqual(after.name, "Plan")
        XCTAssertTrue(after.isStarred)
        XCTAssertEqual(after.lastPageIndex, 3)
        XCTAssertEqual(after.openedTimes, [time])
        XCTAssertEqual(OpenHistory.location(of: after)?.path, newURL.path)

        // Only the case of its letters.
        let recased = try await FileRenaming.rename(after, at: newURL, to: "PLAN", in: history)
        XCTAssertEqual(recased?.lastPathComponent, "PLAN.pdf")
        let recasedNames = try pdfNames
        XCTAssertEqual(recasedNames, ["PLAN.pdf"])
    }

    /// A file that is gone had the name before. The two entries become one, which is not missing.
    func testNameOfAMissingFile() async throws {
        let history = makeHistory()
        let gone = try makeFile("Plan.pdf"), report = try makeFile("Report.pdf")
        history.fileOpened(report, at: time)
        history.fileOpened(gone, at: time + 1)
        try FileManager.default.removeItem(at: gone)
        await history.followMovedFiles()
        XCTAssertEqual(history.missingFiles.count, 1)
        let file = try XCTUnwrap(history.files.first { $0.name == "Report" })
        _ = try await FileRenaming.rename(file, at: report, to: "Plan", in: history)
        XCTAssertEqual(history.files.map(\.name), ["Plan"])
        XCTAssertTrue(history.missingFiles.isEmpty)
        let found = OpenHistory.location(of: try XCTUnwrap(history.files.first))
        XCTAssertEqual(found?.path, gone.path)
    }

    func testUndo() async throws {
        let history = makeHistory(), undoManager = UndoManager()
        let report = try makeFile("Report.pdf")
        history.fileOpened(report, at: time)
        let file = try XCTUnwrap(history.files.first)
        _ = try await FileRenaming.rename(file, at: report, to: "Plan", in: history)
        history.registerRenaming(of: file.id, backTo: "Report", from: "Plan", undoManager: undoManager)
        func wait(for name: String) async throws {
            for _ in 1...100 where history.files.first?.name != name { try await Task.sleep(for: .milliseconds(20)) }
            let names = try pdfNames
            XCTAssertEqual(names, [name + ".pdf"])
        }
        undoManager.undo()
        try await wait(for: "Report")
        undoManager.redo()
        try await wait(for: "Plan")
        XCTAssertTrue(undoManager.canUndo)
    }
}
