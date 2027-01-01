import XCTest
@testable import KaruwazaPDF

/// The history of opened documents that the Lounge lists.
@MainActor
final class OpenHistoryTests: XCTestCase {
    private let time = Date(timeIntervalSinceReferenceDate: 0)
    private var folder = URL.temporaryDirectory
    private var historyFile: URL { folder.appending(path: "Lounge/OpenHistory.plist") }

    override func setUp() async throws {
        // The bookmarks come back with links resolved, so the paths compared must have none.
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

    private func entry(_ path: String, _ seconds: [TimeInterval]) -> OpenedFile {
        OpenedFile(bookmark: Data(), path: path, openedTimes: seconds.map { time + $0 })
    }

    /// Most recent first, one entry per file however often it is opened, and there after a relaunch.
    func testHistoryIsOrderedAndKept() throws {
        let contract = try makeFile("Contract.pdf"), report = try makeFile("Report.pdf")
        let history = OpenHistory(fileURL: historyFile)
        history.fileOpened(contract, at: time)
        history.fileOpened(report, at: time + 1)
        XCTAssertEqual(history.files.map(\.name), ["Report", "Contract"])
        history.fileOpened(contract, at: time + 2)

        let relaunched = OpenHistory(fileURL: historyFile)
        XCTAssertEqual(relaunched.files.map(\.name), ["Contract", "Report"])
        XCTAssertEqual(relaunched.files.first?.openedTimes, [time, time + 2])
        let file = try XCTUnwrap(relaunched.files.first)
        XCTAssertEqual(OpenHistory.location(of: file)?.path, contract.path)
    }

    /// The bar in the Lounge: none for a document left at its beginning, full at the last page.
    func testHowFarADocumentWasRead() {
        func fraction(page: Int?, of pageCount: Int?) -> Double? {
            var file = entry("/A.pdf", [0])
            (file.lastPageIndex, file.pageCount) = (page, pageCount)
            return file.readFraction
        }
        XCTAssertNil(fraction(page: nil, of: nil))
        XCTAssertNil(fraction(page: 0, of: 10))
        XCTAssertNil(fraction(page: 4, of: nil))
        XCTAssertEqual(fraction(page: 4, of: 10), 0.5)
        XCTAssertEqual(fraction(page: 9, of: 10), 1)
        XCTAssertEqual(fraction(page: 9, of: 5), 1)
    }

    /// Going through the pictures of the Lounge's list with the keys, as laid out in three columns:
    /// A B C / D E and, under the next heading, F.
    /// With larger text a picture gets wider for its name, unless it has the room already.
    func testPictureSizes() {
        XCTAssertEqual(PictureSize.allCases.map { $0.widthPt(textScale: 1) }, [72, 96, 148])
        XCTAssertEqual(PictureSize.allCases.map { $0.widthPt(textScale: 1.5) }, [108, 144, 148])
        XCTAssertEqual(PictureSize.large.widthPt(textScale: 2), 192)
        // Smaller text leaves the picture its room.
        XCTAssertEqual(PictureSize.allCases.map { $0.widthPt(textScale: 0.8) }, [72, 96, 148])
    }

    func testSelectingAllPictures() {
        let files = ["A", "B", "C", "D"].map { entry("/\($0).pdf", [0]) }
        let lines = PictureLine.lines(of: files, columnCount: 3)
        var selection = PictureSelection(allOf: lines)
        XCTAssertEqual(selection.files, Set(files.map(\.id)))
        // It goes on from the last one.
        XCTAssertEqual(selection.move(.left, extending: true, in: lines), files[2].id)
        XCTAssertEqual(selection.files, Set(files[...2].map(\.id)))
        XCTAssertTrue(PictureSelection(allOf: []).files.isEmpty)
    }

    func testGoingFromDayToDay() throws {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = try XCTUnwrap(TimeZone(identifier: "Asia/Tokyo"))
        calendar.firstWeekday = 2
        // A Monday.
        let now = try XCTUnwrap(calendar.date(from: DateComponents(year: 2026, month: 12, day: 28, hour: 15)))
        func day(_ daysAgo: Int) throws -> Date {
            try XCTUnwrap(calendar.date(byAdding: .day, value: -daysAgo, to: calendar.startOfDay(for: now)))
        }
        let openings = [try day(0): 1, try day(9): 3, try day(300): 2]
        XCTAssertEqual(OpenHistory.dayOpened(.earlier, try day(0), in: openings), try day(9))
        XCTAssertEqual(OpenHistory.dayOpened(.earlier, try day(9), in: openings), try day(300))
        XCTAssertNil(OpenHistory.dayOpened(.earlier, try day(300), in: openings))
        XCTAssertNil(OpenHistory.dayOpened(.later, try day(0), in: openings))
        // Also from a day on which nothing was opened.
        XCTAssertEqual(OpenHistory.dayOpened(.later, try day(20), in: openings), try day(9))

        func weeksBack(_ daysAgo: Int, from weeksBack: Int) throws -> Int {
            OpenHistory.weeksBack(showing: try day(daysAgo), from: weeksBack, weekCount: 10, now: now, calendar: calendar)
        }
        // Shown already, up to the first day of the first week.
        XCTAssertEqual(try weeksBack(0, from: 0), 0)
        XCTAssertEqual(try weeksBack(63, from: 0), 0)
        XCTAssertEqual(try weeksBack(64, from: 0), 10)
        // Back on again, as far as this week at most.
        XCTAssertEqual(try weeksBack(64, from: 30), 1)
        XCTAssertEqual(try weeksBack(9, from: 30), 0)
        // Wherever it comes from, the day is among the weeks shown.
        for from in 0...45 {
            for daysAgo in stride(from: 0, through: 320, by: 5) {
                let weeks = OpenHistory.activityHistoryWeeks(10, endingWeeksBack: try weeksBack(daysAgo, from: from), now: now, calendar: calendar)
                XCTAssertTrue(weeks.joined().contains(try day(daysAgo)))
            }
        }
    }

    func testSelectingPictures() throws {
        let files = ["A", "B", "C", "D", "E", "F"].map { entry("/\($0).pdf", [0]) }
        let lines = PictureLine.lines(of: Array(files[..<5]), columnCount: 3) + PictureLine.lines(of: [files[5]], columnCount: 3)
        XCTAssertEqual(lines.map { $0.files.map(\.name).joined() }, ["ABC", "DE", "F"])
        XCTAssertTrue(PictureLine.lines(of: [], columnCount: 3).isEmpty)

        var selection = PictureSelection()
        func names() -> String { files.filter { selection.files.contains($0.id) }.map(\.name).joined() }
        func press(_ step: PictureSelection.Step, extending: Bool = false) -> String? {
            let reached = selection.move(step, extending: extending, in: lines)
            return files.first { $0.id == reached }?.name
        }
        // The first key only comes to the first picture.
        XCTAssertEqual(press(.down), "A")
        XCTAssertNil(press(.left))
        XCTAssertNil(press(.up))
        XCTAssertEqual(names(), "A")
        XCTAssertEqual(press(.right), "B")
        XCTAssertEqual(press(.right), "C")
        // A shorter line has nothing right below.
        XCTAssertEqual(press(.down), "E")
        XCTAssertEqual(press(.right), "F")
        XCTAssertEqual(names(), "F")
        XCTAssertNil(press(.down))
        XCTAssertEqual(press(.up, extending: true), "D")
        XCTAssertEqual(names(), "DEF")
        XCTAssertEqual(press(.right, extending: true), "E")
        XCTAssertEqual(names(), "EF")

        selection.toggle(files[0].id)
        XCTAssertEqual(names(), "AEF")
        selection.toggle(files[4].id)
        XCTAssertEqual(names(), "AF")
        selection.extend(to: files[2].id, in: lines)
        XCTAssertEqual(names(), "CDE")
        // Taken out of the history: the selection begins anew.
        let left = PictureLine.lines(of: Array(files[..<2]), columnCount: 3)
        XCTAssertEqual(selection.move(.right, extending: true, in: left), files[0].id)
        XCTAssertEqual(names(), "A")
    }

    /// A damaged history file is no reason not to start: the history begins anew and is kept again.
    func testDamagedHistoryFileStartsEmpty() throws {
        try FileManager.default.createDirectory(at: historyFile.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data("not a property list".utf8).write(to: historyFile)
        let history = OpenHistory(fileURL: historyFile)
        XCTAssertTrue(history.files.isEmpty)
        // The damaged file is set aside, not written over.
        let setAside = historyFile.deletingLastPathComponent().appending(path: "OpenHistory.unreadable.plist")
        XCTAssertEqual(try Data(contentsOf: setAside), Data("not a property list".utf8))
        history.fileOpened(try makeFile("After.pdf"), at: time)
        XCTAssertEqual(OpenHistory(fileURL: historyFile).files.map(\.name), ["After"])
    }

    /// A file that comes back after Quit keeps the times it was opened at, also when it was renamed
    /// meanwhile, and one taken out of the history does not come back into it.
    func testReopeningAfterQuitIsNoOpening() throws {
        let contract = try makeFile("Contract.pdf"), report = try makeFile("Report.pdf"), removed = try makeFile("Removed.pdf")
        let history = OpenHistory(fileURL: historyFile)
        history.fileOpened(contract, at: time)
        history.fileOpened(report, at: time + 1)
        history.fileReopened(contract)
        history.fileReopened(removed)
        XCTAssertEqual(history.files.map(\.name), ["Report", "Contract"])
        XCTAssertEqual(history.files.last?.openedTimes, [time])

        let renamed = folder.appending(path: "Signed.pdf")
        try FileManager.default.moveItem(at: contract, to: renamed)
        history.fileReopened(renamed)
        XCTAssertEqual(OpenHistory(fileURL: historyFile).files.map(\.name), ["Report", "Signed"])
        XCTAssertEqual(history.files.last?.openedTimes, [time])
    }

    /// Renaming an open document is not an opening, but Save As brings a file of its own.
    func testRenameIsNoOpeningAndSaveAsIs() throws {
        let draft = try makeFile("Draft.pdf")
        let history = OpenHistory(fileURL: historyFile)
        history.fileOpened(draft, at: time)
        let renamed = folder.appending(path: "Final.pdf")
        try FileManager.default.moveItem(at: draft, to: renamed)
        history.fileChangedLocation(from: draft, to: renamed)
        XCTAssertEqual(history.files.map(\.name), ["Final"])
        XCTAssertEqual(history.files.first?.openedTimes, [time])

        history.fileChangedLocation(from: renamed, to: try makeFile("Copy.pdf"))
        XCTAssertEqual(history.files.map(\.name), ["Copy", "Final"])
        // The first save of a new document, which had no file before.
        history.fileChangedLocation(from: nil, to: try makeFile("New.pdf"))
        XCTAssertEqual(history.files.map(\.name), ["New", "Copy", "Final"])
    }

    /// A file renamed while it was closed is listed by its new name, together with an entry made
    /// for that name in the meantime; a missing one stays listed.
    func testFollowsRenamedFilesAndKeepsMissingOnes() async throws {
        let old = try makeFile("Old.pdf"), gone = try makeFile("Gone.pdf")
        let history = OpenHistory(fileURL: historyFile)
        history.fileOpened(gone, at: time)
        history.fileOpened(old, at: time + 1)
        history.filePageChanged(old, to: 4, of: 9)
        let renamed = folder.appending(path: "Renamed.pdf")
        try FileManager.default.moveItem(at: old, to: renamed)
        try FileManager.default.removeItem(at: gone)
        history.fileOpened(renamed, at: time + 2)
        XCTAssertEqual(history.files.count, 3)

        await history.followMovedFiles()
        XCTAssertEqual(history.files.map(\.name), ["Renamed", "Gone"])
        XCTAssertEqual(history.files.first?.openedTimes, [time + 1, time + 2])
        XCTAssertEqual(history.filesToContinueReading().first?.lastPageIndex, 4)
        let missing = try XCTUnwrap(history.files.last)
        XCTAssertNil(OpenHistory.location(of: missing))
        XCTAssertEqual(history.missingFiles, [missing.id])
        // Opened again while no bookmark can be made of it: the opening still counts.
        history.fileOpened(gone, at: time + 3)
        XCTAssertEqual(history.files.first?.openedTimes, [time, time + 3])
    }

    /// An entry whose bookmark still finds its file but whose written-down place is out of date is
    /// moved to where the file is, and joined with the entry made there. iOS does this to the app's
    /// own files after a reinstall, without marking the bookmark stale.
    func testEntryWithAnOutdatedPlaceJoinsTheCurrentOne() async throws {
        let report = try makeFile("Report.pdf")
        let history = OpenHistory(fileURL: historyFile)
        history.fileOpened(report, at: time + 1)
        var outdated = try XCTUnwrap(history.files.first)
        outdated.id = UUID()
        outdated.path = "/Old Container/Documents/Report.pdf"
        outdated.openedTimes = [time]
        let encoder = PropertyListEncoder()
        encoder.outputFormat = .binary
        try encoder.encode([outdated] + history.files).write(to: historyFile)

        let relaunched = OpenHistory(fileURL: historyFile)
        XCTAssertEqual(relaunched.files.count, 2)
        await relaunched.followMovedFiles()
        XCTAssertEqual(relaunched.files.map(\.path), [report.path])
        XCTAssertEqual(relaunched.files.first?.openedTimes, [time, time + 1])
        XCTAssertEqual(relaunched.missingFiles, [])
    }

    /// A document saved (a new file in the old one's place) and closed is found after a rename too.
    func testClosedDocumentIsFoundAfterSaveAndRename() throws {
        let saved = try makeFile("Saved.pdf")
        let history = OpenHistory(fileURL: historyFile)
        history.fileOpened(saved, at: time)
        try Data("saved again".utf8).write(to: saved, options: .atomic)
        history.fileClosed(saved)
        let renamed = folder.appending(path: "Moved.pdf")
        try FileManager.default.moveItem(at: saved, to: renamed)
        let file = try XCTUnwrap(history.files.first)
        XCTAssertEqual(OpenHistory.location(of: file)?.path, renamed.path)
        XCTAssertEqual(file.openedTimes, [time])
    }

    /// Removing forgets the file and its openings for good, and leaves the file itself alone.
    func testRemovingForgetsTheFileButKeepsIt() throws {
        let kept = try makeFile("Kept.pdf"), removed = try makeFile("Removed.pdf")
        let history = OpenHistory(fileURL: historyFile)
        history.fileOpened(kept, at: time)
        history.fileOpened(removed, at: time + 1)
        history.remove([try XCTUnwrap(history.files.first)])
        XCTAssertEqual(OpenHistory(fileURL: historyFile).files.map(\.name), ["Kept"])
        XCTAssertTrue(FileManager.default.fileExists(atPath: removed.path))
    }

    /// Nothing is kept of a folder the person wants to leave no trace, nor of those inside it, also after the app
    /// quit. A folder whose name only begins the same is another one.
    func testFolderNotKeptLeavesNoTrace() throws {
        func makeFile(in name: String) throws -> URL {
            let inside = folder.appending(path: name, directoryHint: .isDirectory)
            try FileManager.default.createDirectory(at: inside, withIntermediateDirectories: true)
            return try self.makeFile(name + "/File.pdf")
        }
        let secret = try makeFile(in: "Secret"), deeper = try makeFile(in: "Secret/Deeper"), other = try makeFile(in: "Secret 2")
        var history = OpenHistory(fileURL: historyFile)
        for (index, url) in [other, secret, deeper].enumerated() { history.fileOpened(url, at: time + Double(index)) }
        history.toggleStar(try XCTUnwrap(history.files.first { $0.path == secret.path }))
        let before = history.files, folders: Set = [try XCTUnwrap(before.first { $0.path == secret.path }).folder]

        let undoManager = UndoManager()
        undoManager.groupsByEvent = false
        undoManager.beginUndoGrouping()
        history.stopKeeping(folders, undoManager: undoManager)
        undoManager.endUndoGrouping()
        XCTAssertEqual(history.files.map(\.path), [other.path])
        undoManager.undo()
        XCTAssertEqual(history.files, before)
        XCTAssertEqual(history.foldersNotKept, [])
        undoManager.redo()
        XCTAssertEqual(history.files.map(\.path), [other.path])

        history = OpenHistory(fileURL: historyFile)
        for url in [secret, deeper] { history.fileOpened(url, at: time + 5) }
        XCTAssertEqual(history.files.map(\.path), [other.path])
        // Moved there, a file goes as well.
        history.fileRenamed(try XCTUnwrap(history.files.first), from: other, to: secret)
        XCTAssertEqual(history.files, [])

        XCTAssertEqual(Set(history.foldersNotKept), folders)
        history.keepAgain(folders)
        history.fileOpened(secret, at: time + 6)
        XCTAssertEqual(history.files.map(\.path), [secret.path])
    }

    /// A file in the Trash counts as missing under the name it had, and is back when it is put back.
    func testFileInTheTrashIsMissingUntilPutBack() async throws {
        let file = try makeFile("Letter.pdf")
        let history = OpenHistory(fileURL: historyFile)
        history.fileOpened(file, at: time)
        let trash = folder.appending(path: ".Trash", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: trash, withIntermediateDirectories: true)
        let trashed = trash.appending(path: "Letter 2.pdf")
        try FileManager.default.moveItem(at: file, to: trashed)
        await history.followMovedFiles()
        XCTAssertEqual(history.missingFiles.count, 1)
        XCTAssertEqual(history.files.map(\.name), ["Letter"])

        try FileManager.default.moveItem(at: trashed, to: file)
        await history.followMovedFiles()
        XCTAssertTrue(history.missingFiles.isEmpty)
    }

    /// Pinned files come first whatever was opened last, stars only filter, and both are kept.
    func testStarsFilterAndPinsComeFirst() throws {
        let history = OpenHistory(fileURL: historyFile)
        for (index, name) in ["A.pdf", "B.pdf", "C.pdf", "D.pdf"].enumerated() {
            history.fileOpened(try makeFile(name), at: time + Double(index))
        }
        func file(_ name: String) throws -> OpenedFile { try XCTUnwrap(history.files.first { $0.name == name }) }
        history.togglePin(try file("A"))
        history.togglePin(try file("B"))
        history.toggleStar(try file("A"))
        history.toggleStar(try file("C"))
        XCTAssertEqual(history.listedFiles(starredOnly: false, includingMissing: true).map(\.name), ["B", "A", "D", "C"])
        XCTAssertEqual(history.listedFiles(starredOnly: true, includingMissing: true).map(\.name), ["A", "C"])

        let relaunched = OpenHistory(fileURL: historyFile)
        XCTAssertEqual(relaunched.listedFiles(starredOnly: false, includingMissing: true), history.listedFiles(starredOnly: false, includingMissing: true))
        history.togglePin(try file("B"))
        history.toggleStar(try file("A"))
        XCTAssertEqual(history.listedFiles(starredOnly: false, includingMissing: true).map(\.name), ["A", "D", "C", "B"])
        XCTAssertEqual(history.listedFiles(starredOnly: true, includingMissing: true).map(\.name), ["C"])
    }

    /// Each folder is listed once, the one with the latest opening first. A missing file is listed
    /// only when asked for, and a folder with nothing but missing files never.
    func testMissingFilesAndTheirFoldersAreLeftOut() async throws {
        for name in ["Work", "Home"] {
            try FileManager.default.createDirectory(at: folder.appending(path: name), withIntermediateDirectories: true)
        }
        let history = OpenHistory(fileURL: historyFile)
        let gone = try makeFile("Home/Gone.pdf"), alsoGone = try makeFile("Work/Also Gone.pdf")
        history.fileOpened(try makeFile("Work/First.pdf"), at: time)
        history.fileOpened(try makeFile("Top.pdf"), at: time + 1)
        history.fileOpened(alsoGone, at: time + 2)
        history.fileOpened(gone, at: time + 3)
        XCTAssertEqual(history.folders.map(\.name), ["Home", "Work", folder.lastPathComponent])

        try FileManager.default.removeItem(at: gone)
        try FileManager.default.removeItem(at: alsoGone)
        await history.followMovedFiles()
        XCTAssertEqual(history.listedFiles(starredOnly: false, includingMissing: false).map(\.name), ["Top", "First"])
        XCTAssertEqual(history.listedFiles(starredOnly: false, includingMissing: true).count, 4)
        XCTAssertEqual(history.folders.map(\.name), [folder.lastPathComponent, "Work"])
        // The files of a folder are the listed ones whose folder it is.
        let work = try XCTUnwrap(history.folders.last)
        XCTAssertEqual(history.files.filter { $0.folder == work }.map(\.name), ["Also Gone", "First"])
    }

    /// The list can go by name, as the Finder does with numbers, or by how often a file was opened.
    /// Pinned files stay first, and files that are alike stay most recent first.
    func testListOrders() throws {
        let history = OpenHistory(fileURL: historyFile)
        for (index, name) in ["b 10.pdf", "B 2.pdf", "a.pdf", "c.pdf", "a.pdf"].enumerated() {
            history.fileOpened(try makeFile(name), at: time + Double(index))
        }
        func listed(_ order: ListOrder) -> [String] {
            history.listedFiles(starredOnly: false, includingMissing: true, order: order).map(\.name)
        }
        XCTAssertEqual(listed(.lastOpened), ["a", "c", "B 2", "b 10"])
        XCTAssertEqual(listed(.name), ["a", "B 2", "b 10", "c"])
        XCTAssertEqual(listed(.openings), ["a", "c", "B 2", "b 10"])
        history.fileOpened(try makeFile("b 10.pdf"), at: time - 1)
        XCTAssertEqual(listed(.openings), ["a", "b 10", "c", "B 2"])
        history.togglePin(try XCTUnwrap(history.files.first { $0.name == "c" }))
        XCTAssertEqual(listed(.name), ["c", "a", "B 2", "b 10"])
        XCTAssertEqual(listed(.openings), ["c", "a", "b 10", "B 2"])
    }

    /// Several files are forgotten at once, for good, and the others stay.
    func testRemovingMissingFilesKeepsTheOthers() async throws {
        let history = OpenHistory(fileURL: historyFile)
        let gone = [try makeFile("Gone 1.pdf"), try makeFile("Gone 2.pdf")]
        history.fileOpened(gone[0], at: time)
        history.fileOpened(try makeFile("Kept.pdf"), at: time + 1)
        history.fileOpened(gone[1], at: time + 2)
        for url in gone { try FileManager.default.removeItem(at: url) }
        await history.followMovedFiles()
        XCTAssertEqual(history.missingFiles.count, 2)

        history.remove(history.files.filter { history.missingFiles.contains($0.id) })
        XCTAssertEqual(history.files.map(\.name), ["Kept"])
        XCTAssertEqual(history.missingFiles, [])
        XCTAssertEqual(OpenHistory(fileURL: historyFile).files, history.files)
    }

    /// Undo brings a removed file back as it was, also one that was missing or was opened again
    /// meanwhile, and Redo removes it again.
    func testUndoPutsRemovedFilesBack() async throws {
        let history = OpenHistory(fileURL: historyFile)
        let gone = try makeFile("Gone.pdf"), letter = try makeFile("Letter.pdf")
        history.fileOpened(gone, at: time)
        history.fileOpened(letter, at: time + 1)
        history.toggleStar(try XCTUnwrap(history.files.last))
        try FileManager.default.removeItem(at: gone)
        await history.followMovedFiles()
        let files = history.files, missing = history.missingFiles
        XCTAssertEqual(missing.count, 1)

        let undoManager = UndoManager()
        undoManager.groupsByEvent = false
        undoManager.beginUndoGrouping()
        history.remove(files, undoManager: undoManager)
        undoManager.endUndoGrouping()
        XCTAssertEqual(history.files, [])
        undoManager.undo()
        XCTAssertEqual(history.files, files)
        XCTAssertEqual(history.missingFiles, missing)
        XCTAssertEqual(OpenHistory(fileURL: historyFile).files, files)

        undoManager.redo()
        XCTAssertEqual(history.files, [])
        history.fileOpened(letter, at: time + 5)
        undoManager.undo()
        XCTAssertEqual(history.files.map(\.name), ["Letter", "Gone"])
        XCTAssertEqual(history.files.first?.openedTimes, [time + 1, time + 5])
        undoManager.redo()
        XCTAssertEqual(history.files, [])
    }

    /// Only different files with one name need their folders, not a file that is there twice.
    func testFilesSharingAName() {
        let a = entry("/A/Report.pdf", [1]), b = entry("/B/Report.pdf", [2]), other = entry("/A/Letter.pdf", [3])
        XCTAssertEqual(OpenHistory.filesSharingAName([a, other, b, other]), [a.id, b.id])
        XCTAssertEqual(OpenHistory.filesSharingAName([a, other, a]), [])
    }

    /// The search looks at the files' names, in any case, and goes together with the filter.
    func testSearchFindsFilesByName() throws {
        let history = OpenHistory(fileURL: historyFile)
        for (index, name) in ["Report May.pdf", "Contract.pdf", "report june.pdf"].enumerated() {
            history.fileOpened(try makeFile(name), at: time + Double(index))
        }
        func found(_ text: String, starredOnly: Bool = false) -> [String] {
            history.listedFiles(starredOnly: starredOnly, includingMissing: false, words: SearchedWords(text).all).map(\.name)
        }
        XCTAssertEqual(found("REPORT"), ["report june", "Report May"])
        XCTAssertEqual(found("pdf"), [])
        XCTAssertEqual(found(""), ["report june", "Contract", "Report May"])
        history.toggleStar(try XCTUnwrap(history.files.last))
        XCTAssertEqual(found("report", starredOnly: true), ["Report May"])
    }

    /// A folder's name finds the files in it, together with the files of that name. The folders
    /// further up find nothing, as the rows do not show them.
    func testSearchFindsFilesByFolderName() throws {
        try FileManager.default.createDirectory(at: folder.appending(path: "Clients/Invoices"), withIntermediateDirectories: true)
        let history = OpenHistory(fileURL: historyFile)
        for (index, name) in ["Clients/Invoices/May.pdf", "Clients/Plan.pdf", "Invoice Template.pdf"].enumerated() {
            history.fileOpened(try makeFile(name), at: time + Double(index))
        }
        func found(_ text: String) -> [String] {
            history.listedFiles(starredOnly: false, includingMissing: false, words: SearchedWords(text).all).map(\.name)
        }
        XCTAssertEqual(found("invoice"), ["Invoice Template", "May"])
        XCTAssertEqual(found("clients"), ["Plan"])
        XCTAssertEqual(found("Clients/"), [])
    }

    /// Several words may be in any order, one in the name and another in the folder's; each has to be there.
    func testSearchFindsFilesWithEveryWord() throws {
        try FileManager.default.createDirectory(at: folder.appending(path: "Clients"), withIntermediateDirectories: true)
        let history = OpenHistory(fileURL: historyFile)
        for (index, name) in ["Clients/Report May.pdf", "Report June.pdf", "Clients/Plan.pdf"].enumerated() {
            history.fileOpened(try makeFile(name), at: time + Double(index))
        }
        func found(_ text: String) -> [String] {
            history.listedFiles(starredOnly: false, includingMissing: false, words: SearchedWords(text).all).map(\.name)
        }
        XCTAssertEqual(found("may report"), ["Report May"])
        XCTAssertEqual(found("report　clients"), ["Report May"])
        XCTAssertEqual(found("report august"), [])
    }

    /// A memo is one line, is kept, finds its file, and goes when nothing is left of it.
    func testMemo() throws {
        let history = OpenHistory(fileURL: historyFile), undoManager = UndoManager()
        undoManager.groupsByEvent = false
        func change(_ memo: String, of id: OpenedFile.ID) {
            undoManager.beginUndoGrouping()
            history.setMemo(memo, of: id, undoManager: undoManager)
            undoManager.endUndoGrouping()
        }
        for (index, name) in ["Report.pdf", "Plan.pdf"].enumerated() {
            history.fileOpened(try makeFile(name), at: time + Double(index))
        }
        let report = try XCTUnwrap(history.files.last)
        change("  Return by\n\n March 10 ", of: report.id)
        XCTAssertEqual(OpenHistory(fileURL: historyFile).files.last?.memo, "Return by March 10")
        func found(_ text: String) -> [String] {
            let words = SearchedWords(text)
            return history.listedFiles(starredOnly: false, includingMissing: false, words: words.all, wordsToLeaveOut: words.toLeaveOut).map(\.name)
        }
        XCTAssertEqual(found("march report"), ["Report"])
        XCTAssertEqual(found("-march"), ["Plan"])

        change(" ", of: report.id)
        XCTAssertEqual(history.files.last?.memo, "")
        undoManager.undo()
        XCTAssertEqual(history.files.last?.memo, "Return by March 10")
        undoManager.undo()
        XCTAssertEqual(history.files.last?.memo, "")
        undoManager.redo()
        XCTAssertEqual(history.files.last?.memo, "Return by March 10")
    }

    /// Neither the limit nor merging two entries of one file loses a memo.
    func testMemoSurvivesLimitAndMerging() {
        var file = entry("/a.pdf", [1, 2]), later = entry("/a.pdf", [5])
        file.memo = "First"
        XCTAssertEqual(OpenHistory.tidied([file, entry("/b.pdf", [3, 4])], limit: 2).map(\.path), ["/b.pdf", "/a.pdf"])
        XCTAssertEqual(OpenHistory.tidied([file, later], limit: 9).map(\.memo), ["First"])
        later.memo = "First"
        XCTAssertEqual(OpenHistory.tidied([file, later], limit: 9).map(\.memo), ["First"])
        later.memo = "Second"
        XCTAssertEqual(OpenHistory.tidied([file, later], limit: 9).map(\.memo), ["Second / First"])
    }

    /// A word to leave out counts in the name and in the folder's, also when it is all that is typed.
    func testSearchLeavesFilesOut() throws {
        try FileManager.default.createDirectory(at: folder.appending(path: "Drafts"), withIntermediateDirectories: true)
        let history = OpenHistory(fileURL: historyFile)
        for (index, name) in ["Drafts/Report May.pdf", "Report June.pdf", "Report July draft.pdf"].enumerated() {
            history.fileOpened(try makeFile(name), at: time + Double(index))
        }
        func found(_ text: String) -> [String] {
            let words = SearchedWords(text)
            return history.listedFiles(starredOnly: false, includingMissing: false, words: words.all, wordsToLeaveOut: words.toLeaveOut)
                .map(\.name)
        }
        XCTAssertEqual(found("report -draft"), ["Report June"])
        XCTAssertEqual(found("－june"), ["Report July draft", "Report May"])
        // The word to leave out is still to be typed.
        XCTAssertEqual(found("report -").count, 3)
    }

    /// The conditions of a search: one folder and not those in it, and whole days of which today is one.
    func testListIsNarrowedDown() throws {
        try FileManager.default.createDirectory(at: folder.appending(path: "Clients"), withIntermediateDirectories: true)
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = try XCTUnwrap(TimeZone(identifier: "Asia/Tokyo"))
        let now = try XCTUnwrap(calendar.date(from: DateComponents(year: 2026, month: 12, day: 27, hour: 9)))
        let history = OpenHistory(fileURL: historyFile)
        for (name, daysAgo) in [("Year.pdf", 300), ("Month.pdf", 29), ("Clients/Week.pdf", 6), ("Today.pdf", 0)] {
            let day = try XCTUnwrap(calendar.date(byAdding: .day, value: -daysAgo, to: calendar.startOfDay(for: now)))
            history.fileOpened(try makeFile(name), at: day)
        }
        func listed(_ period: SearchedPeriod, in folder: OpenedFolder? = nil) -> [String] {
            history.listedFiles(starredOnly: false, includingMissing: false, folder: folder,
                                openedSince: period.start(now: now, calendar: calendar)).map(\.name)
        }
        XCTAssertEqual(listed(.anyTime).count, 4)
        XCTAssertEqual(listed(.today), ["Today"])
        XCTAssertEqual(listed(.past7Days), ["Today", "Week"])
        XCTAssertEqual(listed(.past30Days), ["Today", "Week", "Month"])
        XCTAssertEqual(listed(.pastYear).count, 4)
        let clients = try XCTUnwrap(history.folders.first { $0.name == "Clients" })
        XCTAssertEqual(listed(.anyTime, in: clients), ["Week"])
        XCTAssertEqual(listed(.today, in: clients), [])
    }

    /// The latest search is first and there once, a few are kept, and they are there after a restart.
    func testRecentSearches() throws {
        let suite = UUID().uuidString, defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let recent = RecentSearches(defaults: defaults)
        for words in ["rent", "plan", ""] { recent.note(RecentSearch(words: words)) }
        // The same words again, now narrowed down.
        let narrowed = RecentSearch(words: "RENT", folder: .init(path: "/A/Clients", name: "Clients"), period: .past7Days)
        recent.note(narrowed)
        XCTAssertEqual(recent.searches, [narrowed, RecentSearch(words: "plan")])
        XCTAssertEqual(RecentSearches(defaults: defaults).searches, recent.searches)
        recent.remove(narrowed)
        XCTAssertEqual(recent.searches.map(\.words), ["plan"])
        for number in 1...RecentSearches.limit { recent.note(RecentSearch(words: "\(number)")) }
        XCTAssertEqual(recent.searches.count, RecentSearches.limit)
        XCTAssertFalse(recent.searches.contains { $0.words == "plan" })
        recent.removeAll()
        XCTAssertEqual(RecentSearches(defaults: defaults).searches, [])
        // Kept before the conditions were.
        defaults.set(["rent", "plan"], forKey: "recentSearches")
        XCTAssertEqual(RecentSearches(defaults: defaults).searches, [RecentSearch(words: "rent"), RecentSearch(words: "plan")])
    }

    /// The headings of the list: each day under the first that has it, by the day the person's week starts on.
    func testListIsPartedByPeriods() throws {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = try XCTUnwrap(TimeZone(identifier: "Asia/Tokyo"))
        calendar.firstWeekday = 2
        func at(_ month: Int, _ day: Int, _ hour: Int) throws -> TimeInterval {
            try XCTUnwrap(calendar.date(from: DateComponents(year: 2026, month: month, day: day, hour: hour))).timeIntervalSince(time)
        }
        // A Thursday; its week began on Monday the 14th.
        let now = time + (try at(12, 17, 10))
        var pinned = entry("/Pinned.pdf", [try at(3, 1, 9)])
        pinned.isPinned = true
        let files = [
            pinned, entry("/Later.pdf", [try at(12, 17, 11)]), entry("/Morning.pdf", [try at(12, 17, 0)]),
            entry("/Yesterday.pdf", [try at(12, 16, 23)]), entry("/Monday.pdf", [try at(12, 14, 0)]),
            entry("/Sunday.pdf", [try at(12, 13, 23)]), entry("/November.pdf", [try at(11, 30, 23)]),
        ]
        func parted() -> [String] {
            OpenHistory.periods(of: files, now: now, calendar: calendar).map { "\($0.period): \($0.files.map(\.name).joined(separator: " "))" }
        }
        XCTAssertEqual(parted(), ["pinned: Pinned", "today: Later Morning", "yesterday: Yesterday", "thisWeek: Monday",
                                  "thisMonth: Sunday", "earlier: November"])
        calendar.firstWeekday = 1
        XCTAssertEqual(parted(), ["pinned: Pinned", "today: Later Morning", "yesterday: Yesterday", "thisWeek: Monday Sunday",
                                  "earlier: November"])
    }

    /// A history written before there were stars and pins is read, not taken for a damaged one.
    func testHistoryWithoutStarsAndPinsIsRead() throws {
        struct EarlierFile: Encodable {
            var id = UUID(), bookmark = Data(), path = "/Old.pdf", openedTimes = [Date(timeIntervalSinceReferenceDate: 0)]
        }
        try FileManager.default.createDirectory(at: historyFile.deletingLastPathComponent(), withIntermediateDirectories: true)
        try PropertyListEncoder().encode([EarlierFile()]).write(to: historyFile)
        let file = try XCTUnwrap(OpenHistory(fileURL: historyFile).files.first)
        XCTAssertEqual(file.name, "Old")
        XCTAssertFalse(file.isStarred || file.isPinned)
        XCTAssertEqual(file.memo, "")
    }

    /// Neither the limit nor merging two entries of one file loses a star or a pin.
    func testMarkedFilesSurviveLimitAndMerging() {
        var starred = entry("/starred.pdf", [1, 2]), pinned = entry("/pinned.pdf", [3])
        starred.isStarred = true
        pinned.isPinned = true
        let plain = entry("/plain.pdf", [4]), recent = entry("/recent.pdf", [5, 6])
        let kept = OpenHistory.tidied([starred, pinned, plain, recent], limit: 2)
        XCTAssertEqual(kept.map(\.path), ["/recent.pdf", "/pinned.pdf", "/starred.pdf"])
        XCTAssertEqual(kept.last?.openedTimes, [time + 2])

        let merged = OpenHistory.tidied([starred, entry("/starred.pdf", [7])], limit: 10)
        XCTAssertEqual(merged.map(\.isStarred), [true])
    }


    /// The clock in Greenwich, so that the times below read the same on every Mac.
    private var greenwich: Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "GMT")!
        return calendar
    }

