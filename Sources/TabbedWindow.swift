#if os(macOS)
import AppKit
import os
import SwiftUI

// The Mac's windows of tabs: one window holds several PDFs, each a tab, and a Lounge as the tab at
// the right end of the tabs. SwiftUI's `DocumentGroup` makes one window per document and has no way to put
// several into one, so on the Mac the documents are AppKit's own (`NSDocument`, opened, saved,
// versioned and closed by `NSDocumentController`), and the window is AppKit's,
// with SwiftUI views in it. iOS keeps its `DocumentGroup` (KaruwazaPDFApp).
//
// The tab bar is drawn in the title bar row (TabBar.swift) and each file tab has its toolbar row
// under it (HorizontalToolbar.swift); file tabs are dragged between windows in TabDragging.swift. The
// windows and their tabs come back after Quit (TabbedWindowRestoration.swift).

/// The document of one file tab: AppKit's document, holding the same `PDFFileDocument` that the
/// iOS `DocumentGroup` holds, so that reading and saving follow one set of rules.
///
/// Named for Objective-C as well: `CFBundleDocumentTypes` names it (`NSDocumentClass`), which is
/// how `NSDocumentController` knows what to make for a PDF.
///
/// Browse All Versions makes one more of these for each old version it shows, in viewing mode
/// (`isInViewingMode`). Not final, so that the tests can stand in for such a version.
@objc(TabbedDocument)
class TabbedDocument: NSDocument {
    /// The tab that shows this document, with what its view reads.
    let tab = FileTab()
    /// Set while the file is read again because it changed elsewhere, rather than for Revert.
    private var isFollowingChangeElsewhere = false
    /// A file opened from the Lounge, whose access (it came out of a bookmark) is kept until the
    /// document closes. Given back any earlier, a file moved to another folder could be read but
    /// no longer saved.
    private var securityScopedURL: URL?

    override init() {
        super.init()
        tab.document = self
    }

    /// Only Save writes the file. Closing a document with changes, or Quit, then has AppKit ask whether
    /// to save them, and says that they are lost otherwise. Saved in place as the person goes, the
    /// changes went into the file without a word, also those not meant to be kept.
    nonisolated override class var autosavesInPlace: Bool { false }
    /// Each Save still keeps versions, for Browse All Versions. By itself AppKit keeps them only of
    /// documents saved in place. It asks on the thread it has written the file on. What it keeps is the
    /// version just saved; the one before is kept in `writeSafely`.
    nonisolated override class var preservesVersions: Bool { true }

    // MARK: Reading and writing

    // AppKit reads and writes the file on the main thread: this class reads no documents at the
    // same time (`canConcurrentlyReadDocuments`) and writes none in the background
    // (`canAsynchronouslyWrite`). The PDF is touched only there.

    override func read(from url: URL, ofType typeName: String) throws {
        // Every way of opening a file comes through here: the Open panel, the Finder, the Lounge,
        // Open Recent, Duplicate.
        let document = UncheckedDocument(document: self)
        guard MainActor.assumeIsolated({ OpenFileLimit.allowsReading(document.document) }) else {
            throw CocoaError(.userCancelled)
        }
        let contents = try Data(contentsOf: url)
        let file = try PDFFileDocument(contents: contents, filename: url.lastPathComponent)
        MainActor.assumeIsolated {
            // Revert To (the person's own choice) discards their changes, so the window must not
            // ask whether to keep them, as it does for a file changed elsewhere (`DocumentView`).
            if !isFollowingChangeElsewhere { tab.file.unsavedChanges = UnsavedChanges() }
            tab.file = file
            isFileReplaced = false
        }
    }

    override func data(ofType typeName: String) throws -> Data {
        try MainActor.assumeIsolated { try tab.file.savedData(keepingFile: isWritingOverFile) }
    }

    /// Save keeps the file as it is on the disk before writing over it. Otherwise a file saved here for
    /// the first time, or written by another app since, could not be brought back.
    override func writeSafely(to url: URL, ofType typeName: String, for saveOperation: NSDocument.SaveOperationType) throws {
        if saveOperation == .saveOperation { Self.keepVersion(of: url) }
        MainActor.assumeIsolated { isWritingOverFile = fileURL.map { url.isSameFile(as: $0) } ?? false }
        defer { MainActor.assumeIsolated { isWritingOverFile = false } }
        try super.writeSafely(to: url, ofType: typeName, for: saveOperation)
    }

    /// Adds the file to its versions, unless it is there already: AppKit has added what was last saved here.
    /// Not every disk can hold versions, so the file is saved also when this fails.
    nonisolated static func keepVersion(of url: URL) {
        do {
            guard let changed = try FileManager.default.attributesOfItem(atPath: url.path)[.modificationDate] as? Date else { return }
            // A version has the date of the file, but less exact than the disk has it.
            let isKept = (NSFileVersion.otherVersionsOfItem(at: url) ?? []).contains { version in
                version.modificationDate.map { abs($0.timeIntervalSince(changed)) < 0.001 } ?? false
            }
            guard !isKept else { return }
            try NSFileVersion.addOfItem(at: url, withContentsOf: url)
        } catch {
            // Without the file's name, which may say something about the person.
            let error = error as NSError
            Logger().error("The version before Save was not kept: \(error.domain, privacy: .public) \(error.code)")
        }
    }

    override var fileURL: URL? {
        didSet {
            let document = UncheckedDocument(document: self)
            if Thread.isMainThread {
                MainActor.assumeIsolated { document.document.tab.documentNameChanged() }
            } else {
                DispatchQueue.main.async { MainActor.assumeIsolated { document.document.tab.documentNameChanged() } }
            }
        }
    }

    /// A new document's changes are first written somewhere of AppKit's own, which its window
    /// keeps to open it again after Quit.
    override var autosavedContentsFileURL: URL? {
        didSet {
            let document = UncheckedDocument(document: self)
            DispatchQueue.main.async {
                MainActor.assumeIsolated { document.document.tab.windowController?.window?.invalidateRestorableState() }
            }
        }
    }

    /// A document AppKit opens again at launch (one never saved, kept by autosave) gets its name
    /// after its tab was made.
    override var displayName: String! {
        get { super.displayName }
        set {
            super.displayName = newValue
            MainActor.assumeIsolated { tab.documentNameChanged() }
        }
    }

    override func updateChangeCount(_ change: NSDocument.ChangeType) {
        super.updateChangeCount(change)
        tab.isEdited = isDocumentEdited
    }

    override func updateChangeCount(withToken changeCountToken: Any, for saveOperation: NSDocument.SaveOperationType) {
        super.updateChangeCount(withToken: changeCountToken, for: saveOperation)
        tab.isEdited = isDocumentEdited
    }

    /// Another app wrote the file. It is read again at once, edited or not, and the window gets the
    /// new `PDFFileDocument`; with changes of the person's own at stake the window asks which
    /// version to keep (`DocumentView.fileChangedElsewhere`), as it did under SwiftUI.
    ///
    /// AppKit's own way is left out: it reads an unedited document again by itself, but leaves an
    /// edited one until the next save and then asks in an alert of its own, which would come on
    /// top of the window's question.
    nonisolated override func presentedItemDidChange() {
        let document = UncheckedDocument(document: self)
        DispatchQueue.main.async { MainActor.assumeIsolated { document.document.followChangeElsewhere() } }
    }

