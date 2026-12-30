import XCTest
@testable import KaruwazaPDF

/// What the menu of a file in the Lounge has, and what of it is one step further.
@MainActor
final class LoungeFileMenuTests: XCTestCase {
    private var chosen: [String] = []

    private func menuGroups(of files: [OpenedFile]) -> [LoungeFileActions.MenuGroup] {
        func note(_ name: String) -> ([OpenedFile]) -> Void { { [weak self] _ in self?.chosen.append(name) } }
        func noteOne(_ name: String) -> (OpenedFile) -> Void { { [weak self] _ in self?.chosen.append(name) } }
        let commands = LoungeFileCommands(openAll: note("open"), openAllInNewWindow: note("new window"), preview: note("preview"), showInfo: noteOne("info"),
                                          share: note("share"), remove: note("remove"), stopKeeping: { [weak self] in self?.chosen += $0.map(\.path) }, takeOffContinueReading: note("take off"), chooseAgain: noteOne("choose again"),
                                          rename: noteOne("rename"), move: note("move"), duplicate: note("duplicate"), combine: note("combine"),
                                          putInTrash: note("trash"), writeMemo: noteOne("memo"), removeMemo: noteOne("remove memo"))
        return LoungeFileActions(files: files, commands: commands).menuGroups
    }

    private func symbols(_ actions: [LoungeFileAction]) -> [String] { actions.map(\.symbol) }

    private func file(_ name: String, memo: String = "") -> OpenedFile {
        var file = OpenedFile(bookmark: Data(), path: "/Papers/\(name).pdf", openedTimes: [.now])
        file.memo = memo
        return file
    }

    func testMenuOfOneFile() {
        let groups = menuGroups(of: [file("One")])
        XCTAssertEqual(groups.map { symbols($0.actions) }, [["macwindow.badge.plus"], ["eye", "square.and.arrow.up", "folder"],
                                                            ["star", "pin", "note.text"], ["clock.badge.xmark", "eye.slash", "trash"]])
        XCTAssertEqual(groups.map { symbols($0.fileActions) }, [[], [], ["info.circle", "pencil", "folder", "plus.square.on.square", "doc.on.clipboard"], []])
        groups.flatMap(\.fileActions).prefix(4).forEach { $0.perform() }
        XCTAssertEqual(chosen, ["info", "rename", "move", "duplicate"])
        chosen = []
        groups[3].actions[1].perform()
        XCTAssertEqual(chosen, ["/Papers"])
        XCTAssertTrue(String(localized: groups[3].actions[1].title).contains("“Papers”"))
    }

    func testMenuOfSeveralFiles() {
        let groups = menuGroups(of: [file("One", memo: "Send back"), file("Two")])
        XCTAssertEqual(groups.map { symbols($0.actions) }, [["doc.on.doc", "macwindow.badge.plus"], ["eye", "square.and.arrow.up", "folder", "rectangle.stack"],
                                                            ["star", "pin"], ["clock.badge.xmark", "eye.slash", "trash"]])
        XCTAssertEqual(groups.flatMap { symbols($0.fileActions) }, ["folder", "plus.square.on.square", "doc.on.clipboard"])
    }

    /// The history keeps no marks for it, but the file is there to be renamed or moved.
    func testMenuOfAFileThatIsNotInTheHistory() {
        let groups = menuGroups(of: [OpenedFile(notInHistoryAt: URL(filePath: "/Papers/Other.pdf"))])
        XCTAssertEqual(groups.map { symbols($0.actions) }, [["macwindow.badge.plus"], ["eye", "square.and.arrow.up", "folder"], [], ["trash"]])
        XCTAssertEqual(groups[2].fileActions.count, 5)
    }
}