    /// An hour either side of the clock time counts on any day, and across midnight.
    func testAtThisTimeCountsTheHourAroundTheClockTime() {
        let hour: TimeInterval = 60 * 60, day = 24 * hour
        // `time` is midnight; now is 23:30 some days later.
        let now = time + 9 * day + 23.5 * hour
        let files = [
            entry("/Night.pdf", [0.3 * hour, day + 23 * hour, 2 * day + 22.6 * hour]),  // 0:18, 23:00, 22:36
            entry("/Late.pdf", [22.4 * hour]),                                           // 22:24: 66 minutes before
            entry("/Morning.pdf", [9 * hour, day + 9 * hour, 2 * day + 9 * hour]),
        ]
        let shelf = OpenHistory.oftenOpenedAtThisTime(files, now: now, calendar: greenwich)
        XCTAssertEqual(shelf.map(\.name), ["Night"])
    }

    /// The last 30 days count, the most opened first; with as many, the one opened last.
    func testLatelyCountsThirtyDaysMostFirst() {
        let day: TimeInterval = 24 * 60 * 60
        let now = time + 100 * day
        let files = [
            entry("/Old.pdf", [10 * day, 20 * day, 30 * day, 69 * day]),   // all longer ago than 30 days
            entry("/Twice.pdf", [80 * day, 90 * day]),
            entry("/AlsoTwice.pdf", [71 * day, 95 * day]),
            entry("/Once.pdf", [99 * day]),
            entry("/Edge.pdf", [70 * day]),                                // exactly 30 days ago
        ]
        let shelf = OpenHistory.oftenOpenedLately(files, now: now)
        XCTAssertEqual(shelf.map(\.name), ["AlsoTwice", "Twice", "Once", "Edge"])
    }