    /// Reads the file again if it is not the one last read or saved here.
    private func followChangeElsewhere() {
        // One written by Organize & Combine Pages or Compress PDF is not read (see `isFileReplaced`).
        guard !isBeingReplaced, let url = fileURL, let fileType,
              let attributes = try? FileManager.default.attributesOfItem(atPath: url.path),
              let changed = attributes[.modificationDate] as? Date,
              changed != fileModificationDate else { return }
        isFollowingChangeElsewhere = true
        defer { isFollowingChangeElsewhere = false }
        do {
            // Drops the undo steps, which change the version from before.
            try revert(toContentsOf: url, ofType: fileType)
        } catch {
            // No PDF any more: the window keeps the version from before, and the person is told.
            presentError(error)
        }
    }

    // MARK: Saving under another name only

    /// True while the document's own file is written, by Save or by choosing that file in the save panel.
    private var isWritingOverFile = false
    /// True while the save panel is up for a document that can only be saved as a new file.
    private var isChoosingNewFile = false
    private var saveAnswer: ((Bool) -> Void)?

    /// Whether the changes cannot be added to the file, so that PDFKit has to write all of it, without what it
    /// does not know. The file then stays as it is, and the document can only be saved as another one, which
    /// from then on is saved like any file.
    private var isSavedOnlyAsNewFile: Bool { fileURL != nil && tab.file.isOnlyWrittenAnew }

    /// Save, also the one AppKit offers on closing and on Quit.
    override func save(withDelegate delegate: Any?, didSave didSaveSelector: Selector?, contextInfo: UnsafeMutableRawPointer?) {
        guard isSavedOnlyAsNewFile else {
            return super.save(withDelegate: delegate, didSave: didSaveSelector, contextInfo: contextInfo)
        }
        saveAsNewFile { isSaved in self.tell(delegate, didSaveSelector, isSaved, contextInfo) }
    }

