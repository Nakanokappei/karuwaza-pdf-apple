#if os(macOS)
import AppKit
import PDFKit
import XCTest
@testable import KaruwazaPDF

/// The windows of tabs (TabbedWindow.swift, TabDragging.swift, TabbedWindowRestoration.swift), as
/// far as they can be told without a screen: where a file tab goes when it is dropped, what is left
/// behind, and which tabs a window brings back after Quit.
@MainActor
final class WindowTabsTests: XCTestCase {
    private var controllers: [TabbedWindowController] = []
    private var folder: URL!

    override func setUp() async throws {
        folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    }

    override func tearDown() async throws {
        for controller in controllers {
            for tab in controller.tabs.fileTabs { tab.document?.close() }
            controller.window?.close()
        }
        controllers = []
        try FileManager.default.removeItem(at: folder)
    }

    /// A window not shown on the screen.
    private func makeWindow() -> TabbedWindowController {
        let controller = TabbedWindowController()
        controllers.append(controller)
        return controller
    }

    /// A PDF with one page on disk, with a password if one is given.
    private func makeFile(_ name: String, password: String? = nil) throws -> URL {
        let document = PDFDocument()
        document.insert(PDFPage(), at: 0)
        let url = folder.appendingPathComponent(name)
        let options: [PDFDocumentWriteOption: Any] = password.map {
            [.userPasswordOption: $0, .ownerPasswordOption: $0 + "-owner"]
        } ?? [:]
        guard document.write(to: url, withOptions: options) else { throw CocoaError(.fileWriteUnknown) }
        return url
    }

    /// Opens a file as a tab of a window.
    private func open(_ url: URL, in controller: TabbedWindowController) throws -> TabbedDocument {
        let document = try XCTUnwrap(NSDocumentController.shared.makeDocument(withContentsOf: url, ofType: "com.adobe.pdf")
            as? TabbedDocument)
        NSDocumentController.shared.addDocument(document)
        controller.add(document.tab)
        return document
    }

    /// The state a window writes for after Quit, read by a new window.
    private func bringBack(_ controller: TabbedWindowController) throws -> TabbedWindowController {
        let archiver = NSKeyedArchiver(requiringSecureCoding: true)
        controller.window(try XCTUnwrap(controller.window), willEncodeRestorableState: archiver)
        let state = archiver.encodedData
        for tab in controller.tabs.fileTabs { tab.document?.close() }
        let restored = makeWindow()
        let unarchiver = try NSKeyedUnarchiver(forReadingFrom: state)
        restored.window(try XCTUnwrap(restored.window), didDecodeRestorableState: unarchiver)
        return restored
    }

    /// A change stays out of the file until Save, so that closing has something to ask about.
    func testOnlySaveWritesTheFile() async throws {
        let url = try makeFile("a.pdf"), before = try Data(contentsOf: url)
        let document = try open(url, in: makeWindow())
        document.updateChangeCount(.changeDone)
        XCTAssertTrue(document.isDocumentEdited && document.tab.isEdited)
        XCTAssertFalse(TabbedDocument.autosavesInPlace)
        XCTAssertTrue(TabbedDocument.preservesVersions)
        // AppKit saved in place some seconds after a change.
        try await Task.sleep(for: .seconds(8))
        XCTAssertTrue(document.isDocumentEdited)
        let after = try Data(contentsOf: url)
        XCTAssertEqual(after, before)
        let failure: (any Error)? = await withCheckedContinuation { done in
            document.save(to: url, ofType: "com.adobe.pdf", for: .saveOperation) { done.resume(returning: $0) }
        }
        XCTAssertNil(failure)
        XCTAssertFalse(document.isDocumentEdited || document.tab.isEdited)
    }