    /// A shelf holds five, and a missing file is not on it.
    func testShelfHoldsFiveAndLeavesOutMissingFiles() async throws {
        let history = OpenHistory(fileURL: historyFile)
        // One time for all six: taken anew for each, a slow moment would change their order.
        let now = Date.now
        for index in 1...6 { history.fileOpened(try makeFile("File \(index).pdf"), at: now - Double(index)) }
        XCTAssertEqual(history.oftenOpenedLately().map(\.name), ["File 1", "File 2", "File 3", "File 4", "File 5"])

        try FileManager.default.removeItem(at: folder.appending(path: "File 1.pdf"))
        await history.followMovedFiles()
        XCTAssertEqual(history.oftenOpenedLately().map(\.name), ["File 2", "File 3", "File 4", "File 5", "File 6"])
        let atThisTime = history.oftenOpenedAtThisTime()
        XCTAssertFalse(atThisTime.map(\.name).contains("File 1"))
        XCTAssertEqual(atThisTime.count, 5)
    }

    /// A file shown on a shelf above is left out, and the next one takes its place.
    func testShelfLeavesOutFilesShownAbove() throws {
        let history = OpenHistory(fileURL: historyFile)
        let now = Date.now
        for index in 1...7 { history.fileOpened(try makeFile("File \(index).pdf"), at: now - Double(index)) }
        let shownAbove = Set(history.files.filter { ["File 1", "File 3"].contains($0.name) }.map(\.id))
        let left = ["File 2", "File 4", "File 5", "File 6", "File 7"]
        XCTAssertEqual(history.oftenOpenedAtThisTime(now: now, shownAbove: shownAbove).map(\.name), left)
        XCTAssertEqual(history.oftenOpenedLately(now: now, shownAbove: shownAbove).map(\.name), left)
    }