    /// Says that the document can only be saved under another name, and asks for it. `answer` is told whether
    /// it was saved.
    private func saveAsNewFile(then answer: @escaping (Bool) -> Void) {
        showWindows()
        let alert = NSAlert()
        alert.messageText = String(localized: "This PDF can only be saved under another name.")
        alert.informativeText = [String(localized: "These changes cannot be added to “\(displayName ?? "")”. The original file stays as it is."),
                                 tab.file.passwordProtection.noticeForNewFile].compactMap { $0 }.joined(separator: "\n\n")
        alert.addButton(withTitle: String(localized: "Save As…"))
        alert.addButton(withTitle: String(localized: "Cancel"))
        let use = { (response: NSApplication.ModalResponse) in
            guard response == .alertFirstButtonReturn else { return answer(false) }
            self.isChoosingNewFile = true
            self.saveAnswer = answer
            self.runModalSavePanel(for: .saveAsOperation, delegate: self,
                                   didSave: #selector(self.document(_:didSaveAsNewFile:contextInfo:)), contextInfo: nil)
        }
        if let window = tab.windowController?.window {
            alert.beginSheetModal(for: window) { response in
                // The save panel is a sheet too, and comes up only once this one is gone.
                alert.window.orderOut(nil)
                use(response)
            }
        } else {
            use(alert.runModal())
        }
    }

    @objc private func document(_ document: NSDocument, didSaveAsNewFile isSaved: Bool, contextInfo: UnsafeMutableRawPointer?) {
        isChoosingNewFile = false
        let answer = saveAnswer
        saveAnswer = nil
        answer?(isSaved)
    }

    /// Offers a name other than that of the file, which cannot be chosen.
    override func prepareSavePanel(_ savePanel: NSSavePanel) -> Bool {
        if isChoosingNewFile, let name = fileURL?.deletingPathExtension().lastPathComponent {
            savePanel.nameFieldStringValue = String(localized: "\(name) copy")
        }
        return super.prepareSavePanel(savePanel)
    }

    /// Gives an answer the way AppKit has it given: document(_:didSave:contextInfo:) or
    /// document(_:shouldClose:contextInfo:) of the delegate.
    private func tell(_ delegate: Any?, _ selector: Selector?, _ answer: Bool, _ contextInfo: UnsafeMutableRawPointer?) {
        guard let delegate = delegate as? NSObject, let selector, let method = delegate.method(for: selector) else { return }
        typealias Answer = @convention(c) (NSObject, Selector, NSDocument, ObjCBool, UnsafeMutableRawPointer?) -> Void
        unsafeBitCast(method, to: Answer.self)(delegate, selector, self, ObjCBool(answer), contextInfo)
    }

    // MARK: A file replaced in Organize & Combine Pages or Compress PDF

    /// Whether one of these wrote other contents over the file. The window goes on showing
    /// the version from before, which is then in no file: the document counts as edited until the
    /// person saves it. Nothing but Save may write it, as any other saving would put the version
    /// from before over what was just saved. So the person is asked on closing and on Quit, also
    /// after undoing every change, and in words of its own: here saving replaces the new contents.
    private(set) var isFileReplaced = false {
        didSet {
            guard isFileReplaced != oldValue else { return }
            let isReplaced = isFileReplaced
            savesByItself.withLock { $0 = !isReplaced }
            // Quit must come by here to ask.
            if isReplaced { ProcessInfo.processInfo.disableSuddenTermination() } else { ProcessInfo.processInfo.enableSuddenTermination() }
        }
    }
    /// The same for the threads that others read the file on.
    private let savesByItself = OSAllocatedUnfairLock(initialState: true)
    /// True while the file is written over.
    private var isBeingReplaced = false
    private var isAskingAboutReplacedFile = false

    /// Writes a PDF to a file, which may be open in a tab.
    static func write(_ data: Data, over url: URL) async throws {
        guard let document = NSDocumentController.shared.document(for: url) as? TabbedDocument else {
            return try await url.writeCoordinated(data)
        }
        let wasReplaced = document.isFileReplaced
        // Before the writing, so that no save comes in between.
        (document.isBeingReplaced, document.isFileReplaced) = (true, true)
        defer { document.isBeingReplaced = false }
        do {
            // The document's own address, which has the access to the file.
            try await (document.fileURL ?? url).writeCoordinated(data, for: document)
        } catch {
            document.isFileReplaced = wasReplaced
            throw error
        }
        // Known already, so that Save does not warn of a change made elsewhere.
        document.fileModificationDate = (try? FileManager.default.attributesOfItem(atPath: url.path))?[.modificationDate] as? Date
        document.tab.file.unsavedChanges.wereMade()
        document.updateChangeCount(.changeDone)
    }

    /// Undo may count the changes back to none, while the file is still another one.
    override var isDocumentEdited: Bool { isFileReplaced || super.isDocumentEdited }

    /// Nothing to save by itself. AppKit also asks on the thread it has written the file on.
    nonisolated override var hasUnautosavedChanges: Bool {
        guard savesByItself.withLock({ $0 }) else { return false }
        return super.hasUnautosavedChanges
    }

    override func save(to url: URL, ofType typeName: String, for saveOperation: NSDocument.SaveOperationType,
                       completionHandler: @escaping ((any Error)?) -> Void) {
        let isAskedFor = saveOperation == .saveOperation || saveOperation == .saveAsOperation
        guard !isFileReplaced || isAskedFor || saveOperation == .saveToOperation else {
            return completionHandler(CocoaError(.userCancelled))
        }
        super.save(to: url, ofType: typeName, for: saveOperation) { error in
            if error == nil, isAskedFor {
                self.isFileReplaced = false
                if self.tab.file.wasWrittenAnew { self.tab.file.pdf.fileAsRead?.mayBeWrittenAnew = true }
                self.tab.isEdited = self.isDocumentEdited
            }
            completionHandler(error)
        }
    }

    /// Before Quit closes the documents, and before it renames or duplicates one, AppKit has each saved
    /// here: the person is asked instead. The savings it can do without are left out.
    override func autosave(withImplicitCancellability isImplicitlyCancellable: Bool,
                           completionHandler: @escaping ((any Error)?) -> Void) {
        guard isFileReplaced else {
            return super.autosave(withImplicitCancellability: isImplicitlyCancellable, completionHandler: completionHandler)
        }
        guard !isImplicitlyCancellable, !isAskingAboutReplacedFile else { return completionHandler(CocoaError(.userCancelled)) }
        askAboutReplacedFile { mayGoOn in completionHandler(mayGoOn ? nil : CocoaError(.userCancelled)) }
    }

    /// Someone is about to read the file: they get the pages written over it.
    nonisolated override func savePresentedItemChanges(completionHandler: @escaping @Sendable ((any Error)?) -> Void) {
        guard savesByItself.withLock({ $0 }) else { return completionHandler(nil) }
        super.savePresentedItemChanges(completionHandler: completionHandler)
    }

    override func canClose(withDelegate delegate: Any, shouldClose shouldCloseSelector: Selector?,
                           contextInfo: UnsafeMutableRawPointer?) {
        guard isFileReplaced else {
            return super.canClose(withDelegate: delegate, shouldClose: shouldCloseSelector, contextInfo: contextInfo)
        }
        askAboutReplacedFile { mayClose in self.tell(delegate, shouldCloseSelector, mayClose, contextInfo) }
    }

    /// Asks whether to save the version in the window, over the pages that replaced it, and does so
    /// or lets it go. `answer` is told whether the document may close, or false after Cancel.
    private func askAboutReplacedFile(then answer: @escaping (Bool) -> Void) {
        showWindows()
        isAskingAboutReplacedFile = true
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = String(localized: "Save the version of “\(displayName ?? "")” in this window?")
        alert.informativeText = String(localized: "The file was replaced in another window of the app. What this window shows is lost if you do not save it. If you save it, it replaces the file again.")
        alert.addButton(withTitle: String(localized: "Save"))
        alert.addButton(withTitle: String(localized: "Cancel"))
        alert.addButton(withTitle: String(localized: "Don’t Save")).hasDestructiveAction = true
        let use = { (response: NSApplication.ModalResponse) in
            self.isAskingAboutReplacedFile = false
            switch response {
            case .alertFirstButtonReturn where self.isSavedOnlyAsNewFile:
                alert.window.orderOut(nil)
                self.saveAsNewFile(then: answer)
            case .alertFirstButtonReturn:
                guard let url = self.fileURL, let type = self.fileType else { return answer(false) }
                self.save(to: url, ofType: type, for: .saveOperation) { error in
                    if let error { self.presentError(error) }
                    answer(error == nil)
                }
            case .alertThirdButtonReturn:
                self.loseVersionFromBefore()
                answer(true)
            default: answer(false)
            }
        }
        if let window = tab.windowController?.window {
            alert.beginSheetModal(for: window, completionHandler: use)
        } else {
            use(alert.runModal())
        }
    }

    /// Lets the version in the window go. The window gets the pages of the file, so that a document
    /// that stays open after all cannot write the version from before over them.
    func loseVersionFromBefore() {
        if let fileURL, let fileType { try? revert(toContentsOf: fileURL, ofType: fileType) }
        isFileReplaced = false
        updateChangeCount(.changeCleared)
    }

    // MARK: Windows

    /// A new document goes into the window in front as a new tab, the way a browser opens one.
    /// An old version gets a window of its own: the version browser shows that window beside the
    /// document's, and as a tab there it took the document's window away from the left side.
    override func makeWindowControllers() {
        guard !isInViewingMode else { return TabbedWindowController.forOldVersion().add(tab) }
        TabbedWindowController.forNewTab().add(tab)
        RecentDocuments.shared.update()
    }

    /// Shows the document's tab: also asked for a document that is open already and opened again.
    override func showWindows() {
        tab.windowController?.show(tab)
    }

    /// Takes the tab out of its window first, so that closing the document leaves the window and
    /// its other tabs open; by itself `NSDocument` closes the windows of its window controllers,
    /// which is right for the window of an old version.
    override func close() {
        if !isInViewingMode { tab.windowController?.remove(tab) }
        super.close()
        // The view holds its tab. `remove` lets go of it too, but not for an old version, whose window
        // shows it until it has closed.
        tab.view = nil
        OpenFileLimit.closed(self)
        securityScopedURL?.stopAccessingSecurityScopedResource()
        securityScopedURL = nil
    }

    /// Keeps the access to a file opened from the Lounge until the document closes.
    func keepAccess(to url: URL) {
        securityScopedURL = url
    }
}

/// Carries the document to the main thread from the thread that tells of a change to its file.
private struct UncheckedDocument: @unchecked Sendable {
    let document: TabbedDocument
}

/// A file tab: its document and what the document's view reads, kept up to date as the document
/// is read again, renamed or edited.
@MainActor
@Observable
final class FileTab: Identifiable {
    /// The document, which owns this tab.
    @ObservationIgnored weak var document: TabbedDocument?
    /// The window the tab is in.
    @ObservationIgnored weak var windowController: TabbedWindowController?
    /// The view of the document in the window, made when the tab first goes into one.
    @ObservationIgnored var view: NSView?
    /// Whether the tab came back after Quit. Its file then keeps the time it was opened before.
    @ObservationIgnored var isReopenedAfterQuit = false
    /// What Save writes; another one when the file was read again.
    var file = PDFFileDocument()
    /// Where the file is; nil until a new document is first saved. Also nil for an old version, which
    /// macOS keeps in a place of its own: the Lounge's history must not list it.
    private(set) var fileURL: URL?
    /// The name in the tab.
    private(set) var title = ""
    /// Whether there are changes that were not saved yet.
    var isEdited = false
    /// The model the document's view shows, for the menus to act on.
    var model: ViewerModel? {
        didSet { windowController?.updateMenuTarget() }
    }

    /// The document was saved under another name or in another place, or got its first name.
    func documentNameChanged() {
        fileURL = document?.isInViewingMode == true ? nil : document?.fileURL
        title = document?.displayName ?? ""
        RecentDocuments.shared.update()
    }
}

/// The tabs of one window, which its tab bar shows.
@MainActor
@Observable
final class WindowTabs {
    /// The file tabs, left to right. The Lounge's tab is not among them: it always comes after them.
    var fileTabs: [FileTab] = []
    /// The file tab chosen; nil while the Lounge's tab is.
    var selectedTab: FileTab?
    /// The first file tab the tab bar shows, by its index, while not all of them fit
    /// (`TabBar.layout`).
    var firstShownIndex = 0
    /// The room at the left of the tab bar for the window buttons; little in full screen, which has
    /// none there.
    var leadingInset: CGFloat = 78
    /// The height of the tab bar, the title bar row: as high as puts the tabs level with the
    /// window buttons.
    var barHeight: CGFloat = 36