    /// A change that cannot be added to the file leaves it as it is: Save says so and asks for another name,
    /// and the file saved under that name is then saved like any other.
    func testAFileThatWouldBeWrittenAnewIsSavedOnlyUnderAnotherName() async throws {
        func save(_ document: TabbedDocument, to url: URL, for operation: NSDocument.SaveOperationType) async -> (any Error)? {
            await withCheckedContinuation { done in
                document.save(to: url, ofType: "com.adobe.pdf", for: operation) { done.resume(returning: $0) }
            }
        }
        let url = try makeFile("a.pdf"), before = try Data(contentsOf: url), controller = makeWindow()
        let document = try open(url, in: controller)
        controller.window?.orderFront(nil)
        XCTAssertFalse(document.tab.file.isOnlyWrittenAnew)
        document.tab.file.pdf.insert(PDFPage(), at: 0)
        document.tab.file.pdf.fileAsRead?.otherChangeWasMade()
        document.updateChangeCount(.changeDone)
        XCTAssertTrue(document.tab.file.isOnlyWrittenAnew)

        // Save, and Cancel in what it says. The delegate is told that nothing was saved, as closing needs to know.
        let answer = SaveAnswer()
        document.save(withDelegate: answer, didSave: #selector(SaveAnswer.document(_:didSave:contextInfo:)), contextInfo: nil)
        try await press(String(localized: "Cancel"), in: controller)
        XCTAssertEqual(answer.isSaved, false)

        // Nor is it written by choosing the file itself in the save panel.
        for operation in [NSDocument.SaveOperationType.saveOperation, .saveAsOperation] {
            let refusal = await save(document, to: url, for: operation)
            XCTAssertNotNil(refusal)
        }
        let after = try Data(contentsOf: url)
        XCTAssertEqual(after, before)
        XCTAssertTrue(document.isDocumentEdited)

        let copy = folder.appendingPathComponent("b.pdf")
        let failure = await save(document, to: copy, for: .saveAsOperation)
        XCTAssertNil(failure)
        XCTAssertEqual(document.fileURL?.lastPathComponent, "b.pdf")
        XCTAssertFalse(document.isDocumentEdited || document.tab.file.isOnlyWrittenAnew)
        XCTAssertEqual(PDFDocument(url: copy)?.pageCount, 2)
        document.tab.file.pdf.insert(PDFPage(), at: 0)
        document.updateChangeCount(.changeDone)
        let second = await save(document, to: copy, for: .saveOperation)
        XCTAssertNil(second)
        XCTAssertEqual(PDFDocument(url: copy)?.pageCount, 3)
        let original = try Data(contentsOf: url)
        XCTAssertEqual(original, before)
    }

    /// Closing leads there as well: AppKit's question, the word on the other name, and the save panel with a
    /// name of its own. Cancel in the panel keeps the document open.
    func testClosingAsksForAnotherName() async throws {
        let url = try makeFile("a.pdf"), controller = makeWindow(), document = try open(url, in: controller)
        controller.window?.orderFront(nil)
        document.tab.file.pdf.insert(PDFPage(), at: 0)
        document.tab.file.pdf.fileAsRead?.otherChangeWasMade()
        document.updateChangeCount(.changeDone)
        let answer = SaveAnswer()
        document.canClose(withDelegate: answer, shouldClose: #selector(SaveAnswer.document(_:shouldClose:contextInfo:)), contextInfo: nil)
        for _ in 0..<100 where controller.window?.attachedSheet == nil { try await Task.sleep(for: .milliseconds(50)) }
        // AppKit's own first button, whatever the language it is in.
        let question = try XCTUnwrap(controller.window?.attachedSheet)
        let save = try XCTUnwrap(question.defaultButtonCell?.controlView as? NSButton)
        save.performClick(nil)
        for _ in 0..<100 where controller.window?.attachedSheet == nil || controller.window?.attachedSheet === question {
            try await Task.sleep(for: .milliseconds(50))
        }
        XCTAssertNil(answer.mayClose)
        try await press(String(localized: "Save As…"), in: controller, waitsUntilGone: false)
        for _ in 0..<100 where !(controller.window?.attachedSheet is NSSavePanel) { try await Task.sleep(for: .milliseconds(50)) }
        let panel = try XCTUnwrap(controller.window?.attachedSheet as? NSSavePanel)
        let copy = String(localized: "\("a") copy")
        XCTAssertTrue(panel.nameFieldStringValue.hasPrefix(copy), panel.nameFieldStringValue)
        panel.cancel(nil)
        for _ in 0..<100 where answer.mayClose == nil { try await Task.sleep(for: .milliseconds(50)) }
        XCTAssertEqual(answer.mayClose, false)
        XCTAssertTrue(document.isDocumentEdited)
    }

    /// Hears from a document whether it was saved, or may close.
    private final class SaveAnswer: NSObject {
        var isSaved: Bool?, mayClose: Bool?
        @objc func document(_ document: NSDocument, shouldClose: Bool, contextInfo: UnsafeMutableRawPointer?) { mayClose = shouldClose }
        @objc func document(_ document: NSDocument, didSave: Bool, contextInfo: UnsafeMutableRawPointer?) { isSaved = didSave }
    }

    /// Browse All Versions leads back to the file as it was before each Save, the first one included,
    /// and lists nothing twice.
    func testSaveKeepsTheVersionBefore() async throws {
        let url = try makeFile("a.pdf"), document = try open(url, in: makeWindow())
        document.tab.file.pdf.fileAsRead?.mayBeWrittenAnew = true
        defer { try? NSFileVersion.removeOtherVersionsOfItem(at: url) }
        var saved = [try Data(contentsOf: url)]
        for _ in 1...2 {
            let pdf = document.tab.file.pdf
            pdf.insert(PDFPage(), at: 0)
            pdf.fileAsRead?.otherChangeWasMade()
            document.updateChangeCount(.changeDone)
            let failure: (any Error)? = await withCheckedContinuation { done in
                document.save(to: url, ofType: "com.adobe.pdf", for: .saveOperation) { done.resume(returning: $0) }
            }
            XCTAssertNil(failure)
            let contents = try Data(contentsOf: url)
            XCTAssertFalse(saved.contains(contents))
            saved.append(contents)
            // AppKit adds the version just saved on a thread of its own, maybe after it has answered.
            try await Task.sleep(for: .seconds(1))
            let versions = try XCTUnwrap(NSFileVersion.otherVersionsOfItem(at: url)).map { try Data(contentsOf: $0.url) }
            for before in saved.dropLast() { XCTAssertEqual(versions.filter { $0 == before }.count, 1) }
            XCTAssertLessThanOrEqual(versions.count, saved.count)
        }
    }

    /// A version AppKit added has the file's date only to the microsecond, and is still known as the file's.
    func testVersionIsKeptOnceDespiteItsLessExactDate() throws {
        let url = try makeFile("a.pdf")
        defer { try? NSFileVersion.removeOtherVersionsOfItem(at: url) }
        for nanoseconds in [564_411_000, 564_411_763] {
            let date = timespec(tv_sec: 1_700_000_000, tv_nsec: nanoseconds)
            XCTAssertEqual(utimensat(AT_FDCWD, url.path, [date, date], 0), 0)
            TabbedDocument.keepVersion(of: url)
        }
        XCTAssertEqual(NSFileVersion.otherVersionsOfItem(at: url)?.count, 1)
    }

    func testTabsMoveWithinTheWindow() throws {
        let window = makeWindow()
        let a = try open(makeFile("a.pdf"), in: window).tab
        let b = try open(makeFile("b.pdf"), in: window).tab
        let c = try open(makeFile("c.pdf"), in: window).tab
        TabDragging.shared.drop(c, on: window, at: 0)
        XCTAssertTrue(window.tabs.fileTabs.elementsEqual([c, a, b], by: ===))
        // Past the last file tab: still left of the Lounge's tab, which is last in the order.
        TabDragging.shared.drop(c, on: window, at: 3)
        XCTAssertTrue(window.tabs.fileTabs.elementsEqual([a, b, c], by: ===))
        XCTAssertNil(window.tabs.order.last ?? nil)
        XCTAssertTrue(window.tabs.selectedTab === c)
    }

    /// The tab bar shows all file tabs while they fit, and else as many as leave room for the menu, the
    /// Lounge's tab and +, the chosen one among them.
    func testTabBarShowsTheTabsThatFit() {
        func layout(_ count: Int, selected: Int?, firstShown: Int = 0) -> TabBar.FileTabLayout {
            TabBar.layout(count: count, selected: selected, firstShown: firstShown, in: 900, leadingInset: 78)
        }
        // 734 points for the tabs: 6 of the least width.
        XCTAssertEqual(layout(6, selected: 0).shown, 0..<6)
        XCTAssertFalse(layout(6, selected: 0).hidesTabs)
        let many = layout(40, selected: 0)
        XCTAssertEqual(many.shown, 0..<5)
        XCTAssertTrue(many.hidesTabs)
        XCTAssertLessThanOrEqual(many.tabWidth * CGFloat(many.shown.count), 734 - 30)
        // Moved only as far as the chosen tab needs, and not at all for one shown already.
        XCTAssertEqual(layout(40, selected: 39).shown, 35..<40)
        XCTAssertEqual(layout(40, selected: 37, firstShown: 35).shown, 35..<40)
        XCTAssertEqual(layout(40, selected: 20, firstShown: 35).shown, 20..<25)
        // The Lounge chosen: they stay as they were. Tabs closed: no room is left empty.
        XCTAssertEqual(layout(40, selected: nil, firstShown: 10).shown, 10..<15)
        XCTAssertEqual(layout(20, selected: nil, firstShown: 35).shown, 15..<20)
    }

    /// The Show Tabs menu scrolls only when the screen has no room for all tabs, a page for a click on a
    /// chevron and as little as needed for the arrow keys.
    func testTabsMenuScrollsWhenTooTall() {
        // Under the tab bar of a window at the top of a 2560 × 1440 screen with the Dock: all 50.
        XCTAssertFalse(TabsMenuRows(count: OpenFileLimit.maximum, roomHeight: 1254).scrolls)
        // 10 rows, with the chevrons and the room around them.
        let rows = TabsMenuRows(count: 50, roomHeight: 290)
        XCTAssertTrue(rows.scrolls)
        XCTAssertEqual(rows.shownCount, 10)
        XCTAssertEqual(rows.first(afterPage: 1, from: 0), 9)
        XCTAssertEqual(rows.first(afterPage: 1, from: 36), 40)
        XCTAssertEqual(rows.first(afterPage: -1, from: 4), 0)
        XCTAssertEqual(rows.first(showing: 10, from: 0), 1)
        XCTAssertEqual(rows.first(showing: 5, from: 0), 0)
        XCTAssertEqual(rows.first(showing: 3, from: 9), 3)
    }

    /// No file is opened past the limit, and the person is told once, however many there were. The
    /// windows of before Quit come back whole.
    func testNoMoreFilesAreOpenedThanTheLimit() async throws {
        var timesTold = 0
        let tell = OpenFileLimit.tell
        OpenFileLimit.tell = { timesTold += 1 }
        defer { OpenFileLimit.tell = tell }
        let window = makeWindow()
        let first = try open(makeFile("first.pdf"), in: window)
        // The others need no tab to count, and are quicker without.
        let others = (NSDocumentController.shared.documents.count..<OpenFileLimit.maximum).map { _ in TabbedDocument() }
        others.forEach(NSDocumentController.shared.addDocument)
        defer { others.forEach { $0.close() } }
        let extra = try makeFile("extra.pdf"), another = try makeFile("another.pdf")
        for url in [extra, another] {
            XCTAssertThrowsError(try NSDocumentController.shared.makeDocument(withContentsOf: url, ofType: "com.adobe.pdf")) {
                XCTAssertEqual(($0 as? CocoaError)?.code, .userCancelled)
            }
        }
        XCTAssertEqual(NSDocumentController.shared.documents.count, OpenFileLimit.maximum)
        try await Task.sleep(for: .milliseconds(100))
        XCTAssertEqual(timesTold, 1)
        // One open already is read again, and one more can be opened once another is closed.
        try first.revert(toContentsOf: XCTUnwrap(first.fileURL), ofType: "com.adobe.pdf")
        first.close()
        _ = try open(extra, in: window)
        XCTAssertEqual(timesTold, 1)
        XCTAssertNoThrow(try OpenFileLimit.withoutLimit { Result { try open(another, in: window) } }.get())
    }

    /// Files opened together, as from the Finder, stop at the limit too: AppKit reads several before it
    /// lists the first among its documents.
    func testFilesOpenedTogetherStopAtTheLimit() async throws {
        var timesTold = 0
        let tell = OpenFileLimit.tell
        OpenFileLimit.tell = { timesTold += 1 }
        defer { OpenFileLimit.tell = tell }
        let controller = NSDocumentController.shared
        let others = (controller.documents.count..<(OpenFileLimit.maximum - 2)).map { _ in TabbedDocument() }
        others.forEach(controller.addDocument)
        let answered = expectation(description: "each file opened or refused")
        answered.expectedFulfillmentCount = 5
        var opened: [NSDocument] = []
        for number in 1...5 {
            controller.openDocument(withContentsOf: try makeFile("\(number).pdf"), display: false) { document, _, _ in
                if let document { opened.append(document) }
                answered.fulfill()
            }
        }
        await fulfillment(of: [answered], timeout: 20)
        try await Task.sleep(for: .milliseconds(100))
        XCTAssertEqual(opened.count, 2)
        XCTAssertEqual(controller.documents.count, OpenFileLimit.maximum)
        // Once while an alert stays up; this stand-in is gone at once, and the files come in their own time.
        XCTAssertGreaterThanOrEqual(timesTold, 1)
        (others + opened).forEach { $0.close() }
    }

    /// The Lounge marks the files that a tab of any window has.
    func testOpenDocumentsAreThoseOfAllTabs() throws {
        let one = makeWindow(), other = makeWindow()
        TabbedWindowController.openControllers += [one, other]
        defer { TabbedWindowController.openControllers.removeAll { $0 === one || $0 === other } }
        let a = try makeFile("a.pdf"), b = try makeFile("b.pdf"), c = try makeFile("c.pdf")
        let documentA = try open(a, in: one)
        _ = try open(b, in: one)
        _ = try open(c, in: other)
        let paths = OpenDocuments.shared.paths
        XCTAssertTrue(paths.isSuperset(of: [a.path, b.path, c.path]), "\(paths)")
        documentA.close()
        XCTAssertFalse(OpenDocuments.shared.paths.contains(a.path))
        XCTAssertTrue(OpenDocuments.shared.paths.contains(b.path))
    }

    /// Browse All Versions makes a document in viewing mode for each old version. It gets a window
    /// of its own instead of a tab in the document's window, and leaves no trace in the Lounge or
    /// in what comes back after Quit.
    func testOldVersionGetsAWindowOfItsOwn() throws {
        let window = TabbedWindowController.openNewWindow()
        controllers.append(window)
        let current = try open(makeFile("a.pdf"), in: window)
        let versionURL = try makeFile("version.pdf")
        let version = try OldVersion(contentsOf: versionURL, ofType: "com.adobe.pdf")

        version.makeWindowControllers()

        XCTAssertTrue(window.tabs.fileTabs.elementsEqual([current.tab], by: ===))
        XCTAssertTrue(window.tabs.selectedTab === current.tab)
        XCTAssertTrue(current.windowControllers.elementsEqual([window], by: ===))
        let own = try XCTUnwrap(version.tab.windowController)
        XCTAssertFalse(own === window)
        XCTAssertTrue(version.windowControllers.elementsEqual([own], by: ===))
        XCTAssertTrue(own.tabs.fileTabs.elementsEqual([version.tab], by: ===))
        XCTAssertTrue(own.tabs.isBrowsingVersions)
        XCTAssertEqual(own.window?.isRestorable, false)
        XCTAssertFalse(TabbedWindowController.openControllers.contains { $0 === own })
        XCTAssertFalse(OpenDocuments.shared.paths.contains(versionURL.path))
        // What the history is kept by (`OpenHistoryRecorder`).
        XCTAssertNil(version.tab.fileURL)

        // Closing the version closes its window, and only that one.
        expectation(forNotification: NSWindow.willCloseNotification, object: own.window)
        let windowStays = expectation(forNotification: NSWindow.willCloseNotification, object: window.window)
        windowStays.isInverted = true
        version.close()
        waitForExpectations(timeout: 0.5)
        XCTAssertTrue(window.tabs.selectedTab === current.tab)
    }

    /// While its versions are browsed, the window stays with the document: no other tab is chosen
    /// and no new one comes in.
    func testWindowKeepsItsTabWhileVersionsAreBrowsed() throws {
        let window = TabbedWindowController.openNewWindow()
        controllers.append(window)
        _ = try open(makeFile("a.pdf"), in: window)
        let browsed = try open(makeFile("b.pdf"), in: window)
        let note = Notification(name: NSWindow.willEnterVersionBrowserNotification, object: window.window)

        window.windowWillEnterVersionBrowser(note)
        window.selectTab(byStepping: 1)
        XCTAssertTrue(window.tabs.selectedTab === browsed.tab)
        let other = TabbedWindowController.forNewTab()
        XCTAssertFalse(other === window)
        controllers.append(other)

        window.windowDidExitVersionBrowser(note)
        XCTAssertEqual(window.tabs.fileTabs.count, 2)
        window.selectTab(byStepping: 1)
        XCTAssertNil(window.tabs.selectedTab)
    }

    /// A window closed goes away, with what it showed: nothing in it keeps it alive.
    func testClosedWindowGoesAway() async throws {
        weak var controller: TabbedWindowController?
        weak var window: NSWindow?
        weak var tab: FileTab?
        let url = try makeFile("a.pdf")
        try autoreleasepool {
            let opened = TabbedWindowController.openNewWindow()
            let document = try open(url, in: opened)
            (controller, window, tab) = (opened, opened.window, document.tab)
            document.close()
            opened.window?.close()
        }
        await waitUntil { controller == nil && window == nil && tab == nil }
        XCTAssertNil(controller)
        XCTAssertNil(window)
        XCTAssertNil(tab)
    }

    /// So does the window of an old version, once Browse All Versions closes its document.
    func testClosedWindowOfAnOldVersionGoesAway() async throws {
        weak var controller: TabbedWindowController?
        weak var window: NSWindow?
        weak var tab: FileTab?
        let url = try makeFile("version.pdf")
        try autoreleasepool {
            let version = try OldVersion(contentsOf: url, ofType: "com.adobe.pdf")
            version.makeWindowControllers()
            version.showWindows()
            (controller, window, tab) = (version.tab.windowController, version.tab.windowController?.window, version.tab)
            version.close()
        }
        await waitUntil { controller == nil && window == nil && tab == nil }
        XCTAssertNil(controller)
        XCTAssertNil(window)
        XCTAssertNil(tab)
    }

    /// Waits for what AppKit and SwiftUI finish in their own time, for five seconds at most.
    private func waitUntil(_ isDone: () -> Bool) async {
        for _ in 0..<50 where !isDone() { try? await Task.sleep(for: .milliseconds(100)) }
    }

    /// A document never saved moves with its changes and undo steps, stays open, and leaves the
    /// window it came from with its Lounge.
    func testNewDocumentMovesToAnotherWindow() throws {
        let source = makeWindow(), target = makeWindow()
        let document = TabbedDocument()
        NSDocumentController.shared.addDocument(document)
        source.add(document.tab)
        document.tab.file.pdf.insert(PDFPage(), at: 0)
        document.undoManager?.registerUndo(withTarget: document) { _ in }
        document.updateChangeCount(.changeDone)
        let existing = try open(makeFile("a.pdf"), in: target).tab

        TabDragging.shared.drop(document.tab, on: target, at: 0)

        XCTAssertTrue(target.tabs.fileTabs.elementsEqual([document.tab, existing], by: ===))
        XCTAssertTrue(source.tabs.fileTabs.isEmpty)
        XCTAssertNil(source.tabs.selectedTab)
        XCTAssertTrue(NSDocumentController.shared.documents.contains(document))
        XCTAssertTrue(document.windowControllers.elementsEqual([target], by: ===))
        XCTAssertTrue(document.tab.isEdited)
        XCTAssertEqual(document.undoManager?.canUndo, true)
        XCTAssertEqual(document.tab.file.pdf.pageCount, 1)
        XCTAssertNil(document.fileURL)
        document.updateChangeCount(.changeCleared)
    }

    func testClosingTheLastTabLeavesTheLounge() throws {
        let window = makeWindow()
        let document = try open(makeFile("a.pdf"), in: window)
        let windowStays = expectation(forNotification: NSWindow.willCloseNotification, object: window.window)
        windowStays.isInverted = true
        document.close()
        XCTAssertTrue(window.tabs.fileTabs.isEmpty)
        XCTAssertNil(window.tabs.selectedTab)
        wait(for: [windowStays], timeout: 0.2)
    }

    func testTabsComeBackInOrderWithTheOneChosen() throws {
        let window = makeWindow()
        for name in ["a.pdf", "b.pdf", "c.pdf"] { _ = try open(makeFile(name), in: window) }
        window.move(window.tabs.fileTabs[2], to: 0)
        window.select(window.tabs.fileTabs[1])
        let restored = try bringBack(window)
        XCTAssertEqual(restored.tabs.fileTabs.map { $0.fileURL?.lastPathComponent }, ["c.pdf", "a.pdf", "b.pdf"])
        XCTAssertTrue(restored.tabs.selectedTab === restored.tabs.fileTabs[1])
    }

    /// The files that come back keep the time they were opened at in the Lounge, also the ones whose
    /// tab is not chosen; one the person opens then is noted as before.
    func testFilesThatComeBackKeepTheirOpenedTimes() async throws {
        // As the history has them: with links resolved.
        folder = folder.resolvingSymlinksInPath()
        let window = TabbedWindowController.openNewWindow()
        controllers.append(window)
        let urls = try ["a.pdf", "b.pdf"].map { try makeFile($0) }
        for url in urls { _ = try open(url, in: window) }
        try await waitForDocumentsToAppear(in: window)
        func openedTimes() -> [[Date]] {
            urls.map { url in OpenHistory.shared.files.first { $0.path == url.path }?.openedTimes ?? [] }
        }
        let times = openedTimes()
        XCTAssertEqual(times.map(\.count), [1, 1])

        let restored = try bringBack(window)
        restored.showWindow(nil)
        try await waitForDocumentsToAppear(in: restored)
        XCTAssertEqual(restored.tabs.fileTabs.count, 2)
        XCTAssertEqual(openedTimes(), times)

        let third = try makeFile("c.pdf")
        _ = try open(third, in: restored)
        try await waitForDocumentsToAppear(in: restored)
        XCTAssertEqual(OpenHistory.shared.files.first { $0.path == third.path }?.openedTimes.count, 1)
    }

    /// A tab moved to another window was not opened once more.
    func testMovingATabIsNoOpening() async throws {
        folder = folder.resolvingSymlinksInPath()
        let source = TabbedWindowController.openNewWindow(), target = TabbedWindowController.openNewWindow()
        controllers += [source, target]
        let url = try makeFile("moved.pdf")
        let tab = try open(url, in: source).tab
        try await waitForDocumentsToAppear(in: source)
        func openedTimes() -> [Date]? { OpenHistory.shared.files.first { $0.path == url.path }?.openedTimes }
        let times = openedTimes()
        XCTAssertEqual(times?.count, 1)
        for window in [target, source] {
            TabDragging.shared.drop(tab, on: window, at: 0)
            try await Task.sleep(for: .milliseconds(500))
            XCTAssertTrue(window.tabs.fileTabs.contains { $0 === tab })
            XCTAssertEqual(openedTimes(), times)
        }
    }

    /// Japanese still being converted in a form field is kept when the keys go elsewhere. PDFKit opens
    /// a field only in the app in front, so a text view in a page view stands in for one here.
    func testTextBeingConvertedInAFormFieldStaysWhenTheFieldIsLeft() throws {
        let window = try XCTUnwrap(makeWindow().window), content = try XCTUnwrap(window.contentView)
        let pageView = PDFView(frame: CGRect(x: 0, y: 0, width: 300, height: 200))
        let field = NSTextView(frame: CGRect(x: 0, y: 0, width: 200, height: 40))
        let other = NSTextView(frame: CGRect(x: 0, y: 60, width: 200, height: 40))
        content.addSubview(pageView)
        [field, other].forEach(pageView.addSubview)
        field.string = "ab"

        XCTAssertTrue(window.makeFirstResponder(field))
        field.setMarkedText("あいう", selectedRange: NSRange(location: 3, length: 0),
                            replacementRange: NSRange(location: 2, length: 0))
        XCTAssertTrue(window.makeFirstResponder(field))
        XCTAssertTrue(field.hasMarkedText(), "the conversion goes on while the field keeps the keys")

        XCTAssertTrue(window.makeFirstResponder(other))
        XCTAssertFalse(field.hasMarkedText())
        XCTAssertEqual(field.string, "abあいう")
    }

    /// What is under way in a document goes on when its tab moves to another window: Recognize Text
    /// and the pages selected stay, and a notice that was read does not come up again. The offer to
    /// go on reading is made together with the notices.
    func testMovingATabLeavesTheDocumentAsItWas() async throws {
        let source = TabbedWindowController.openNewWindow(), target = TabbedWindowController.openNewWindow()
        controllers += [source, target]
        let url = folder.appendingPathComponent("signed.pdf")
        try SecurityTests.signedPDF().write(to: url)
        let tab = try open(url, in: source).tab
        try await waitForDocumentsToAppear(in: source)
        let model = try XCTUnwrap(tab.model)
        XCTAssertNotNil(model.digitalSignatureNotice)
        try await press(String(localized: "OK"), in: source)
        XCTAssertNil(model.digitalSignatureNotice)
        model.selectedPageIndices = [0]
        let reading = Task<Void, Never> { try? await Task.sleep(for: .seconds(60)) }
        model.textRecognitionTask = reading

        TabDragging.shared.drop(tab, on: target, at: 0)
        try await Task.sleep(for: .seconds(1))

        XCTAssertTrue(tab.model === model)
        XCTAssertTrue(tab.view?.window === target.window)
        XCTAssertFalse(reading.isCancelled, "Recognize Text was stopped")
        XCTAssertNil(model.digitalSignatureNotice, "The notice came up again")
        XCTAssertEqual(model.selectedPageIndices, [0], "The page is no longer selected")

        // Closing the tab still ends what is under way.
        tab.document?.close()
        try await Task.sleep(for: .milliseconds(500))
        XCTAssertTrue(reading.isCancelled)
        reading.cancel()
    }

    /// Waits until the views of a window's file tabs have appeared, which is when they note the
    /// opening and hand over their model.
    private func waitForDocumentsToAppear(in controller: TabbedWindowController) async throws {
        for _ in 0..<100 where controller.tabs.fileTabs.contains(where: { $0.model == nil }) {
            try await Task.sleep(for: .milliseconds(50))
        }
        XCTAssertFalse(controller.tabs.fileTabs.contains { $0.model == nil })
        // The rest of what is done as the views appear.
        try await Task.sleep(for: .milliseconds(300))
    }

    /// Reads the alert up on a window the way a person does: presses its OK, and waits until its sheet
    /// has gone. Clearing the notice in the model instead has SwiftUI close the sheet in the middle of
    /// a layout, and AppKit now and then crashes there (UC::DriverCore, macOS 26.6).
    private func press(_ title: String, in controller: TabbedWindowController, waitsUntilGone: Bool = true) async throws {
        let window = try XCTUnwrap(controller.window)
        for _ in 0..<100 where window.attachedSheet == nil {
            try await Task.sleep(for: .milliseconds(50))
        }
        func buttons(in view: NSView) -> [NSButton] {
            (view as? NSButton).map { [$0] } ?? view.subviews.flatMap { buttons(in: $0) }
        }
        let content = try XCTUnwrap(window.attachedSheet?.contentView)
        let button = try XCTUnwrap(buttons(in: content).first { $0.title == title })
        button.performClick(nil)
        guard waitsUntilGone else { return }
        for _ in 0..<100 where window.attachedSheet != nil {
            try await Task.sleep(for: .milliseconds(50))
        }
        XCTAssertNil(window.attachedSheet)
    }

    /// A file with a password comes back as its tab, locked: the password is asked for again.
    func testFileWithPasswordComesBackLocked() throws {
        let window = makeWindow()
        let document = try open(makeFile("locked.pdf", password: "tabs"), in: window)
        XCTAssertTrue(document.tab.file.pdf.unlock(withPassword: "tabs"))
        let restored = try bringBack(window)
        XCTAssertEqual(restored.tabs.fileTabs.map { $0.fileURL?.lastPathComponent }, ["locked.pdf"])
        XCTAssertEqual(restored.tabs.selectedTab?.file.pdf.isLocked, true)
    }

    /// AppKit takes the first split view of a window for one that reaches under the title bar, and
    /// kept the top of its sidebar clear of it: an empty band over the thumbnails (SidebarHandle).
    func testNoEmptyBandOverTheSidebarOfTheFirstTab() async throws {
        let window = TabbedWindowController.openNewWindow()
        controllers.append(window)
        let tab = try open(makeFile("a.pdf"), in: window).tab
        try await Task.sleep(for: .seconds(1))
        func splitView(in view: NSView) -> NSSplitView? {
            view as? NSSplitView ?? view.subviews.lazy.compactMap { splitView(in: $0) }.first
        }
        let tabView = try XCTUnwrap(tab.view)
        let sidebar = try XCTUnwrap(splitView(in: tabView)?.arrangedSubviews.first)
        XCTAssertGreaterThan(sidebar.frame.width, 0)
        XCTAssertEqual(sidebar.additionalSafeAreaInsets.top, 0)
    }

    /// A tab dropped outside the windows: its new window has the tab under the pointer where there
    /// is room, and is all on the screen otherwise, as when it comes from a window as big as the
    /// screen (its search field was past the right edge).
    func testWindowOfADroppedTabStaysOnTheScreen() {
        let visibleFrame = NSRect(x: 0, y: 80, width: 2560, height: 1330)
        func frame(_ size: NSSize, _ point: NSPoint) -> NSRect {
            TabDragging.newWindowFrame(size: size, tabDroppedAt: point, leadingInset: 78, barHeight: 32,
                                       visibleFrame: visibleFrame)
        }
        XCTAssertEqual(frame(NSSize(width: 900, height: 450), NSPoint(x: 1000, y: 1000)),
                       NSRect(x: 882, y: 566, width: 900, height: 450), "the tab is under the pointer")
        XCTAssertEqual(frame(NSSize(width: 2560, height: 1440), NSPoint(x: 387, y: 1123)), visibleFrame,
                       "from a window as big as the screen")
        for point in [NSPoint(x: 0, y: 0), NSPoint(x: 2560, y: 1440), NSPoint(x: 2500, y: 100)] {
            let dropped = frame(NSSize(width: 900, height: 450), point)
            XCTAssertTrue(visibleFrame.contains(dropped), "dropped at \(point): \(dropped)")
            XCTAssertEqual(dropped.size, NSSize(width: 900, height: 450))
        }
    }

    /// Focus asked for with a click makes the pages as large as the full-screen window and no larger,
    /// and leaving it makes them as large as before. SwiftUI tells of the change while the window
    /// lays itself out; with full screen entered right then, AppKit added the window's growth to its
    /// content twice, and the pages were cut off at the right and the top.
    func testFocusMakesThePagesAsLargeAsTheScreen() async throws {
        let controller = makeWindow()
        let window = standInForFullScreen(of: controller)
        let model = try await modelShown(by: open(makeFile("a.pdf"), in: controller), in: controller)
        let content = try XCTUnwrap(window.contentView), pdfView = try XCTUnwrap(model.pdfView)
        window.layoutIfNeeded()
        let sizeBefore = pdfView.frame.size, contentBefore = content.frame.size

        model.enterFocus()
        try await layOut(window) { window.isFullScreen && pdfView.frame.width == window.frame.width }
        XCTAssertTrue(window.isFullScreen)
        XCTAssertEqual(content.frame.size, window.frame.size)
        XCTAssertEqual(pdfView.frame.width, window.frame.width)
        // In this window, unlike in one really in full screen, the tab bar may keep its room.
        XCTAssertEqual(pdfView.frame.height, window.frame.height, accuracy: controller.tabs.barHeight)

        model.exitFocus()
        try await layOut(window) { !window.isFullScreen && pdfView.frame.height == sizeBefore.height }
        XCTAssertFalse(window.isFullScreen)
        XCTAssertEqual(content.frame.size, contentBefore)
        XCTAssertEqual(pdfView.frame.height, sizeBefore.height)
        // The sidebar may come back a point or two narrower than it opened.
        XCTAssertEqual(pdfView.frame.width, sizeBefore.width, accuracy: 2)
    }

    /// Focus left again before the window has gone to full screen leaves the window as it was.
    func testFocusLeftAtOnceStaysOutOfFullScreen() async throws {
        let controller = makeWindow()
        let window = standInForFullScreen(of: controller)
        let model = try await modelShown(by: open(makeFile("a.pdf"), in: controller), in: controller)
        let frame = window.frame
        controller.setFocus(true)
        controller.setFocus(false)
        try await layOut(window) { false }
        XCTAssertFalse(window.isFullScreen)
        XCTAssertEqual(window.frame, frame)
        XCTAssertFalse(model.isInFocus)
    }

    /// The model of a document whose pages are up in its window.
    private func modelShown(by document: TabbedDocument, in controller: TabbedWindowController) async throws -> ViewerModel {
        for _ in 0..<100 where document.tab.model?.pdfView?.window == nil {
            controller.window?.layoutIfNeeded()
            try await Task.sleep(for: .milliseconds(20))
        }
        // The rest of what is done as the view appears.
        try await Task.sleep(for: .milliseconds(300))
        return try XCTUnwrap(document.tab.model)
    }

    /// Moves a window's content into one that goes to full screen without taking the screen. To be
    /// done before a file is opened: SwiftUI makes the views of a moved tab, and its model, anew.
    private func standInForFullScreen(of controller: TabbedWindowController) -> FullScreenStandIn {
        let content = controller.window?.contentView
        controller.window?.contentView = nil
        controller.window?.close()
        let window = FullScreenStandIn(contentRect: NSRect(x: 100, y: 100, width: 900, height: 450),
                                       styleMask: [.titled, .resizable, .fullSizeContentView], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = content
        controller.window = window
        // SwiftUI updates the views of a window only while it shows.
        window.orderFront(nil)
        return window
    }

    /// Lays a window out as the display would, until something is so, for a second at most.
    private func layOut(_ window: NSWindow, until isDone: () -> Bool) async throws {
        for _ in 0..<50 {
            window.layoutIfNeeded()
            if isDone() { return }
            try await Task.sleep(for: .milliseconds(20))
        }
    }

    /// A new window opens a little lower and to the right of the one in front, and stays there when
    /// shown.
    func testNewWindowOpensNextToTheOneInFront() throws {
        let front = TabbedWindowController.openNewWindow()
        controllers.append(front)
        let screen = try XCTUnwrap(NSScreen.main).visibleFrame
        let frontWindow = try XCTUnwrap(front.window)
        frontWindow.setFrameOrigin(NSPoint(x: screen.midX - 450, y: screen.midY - 225))
        let next = try XCTUnwrap(makeWindow().window)
        for _ in 0..<2 {
            XCTAssertEqual(next.frame.minX - frontWindow.frame.minX, 30, accuracy: 15)
            XCTAssertEqual(frontWindow.frame.maxY - next.frame.maxY, 30, accuracy: 15)
            next.windowController?.showWindow(nil)
        }
    }

    /// The first window opens in the middle of the screen, and stays there when shown.
    func testFirstWindowOpensInTheMiddle() throws {
        // The app the tests run in may have a window of its own.
        let others = NSApp.windows.filter { $0.isVisible && $0.windowController is TabbedWindowController }
        others.forEach { $0.orderOut(nil) }
        defer { others.forEach { $0.orderFront(nil) } }
        let first = try XCTUnwrap(makeWindow().window)
        let screen = try XCTUnwrap(NSScreen.main)
        for _ in 0..<2 {
            XCTAssertEqual(first.frame.midX, screen.visibleFrame.midX, accuracy: 2)
            XCTAssertTrue(screen.visibleFrame.contains(first.frame))
            first.windowController?.showWindow(nil)
        }
    }
}

/// A window that goes to full screen as AppKit's does, all at once in `toggleFullScreen`, but to a
/// size of its own and without a Space, so that a test does not take the screen.
private final class FullScreenStandIn: NSWindow {
    private(set) var isFullScreen = false
    private var frameBefore = NSRect.zero

    override var styleMask: StyleMask {
        get { isFullScreen ? super.styleMask.union(.fullScreen) : super.styleMask }
        set { super.styleMask = newValue }
    }

    override func toggleFullScreen(_ sender: Any?) {
        isFullScreen.toggle()
        if isFullScreen { frameBefore = frame }
        setFrame(isFullScreen ? NSRect(x: 0, y: 0, width: 2560, height: 1440) : frameBefore, display: false)
    }

    /// Not kept within the screen of the Mac the test runs on.
    override func constrainFrameRect(_ frameRect: NSRect, to screen: NSScreen?) -> NSRect { frameRect }
}

/// Stands in for the document AppKit makes for an old version in the version browser.
private final class OldVersion: TabbedDocument {
    override var isInViewingMode: Bool { true }
}
#endif