    /// A day is counted in the person's calendar: a minute either side of midnight is two days.
    func testOpeningsPerDayFollowTheCalendarsMidnight() {
        let minute: TimeInterval = 60, day: TimeInterval = 24 * 60 * 60
        // `time` is midnight in Greenwich; in Tokyo it is nine in the morning.
        let files = [
            entry("/A.pdf", [day - minute, day + minute, day + 2 * minute]),
            entry("/B.pdf", [day - 2 * minute]),
        ]
        let greenwichDays = OpenHistory.openingsPerDay(files, calendar: greenwich)
        XCTAssertEqual(greenwichDays, [time: 2, time + day: 2])
        var tokyo = greenwich
        tokyo.timeZone = TimeZone(identifier: "Asia/Tokyo")!
        // Midnight in Greenwich is 9:00 in Tokyo: all four fall on one Tokyo day.
        XCTAssertEqual(OpenHistory.openingsPerDay(files, calendar: tokyo).values.sorted(), [4])
    }

    /// The documents of one day, the last opened that day first, and none from other days.
    func testFilesOpenedOnADay() {
        let hour: TimeInterval = 60 * 60, day = 24 * hour
        let files = [
            entry("/Morning.pdf", [2 * day + 9 * hour, 5 * day]),       // opened later on another day
            entry("/Evening.pdf", [2 * day + 18 * hour]),
            entry("/Other.pdf", [3 * day + 9 * hour]),
        ]
        let opened = OpenHistory.files(files, openedOn: time + 2 * day, calendar: greenwich)
        XCTAssertEqual(opened.map(\.name), ["Evening", "Morning"])
    }