    /// True while the chosen document is in Focus: the window is in full screen and the tab bar
    /// is hidden (Focus.swift).
    var isInFocus = false
    /// True while Browse All Versions shows the window, on either side: the tab bar then has only
    /// the document's name, as choosing another tab would take the window from the document browsed.
    var isBrowsingVersions = false

    /// The tabs in the order ⌃Tab steps through them: the file tabs, then the Lounge's (nil).
    var order: [FileTab?] { fileTabs.map { $0 } + [nil] }
}

/// One window of tabs: its file tabs and its Lounge.
///
/// The window controller belongs to the document of the tab chosen, and is moved to the next
/// document when another tab is chosen (`select`). So Save and the other document commands reach
/// that document through the responder chain, its sheets come on this window, and the window shows
/// its name. A document whose tab is not chosen has no window controller for that time, which does
/// not close it.
@MainActor
final class TabbedWindowController: NSWindowController, NSWindowDelegate {
    /// The size a new window opens at: a golden rectangle lying on its side (900 ÷ 1.618 ≈ 556).
    static let defaultWindowSize = CGSize(width: 900, height: 556)
    /// The open windows; AppKit does not keep a window controller alive.
    static var openControllers: [TabbedWindowController] {
        get { OpenDocuments.shared.windowControllers }
        set { OpenDocuments.shared.windowControllers = newValue }
    }

    let tabs = WindowTabs()
    /// Where the chosen tab's view goes, under the tab bar.
    private let tabArea = NSView()
    /// The tab bar's top: the top of the window, or in full screen under the title bar while it
    /// is down (`followTitleBar`).
    private var tabBarTop: NSLayoutConstraint?
    /// Watches the window that holds the title bar in full screen, which AppKit moves.
    private var titleBarMoveObserver: NSObjectProtocol?
    /// Follows whether the title bar's window is transparent, for the same time.
    private var titleBarAlphaObserver: NSKeyValueObservation?
    /// The Lounge's view, made with the window.
    private let loungeView: NSView
    private let loungeSearch = LoungeSearch()
    /// The undo manager of the Lounge's tab, which takes back removing files from the history; the
    /// documents have their own.
    private let loungeUndoManager = UndoManager()
    /// What to do when the document being closed has answered whether it may close.
    private var closeAnswer: ((Bool) -> Void)?
    /// What waits for the sheet on the window to go (`afterSheet`).
    private var actionsAfterSheet: [() -> Void] = []
    /// Whether the window was in full screen before Focus, so that leaving Focus keeps it there.
    private var wasFullScreenBeforeFocus = false
    /// The window's size before it went into full screen; nil when it came back in full screen at
    /// launch, and its size before is not known.
    private var sizeBeforeFullScreen: NSSize?

    /// The window's size, or in full screen the size it had before: how big a new window made from
    /// this one is.
    var sizeOutsideFullScreen: NSSize {
        guard let window else { return Self.defaultWindowSize }
        guard window.styleMask.contains(.fullScreen) else { return window.frame.size }
        return sizeBeforeFullScreen ?? Self.defaultWindowSize
    }

    /// The window in front, for a new tab; a new window when there is none.
    ///
    /// A window with a sheet up is passed over: the sheet asks about the document of the tab
    /// chosen (keep a new document? save?), and a new tab would be chosen in its place under the
    /// sheet, taking the window from the document the sheet is about. So is a window whose document's
    /// versions are browsed, for the same reason, and one just closed, which AppKit can still list.
    static func forNewTab() -> TabbedWindowController {
        let windows = [NSApp.mainWindow].compactMap { $0 } + NSApp.orderedWindows
        let front = windows.lazy
            .filter { $0.attachedSheet == nil }
            .compactMap { $0.windowController as? TabbedWindowController }
            .first { controller in
                !controller.tabs.isBrowsingVersions && openControllers.contains { $0 === controller }
            }
        return front ?? openNewWindow()
    }

    /// A new window with only its Lounge (File › New Window, and when the app has no window).
    @discardableResult
    static func openNewWindow() -> TabbedWindowController {
        let controller = TabbedWindowController()
        openControllers.append(controller)
        controller.showWindow(nil)
        return controller
    }

    /// The window of an old version in the version browser, for its document only. It is not among
    /// the open windows, so it takes no new tabs and its file is not marked as open in the Lounge,
    /// and it does not come back after Quit. Its document keeps it alive.
    static func forOldVersion() -> TabbedWindowController {
        let controller = TabbedWindowController()
        controller.tabs.isBrowsingVersions = true
        controller.window?.isRestorable = false
        return controller
    }

    /// Chooses the Lounge's tab of the window in front, or opens a new window for it.
    static func showLounge() {
        let controller = forNewTab()
        controller.select(nil)
        controller.showWindow(nil)
    }

    init() {
        let window = TabbedWindow(contentRect: NSRect(origin: .zero, size: Self.defaultWindowSize),
                                  styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
                                  backing: .buffered, defer: false)
        // The tabs are drawn here; the system's window tabs would be a second row of them.
        window.tabbingMode = .disallowed
        // The tab bar takes the title bar's row, beside the window buttons, as in a browser. The
        // title is still set, for the Window menu and Mission Control.
        window.titleVisibility = .hidden
        window.titlebarAppearsTransparent = true
        window.isReleasedWhenClosed = false
        // Brought back after Quit with its tabs, by this class rather than by AppKit's documents
        // (TabbedWindowRestoration.swift).
        window.isRestorable = true
        window.restorationClass = Self.self
        window.identifier = Self.restorationIdentifier
        loungeView = NSHostingView(rootView: LoungeView(openDocument: { MacAppDelegate.openDocument(at: $0) },
                                                        openInNewWindow: MacAppDelegate.openInNewWindow, search: loungeSearch,
                                                        undoManager: loungeUndoManager))
        super.init(window: window)
        loungeSearch.view = loungeView
        window.delegate = self
        window.contentView = makeContent()
        window.minSize = NSSize(width: 480, height: 300)
        // Each new window a little lower and to the right of the one before. The new one is itself
        // among the windows already, and must not be taken for the one before: the first window
        // opened at the bottom left, its status bar behind the Dock.
        if let front = NSApp.orderedWindows.first(where: {
            $0 !== window && $0.isVisible && $0.windowController is TabbedWindowController
        }) {
            window.setFrameTopLeftPoint(window.cascadeTopLeft(from: front.frame.origin.applying(
                .init(translationX: 0, y: front.frame.height))))
        } else {
            window.center()
        }
        place(loungeView)
        select(nil)
        fitTabBarToWindowButtons()
        keepRestorableStateUpToDate()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("not made from a nib") }

    /// The tab bar along the top, and the area for the chosen tab's view under it.
    private func makeContent() -> NSView {
        let content = NSView()
        // Also where a dragged file tab is dropped (TabDragging.swift).
        let tabBar = TabBarHostingView(tabs: tabs, controller: self)
        // Only its height counts; many tabs must not widen the window.
        tabBar.sizingOptions = [.intrinsicContentSize]
        tabBar.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        // It is the title bar itself, so the title bar is no inset of it.
        tabBar.safeAreaRegions = []
        for view in [tabBar, tabArea] {
            view.translatesAutoresizingMaskIntoConstraints = false
            content.addSubview(view)
        }
        let tabBarTop = tabBar.topAnchor.constraint(equalTo: content.topAnchor)
        self.tabBarTop = tabBarTop
        NSLayoutConstraint.activate([
            tabBarTop,
            tabBar.leadingAnchor.constraint(equalTo: content.leadingAnchor),
            tabBar.trailingAnchor.constraint(equalTo: content.trailingAnchor),
            tabArea.topAnchor.constraint(equalTo: tabBar.bottomAnchor),
            tabArea.leadingAnchor.constraint(equalTo: content.leadingAnchor),
            tabArea.trailingAnchor.constraint(equalTo: content.trailingAnchor),
            tabArea.bottomAnchor.constraint(equalTo: content.bottomAnchor),
        ])
        return content
    }