    /// Choosing a day leaves its files in the list. By the date opened they go by their last opening on that
    /// day, whatever was opened again since; pins, stars and the other orders work as ever.
    func testListIsNarrowedDownToADay() throws {
        let hour: TimeInterval = 60 * 60, day = 24 * hour
        let history = OpenHistory(fileURL: historyFile)
        for (name, opened) in [("C.pdf", 9 * hour), ("A.pdf", 12 * hour), ("B.pdf", 18 * hour), ("Other.pdf", day + hour), ("C.pdf", 2 * day)] {
            history.fileOpened(try makeFile(name), at: time + opened)
        }
        func listed(_ dayStart: Date, starredOnly: Bool = false, _ order: ListOrder = .lastOpened) -> [String] {
            history.listedFiles(starredOnly: starredOnly, includingMissing: true, openedOn: dayStart, calendar: greenwich, order: order).map(\.name)
        }
        XCTAssertEqual(listed(time), ["B", "A", "C"])
        XCTAssertEqual(listed(time, .name), ["A", "B", "C"])
        XCTAssertEqual(listed(time + 2 * day), ["C"])
        XCTAssertEqual(listed(time + 3 * day), [])
        let a = try XCTUnwrap(history.files.first { $0.name == "A" })
        history.togglePin(a)
        history.toggleStar(a)
        XCTAssertEqual(listed(time), ["A", "B", "C"])
        XCTAssertEqual(listed(time, starredOnly: true), ["A"])
    }

    /// The activity history holds the weeks asked for, whole but for the days after today, each day in the
    /// place of its weekday, also across the day in March that has 23 hours in New York.
    func testActivityHistoryHoldsWholeWeeksUpToToday() throws {
        var newYork = Calendar(identifier: .gregorian)
        newYork.timeZone = try XCTUnwrap(TimeZone(identifier: "America/New_York"))
        for firstWeekday in [1, 2] {
            newYork.firstWeekday = firstWeekday
            // A week of last days, so that today falls on every weekday once.
            for dayOfApril in 1...7 {
                let now = try XCTUnwrap(newYork.date(from: DateComponents(year: 2026, month: 4, day: dayOfApril, hour: 15)))
                let weeks = OpenHistory.activityHistoryWeeks(13, now: now, calendar: newYork)
                let days = weeks.flatMap { $0 }.compactMap { $0 }
                XCTAssertEqual(weeks.count, 13)
                XCTAssertEqual(days.count, 12 * 7 + (newYork.component(.weekday, from: now) - firstWeekday + 7) % 7 + 1)
                XCTAssertEqual(days.last, newYork.startOfDay(for: now))
                for (day, next) in zip(days, days.dropFirst()) {
                    XCTAssertEqual(newYork.dateComponents([.day], from: day, to: next).day, 1)
                }
                for week in weeks {
                    XCTAssertEqual(week.count, 7)
                    for (place, day) in week.enumerated() {
                        guard let day else { continue }
                        XCTAssertEqual(newYork.component(.weekday, from: day), (firstWeekday - 1 + place) % 7 + 1)
                    }
                }
            }
        }
    }