    /// Puts a tab's view into the tab area, hidden until its tab is chosen. The views of the tabs
    /// not chosen stay, so that each keeps its place, its zoom and its work under way.
    private func place(_ view: NSView) {
        // The window's size is the person's: a tab's view must not change it. Left to itself, a
        // hosting view sizes the window to its content, and a new document with no pages shrank it.
        (view as? HostingViewBridging)?.leavesWindowSizeAlone()
        view.translatesAutoresizingMaskIntoConstraints = false
        view.isHidden = true
        tabArea.addSubview(view)
        NSLayoutConstraint.activate([
            view.topAnchor.constraint(equalTo: tabArea.topAnchor),
            view.leadingAnchor.constraint(equalTo: tabArea.leadingAnchor),
            view.trailingAnchor.constraint(equalTo: tabArea.trailingAnchor),
            view.bottomAnchor.constraint(equalTo: tabArea.bottomAnchor),
        ])
    }

    // MARK: Tabs

    /// Adds a file tab, by default at the right end of the file tabs, left of the Lounge, and
    /// chooses it. A tab dragged in from another window brings its view, with its place and zoom.
    func add(_ tab: FileTab, at index: Int? = nil) {
        tab.windowController = self
        tab.documentNameChanged()
        let view = tab.view ?? NSHostingView(rootView: FileTabContent(tab: tab))
        tab.view = view
        place(view)
        tabs.fileTabs.insert(tab, at: min(index ?? tabs.fileTabs.count, tabs.fileTabs.count))
        select(tab)
    }

    /// Moves a file tab of this window to stand before the tab now at `index` (the count: last,
    /// still left of the Lounge), as when it is dragged along the tab bar.
    func move(_ tab: FileTab, to index: Int) {
        guard let from = tabs.fileTabs.firstIndex(where: { $0 === tab }) else { return }
        tabs.fileTabs.remove(at: from)
        tabs.fileTabs.insert(tab, at: min(from < index ? index - 1 : index, tabs.fileTabs.count))
    }

    /// Chooses a file tab, or the Lounge's tab for nil, and moves the window controller to its
    /// document.
    func select(_ tab: FileTab?) {
        let previous = tabs.selectedTab
        // Focus belongs to the document it was asked for: choosing another tab (⌃Tab) ends it.
        if previous !== tab, tabs.isInFocus { previous?.model?.exitFocus() }
        if previous !== tab, let document = previous?.document, document.windowControllers.contains(self) {
            document.removeWindowController(self)
        }
        tabs.selectedTab = tab
        if let document = tab?.document {
            if !document.windowControllers.contains(self) { document.addWindowController(self) }
            // A window controller with a document hands its window to AppKit's documents to bring
            // back, which would put only this document back, in whichever window is in front.
            window?.restorationClass = Self.self
        } else {
            document = nil
            window?.title = String(localized: "Lounge")
            window?.representedURL = nil
            window?.isDocumentEdited = false
        }
        // Only the chosen tab's view is shown. Each file tab draws its own toolbar row; the window
        // has no toolbar, so its height stays the same from tab to tab.
        let shown = tab?.view ?? loungeView
        for view in tabArea.subviews where view !== shown {
            view.isHidden = true
        }
        shown.isHidden = false
        // The keys go to the chosen tab, not to a hidden one.
        window?.makeFirstResponder(shown)
        updateMenuTarget()
    }

    /// Shows a tab and brings its window to the front. While a sheet is up on the window, the
    /// window only comes to the front: the sheet's document keeps its tab (see `forNewTab`).
    func show(_ tab: FileTab) {
        if window?.attachedSheet == nil { select(tab) }
        showWindow(nil)
    }

    /// Does something once the sheet up on the window has gone, or at once when there is none. The
    /// button of an alert acts while its sheet is still up, when the window neither chooses another
    /// tab nor takes new ones (`show`, `forNewTab`).
    func afterSheet(_ action: @escaping () -> Void) {
        if window?.attachedSheet == nil { action() } else { actionsAfterSheet.append(action) }
    }

    func windowDidEndSheet(_ notification: Notification) {
        guard !actionsAfterSheet.isEmpty else { return }
        // On the next turn, when the sheet is no longer the window's.
        DispatchQueue.main.async { [self] in
            let actions = actionsAfterSheet
            actionsAfterSheet = []
            actions.forEach { $0() }
        }
    }

    /// Chooses the tab after the chosen one (⌃Tab), or before it (⌃⇧Tab), going round past the
    /// Lounge's tab after the file tabs.
    func selectTab(byStepping step: Int) {
        guard !tabs.isBrowsingVersions else { return }
        let order = tabs.order
        let index = order.firstIndex { $0 === tabs.selectedTab } ?? order.count - 1
        select(order[(index + step + order.count) % order.count])
    }

    /// The + of the tab bar: the Open panel, as File › Open… The files chosen open as tabs of the
    /// window in front, which is this one again once the panel has gone (`forNewTab`).
    func openInNewTab() {
        showWindow(nil)
        NSDocumentController.shared.openDocument(nil)
    }

    /// Close (⌘W): the chosen file tab, or the window while the Lounge's tab is chosen.
    func closeSelectedTab() {
        if let tab = tabs.selectedTab {
            close(tab)
        } else {
            closeWindowAfterTabs()
        }
    }

    /// Takes a file tab out of the window, as its document closes.
    func remove(_ tab: FileTab) {
        takeOut(tab)
        tab.view?.removeFromSuperview()
        tab.view = nil
    }

    /// Takes a file tab out of the window, keeping its document open and its view for the window
    /// it goes to (`add`). Its neighbour to the right is chosen if it was, else the one to the left,
    /// else the Lounge's; the window stays.
    ///
    /// The view stays in the window, hidden, until `add` moves it straight to the other one. Out of
    /// every window in between, it would count as gone and then as opened anew: Recognize Text would
    /// stop, the pages selected would be forgotten, and the notices and the offer to go on reading
    /// would come up again.
    func takeOut(_ tab: FileTab) {
        guard let index = tabs.fileTabs.firstIndex(where: { $0 === tab }) else { return }
        if tabs.selectedTab === tab {
            let others = tabs.fileTabs.filter { $0 !== tab }
            select(others.isEmpty ? nil : others[min(index, others.count - 1)])
        }
        tabs.fileTabs.remove(at: index)
        tab.windowController = nil
    }

    /// Closes a file tab, asking first about unsaved changes, on its own window.
    func close(_ tab: FileTab) {
        guard let document = tab.document else { return }
        select(tab)
        askToClose(document) { _ in }
    }