    /// Further back come the weeks right before, none of them twice or left out, and the week of a day is
    /// found on whichever day it starts.
    func testActivityHistoryGoesBack() throws {
        var newYork = Calendar(identifier: .gregorian)
        newYork.timeZone = try XCTUnwrap(TimeZone(identifier: "America/New_York"))
        for firstWeekday in [1, 2] {
            newYork.firstWeekday = firstWeekday
            for dayOfApril in 1...7 {
                let now = try XCTUnwrap(newYork.date(from: DateComponents(year: 2026, month: 4, day: dayOfApril, hour: 15)))
                let all = OpenHistory.activityHistoryWeeks(60, now: now, calendar: newYork)
                let earlier = OpenHistory.activityHistoryWeeks(20, endingWeeksBack: 40, now: now, calendar: newYork)
                XCTAssertEqual(earlier, Array(all.prefix(20)))
                for (index, week) in all.enumerated() {
                    for day in week.compactMap({ $0 }) {
                        XCTAssertEqual(OpenHistory.weeksBack(to: day, now: now, calendar: newYork), 59 - index)
                    }
                }
                XCTAssertEqual(OpenHistory.weeksBack(to: now + 30 * 86_400, now: now, calendar: newYork), 0)
            }
        }
    }

    /// The day goes by the calendar's midnight, not by the hours that have passed.
    func testDaysAreSaidShortly() throws {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = try XCTUnwrap(TimeZone(identifier: "Asia/Tokyo"))
        func time(_ year: Int, _ month: Int, _ day: Int, _ hour: Int, _ minute: Int = 0) throws -> Date {
            try XCTUnwrap(calendar.date(from: DateComponents(year: year, month: month, day: day, hour: hour, minute: minute)))
        }
        let now = try time(2027, 1, 2, 0, 30)
        func said(_ time: Date) -> OpenHistory.DaySaid { OpenHistory.daySaid(of: time, now: now, calendar: calendar) }
        XCTAssertEqual(said(try time(2027, 1, 2, 0)), .today)
        XCTAssertEqual(said(try time(2027, 1, 1, 23, 59)), .yesterday)
        XCTAssertEqual(said(try time(2027, 1, 1, 0)), .yesterday)
        XCTAssertEqual(said(try time(2026, 12, 31, 23, 59)), .inAnotherYear)
        XCTAssertEqual(OpenHistory.daySaid(of: try time(2026, 12, 31, 9), now: try time(2027, 1, 1, 9), calendar: calendar), .yesterday)
        XCTAssertEqual(OpenHistory.daySaid(of: try time(2027, 1, 1, 9), now: try time(2027, 1, 3, 9), calendar: calendar), .inThisYear)
        // The clock was set back since: the time is told in full rather than as a day it is not.
        XCTAssertEqual(said(try time(2027, 1, 3, 9)), .inThisYear)
    }

    /// Only folders that share a name say where they are, with as little as tells them apart.
    func testPlacesTellFoldersOfTheSameNameApart() {
        func places(_ paths: String...) -> [String: String] {
            OpenedFolder.placesTellingApart(paths.map { OpenedFolder(path: $0) })
        }
        XCTAssertEqual(places("/a/Work/Papers", "/a/Home/Bills"), [:])
        XCTAssertEqual(places("/a/Work/Papers", "/a/Home/Papers", "/a/Home/Bills"),
                       ["/a/Work/Papers": "Work", "/a/Home/Papers": "Home"])
        XCTAssertEqual(places("/a/Work/2025/Papers", "/a/Home/2025/Papers", "/a/Home/2026/Papers"),
                       ["/a/Work/2025/Papers": "Work/2025", "/a/Home/2025/Papers": "Home/2025", "/a/Home/2026/Papers": "2026"])
        // One inside a folder of the same name, and one with nothing above it.
        XCTAssertEqual(places("/Papers", "/Papers/Papers"), ["/Papers/Papers": "Papers"])
        // An app's own folder is in one with a number for its name, which says nothing.
        let app = "/a/\(UUID().uuidString)/Documents"
        XCTAssertEqual(places(app, "/a/Work/Documents", app + "/Papers", "/a/Work/Papers"),
                       ["/a/Work/Documents": "Work", app + "/Papers": "Documents", "/a/Work/Papers": "Work"])
    }

    /// The activity history's steps are fixed, not matched to the busiest day.
    func testUsageLevelsAreFixedSteps() {
        XCTAssertEqual([0, 1, 2, 3, 5, 6, 9, 10, 40].map { OpenHistory.usageLevel(openings: $0) },
                       [0, 1, 1, 2, 2, 3, 3, 4, 4])
    }
    /// The oldest openings go first, and a file goes with its last one.
    func testLimitDropsTheOldestOpenings() {
        let files = [entry("/a.pdf", [1, 4]), entry("/b.pdf", [2]), entry("/c.pdf", [3, 5])]
        let tidied = OpenHistory.tidied(files, limit: 3)
        XCTAssertEqual(tidied.map(\.path), ["/c.pdf", "/a.pdf"])
        XCTAssertEqual(tidied.map(\.openedTimes), [[time + 3, time + 5], [time + 4]])
        XCTAssertEqual(OpenHistory.tidied(files, limit: 5).map(\.path), ["/c.pdf", "/a.pdf", "/b.pdf"])
    }

    /// The page last read is kept with the file, also through a rename and a relaunch, and is handed
    /// once to the window that the Lounge opens.
    func testPageLastReadIsKeptAndHandedOutOnce() throws {
        let report = try makeFile("Report.pdf")
        let history = OpenHistory(fileURL: historyFile)
        history.fileOpened(report, at: time)
        XCTAssertNil(history.files.first?.lastPageIndex)
        history.filePageChanged(report, to: 11, of: 12)
        history.fileOpened(report, at: time + 1)

        let relaunched = OpenHistory(fileURL: historyFile)
        let file = try XCTUnwrap(relaunched.files.first)
        XCTAssertEqual(file.lastPageIndex, 11)
        XCTAssertEqual(file.pageCount, 12)
        XCTAssertNil(relaunched.takePlaceToGoOnFrom(of: report), "only the Lounge goes on reading")
        relaunched.goOnReading(file, at: report)
        XCTAssertEqual(relaunched.takePlaceToGoOnFrom(of: report)?.pageIndex, 11)
        XCTAssertNil(relaunched.takePlaceToGoOnFrom(of: report))
    }

    /// The number of pages is noted anew at the same page: a history from before has none, and pages
    /// can be added or removed.
    func testPageCountFollowsTheDocument() throws {
        let report = try makeFile("Report.pdf")
        let history = OpenHistory(fileURL: historyFile)
        history.fileOpened(report, at: time)
        history.filePageChanged(report, to: 4, of: 12)
        history.filePageChanged(report, to: 4, of: 10)
        XCTAssertEqual(OpenHistory(fileURL: historyFile).files.first?.pageCount, 10)
    }

    /// The shelf of documents read in part leaves out those not begun, read to the end, or without a
    /// known number of pages.
    func testFilesToContinueReading() throws {
        let history = OpenHistory(fileURL: historyFile)
        for (index, (page, count)) in [(0, 9), (1, 9), (7, 9), (8, 9)].enumerated() {
            let file = try makeFile("File \(index).pdf")
            history.fileOpened(file, at: time + Double(index))
            history.filePageChanged(file, to: page, of: count)
        }
        history.fileOpened(try makeFile("Unread.pdf"), at: time + 9)
        XCTAssertEqual(history.filesToContinueReading().map(\.name), ["File 2", "File 1"])
    }