    /// Closes the window: each document's tab in turn, asking about any unsaved changes, and the
    /// window when all have closed. Stops at the first document the person keeps open.
    /// The documents that may ask (never saved, or with changes) go first, so that choosing
    /// Cancel leaves every tab open: the saved ones close without a word, and closing them
    /// before the question closed them even when the window then stayed.
    func closeWindowAfterTabs() {
        let mayAsk = tabs.fileTabs.first { tab in
            guard let document = tab.document else { return false }
            return document.fileURL == nil || document.isDocumentEdited
        }
        guard let tab = mayAsk ?? tabs.fileTabs.first, let document = tab.document else {
            window?.close()
            return
        }
        select(tab)
        askToClose(document) { [weak self] didClose in
            if didClose { self?.closeWindowAfterTabs() }
        }
    }

    /// Asks the document whether it may close, which saves it or asks the person as needed, and
    /// closes it if so.
    private func askToClose(_ document: NSDocument, then answer: @escaping (Bool) -> Void) {
        closeAnswer = { shouldClose in
            if shouldClose { document.close() }
            answer(shouldClose)
        }
        document.canClose(withDelegate: self, shouldClose: #selector(document(_:shouldClose:contextInfo:)),
                          contextInfo: nil)
    }

    @objc private func document(_ document: NSDocument, shouldClose: Bool, contextInfo: UnsafeMutableRawPointer?) {
        let answer = closeAnswer
        closeAnswer = nil
        answer?(shouldClose)
    }

    // MARK: Menus and undo

    /// Points the menus at the chosen tab's document, or at the Lounge's search on its tab, while
    /// this is the main window.
    func updateMenuTarget() {
        guard window?.isMainWindow == true else { return }
        KeyDocumentWindow.shared.model = tabs.selectedTab?.model
        KeyDocumentWindow.shared.loungeSearch = tabs.selectedTab == nil ? loungeSearch : nil
    }

    /// Takes the menus off this window, unless they are on another one already.
    private func clearMenuTarget() {
        if KeyDocumentWindow.shared.model === tabs.selectedTab?.model {
            KeyDocumentWindow.shared.model = nil
        }
        if KeyDocumentWindow.shared.loungeSearch === loungeSearch {
            KeyDocumentWindow.shared.loungeSearch = nil
        }
    }

    func windowDidBecomeMain(_ notification: Notification) {
        updateMenuTarget()
    }

    /// The window with the keys is the one the menus act on. Started while another app was in front, with a file
    /// and a window of the last time, AppKit took one window for the keys and the other for the main one, again
    /// each time the app came to the front: the menus stayed with the Lounge behind the document.
    func windowDidBecomeKey(_ notification: Notification) {
        // On the next turn: as the app comes to the front, AppKit is still giving both out.
        DispatchQueue.main.async { [weak self] in
            guard let window = self?.window, window.isKeyWindow, !window.isMainWindow else { return }
            window.makeMain()
        }
    }

    // MARK: Title bar

    /// Sets the tab bar to the window buttons: it starts right of them and is as high as puts the
    /// tabs level with them. Full screen has no window buttons in the row, so the tabs start at
    /// the left edge there.
    private func fitTabBarToWindowButtons() {
        guard let window else { return }
        if window.styleMask.contains(.fullScreen) {
            tabs.leadingInset = 8
            return
        }
        guard let zoomButton = window.standardWindowButton(.zoomButton),
              let closeButton = window.standardWindowButton(.closeButton) else { return }
        let zoom = zoomButton.convert(zoomButton.bounds, to: nil)
        // The same room right of the last button as left of the first.
        let close = closeButton.convert(closeButton.bounds, to: nil)
        tabs.leadingInset = (zoom.maxX + close.minX).rounded()
        // From the top of the window down to the buttons' middle, twice: the row's middle.
        let buttonsMiddleFromTop = window.frame.height - zoom.midY
        tabs.barHeight = max(32, (buttonsMiddleFromTop * 2).rounded())
    }

    func windowWillEnterFullScreen(_ notification: Notification) {
        sizeBeforeFullScreen = window?.frame.size
        tabs.leadingInset = 8
    }

    func windowDidEnterFullScreen(_ notification: Notification) {
        followTitleBar(isFullScreen: true)
    }

    func windowWillExitFullScreen(_ notification: Notification) {
        followTitleBar(isFullScreen: false)
    }

    func windowDidResize(_ notification: Notification) {
        // A window that comes back in full screen at launch takes the screen's size after the
        // title bar has last moved.
        moveTabBarUnderTitleBar()
    }

    func windowDidExitFullScreen(_ notification: Notification) {
        fitTabBarToWindowButtons()
        // Full screen left some other way (the green button, View › Exit Full Screen) ends Focus.
        if tabs.isInFocus {
            wasFullScreenBeforeFocus = true
            tabs.selectedTab?.model?.exitFocus()
        }
    }

    // MARK: Browse All Versions

    func windowWillEnterVersionBrowser(_ notification: Notification) {
        tabs.isBrowsingVersions = true
    }

    func windowDidExitVersionBrowser(_ notification: Notification) {
        tabs.isBrowsingVersions = false
    }

    // MARK: Focus

    /// Puts the window into Focus or takes it out, as the chosen document asks (Focus.swift):
    /// in Focus the window is in full screen and its tab bar is hidden. A window that was in full
    /// screen before stays there afterwards.
    func setFocus(_ isInFocus: Bool) {
        guard let window, isInFocus != tabs.isInFocus else { return }
        tabs.isInFocus = isInFocus
        if isInFocus { wasFullScreenBeforeFocus = window.styleMask.contains(.fullScreen) }
        guard !wasFullScreenBeforeFocus else { return }
        // The tab bar, toolbar, sidebar and status bar go or come back first, and full screen is
        // entered or left once that is laid out. SwiftUI tells of the change in the middle of the
        // window's own layout. With the window resized right then, AppKit added the change of size
        // to its content twice: the pages were larger than the screen in Focus and cut off at the
        // right and the top, and an empty band was left over the tabs after it.
        DispatchQueue.main.async { [weak self] in
            // Focus may have been left or asked for again, or full screen left, in the meantime.
            guard let self, let window = self.window, self.tabs.isInFocus == isInFocus,
                  window.styleMask.contains(.fullScreen) != isInFocus else { return }
            window.contentView?.layoutSubtreeIfNeeded()
            window.toggleFullScreen(nil)
        }
    }

    /// In full screen the title bar comes down over the top of the window with the menu bar, in a
    /// window of its own, and covered the tabs and the toolbar row. While it is down, the tab bar
    /// and all under it go down as far; when it goes up again, so do they. AppKit gives no notice
    /// of it but the move of that window, which holds the window buttons.
    private func followTitleBar(isFullScreen: Bool) {
        if let titleBarMoveObserver { NotificationCenter.default.removeObserver(titleBarMoveObserver) }
        titleBarMoveObserver = nil
        titleBarAlphaObserver = nil
        tabBarTop?.constant = 0
        guard isFullScreen else { return }
        // Also here: a window that comes back in full screen at launch is told only this.
        tabs.leadingInset = 8
        titleBarMoveObserver = NotificationCenter.default.addObserver(
            forName: NSWindow.didMoveNotification, object: nil, queue: .main) { [weak self] note in
            let movedWindow = (note.object as AnyObject?).map(ObjectIdentifier.init)
            MainActor.assumeIsolated {
                guard let self, let titleBarWindow = self.window?.standardWindowButton(.closeButton)?.window,
                      movedWindow == ObjectIdentifier(titleBarWindow) else { return }
                self.moveTabBarUnderTitleBar()
            }
        }
        // At launch AppKit makes the title bar's window transparent without moving it.
        titleBarAlphaObserver = window?.standardWindowButton(.closeButton)?.window?
            .observe(\.alphaValue) { [weak self] _, _ in
                MainActor.assumeIsolated { self?.moveTabBarUnderTitleBar() }
            }
        moveTabBarUnderTitleBar()
    }

    /// Puts the top of the tab bar at the bottom of the title bar while it is down over the window.
    private func moveTabBarUnderTitleBar() {
        guard let window, window.styleMask.contains(.fullScreen),
              let titleBarWindow = window.standardWindowButton(.closeButton)?.window,
              titleBarWindow !== window else { return }
        // The menu bar comes down above the title bar, so this is both their heights; while
        // they are up, the title bar's window is above the screen and nothing is covered. A window
        // that comes back in full screen at launch has it over the top but transparent, until the
        // pointer first brings it down: nothing is covered then either.
        let coveredHeight = titleBarWindow.alphaValue > 0 ? window.frame.maxY - titleBarWindow.frame.minY : 0
        tabBarTop?.constant = max(0, coveredHeight.rounded())
    }

    func windowDidResignMain(_ notification: Notification) {
        clearMenuTarget()
    }

    /// Edit › Undo and Redo act on the chosen tab's document.
    func windowWillReturnUndoManager(_ window: NSWindow) -> UndoManager? {
        tabs.selectedTab?.document?.undoManager ?? loungeUndoManager
    }

    func windowWillClose(_ notification: Notification) {
        clearMenuTarget()
        Self.openControllers.removeAll { $0 === self }
    }
}

/// The window of tabs. Its close button and File › Close Window close it: its documents one by one
/// first, each asking about its unsaved changes. File › Close Tab (⌘W, which AppKit also sends as
/// `performClose`) closes the chosen file tab only.
private final class TabbedWindow: NSWindow {
    /// Japanese still being converted in a form field is taken as it stands before the keys go
    /// anywhere else: another field, the page, the Find field. PDFKit takes only the text converted
    /// already, and the rest was lost. Every way out of the field comes through here.
    override func makeFirstResponder(_ responder: NSResponder?) -> Bool {
        if let typing = firstResponder as? NSTextView, typing !== responder, typing.isInPageView {
            typing.acceptTextBeingConverted()
        }
        return super.makeFirstResponder(responder)
    }

    override func performClose(_ sender: Any?) {
        guard let controller = windowController as? TabbedWindowController else {
            return super.performClose(sender)
        }
        if let button = sender as? NSButton, button === standardWindowButton(.closeButton) {
            controller.closeWindowAfterTabs()
        } else {
            controller.closeSelectedTab()
        }
    }
}

/// A hosting view that is told to leave the window's size to the person.
@MainActor
private protocol HostingViewBridging: AnyObject {
    func leavesWindowSizeAlone()
}

extension NSHostingView: HostingViewBridging {
    func leavesWindowSizeAlone() {
        sizingOptions = []
        // Under the tab bar, out of the title bar: nothing of it to keep clear.
        safeAreaRegions = []
    }
}

// MARK: Views

/// A file tab's view: the document, from the file its document holds now.
private struct FileTabContent: View {
    let tab: FileTab

    var body: some View {
        DocumentView(file: tab.file, fileURL: tab.fileURL, undoManager: tab.document?.undoManager)
            .environment(\.isReopenedAfterQuit, tab.isReopenedAfterQuit)
            .environment(\.showsViewerModel) { [weak tab] model in tab?.model = model }
            .environment(\.showsOwnTab) { [weak tab] in
                guard let tab else { return }
                tab.windowController?.show(tab)
            }
            .environment(\.setsWindowFocus) { [weak tab] isInFocus in
                tab?.windowController?.setFocus(isInFocus)
            }
    }
}

extension EnvironmentValues {
    /// Told by `DocumentView` of the model it shows, so that the menus can act on it.
    @Entry var showsViewerModel: (@MainActor (ViewerModel) -> Void)?
    /// Chooses the document's own tab and brings its window to the front.
    @Entry var showsOwnTab: (@MainActor () -> Void)?
    /// Puts the document's window into Focus (full screen, no tab bar) or takes it out.
    @Entry var setsWindowFocus: (@MainActor (Bool) -> Void)?
}

// MARK: App

/// Opens a window with the Lounge when the app starts without a file or is brought back with
/// none, and opens the files chosen in a Lounge.
@MainActor
final class MacAppDelegate: NSObject, NSApplicationDelegate {
    func applicationWillFinishLaunching(_ notification: Notification) {
        // The system's window tabs are replaced by the tabs drawn here.
        NSWindow.allowsAutomaticWindowTabbing = false
        RecentDocuments.keepOutFoldersNotKept()
        // Before AppKit looks whether to bring the windows back.
        TabbedWindowController.keepWindowsOnQuitByDefault()
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        AnnotationPanels.shared.start()
        Toolbars.shared.start()
        SidebarPanels.shared.start()
        // Files the app was started with are opened by now, or are on their way on the next turn.
        DispatchQueue.main.async {
            if NSApp.windows.allSatisfy({ !($0.windowController is TabbedWindowController) }) {
                TabbedWindowController.openNewWindow()
            }
        }
    }

    /// No empty document at launch: the Lounge comes instead.
    func applicationDidBecomeActive(_ notification: Notification) {
        RecentDocuments.shared.update()
    }

    func applicationShouldOpenUntitledFile(_ sender: NSApplication) -> Bool { false }

    /// A click on the Dock icon with no window open: a window with the Lounge.
    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows: Bool) -> Bool {
        guard !hasVisibleWindows else { return true }
        TabbedWindowController.openNewWindow()
        return false
    }

    func applicationDockMenu(_ sender: NSApplication) -> NSMenu? {
        AppIconMenu.dockMenu(opening: self, #selector(openFromDock))
    }

    @objc private func openFromDock(_ item: NSMenuItem) { Task { await AppIconMenu.open(item) } }

    /// Opens a file whose location came out of a bookmark as a tab of the window in front, which
    /// is the Lounge it was chosen in, and keeps the access to it until the document closes.
    /// With `show`, that puts the document into a window instead.
    static func openDocument(at url: URL, show: ((TabbedDocument) -> Void)? = nil) {
        let controller = NSDocumentController.shared
        let isAccessing = url.startAccessingSecurityScopedResource()
        controller.openDocument(withContentsOf: url, display: show == nil) { document, wasOpen, error in
            if isAccessing {
                // A document that was open already has its own access.
                if let document = document as? TabbedDocument, !wasOpen {
                    document.keepAccess(to: url)
                } else {
                    url.stopAccessingSecurityScopedResource()
                }
            }
            // It is shown where it stands, and must not jump there when it is opened anew later.
            if wasOpen || error != nil { _ = OpenHistory.shared.takePlaceToGoOnFrom(of: url) }
            if let document = document as? TabbedDocument { show?(document) }
            if let error { controller.presentError(error) }
        }
    }

    /// Opens files as the tabs of one new window. A document that is open already has its tab, and
    /// is shown where that is.
    static func openInNewWindow(_ urls: [URL]) {
        // Made for the first document that needs it, so that none is left empty.
        var window: TabbedWindowController?
        for url in urls {
            openDocument(at: url) { document in
                if document.tab.windowController == nil {
                    let newWindow = window ?? TabbedWindowController.openNewWindow()
                    window = newWindow
                    newWindow.add(document.tab)
                    RecentDocuments.shared.update()
                }
                document.showWindows()
            }
        }
    }
}

/// The system's recent documents, which File › Open Recent lists. SwiftUI's menus cannot hold the
/// menu AppKit fills by itself, so it is made from the same list. AppKit tells of no change to it,
/// and SwiftUI makes its document controller before this app could put a subclass in its place,
/// so the list is read again whenever it may have changed: a document opened or saved under a
/// name, the menu cleared, the app coming to the front.
@MainActor
@Observable
final class RecentDocuments {
    static let shared = RecentDocuments()
    private(set) var urls = kept(NSDocumentController.shared.recentDocumentURLs)