    /// A document taken off the shelf keeps its page and stays off it, until it is read on.
    func testTakenOffContinueReadingUntilReadOn() throws {
        let history = OpenHistory(fileURL: historyFile)
        let report = try makeFile("Report.pdf")
        history.fileOpened(report, at: time)
        history.filePageChanged(report, to: 3, of: 9)
        history.setOffContinueReading(true, Set(history.filesToContinueReading().map(\.id)))

        let relaunched = OpenHistory(fileURL: historyFile)
        XCTAssertTrue(relaunched.filesToContinueReading().isEmpty)
        XCTAssertEqual(relaunched.files.first?.lastPageIndex, 3)
        // Opened again and closed at the same page, it was not read on.
        relaunched.fileOpened(report, at: time + 1)
        relaunched.filePageChanged(report, to: 3, of: 9)
        XCTAssertTrue(relaunched.filesToContinueReading().isEmpty)
        relaunched.filePageChanged(report, to: 4, of: 9)
        XCTAssertEqual(relaunched.filesToContinueReading().map(\.name), ["Report"])
    }

    /// Undo puts a file back on the shelf, and Redo takes it off again.
    func testTakingOffContinueReadingIsUndone() throws {
        let history = OpenHistory(fileURL: historyFile)
        let report = try makeFile("Report.pdf")
        history.fileOpened(report, at: time)
        history.filePageChanged(report, to: 3, of: 9)
        let undoManager = UndoManager()
        history.takeOffContinueReading(Set(history.files.map(\.id)), undoManager: undoManager)
        XCTAssertTrue(history.filesToContinueReading().isEmpty)
        undoManager.undo()
        XCTAssertEqual(history.filesToContinueReading().map(\.name), ["Report"])
        undoManager.redo()
        XCTAssertTrue(history.filesToContinueReading().isEmpty)
    }

    /// A file not found that the person shows the place of keeps what is known of it, also where the
    /// file there was opened since.
    func testFileChosenAgain() async throws {
        let history = OpenHistory(fileURL: historyFile)
        let report = try makeFile("Report.pdf")
        history.fileOpened(report, at: time)
        history.filePageChanged(report, to: 3, of: 9)
        history.toggleStar(try XCTUnwrap(history.files.first))
        try FileManager.default.removeItem(at: report)
        await history.followMovedFiles()
        let missing = try XCTUnwrap(history.files.first)
        XCTAssertEqual(history.missingFiles, [missing.id])

        let copy = try makeFile("Copy.pdf")
        history.fileOpened(copy, at: time + 1)
        history.fileChosenAgain(missing, at: copy)
        XCTAssertEqual(history.files.map(\.name), ["Copy"])
        let file = try XCTUnwrap(history.files.first)
        XCTAssertTrue(file.isStarred)
        XCTAssertEqual(file.lastPageIndex, 3)
        XCTAssertEqual(file.openedTimes, [time, time + 1])
        XCTAssertTrue(history.missingFiles.isEmpty)
        XCTAssertEqual(OpenHistory.location(of: file)?.path, copy.path)
    }

    /// Going on is offered only where there is something to go on with.
    func testPageToOffer() async throws {
        let history = OpenHistory(fileURL: historyFile)
        let report = try makeFile("Report.pdf")
        history.fileOpened(report, at: time)
        let unread = await history.pageToOffer(for: report, of: 9)
        XCTAssertNil(unread)
        history.filePageChanged(report, to: 3, of: 9)
        let begun = await history.pageToOffer(for: report, of: 9)
        XCTAssertEqual(begun, 3)
        // The file has only four pages now: the page is its last.
        let atEnd = await history.pageToOffer(for: report, of: 4)
        XCTAssertNil(atEnd)

        // Renamed outside the app, it is a new file until it is recognized.
        let renamed = folder.appending(path: "Renamed.pdf")
        try FileManager.default.moveItem(at: report, to: renamed)
        history.fileOpened(renamed, at: time + 1)
        let afterRename = await history.pageToOffer(for: renamed, of: 9)
        XCTAssertEqual(afterRename, 3)
    }

    /// A place found in a document goes to its window whether that is open already or still opens, and
    /// each time it is chosen.
    func testChosenPlaceInADocument() throws {
        let history = OpenHistory(fileURL: historyFile)
        let report = try makeFile("Report.pdf")
        history.startReading(report, at: .init(pageIndex: 5, foundText: "rent"))
        let first = history.chosenPlace
        XCTAssertEqual(first?.place.pageIndex, 5)
        XCTAssertEqual(first?.path, report.path)
        XCTAssertEqual(history.takePlaceToGoOnFrom(of: report), .init(pageIndex: 5, foundText: "rent"))
        XCTAssertNil(history.takePlaceToGoOnFrom(of: report))
        history.startReading(report, at: .init(pageIndex: 5, foundText: "rent"))
        XCTAssertNotEqual(history.chosenPlace, first)
    }

    /// A pinned folder comes first, after a relaunch too. The pin goes along when the folder is renamed,
    /// but not when only a file is moved out of it.
    func testPinnedFolderComesFirstAndIsFollowed() async throws {
        for name in ["Work", "Home", "Other"] {
            try FileManager.default.createDirectory(at: folder.appending(path: name), withIntermediateDirectories: true)
        }
        let history = OpenHistory(fileURL: historyFile)
        for (index, name) in ["Work/A.pdf", "Work/B.pdf", "Home/C.pdf"].enumerated() {
            history.fileOpened(try makeFile(name), at: time + Double(index))
        }
        XCTAssertEqual(history.folders.map(\.name), ["Home", "Work"])
        history.togglePin(try XCTUnwrap(history.folders.last))
        XCTAssertEqual(history.folders.map(\.name), ["Work", "Home"])

        let relaunched = OpenHistory(fileURL: historyFile)
        XCTAssertEqual(relaunched.folders.map(\.name), ["Work", "Home"])
        try FileManager.default.moveItem(at: folder.appending(path: "Work/A.pdf"), to: folder.appending(path: "Other/A.pdf"))
        await relaunched.followMovedFiles()
        XCTAssertEqual(relaunched.folders.filter(relaunched.isPinned).map(\.name), ["Work"])

        try FileManager.default.moveItem(at: folder.appending(path: "Work"), to: folder.appending(path: "Job"))
        await relaunched.followMovedFiles()
        XCTAssertEqual(relaunched.folders.filter(relaunched.isPinned).map(\.name), ["Job"])
        relaunched.togglePin(try XCTUnwrap(relaunched.folders.first))
        XCTAssertEqual(relaunched.folders.filter(relaunched.isPinned).count, 0)
    }

    /// A history written before pages were kept can still be read.
    func testHistoryWithoutPagesIsRead() throws {
        let history = OpenHistory(fileURL: historyFile)
        history.fileOpened(try makeFile("Old.pdf"), at: time)
        let written = try PropertyListSerialization.propertyList(from: Data(contentsOf: historyFile), format: nil)
        let entry = try XCTUnwrap((written as? [[String: Any]])?.first)
        XCTAssertNil(entry["lastPageIndex"])
        XCTAssertNil(entry["pageCount"])
        let relaunched = OpenHistory(fileURL: historyFile)
        XCTAssertEqual(relaunched.files.map(\.name), ["Old"])
    }

    /// For several files at once, the star goes to all unless all have it.
    func testMarkingSeveralFiles() throws {
        let history = OpenHistory(fileURL: historyFile)
        for name in ["A.pdf", "B.pdf", "C.pdf"] { history.fileOpened(try makeFile(name), at: time) }
        let two = history.files.filter { $0.name != "C" }
        history.toggleStar(two[0])
        history.toggleMark(\.isStarred, on: two)
        XCTAssertEqual(Set(history.files.filter(\.isStarred).map(\.name)), ["A", "B"])
        history.toggleMark(\.isStarred, on: two)
        XCTAssertTrue(history.files.allSatisfy { !$0.isStarred })
    }
}