    /// Whether the list is about to be read again.
    @ObservationIgnored private var isAboutToUpdate = false

    /// Reads the list again on the next turn: AppKit notes a document it opens only after making its
    /// window. Once for all that asked until then, as each reading waits for the system: with many
    /// files opened together, one for each of them kept the app from answering.
    func update() {
        guard !isAboutToUpdate else { return }
        isAboutToUpdate = true
        DispatchQueue.main.async {
            self.isAboutToUpdate = false
            self.urls = Self.kept(NSDocumentController.shared.recentDocumentURLs)
        }
    }

    /// Has the system's list, which the Dock shows too, take no document in a folder that is not kept in the
    /// Lounge's history. `NSDocumentController` is made to be asked by overriding this method, but a subclass
    /// comes too late here, so the method is replaced on the class of the controller there is.
    static func keepOutFoldersNotKept() {
        let controllerClass: AnyClass = type(of: NSDocumentController.shared)
        let selector = #selector(NSDocumentController.noteNewRecentDocumentURL(_:))
        guard let method = class_getInstanceMethod(controllerClass, selector) else { return }
        typealias Note = @convention(c) (AnyObject, Selector, NSURL) -> Void
        let original = unsafeBitCast(method_getImplementation(method), to: Note.self)
        let replacement: @convention(block) (AnyObject, NSURL) -> Void = { controller, url in
            // AppKit notes documents on the main thread, as it opens and saves them.
            if MainActor.assumeIsolated({ OpenHistory.shared.isKept((url as URL).path) }) { original(controller, selector, url) }
        }
        method_setImplementation(method, imp_implementationWithBlock(replacement))
    }

    /// Takes the documents in such folders off the system's list. It can only be emptied as a whole, so the others
    /// are noted anew, on the next turn: one noted at once was cleared as well (seen on macOS 26.6).
    func removeNotKept() {
        let controller = NSDocumentController.shared, noted = controller.recentDocumentURLs, kept = Self.kept(noted)
        urls = kept
        guard kept.count < noted.count else { return }
        controller.clearRecentDocuments(nil)
        DispatchQueue.main.async {
            // With the access that the entry in the list carries, for a file that is not open.
            for url in kept.reversed() { url.withSecurityScopedAccess { controller.noteNewRecentDocumentURL(url) } }
            self.update()
        }
    }

    /// Without those in the folders that are not kept in the Lounge's history.
    private static func kept(_ urls: [URL]) -> [URL] { urls.filter { OpenHistory.shared.isKept($0.path) } }
}

/// File › New, New Window, Open, Open Recent and the commands on the document itself (Save,
/// Duplicate, Rename, Move To, Revert To), and Window › Show Lounge.
///
/// SwiftUI puts the document commands in the menu only for its own `DocumentGroup`, so they are
/// listed here and sent along the responder chain, where AppKit's document of the chosen tab
/// answers them (`TabbedWindowController.select`): the same commands, with the same panels, as
/// before.
struct TabbedWindowCommands: Commands {
    @MenuViewerModel private var model
    private let recent = RecentDocuments.shared

    var body: some Commands {
        CommandGroup(replacing: .newItem) {
            // A new empty document, as a tab of the window in front.
            Button("New") {
                if OpenFileLimit.allowsOneMore() { NSDocumentController.shared.newDocument(nil) }
            }
                .keyboardShortcut("n")
            // A window of its own with a Lounge in it, as a browser's New Window.
            Button("New Window") { TabbedWindowController.openNewWindow() }
            Button("Open…") { NSDocumentController.shared.openDocument(nil) }
                .keyboardShortcut("o")
            Menu("Open Recent") {
                ForEach(recent.urls, id: \.self) { url in
                    Button(FileManager.default.displayName(atPath: url.path)) {
                        NSDocumentController.shared.openDocument(withContentsOf: url, display: true) { _, _, error in
                            if let error { NSDocumentController.shared.presentError(error) }
                        }
                    }
                }
                Divider()
                Button("Clear Menu") {
                    NSDocumentController.shared.clearRecentDocuments(nil)
                    recent.update()
                }
                    .disabled(recent.urls.isEmpty)
            }
        }
        // Close Tab and Close Window, in place of the one Close; File › Close Tab is a tab's, as in a
        // browser, and closes the window only from its Lounge.
        CommandGroup(replacing: .saveItem) {
            Button("Close Tab") { closeWindow(allTabs: false) }
                .keyboardShortcut("w")
            Button("Close Window") { closeWindow(allTabs: true) }
                .keyboardShortcut("w", modifiers: [.command, .shift])
            Divider()
            Group {
                Button("Save…") { send(#selector(NSDocument.save(_:))) }
                    .keyboardShortcut("s")
                Button("Duplicate") { send(#selector(NSDocument.duplicate(_:))) }
                    .keyboardShortcut("s", modifiers: [.command, .shift])
                Button("Rename…") { send(#selector(NSDocument.rename(_:))) }
                Button("Move To…") { send(#selector(NSDocument.move(_:))) }
                Menu("Revert To") {
                    Button("Last Saved") { send(#selector(NSDocument.revertToSaved(_:))) }
                    Button("Browse All Versions…") { send(#selector(NSDocument.browseVersions(_:))) }
                }
            }
            // The Lounge's tab has no document.
            .disabled(model == nil)
        }
        CommandGroup(before: .windowArrangement) {
            Button("Show Lounge") { TabbedWindowController.showLounge() }
            Button("Show Previous Tab") { frontController?.selectTab(byStepping: -1) }
                .keyboardShortcut(.tab, modifiers: [.control, .shift])
            Button("Show Next Tab") { frontController?.selectTab(byStepping: 1) }
                .keyboardShortcut(.tab, modifiers: .control)
            Divider()
        }
    }

    /// The window of tabs in front, which the tab commands act on.
    private var frontController: TabbedWindowController? {
        NSApp.mainWindow?.windowController as? TabbedWindowController
    }

    /// Close Tab and Close Window. A window that is not one of tabs (such as About) just closes.
    private func closeWindow(allTabs: Bool) {
        guard let controller = frontController else {
            (NSApp.keyWindow ?? NSApp.mainWindow)?.performClose(nil)
            return
        }
        if allTabs {
            controller.closeWindowAfterTabs()
        } else {
            controller.closeSelectedTab()
        }
    }

    /// Sends a document command to the chosen tab's document.
    private func send(_ action: Selector) {
        NSApp.sendAction(action, to: nil, from: nil)
    }
}
#endif
