import Combine
import PDFKit
#if os(iOS)
import PhotosUI
#endif
import SwiftUI
import UniformTypeIdentifiers

/// One PDF window: the sidebar, and the page view with page navigation, zoom, Find and page edits.
struct DocumentView: View {
    @State private var model: ViewerModel
    /// The window's undo manager, which is the document's own where a window shows one document.
    @Environment(\.undoManager) private var windowUndoManager
    #if os(macOS)
    /// Told of the model shown, so that the window's menus reach it (see `TabbedWindowController`).
    @Environment(\.showsViewerModel) private var showsViewerModel
    /// Chooses this document's tab in its window, before asking about its file.
    @Environment(\.showsOwnTab) private var showsOwnTab
    @State private var sidebarVisibility: NavigationSplitViewVisibility = .all
    /// The sidebar as it was before Focus, which hides it.
    @State private var sidebarVisibilityBeforeFocus: NavigationSplitViewVisibility = .all
    /// The sidebar as it was before Organizing, which hides it too.
    @State private var sidebarVisibilityBeforeOrganizing: NavigationSplitViewVisibility = .all
    /// Puts the window into Focus or takes it out (`TabbedWindowController.setFocus`).
    @Environment(\.setsWindowFocus) private var setsWindowFocus
    #else
    /// Whether the sidebar column is shown beside the pages in a wide window (iPad).
    @State private var isSidebarColumnShown = true
    /// The width the sidebar column was dragged to (SidebarWidth.swift).
    @AppStorage(SidebarWidth.key) private var sidebarWidth = SidebarWidth.initial
    /// The window's width, which limits the sidebar's.
    @State private var windowWidth: CGFloat = .infinity
    /// Whether the sidebar sheet is up in a narrow window (iPhone).
    @State private var isSidebarPresented = false
    /// Whether the column was shown before Organizing, which hides it.
    @State private var wasSidebarColumnShown = true
    /// The page command to run once the sidebar sheet it was chosen in has gone.
    @State private var commandAfterSidebar: (@MainActor () -> Void)?
    /// Measured height of the floating bar of page controls and the tool strip above it, which the
    /// pages keep free at their end.
    @State private var touchControlBarHeight: CGFloat = 0
    /// Measured height of the status bar (iPad), which the pages reach under as well.
    @State private var statusBarHeight: CGFloat = 0
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass
    /// Whether the page menu's Undo and Redo have anything to do (see UndoAvailability).
    @State private var canUndo = false
    @State private var canRedo = false
    @State private var isLoungePresented = false
    @State private var loungeSearch = LoungeSearch()
    @State private var isSettingsPresented = false
    /// The document chosen in the Lounge, opened in this window once the Lounge has gone.
    @State private var documentFromLounge: URL?
    #endif

    /// What is typed into the page number field, and whether it is being typed into.
    @State private var typedPageNumber = ""
    @AppStorage(ViewerModel.showsRulerKey) private var showsRuler = false
    @FocusState private var isTypingPageNumber: Bool

    /// The document shown. It stays until the window changes over to `file`.
    @State private var shownFile: PDFFileDocument
    /// True while the person is asked whose changes to keep: theirs, or those made elsewhere.
    @State private var isChoosingVersion = false
    /// True while the person is told that the file was overwritten with something that is no PDF.
    @State private var isTellingUnreadable = false
    /// What the person chose in either of those two alerts, until it is done.
    @State private var changedFileAnswer: ChangedFileAnswer?
    /// The open panels with input that is not in the document yet.
    @State private var inputPanels = InputPanels()
    /// Set while a change made elsewhere waits for the person to finish in a panel: whether
    /// changes of their own were at stake when it came.
    @State private var waitingChangeWouldLoseChanges: Bool?
    /// True when a form field was left for the person, until the pages are shown anew.
    @State private var hasFinishedTyping = false
    /// Where the person was before the file was read again, until its pages are shown.
    @State private var placeBeforeReload: ReadingPlace?
    /// The page last read, while the person is offered to go on from it.
    @State private var offeredPageIndex: Int?

    /// The document Save writes. Another one comes when the file changed elsewhere (from SwiftUI
    /// on iOS, from `TabbedDocument` on the Mac).
    private let file: PDFFileDocument
    /// The file's location may change while the window is open (Save As, a first save).
    private var fileURL: URL? {
        // Until SwiftUI tells of the new place itself, if it does.
        if let rename, rename.isOf(givenURL) { return rename.to }
        return givenURL
    }
    private let givenURL: URL?
    /// The file was renamed in the Lounge while it was open here. On iOS the document goes along and is
    /// saved to the new place, but SwiftUI goes on giving the old one (seen on iOS 26.2).
    @State private var rename: OpenHistory.Rename?
    /// The document's own undo manager, given where one window holds several documents (the Mac's
    /// tabs): there the window's undo manager is that of the tab chosen, which may be another one.
    private let documentUndoManager: UndoManager?

    init(file: PDFFileDocument, fileURL: URL?, undoManager: UndoManager? = nil) {
        _model = State(initialValue: ViewerModel(document: file.pdf, passwordProtection: file.passwordProtection))
        _shownFile = State(initialValue: file)
        self.file = file
        givenURL = fileURL
        documentUndoManager = undoManager
    }

    /// The undo manager of this document, which every edit registers with.
    private var undoManager: UndoManager? { documentUndoManager ?? windowUndoManager }

    var body: some View {
        documentWindow
            // A new model means a new page view, menus and undo target, so all of it is made again.
            .id(ObjectIdentifier(model))
            #if os(iOS)
            // The same document sent again comes to this window instead of a second one.
            .background(OpenWithWindowChoice(fileURL: fileURL))
            .modifier(MissedChangeReader(undoManager: undoManager))
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("Lounge", systemImage: "books.vertical") { isLoungePresented = true }
                }
            }
            .sheet(isPresented: $isLoungePresented, onDismiss: openDocumentFromLounge) {
                LoungeView(openDocument: { url in
                    documentFromLounge = url
                    isLoungePresented = false
                }, search: loungeSearch, shownFileURL: fileURL)
                .onAppear { model.loungeSearch = loungeSearch }
                .onDisappear { model.loungeSearch = nil }
                // As large as an iPad's screen allows, so that the activity history shows more weeks.
                .loungeSheetSize()
            }
            #endif
            .modifier(ChangeObserver(undoManager: undoManager) { documentChanged() })
            // Out here, where a file that is read again does not count as opened once more.
            .modifier(OpenHistoryRecorder(fileURL: fileURL, model: model))
            .onChange(of: OpenHistory.shared.lastRename) { _, last in
                // A second renaming begins at the place the first one led to.
                guard let last, let givenURL, last.isOf(fileURL) else { return }
                rename = OpenHistory.Rename(from: givenURL, to: last.to)
            }
            .onChange(of: ObjectIdentifier(file)) {
                #if os(iOS)
                // UIKit drops the undo steps as it reads a file again, which no notification tells.
                // The window goes on with the same pages here, so its menu has to be told.
                if file.isUnreadable {
                    undoManager?.removeAllActions()
                    (canUndo, canRedo) = (false, false)
                }
                #endif
                fileChangedElsewhere()
            }
            .environment(inputPanels)
            // Taken up here rather than in a sheet's `onDismiss`, which still has the view of when
            // the sheet opened, with the file from before the change.
            .onChange(of: isInPanel) { _, isInPanel in
                if !isInPanel { takeUpWaitingChange() }
            }
            .alert("The file was changed elsewhere", isPresented: $isChoosingVersion) {
                Button("Keep My Changes") { changedFileAnswer = .keepMine }
                // Not marked as destructive: SwiftUI then adds Cancel, which would choose neither.
                Button("Use Changed File") { changedFileAnswer = .useChangedFile }
            } message: {
                Text("Another app or window saved this file while it had changes of yours. Only one version can be kept.")
            }
            .alert("The file was changed elsewhere", isPresented: $isTellingUnreadable) {
                Button("Keep This Version") { changedFileAnswer = .keepOverUnreadableFile }
                Button("Not Now", role: .cancel) { changedFileAnswer = .notNow }
            } message: {
                Text("Another app or window saved this file, and it can no longer be opened as a PDF. This window still shows the version from before. Nothing you change here is saved unless you keep this version.")
            }
            // Done here rather than by the buttons, which still have the view of when the alert
            // came up: the file may have changed again since.
            .onChange(of: changedFileAnswer) { _, answer in
                guard let answer else { return }
                changedFileAnswer = nil
                follow(answer)
            }
    }

    #if os(iOS)
    /// Opens the document chosen in the Lounge in place of this one. Only once the sheet is gone,
    /// since the document window cannot go back to the document list under it.
    private func openDocumentFromLounge() {
        guard let url = documentFromLounge else { return }
        documentFromLounge = nil
        // Before iOS 18 the Lounge offers only the document that is here already (see LoungeView).
        guard #available(iOS 18.0, *),
              let scene = model.pdfView?.window?.windowScene,
              let documentScreen = DocumentWindowSwitch.documentScreen(in: scene) else { return }
        Task { await DocumentWindowSwitch.open(url, in: documentScreen) }
    }
    #endif

    /// The person changed the document, which Save then has to write.
    private func documentChanged() {
        shownFile.unsavedChanges.wereMade()
        // A change that cannot be saved must not go without a word, also after Not Now.
        if file.isUnreadable { fileChangedElsewhere() }
    }

    /// Another app, or another window, saved this file, and it was read again. The `State`
    /// above keeps the first document; left at that, the window went on showing the old pages,
    /// and the next save wrote them over the other version, or left out what was edited here.
    private func fileChangedElsewhere() {
        // Asked now: the time to finish the typing must not make a save of a moment ago look old.
        let wouldLoseChanges = shownFile.unsavedChanges.wouldBeLost(at: file.changedAt)
        // What is typed in a panel is in the panel alone until its button is pressed, and both the
        // question and the pages shown anew would close it, so they wait for the person to finish.
        guard !isInPanel else {
            waitingChangeWouldLoseChanges = wouldLoseChanges || waitingChangeWouldLoseChanges == true
            return
        }
        guard model.isTypingInFormField else {
            showOrAskAboutChangedFile(wouldLoseChanges: wouldLoseChanges)
            return
        }
        // Text still in its form field is not in the document yet and does not count as a change,
        // so it would go without a word. Put in first, it counts, and is there to be kept.
        Task {
            let hasTyped = await model.finishTypingInFormField()
            hasFinishedTyping = true
            if hasTyped { shownFile.unsavedChanges.wereMade() }
            showOrAskAboutChangedFile(wouldLoseChanges: wouldLoseChanges || hasTyped)
        }
    }

    /// True while the person is in a panel that the file read again would take away: one with
    /// their input, the save panel of Extract Page, Export Text, Split File and Export Page as
    /// Image, or the notice after Export Text of the pages it left out.
    private var isInPanel: Bool {
        inputPanels.isAnyOpen
            || !model.pendingSplitFiles.isEmpty || !model.splitFiles.isEmpty
            || !model.pendingPageImages.isEmpty || !model.exportedPageImages.isEmpty
            || model.exportedFile != nil || model.textExportNotice != nil
    }

    /// The panel is gone: a change made elsewhere meanwhile gets its turn. Input that was
    /// confirmed counts as a change by now, input that was canceled does not.
    private func takeUpWaitingChange() {
        guard let wouldLoseChanges = waitingChangeWouldLoseChanges else { return }
        waitingChangeWouldLoseChanges = nil
        // An alert is gone as soon as its button is pressed, before the undo group of the edit it
        // made has closed, which is when the edit gets counted (see `ChangeObserver`).
        let isEditBeingMade = (undoManager?.groupingLevel ?? 0) > 0
        showOrAskAboutChangedFile(wouldLoseChanges: wouldLoseChanges || isEditBeingMade
            || shownFile.unsavedChanges.wouldBeLost())
    }

    /// Asks which version to keep when changes of the person's own are at stake, and otherwise
    /// shows the file as it is now.
    private func showOrAskAboutChangedFile(wouldLoseChanges: Bool) {
        #if os(macOS)
        // A question about this file comes on its own tab, not over another tab or the Lounge.
        if file.isUnreadable || wouldLoseChanges { showsOwnTab?() }
        #endif
        // There is no other version to show: the person is told, and goes on seeing theirs.
        if file.isUnreadable {
            isTellingUnreadable = !isChoosingVersion
            // Remembered until a readable version comes, also where they were saved a moment ago:
            // that save is gone from the file.
            if wouldLoseChanges { shownFile.unsavedChanges.wereMade() }
            return
        }
        // With changes of their own at stake, the person chooses; until then they see their version.
        if wouldLoseChanges {
            // An alert that is up cannot be changed for another; its button comes back here.
            isChoosingVersion = !isTellingUnreadable
        } else if !isChoosingVersion {
            isTellingUnreadable = false
            showReloadedDocument()
        }
    }

    /// Does what the person chose, unless the file has meanwhile turned from a readable version
    /// into an unreadable one or back: that is a question they have not seen yet.
    private func follow(_ answer: ChangedFileAnswer) {
        switch (answer, file.isUnreadable) {
        case (.keepMine, false): keepMyChanges()
        case (.useChangedFile, false): showReloadedDocument()
        // Their own version was chosen over a readable one; all the more over this.
        case (.keepMine, true), (.keepOverUnreadableFile, true): keepVersionOverUnreadableFile()
        case (.notNow, true): break
        case (.useChangedFile, true), (.keepOverUnreadableFile, false), (.notNow, false):
            // The alert about an unreadable file stays for a readable one only with changes at stake.
            showOrAskAboutChangedFile(wouldLoseChanges: true)
        }
    }

    /// Keep This Version: the pages shown go back into the file, which is saved at once.
    private func keepVersionOverUnreadableFile() {
        file.takeContents(from: shownFile)
        shownFile = file
        // The pages stay as they are, except after the typing in a form field was finished for the
        // person (see `keepMyChanges`).
        if hasFinishedTyping {
            show(ViewerModel(document: file.pdf, passwordProtection: file.passwordProtection))
        }
        #if os(iOS)
        file.unsavedChanges.wereMade()
        // There is no new undo step, which is what otherwise marks the document as changed.
        guard let document = UIDocument.open(with: undoManager) else { return }
        document.updateChangeCount(.done)
        Task { await document.autosave() }
        #endif
    }

    /// Keep My Changes: what the window shows stays, and goes into the file with the next save.
    private func keepMyChanges() {
        let changedFile = ViewerModel(document: file.pdf, passwordProtection: file.passwordProtection)
        file.takeContents(model.document, passwordProtection: model.passwordProtectionSetting)
        shownFile = file
        // PDFKit does not notice that the typing in a form field was finished for it, and would
        // not let the person into that field again (seen on iOS 26.2), so the same pages are
        // shown anew. Otherwise the window stays as it is, with its scrolling and any work under way.
        if hasFinishedTyping {
            show(ViewerModel(document: file.pdf, passwordProtection: file.passwordProtection))
        }
        // The earlier steps belong to this version, so Undo must not reach them from the other one.
        // On the Mac `NSDocument` has already dropped them, as it does when it reads a file again.
        undoManager?.removeAllActions()
        registerSwitch(to: changedFile)
    }

    /// Makes Undo (or Redo) of Keep My Changes show the other version. The undo step is also what
    /// makes the system save the kept version: it does so only for a document marked as changed.
    private func registerSwitch(to version: ViewerModel) {
        undoManager?.registerUndo(withTarget: file) { _ in
            MainActor.assumeIsolated {
                let previous = model
                file.takeContents(version.document, passwordProtection: version.passwordProtectionSetting)
                show(version)
                registerSwitch(to: previous)
            }
        }
        undoManager?.setActionName(String(localized: "Keep My Changes"))
    }

    /// Changes the window over to the file as it is now, at the page it showed.
    private func showReloadedDocument() {
        model.cancelTextRecognition()
        // The undo steps change the old document, which is no longer the one shown or saved.
        undoManager?.removeAllActions()
        shownFile = file
        show(ViewerModel(document: file.pdf, passwordProtection: file.passwordProtection))
    }

    /// Puts a version of the document on screen, at the page the window showed.
    private func show(_ version: ViewerModel) {
        let place = model.readingPlace
        placeBeforeReload = place
        hasFinishedTyping = false
        version.openFindField(as: place.find)
        // The file read again stays in the mode the person chose, if its permissions allow it.
        version.choose(model.documentMode)
        model = version
    }

    /// Goes to the page last read, if the document was opened from the Lounge, and otherwise offers
    /// to. One that is locked has to wait for its password.
    private func goOnReading() {
        guard !model.isLocked, let fileURL else { return }
        if let place = OpenHistory.shared.takePlaceToGoOnFrom(of: fileURL) {
            model.goOnReading(at: place)
        } else if model.currentPageIndex == 0 {
            let model = model
            Task {
                let index = await OpenHistory.shared.pageToOffer(for: fileURL, of: model.pageCount)
                // The person may be on their way already.
                guard model.currentPageIndex == 0 else { return }
                withAnimation { offeredPageIndex = index }
            }
        }
    }

    /// The height of the bar that floats over the pages, where there is one.
    private var floatingBarHeightPt: CGFloat {
        #if os(iOS)
        touchControlBarHeight
        #else
        0
        #endif
    }

    private var documentWindow: some View {
        windowContent
            .focusedSceneValue(\.viewerModel, model)
            #if os(iOS)
            // The focused scene value does not reach the menu bar on iPadOS; see MenuViewerModel.
            .modifier(MenuBarTarget(model: model))
            .background(DocumentNavigationBarFix(isInFocus: model.isInFocus))
            #endif
            // The document closed: what Recognize Text reads has nowhere to go, and it would go on
            // using the processor for as long as the pages last.
            .onDisappear { model.cancelTextRecognition() }
            // Page edits register their undo with the window's undo manager.
            .onAppear {
                model.undoManager = undoManager
                model.fileURL = fileURL
                #if os(macOS)
                showsViewerModel?(model)
                #endif
            }
            // After the window is on screen: an alert asked for in onAppear is dropped on macOS.
            .task {
                await Task.yield()
                if let place = placeBeforeReload {
                    placeBeforeReload = nil
                    model.go(to: place)
                } else {
                    goOnReading()
                }
                model.showOpeningNotices()
            }
            // The password was given: the pages are there from now on.
            .onChange(of: model.isLocked) {
                Task {
                    await Task.yield()
                    goOnReading()
                }
            }
            // Open already as a place in it is chosen in the Lounge. A document that is only being
            // opened for it takes the place from the history (see `goOnReading`).
            .onChange(of: OpenHistory.shared.chosenPlace) { _, chosen in
                guard let chosen, let fileURL, fileURL.resolvingSymlinksInPath().path == chosen.path else { return }
                _ = OpenHistory.shared.takePlaceToGoOnFrom(of: fileURL)
                model.goOnReading(at: chosen.place)
            }
            .onChange(of: undoManager) { _, manager in model.undoManager = manager }
            .onChange(of: fileURL) { _, url in model.fileURL = url }
            .modifier(PageFilePanels(model: model, isOnTop: !isSidebarShownAsSheet))
            .modifier(OrganizingQuestion(model: model, isOnTop: !isSidebarShownAsSheet) { command in
                model.choose(.organizing)
                command()
            })
            .sheet(item: commentEditorBinding(fromSidebar: false)) { editing in
                CommentEditor(model: model, annotation: editing.annotation)
                    .holdsInput()
            }
            #if os(iOS)
            .sheet(isPresented: $isSettingsPresented) { SettingsSheet() }
            #endif
            .overlay {
                // Recognize Text covers the pages with its progress and a Cancel button.
                if let progress = model.textRecognitionProgress {
                    PageProgressView(title: "Recognizing Text", progress: progress,
                                     cancel: model.cancelTextRecognition)
                }
            }
            #if os(iOS)
            // Recognize Text started from the sidebar: its progress and notice are shown on the
            // window, which the sidebar sheet would cover, so the sheet steps aside.
            .onChange(of: model.isRecognizingText || model.textRecognitionNotice != nil) { _, isShowing in
                if isShowing { isSidebarPresented = false }
            }
            // Organizing shows the thumbnails in the window: the sheet steps aside, and the column
            // makes room and comes back as it was.
            .onChange(of: model.showsPageGrid) { _, isShown in
                if isShown {
                    isSidebarPresented = false
                    wasSidebarColumnShown = isSidebarColumnShown
                    isSidebarColumnShown = false
                } else {
                    isSidebarColumnShown = wasSidebarColumnShown
                }
            }
            // The window widened (iPad multitasking) while the sheet was up: the sidebar moves
            // into its column, so the sheet goes away rather than linger over the split view.
            .onChange(of: usesSidebarColumn) { _, isColumn in
                if isColumn { isSidebarPresented = false }
            }
            #endif
            .noticeAlert("Recognize Text", message: Bindable(model).textRecognitionNotice)
            .noticeAlert("Password Protection", message: Bindable(model).protectionNotice)
            // Shown after the Password Protection notice, if both apply: one alert at a time.
            .noticeAlert("Digital Signature", message: Bindable(model).digitalSignatureNotice,
                         isOnTop: model.protectionNotice == nil)
            .noticeAlert("Page Edit Failed", message: Bindable(model).editFailure)
            .noticeAlert("Link Not Opened", message: Bindable(model).linkNotice)
    }

    /// The comment editor's presentation, given to the sheet that is on top: the sidebar sheet's
    /// while it is up (iPhone), the window's otherwise.
    private func commentEditorBinding(fromSidebar: Bool) -> Binding<CommentEditing?> {
        let isOnTop = isSidebarShownAsSheet == fromSidebar
        return Binding(get: { isOnTop ? model.editingComment : nil },
                       set: { model.editingComment = $0 })
    }

    #if os(iOS)
    /// True where the window is wide enough (iPad, regular width) for the sidebar to sit beside
    /// the pages, as on the Mac. A narrow window (iPhone) gets the sidebar as a sheet instead.
    private var usesSidebarColumn: Bool {
        horizontalSizeClass == .regular
    }
    #endif

    /// True while the sidebar sheet is up (iPhone); panels then open over it, not under it.
    /// A sidebar column is part of the window, so panels open on the window as on the Mac.
    private var isSidebarShownAsSheet: Bool {
        #if os(iOS)
        isSidebarPresented && !usesSidebarColumn
        #else
        false
        #endif
    }

    #if os(iOS)
    /// The Sidebar button in the touch control bar: shows or hides the column where there is one
    /// (iPad), else opens the sheet (iPhone). The Mac uses the split view's own toggle.
    private func toggleSidebar() {
        // A narrow window has no column; its sheet carries its own Done button to close it.
        guard usesSidebarColumn else {
            isSidebarPresented = true
            return
        }
        withAnimation { isSidebarColumnShown.toggle() }
    }
    #endif


    /// What the window shows: on the Mac with the toolbar row over it, as the tab's window has no
    /// toolbar of its own (`DocumentToolbar`), and the status bar under it; on iOS the system's bars
    /// are around it, and an iPad's wide window has the status bar along the bottom.
    @ViewBuilder
    private var windowContent: some View {
        #if os(macOS)
        VStack(spacing: 0) {
            // Focus shows the pages only (Focus.swift).
            if !model.isInFocus {
                DocumentToolbar(model: model, sidebarVisibility: $sidebarVisibility)
                Divider()
            }
            content
            if !model.isInFocus {
                Divider()
                StatusBar(model: model, pageNumberField: pageNumberField)
            }
        }
        .modifier(FocusExit(model: model))
        .onChange(of: model.isInFocus) { _, isInFocus in
            // The sidebar goes for Focus and comes back as it was.
            if isInFocus {
                sidebarVisibilityBeforeFocus = sidebarVisibility
                sidebarVisibility = .detailOnly
            } else {
                sidebarVisibility = sidebarVisibilityBeforeFocus
            }
            setsWindowFocus?(isInFocus)
        }
        .onChange(of: model.showsPageGrid) { _, isShown in
            // The thumbnails take the sidebar's room, and it comes back as it was. In Focus it is
            // hidden already, so what comes back after Focus is changed instead.
            let sidebar = model.isInFocus ? $sidebarVisibilityBeforeFocus : $sidebarVisibility
            if isShown {
                sidebarVisibilityBeforeOrganizing = sidebar.wrappedValue
                sidebar.wrappedValue = .detailOnly
            } else {
                sidebar.wrappedValue = sidebarVisibilityBeforeOrganizing
                model.returnKeysToPages()
            }
        }
        #else
        content
            .modifier(FocusExit(model: model))
            // Focus hides the system's bars too: the navigation bar, the status bar and the home
            // indicator belong to `DocumentGroup`'s controllers outside this content, so
            // `DocumentNavigationBarFix` hides them through UIKit.
            .safeAreaInset(edge: .bottom, spacing: 0) {
                if showsStatusBar && !model.isInFocus {
                    VStack(spacing: 0) {
                        Divider()
                        StatusBar(model: model, pageNumberField: pageNumberField)
                    }
                    .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { statusBarHeight = $0 }
                }
            }
        #endif
    }

    #if os(iOS)
    /// True where the window is wide enough for the status bar (iPad), which then holds the page
    /// navigation and Page Display; an iPhone keeps them in its floating bar and page menu.
    private var showsStatusBar: Bool { usesSidebarColumn }
    #endif

    @ViewBuilder
    private var content: some View {
        // Pick what to show: the password prompt, an empty new document, or the pages.
        if model.isLocked {
            PasswordPrompt(model: model)
                // All the room there is, or the toolbar row above it on the Mac would come down to it.
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else if model.pageCount == 0 {
            ContentUnavailableView {
                Label("No Pages", systemImage: "doc")
            } description: {
                Text("Insert pages from PDF files or images, or a blank page, to build this document.")
            } actions: {
                // The same choices as in the page actions, stacked as buttons.
                VStack {
                    Button("Insert Pages…") { model.inOrganizing { model.isChoosingPagesToInsert = true } }
                        .disabled(!model.canChoosePageCommands)
                    NewPageButtons(model: model)
                    #if os(iOS)
                    // The bar with Undo and Redo comes with the pages, so once the last page was
                    // undone there would be no way back to it.
                    if canUndo || canRedo {
                        HStack(spacing: 24) { undoButtons }
                    }
                    #endif
                }
                .labelStyle(.titleOnly)
            }
            // All the room there is, for the same reason as the password prompt.
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            #if os(iOS)
            .modifier(UndoAvailability(undoManager: undoManager, canUndo: $canUndo, canRedo: $canRedo))
            #endif
        } else {
            #if os(macOS)
            NavigationSplitView(columnVisibility: $sidebarVisibility) {
                HStack(spacing: 0) {
                    SidebarView(model: model, isColumnShown: sidebarVisibility != .detailOnly)
                    // Beside the thumbnails, not over them: a scroll bar may be there.
                    SidebarHandle()
                }
                .navigationSplitViewColumnWidth(min: SidebarWidth.minimum, ideal: SidebarWidth.chosen, max: SidebarWidth.maximum)
            } detail: {
                // The panels come and go beside the page view, which stays the same view.
                pageView.modifier(AnnotationDockBeside(model: model))
            }
            #else
            pagesWithSidebar
            #endif
        }
    }

    #if os(iOS)
    /// The pages with the sidebar: a column beside them in a wide window (iPad), where choosing
    /// a page or bookmark leaves it open, and a sheet over them in a narrow one (iPhone), where
    /// choosing closes it. The Sidebar button shows and hides either.
    ///
    /// The pages stay the same view in both. With a layout of its own for each width, SwiftUI
    /// made a new PDFView whenever the window crossed over, and the place, the zoom and the page
    /// layout were lost. This is a plain stack, not a NavigationSplitView: the iOS document
    /// window already has its own navigation bar, and a split view inside it adds a second bar
    /// with a second title and back button.
    private var pagesWithSidebar: some View {
        HStack(spacing: 0) {
            // The column needs a wide window, and comes and goes with the Sidebar button.
            if usesSidebarColumn && isSidebarColumnShown && !model.isInFocus {
                SidebarView(model: model)
                    .frame(width: min(sidebarWidth, SidebarWidth.maximum(inWindowWidth: windowWidth)))
                    .transition(.move(edge: .leading))
                Divider()
                    .ignoresSafeArea(edges: .bottom)
                    .overlay {
                        SidebarHandle(width: $sidebarWidth, maximum: SidebarWidth.maximum(inWindowWidth: windowWidth))
                    }
                    // Over the pages, which would else lie on the handle's right half.
                    .zIndex(1)
            }
            pageView
        }
        .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { windowWidth = $0 }
        // Across the sidebar column too, as the field is as wide as the window.
        .safeAreaInset(edge: .bottom, spacing: 0) { FindFieldBackdrop(model: model) }
        .modifier(DismissedKeyboardFix(model: model))
        .sheet(isPresented: $isSidebarPresented, onDismiss: {
            commandAfterSidebar?()
            commandAfterSidebar = nil
        }) {
            NavigationStack {
                // Choosing a page or bookmark closes the sheet to show it.
                SidebarView(model: model) { isSidebarPresented = false }
                    .toolbar {
                        ToolbarItem(placement: .confirmationAction) {
                            Button("Done") { isSidebarPresented = false }
                        }
                    }
                    // The document window's back button leaks into the sheet and does nothing there.
                    .navigationBarBackButtonHidden()
                    // iOS shows one sheet at a time, so the comment editor opens over the
                    // sidebar while the sidebar is up.
                    .sheet(item: commentEditorBinding(fromSidebar: true)) { editing in
                        CommentEditor(model: model, annotation: editing.annotation)
                            .holdsInput()
                    }
                    // The same goes for the file panels of the thumbnails' page actions.
                    .modifier(PageFilePanels(model: model, isOnTop: true))
                    // Changing to Organizing closes the sheet, and a file panel can open only then.
                    .modifier(OrganizingQuestion(model: model, isOnTop: true) { command in
                        commandAfterSidebar = command
                        model.choose(.organizing)
                    })
            }
            .presentationDetents([.medium, .large])
        }
    }
    #endif

    /// The page view itself; on iOS it is told the height of the bars over its end.
    private var pages: PDFKitView {
        #if os(iOS)
        PDFKitView(model: model, isHidden: model.showsPageGrid, touchControlBarHeight: touchControlBarHeight
                   + (showsStatusBar && !model.isInFocus ? statusBarHeight : 0))
        #else
        PDFKitView(model: model, isHidden: model.showsPageGrid)
        #endif
    }

    private var pageNumberField: PageNumberField {
        PageNumberField(model: model, typedNumber: $typedPageNumber, isEditing: $isTypingPageNumber)
    }

    /// The pages with Find and the page controls.
    private var pageView: some View {
        // Focus shows the pages only (Focus.swift).
        RulerFrame(model: model, isShown: showsRuler && !model.isInFocus && !model.showsPageGrid) {
            pages
                // Below the layers of the tools, which take the clicks while one is picked.
                .overlay { if !model.showsPageGrid { PageBookmarkMarks(model: model) } }
                .overlay {
                    // Marking Black Out areas takes drags first; otherwise a drawing tool takes
                    // taps and drags, and Select Text leaves them to PDFKit.
                    if model.isMarkingBlackOut {
                        BlackOutCanvas(model: model)
                    } else {
                        switch model.annotationTool {
                        case _ where model.showsPageGrid: EmptyView()
                        case .selectText: ArrowGoneToRing(model: model).allowsHitTesting(false)
                        case .selectAnnotation: AnnotationSelectionCanvas(model: model)
                        default: AnnotationCanvas(model: model)
                        }
                    }
                }
                .ignoresSafeArea(edges: .bottom)
        }
        // Organizing shows all pages as thumbnails. The page view stays behind them, hidden, so
        // that it keeps its place and zoom.
        .overlay {
            if model.showsPageGrid { ThumbnailList(model: model, isPageGrid: true) }
        }
        #if os(iOS)
        .searchable(text: $model.findText, isPresented: $model.isFindFieldOpen, prompt: "Find")
        .modifier(FindFieldFocus(model: model))
        .onSubmit(of: .search) { model.findOrGoToNextMatch() }
        #endif
        .onChange(of: model.findText) { _, newValue in
            // Clearing the field (or its ✕ button) removes the highlights.
            if newValue.isEmpty { model.clearFind() }
        }
        #if os(iOS)
        // iOS shows no bottom toolbar inside a document window, so the controls
        // float in a bar of their own above the Find field.
        .safeAreaInset(edge: .bottom) {
            // Focus shows the pages only (Focus.swift).
            if !model.isInFocus {
                VStack(spacing: 0) {
                    AnnotationToolStrip(model: model, isTypingPageNumber: isTypingPageNumber)
                    touchControlBar
                }
                // The pages reach under the bars and keep their height free at their end.
                .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { touchControlBarHeight = $0 }
            }
        }
        #endif
        .modifier(ContinueReadingOffer(model: model, pageIndex: $offeredPageIndex, bottomInsetPt: floatingBarHeightPt))
    }

    #if os(iOS)
    /// Page navigation and find results for touch screens, in one compact bar.
    /// Every icon is a full 44×44 touch target, so on an iPhone the bar cannot hold the page
    /// buttons and the find results at once. `ViewThatFits` measures each arrangement in turn and
    /// shows the first that fits on one line, so nothing in it ever wraps: an iPad or a phone
    /// with no search shows everything, while search results on a phone take the place of the
    /// Previous Page and Next Page buttons (the matches move through the pages, and the page
    /// field still jumps to a number), and a long count such as "12 of 120" is shortened last.
    private var touchControlBar: some View {
        ViewThatFits(in: .horizontal) {
            touchControlRow(showsPageButtons: true)
            touchControlRow(showsPageButtons: false)
            touchControlRow(showsPageButtons: false, isMatchCountShort: true)
        }
        .labelStyle(TouchTargetIconLabelStyle())
        // One line has no room for the accessibility text sizes: the page buttons went missing and
        // the match count was cut to "…". As in the system's own bars, the text stops growing.
        .dynamicTypeSize(...DynamicTypeSize.xxxLarge)
        .padding(.horizontal, 8)
        .background(.regularMaterial, in: Capsule())
        .padding(.bottom, 8)
    }

    /// One arrangement of the bar's controls for `touchControlBar` to try. The touch targets
    /// touch each other, so the space between the icons is the targets' own margin.
    private func touchControlRow(showsPageButtons: Bool, isMatchCountShort: Bool = false) -> some View {
        HStack(spacing: 0) {
            // An iPhone's number pad has no key to confirm or to leave, so while a page number is
            // typed, the buttons at the ends of the bar do that. They are as wide as the ones they
            // stand in for: another arrangement would make the field anew and end the typing.
            if isTypingPageNumber {
                Button("Cancel", systemImage: "xmark") { isTypingPageNumber = false }
            } else {
                Button("Sidebar", systemImage: "sidebar.left") { toggleSidebar() }
            }
            // The page buttons are the first to give way to the find results. With a status bar
            // (iPad) the page navigation is there instead.
            if showsPageButtons && !showsStatusBar {
                Button("Previous Page", systemImage: "chevron.up") { model.goToPreviousPage() }
                    .disabled(!model.canGoToPreviousPage)
            }
            if !showsStatusBar {
                pageNumberField
                    // The stack would share the room left evenly with the match count, and so cut
                    // the number of pages short although all of it fits.
                    .layoutPriority(1)
            }
            if showsPageButtons && !showsStatusBar {
                Button("Next Page", systemImage: "chevron.down") { model.goToNextPage() }
                    .disabled(!model.canGoToNextPage)
            }
            FindStatus(model: model, isMatchCountShort: isMatchCountShort)
            annotateMenu.disabled(model.showsPageGrid)
            if isTypingPageNumber {
                Button("Go to Page", systemImage: "checkmark") {
                    pageNumberField.jump()
                    isTypingPageNumber = false
                }
            } else {
                pageMenu
            }
        }
    }

    /// Text markup and drawing tools; the icon shows the tool in use.
    private var annotateMenu: some View {
        Menu("Annotate", systemImage: model.annotationTool == .selectText
             ? "pencil.tip.crop.circle" : model.annotationTool.systemImage) {
            AnnotationActions(model: model)
        }
        // The icon's own name ("Markup", "Draw") would replace the menu's name for VoiceOver.
        .accessibilityLabel(Text("Annotate"))
        .accessibilityValue(Text(model.annotationTool.title))
    }

    /// Undo and Redo for touch screens; their availability comes from UndoAvailability.
    @ViewBuilder
    private var undoButtons: some View {
        Button("Undo", systemImage: "arrow.uturn.backward") { undoManager?.undo() }
            .disabled(!canUndo)
        Button("Redo", systemImage: "arrow.uturn.forward") { undoManager?.redo() }
            .disabled(!canRedo)
    }

    /// Page edits for touch screens, where there is no menu bar; Undo and Redo come first.
    /// A menu on iOS shows only about eleven rows before it scrolls, so Undo and Redo share one
    /// row, the items for the whole file sit in a File submenu (as in the Mac's File menu), and
    /// the page actions in a Page Actions submenu (named as the sidebar's button for them).
    /// Its icon is a page with "…", the menu of more for the page and the file; two stacked pages
    /// ("doc.on.doc") is the system's Copy icon and read as one.
    private var pageMenu: some View {
        Menu("Page", systemImage: "doc.badge.ellipsis") {
            ControlGroup { undoButtons }
            // Without a status bar (iPhone) the mode is chosen here.
            if !showsStatusBar {
                Menu("Mode", systemImage: model.documentMode.systemImage) {
                    DocumentModeOptions(model: model)
                }
                .disabled(model.isLocked)
            }
            Menu("File", systemImage: "doc") {
                Button("Print…", systemImage: "printer") { model.printDocument() }
                    .disabled(!model.canPrint)
                ExportTextButton(model: model)
                SplitFileButton(model: model)
                PageNumbersAndWatermarkButton(model: model)
                BlackOutButton(model: model)
                DocumentInfoButton(model: model)
                PasswordProtectionButton(model: model)
            }
            Divider()
            ClearFormButton(model: model)
            RecognizeTextButton(model: model)
            OCRButton(model: model)
            Divider()
            // With a status bar (iPad) Page Display and the zoom are there instead.
            if !showsStatusBar {
                Menu("Page Display", systemImage: model.pageLayout.systemImage) {
                    PageDisplayOptions(model: model)
                    Button("Actual Size", systemImage: "1.magnifyingglass") { model.zoomToActualSize() }
                        .disabled(model.showsPageGrid)
                }
                Divider()
            }
            Menu("Page Actions", systemImage: "ellipsis.circle") {
                PageActions(model: model, pageIndices: model.pageIndicesForActions)
            }
            Divider()
            // The Mac has it in the app menu.
            Button("Settings…", systemImage: "gearshape") { isSettingsPresented = true }
        }
        .modifier(UndoAvailability(undoManager: undoManager, canUndo: $canUndo, canRedo: $canRedo))
    }
    #endif
}

#if os(iOS)
/// Leaves out the room SwiftUI keeps for the software keyboard while no keyboard is up, and keeps
/// the right one for an iPad's minimized keyboard.
///
/// SwiftUI remembers the last keyboard's height, and puts its room back when the app goes to the
/// background, although the keyboard is long gone (seen on iOS 26.2: up while the device was on
/// its side, then closed and the device turned upright). The bar of page controls then floated
/// that much too high until the device was turned again. UIKit tells rightly when the keyboard
/// comes and goes, so that is followed instead.
///
/// The state lives here and not in DocumentView, so that a keyboard coming or going does not
/// evaluate the whole window again, with the Find field that may be typed into just then.
private struct DismissedKeyboardFix: ViewModifier {
    let model: ViewerModel
    /// Whether the keyboard went away, or covers none of the window. False until then, so a
    /// keyboard that is already up when the document appears gets its room.
    @State private var isKeyboardDismissed = false
    /// How far the small bar of an iPad's minimized keyboard reaches up from the window's bottom
    /// safe area, or nil while there is none.
    @State private var minimizedKeyboardRoom: CGFloat?

    func body(content: Content) -> some View {
        content
            .safeAreaPadding(.bottom, minimizedKeyboardRoom ?? 0)
            .ignoresSafeArea(isKeyboardDismissed || minimizedKeyboardRoom != nil ? .keyboard : [], edges: .bottom)
            .onReceive(NotificationCenter.default.publisher(for: UIResponder.keyboardWillShowNotification)) {
                isKeyboardDismissed = !isKeyboardOverWindow($0)
            }
            .onReceive(NotificationCenter.default.publisher(for: UIResponder.keyboardWillHideNotification)) { _ in
                isKeyboardDismissed = true
            }
            .onReceive(NotificationCenter.default.publisher(for: UIResponder.keyboardWillChangeFrameNotification)) {
                isKeyboardDismissed = !isKeyboardOverWindow($0)
                // A keyboard of no size after a minimized one does not move it, and the room stays.
                if minimizedKeyboardRoom != nil, UIWindow.tellsOfKeyboardWithNoSize($0) { return }
                minimizedKeyboardRoom = roomForMinimizedKeyboard($0)
            }
    }

    /// Whether the keyboard reaches into the window. An iPad's keyboard minimized in a window as
    /// wide as the screen is a small round button in the corner, which is told of as shown but with
    /// no size at the bottom of the screen; SwiftUI still kept some room for it, and the bar of page
    /// controls floated over the last form field (seen on iPadOS 26.2). Without a window to measure
    /// in, the keyboard is taken to be over it, as before.
    private func isKeyboardOverWindow(_ notification: Notification) -> Bool {
        guard let window = model.pdfView?.window,
              let onScreen = notification.userInfo?[UIResponder.keyboardFrameEndUserInfoKey] as? CGRect
        else { return true }
        let keyboard = window.convert(onScreen, from: window.screen.coordinateSpace)
        // A keyboard of no height, or one below the window, leaves the whole window free.
        return keyboard.height > 0 && keyboard.minY < window.bounds.maxY
    }

    /// The room a minimized keyboard needs. It is a low bar of buttons, for which SwiftUI keeps too
    /// little room while a form field is typed in, or none (seen on iPadOS 26.2), so that it lay
    /// over the buttons at the left of the bar of page controls.
    ///
    /// Only a change of frame tells of it every time: minimizing a keyboard that is up reports it
    /// as hidden and not as shown again. The frame it gives is not the bar's, so the room is the
    /// bar's own height, as `UIWindow.minimizedKeyboardTop(from:)` explains.
    private func roomForMinimizedKeyboard(_ notification: Notification) -> CGFloat? {
        model.pdfView?.window?.minimizedKeyboardRoom(from: notification)
    }
}

/// Darkens what is behind the Find field at the bottom of an iPhone in Dark Mode, where its text
/// could not be read.
///
/// The field is made of glass. iOS 26.2 turns its text black over a white page, but not while the
/// keyboard is up, nor where the field lies over the dark sidebar column as well (an iPhone Pro
/// Max on its side): the text was white on light gray. Over the dark space past the last page it
/// can be read, so the same dark goes between the pages and the field.
private struct FindFieldBackdrop: View {
    let model: ViewerModel
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass
    /// Kept here and not in DocumentView for the same reason as in DismissedKeyboardFix.
    @State private var isKeyboardShown = false

    var body: some View {
        // Takes no room itself, and reaches from there down behind the field.
        Color.clear
            .frame(height: 0)
            .background {
                if isTextUnreadable { Color(.systemBackground).ignoresSafeArea(edges: [.horizontal, .bottom]) }
            }
            .tellsWhetherKeyboardIsShown($isKeyboardShown)
    }

    private var isTextUnreadable: Bool {
        // An iPad has the field at the top, over the bar.
        guard colorScheme == .dark, UIDevice.current.userInterfaceIdiom == .phone else { return false }
        return horizontalSizeClass == .regular || (isKeyboardShown && model.isFindFieldOpen)
    }
}

/// Works around three iOS 26 faults around a document that `DocumentGroup` shows. An app of
/// nothing but a `DocumentGroup`, a plain color and `.searchable` shows the two in the
/// navigation bar.
///
/// - The bar can stay in the other appearance than its window, when a document opens or when the
///   appearance changes while one is open: the title and the status bar's clock are then white on
///   white or black on black. `toolbarColorScheme` does not reach this bar.
/// - A closed document's Find field stays behind. It covers the tabs of the document browser, and
///   the next document shows two Find fields.
/// - A document opened as the app starts can stay blank; see `showAgainIfDropped(_:)`.
///
/// It also hides the bar in Focus (Focus.swift): `.toolbar(.hidden, for: .navigationBar)` in the
/// content does not reach a bar that `DocumentGroup` owns.
///
/// The bar is UIKit's and outside the SwiftUI content, so a view in the document finds it up the
/// responder chain and puts it right through UIKit's public properties.
private struct DocumentNavigationBarFix: UIViewRepresentable {
    /// True while the document is in Focus, which shows the pages only.
    let isInFocus: Bool

    func makeUIView(context: Context) -> FixingView { FixingView() }
    func updateUIView(_ view: FixingView, context: Context) { view.hidesBar(isInFocus) }

    final class FixingView: UIView {
        /// The view controller of this document's content, and the navigation controller around it.
        /// Both are kept from the time the document opens: once it closes, the chain is cut.
        private weak var documentController: UIViewController?
        private weak var navigation: UINavigationController?
        /// The document this content shows, to tell its closing from its content being dropped.
        private weak var document: UIDocument?

        override init(frame: CGRect) {
            super.init(frame: frame)
            isUserInteractionEnabled = false
            // The appearance changed while the document is open.
            registerForTraitChanges([UITraitUserInterfaceStyle.self]) { (view: FixingView, _) in
                view.matchBarToWindow()
            }
        }

        @available(*, unavailable)
        required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

        override func didMoveToWindow() {
            super.didMoveToWindow()
            if window != nil {
                // The document opened, or its content was made again.
                findNavigation()
                matchBarToWindow()
                let documentScreen = navigation?.topViewController as? UIDocumentViewController
                documentScreen?.finishTypingBeforeBack()
                document = documentScreen?.document
            } else if documentController?.viewIfLoaded?.window == nil {
                // The document closed. While its own view is still on screen, SwiftUI only made
                // this view again (the sidebar became a column as an iPhone Pro Max turned), and
                // the new one has the bar already.
                releaseBar()
                if #available(iOS 18.0, *), let document {
                    (navigation?.topViewController as? UIDocumentViewController)?.showAgainIfDropped(document)
                }
            }
        }

        /// Looks up the responder chain for the first view controller inside a navigation controller.
        private func findNavigation() {
            documentController = sequence(first: self as UIResponder, next: \.next)
                .lazy.compactMap { $0 as? UIViewController }
                .first { $0.navigationController != nil }
            navigation = documentController?.navigationController
        }

        /// Hides the bar for Focus and shows it again after.
        func hidesBar(_ isHidden: Bool) {
            hidesStatusBar(isHidden)
            guard let navigation, navigation.isNavigationBarHidden != isHidden else { return }
            navigation.setNavigationBarHidden(isHidden, animated: true)
        }

        /// The window that hides the system's status bar while in Focus.
        private var statusBarHidingWindow: UIWindow?

        /// Hides the status bar (clock, battery) and the home indicator for Focus, and shows it again after.
        /// UIKit asks the document window's navigation controller and then `DocumentGroup`'s
        /// document controller whether to hide it; that one does not pass the question on to the
        /// content, so `.statusBarHidden` there is never read. A see-through window above the
        /// document, whose controller asks to hide it, answers instead; touches go through it.
        private func hidesStatusBar(_ isHidden: Bool) {
            if isHidden {
                guard statusBarHidingWindow == nil, let scene = window?.windowScene else { return }
                let hidingWindow = PassThroughWindow(windowScene: scene)
                hidingWindow.rootViewController = StatusBarHidingController()
                hidingWindow.windowLevel = .normal + 1
                hidingWindow.isHidden = false
                statusBarHidingWindow = hidingWindow
            } else {
                statusBarHidingWindow?.isHidden = true
                statusBarHidingWindow = nil
            }
        }

        /// Gives the bar this view's own appearance, which comes from the window.
        private func matchBarToWindow() {
            guard window != nil else { return }
            navigation?.navigationBar.overrideUserInterfaceStyle = traitCollection.userInterfaceStyle
        }

        /// A window that takes no touches, so the document's window below gets them all.
        private final class PassThroughWindow: UIWindow {
            override func hitTest(_ point: CGPoint, with event: UIEvent?) -> UIView? { nil }
        }

        /// Asks for the status bar to be hidden, and shows nothing.
        private final class StatusBarHidingController: UIViewController {
            override var prefersStatusBarHidden: Bool { true }
            override var prefersHomeIndicatorAutoHidden: Bool { true }
            override func loadView() {
                view = UIView()
                view.backgroundColor = .clear
            }
        }

        /// Takes the closed document's Find field off the bar and lets the bar follow the system
        /// again, for the document browser.
        private func releaseBar() {
            // The document browser needs its bar, even if the document closed in Focus.
            hidesBar(false)
            guard let navigation, let barItem = navigation.topViewController?.navigationItem else { return }
            // Another document may have taken the bar over already; its Find field stays.
            guard barItem.searchController === documentController?.navigationItem.searchController else { return }
            barItem.searchController = nil
            navigation.navigationBar.overrideUserInterfaceStyle = .unspecified
        }
    }
}
#endif

/// Shows "page / count" and jumps to a page number typed into it.
/// The window holds what is typed, as its bar has the buttons for it on a touch screen.
struct PageNumberField: View {
    let model: ViewerModel
    @Binding var typedNumber: String
    @FocusState.Binding var isEditing: Bool

    var body: some View {
        HStack(spacing: 4) {
            // As wide as the document's largest page number, so that "288" is not cut to "2…",
            // and never narrower than before. A text field takes all the width it is offered, so
            // a hidden number of that many digits sets the width and the field lies over it.
            Text(verbatim: String(repeating: "8", count: String(model.pageCount).count))
                .monospacedDigit()
                .padding(.horizontal, 8)
                .frame(minWidth: 44)
                .hidden()
                .overlay {
                    TextField("Page", text: $typedNumber)
                        .focused($isEditing)
                        .multilineTextAlignment(.trailing)
                        .textFieldStyle(.roundedBorder)
                        #if os(iOS)
                        .keyboardType(.numberPad)
                        #endif
                        .onSubmit(jump)
                        .accessibilityLabel("Page Number")
                }
            Text("/ \(model.pageCount)")
                .monospacedDigit()
                .lineLimit(1)
                .foregroundStyle(.secondary)
                // Read as words after the field's number, not as "slash 4".
                .accessibilityLabel(Text("of \(model.pageCount) pages"))
        }
        .onAppear { typedNumber = model.currentPageNumber }
        .onChange(of: model.currentPageIndex) {
            // Follow the view's page unless the person is typing a number.
            if !isEditing { typedNumber = model.currentPageNumber }
        }
        #if os(iOS)
        .onChange(of: isEditing) {
            if isEditing {
                // Typing replaces the number shown. UIKit puts its caret once the field has the
                // focus, so the selection comes after that.
                DispatchQueue.main.async {
                    UIApplication.shared.sendAction(#selector(UIResponder.selectAll(_:)), to: nil, from: nil, for: nil)
                }
            } else {
                // Left without Go to Page: the field says again where the pages are.
                typedNumber = model.currentPageNumber
            }
        }
        #endif
    }

    /// Goes to the page typed.
    func jump() {
        // Accept only a page number; anything else resets the field to the current page.
        if let number = Int(typedNumber) { model.goToPage(number: number) }
        typedNumber = model.currentPageNumber
    }
}

/// Match count and previous/next match buttons, shown only after a search.
struct FindStatus: View {
    let model: ViewerModel
    /// Shows the count as "1/4" instead of "1 of 4", for an iPhone's bar that is short of room.
    var isMatchCountShort = false

    var body: some View {
        if let index = model.currentMatchIndex {
            Button("Previous Match", systemImage: "chevron.left") { model.findPrevious() }
            // The short form is only digits and a slash, the same in every language.
            Group {
                if isMatchCountShort {
                    Text(verbatim: "\(index + 1)/\(model.findMatches.count)")
                        // Nothing else is left to give way, so a longer one gets smaller.
                        .minimumScaleFactor(0.5)
                } else {
                    Text("\(index + 1) of \(model.findMatches.count)")
                }
            }
            .monospacedDigit()
            .lineLimit(1)
            // Read as it is announced after each search, which says what the numbers count.
            .accessibilityLabel(Text(verbatim: model.findStatusDescription ?? ""))
            Button("Next Match", systemImage: "chevron.right") { model.findNext() }
        } else if model.searchedText != nil {
            // A search ran and found nothing.
            Text("No matches")
                .foregroundStyle(.secondary)
        }
    }
}

/// Asks for the password of an encrypted PDF and retries until it opens.
private struct PasswordPrompt: View {
    let model: ViewerModel
    @State private var password = ""
    @State private var wasRejected = false
    @FocusState private var isPasswordFocused: Bool

    var body: some View {
        VStack(spacing: 12) {
            // The lock only decorates the sentence below, so the reader skips it instead of
            // reading out the symbol's name.
            Image(systemName: "lock.doc")
                .font(.largeTitle)
                .accessibilityHidden(true)
            Text("This document is protected by a password.")
            // The rounded field shows its title only as a placeholder, which the accessibility
            // tree does not give as the field's name, so the name is set explicitly.
            SecureField("Password", text: $password)
                .textFieldStyle(.roundedBorder)
                .accessibilityLabel(Text("Password"))
                .frame(maxWidth: 280)
                .onSubmit(tryUnlock)
                .focused($isPasswordFocused)
                #if os(macOS)
                // Ready to type into. Without this the letters went nowhere, and Return pressed
                // Open with no password. Not in onAppear: the field is not yet in the window then,
                // and the focus is dropped. On iOS the keyboard comes when the field is tapped.
                .task { isPasswordFocused = true }
                #endif
            if wasRejected {
                Text("The password is incorrect.")
                    .foregroundStyle(.red)
            }
            Button("Open", action: tryUnlock)
                .keyboardShortcut(.defaultAction)
        }
        .padding()
    }

    private func tryUnlock() {
        wasRejected = !model.unlock(password: password)
        if wasRejected { password = "" }
    }
}

/// The file panels of the page actions: Insert Pages (from PDFs, images or photos), Extract Page,
/// Export Page as Image, Export Text and Split File, and the sheets of the other features.
/// Only the panels on the view that is on top (`isOnTop`) open,
/// as a panel under a sheet cannot.
private struct PageFilePanels: WindowPanels {
    let model: ViewerModel
    let isOnTop: Bool

    func body(content: Content) -> some View {
        content
            .fileImporter(isPresented: shown(\.isChoosingPagesToInsert),
                          allowedContentTypes: [.pdf],
                          allowsMultipleSelection: true) { result in
                // A cancelled picker gives no URLs; a failed one has nothing to insert either.
                if case let .success(urls) = result { model.insertPages(from: urls) }
            }
            // A second panel on the same view would be ignored, so each further one sits on a background.
            // Images and photos have pickers of their own, kept apart so the compiler can check this.
            .modifier(NewPagePickers(model: model, isOnTop: isOnTop))
            .background {
                Color.clear.fileExporter(isPresented: shown(model.exportedFile != nil) { model.exportedFile = nil },
                                         document: model.exportedFile,
                                         contentType: model.exportedFile?.contentType ?? .pdf,
                                         defaultFilename: model.exportedFile?.name) { result in
                    model.exportedFile = nil
                    model.finishFileExport(saved: (try? result.get()) != nil)
                }
            }
            // Pages Export Text left out are told after the save, so the alert never meets the panel.
            .noticeAlert("Export Text", message: Bindable(model).textExportNotice, isOnTop: isOnTop)
            // Export Page as Image first asks which pages, in which format and at what resolution;
            // its save panel opens only once this sheet has gone, as iOS shows one at a time.
            .sheet(item: shown(\.imageExportOptions), onDismiss: model.showPendingImageExport) { options in
                ImageExportSheet(model: model, options: options)
                    .holdsInput()
            }
            // The sheets with nothing of their own to save, kept apart so the compiler can check this.
            .modifier(FeatureSheets(model: model, isOnTop: isOnTop))
            .modifier(SplitFilePanels(model: model, isOnTop: isOnTop))
            // One page is saved under a name; several go into a chosen folder. Both in the format
            // picked in the sheet.
            .background {
                Color.clear.fileExporter(isPresented: shown(model.exportedPageImages.count == 1) {
                                             model.exportedPageImages = []
                                         },
                                         document: model.exportedPageImages.first,
                                         contentTypes: [exportedImageType],
                                         defaultFilename: model.exportedPageImages.first?.name) { result in
                    finishImageExport(result.map { _ in () })
                }
            }
            .background {
                Color.clear.fileExporter(isPresented: shown(model.exportedPageImages.count > 1) {
                                             model.exportedPageImages = []
                                         },
                                         documents: model.exportedPageImages,
                                         contentTypes: [exportedImageType]) { result in
                    finishImageExport(result.map { _ in () })
                }
            }
    }


    /// The file type of the images waiting to be saved.
    private var exportedImageType: UTType {
        model.exportedPageImages.first?.format.contentType ?? .png
    }

    /// Clears the saved images; a page that could not be drawn or written is reported.
    private func finishImageExport(_ result: Result<Void, any Error>) {
        model.exportedPageImages = []
        if case .failure = result {
            model.editFailure = String(localized: "The page could not be exported as an image.")
        }
    }
}

/// The sheets that a feature opens by setting a flag, or what it is to work on, in the model.
private struct FeatureSheets: WindowPanels {
    let model: ViewerModel
    let isOnTop: Bool

    func body(content: Content) -> some View {
        content
            .windowSheet(shown(\.isShowingDocumentInfo)) { DocumentInfoSheet(model: model) }
            .windowSheet(shown(\.isShowingPasswordProtection)) { PasswordProtectionSheet(model: model) }
            .windowSheet(shown(\.pageNumbersAndWatermarkOptions)) { PageNumbersAndWatermarkSheet(model: model, options: $0) }
            .windowSheet(shown(\.isShowingSignature)) { SignatureSheet(model: model) }
            .windowSheet(shown(\.isShowingSeals)) { SealSheet(model: model) }
            #if os(iOS)
            // The Mac has a window for it (OCRWindow).
            .windowSheet(shown(\.isShowingOCR)) { OCRSheet(model: model) }
            #endif
            .windowSheet(shown(\.fillInTextEntry)) { FillInTextSheet(model: model, entry: $0).presentationDetents([.medium]) }
            .windowSheet(shown(\.proofreadingEntry)) { ProofreadingSheet(model: model, entry: $0).presentationDetents([.medium]) }
    }
}

/// The pickers of Insert from File (PDFs and images, between two thumbnails), Insert Pages from
/// Images (files, both platforms) and Insert Pages from Photos (photo library, iOS), opened only on the view that is on top, as PageFilePanels' are.
private struct NewPagePickers: WindowPanels {
    let model: ViewerModel
    let isOnTop: Bool
    #if os(iOS)
    /// The photos picked in Insert Pages from Photos, until they have been read.
    @State private var chosenPhotos: [PhotosPickerItem] = []
    #endif

    func body(content: Content) -> some View {
        content
            .background {
                Color.clear.fileImporter(isPresented: shown(\.isChoosingFilesToInsert),
                                         allowedContentTypes: [.pdf, .image],
                                         allowsMultipleSelection: true) { result in
                    if case let .success(urls) = result { model.insertPages(fromFiles: urls) }
                }
            }
            .background {
                Color.clear.fileImporter(isPresented: shown(\.isChoosingImagesToInsert),
                                         allowedContentTypes: [.image],
                                         allowsMultipleSelection: true) { result in
                    if case let .success(urls) = result { model.insertPages(fromImages: urls) }
                }
            }
            #if os(iOS)
            .background {
                Color.clear.photosPicker(isPresented: shown(\.isChoosingPhotosToInsert),
                                         selection: $chosenPhotos,
                                         selectionBehavior: .ordered,
                                         matching: .images,
                                         // The original file, so a photo keeps its orientation and resolution.
                                         preferredItemEncoding: .current)
            }
            .onChange(of: chosenPhotos) { _, photos in insertChosenPhotos(photos) }
            #endif
    }

    #if os(iOS)
    /// Reads the photos picked for Insert Pages from Photos, in the order picked, and inserts
    /// them as one undo step. The picker is emptied so the same photos can be picked again.
    private func insertChosenPhotos(_ photos: [PhotosPickerItem]) {
        guard !photos.isEmpty else { return }
        chosenPhotos = []
        Task {
            var images: [(name: String, data: Data)] = []
            // One at a time, so the pages keep the order the photos were picked in.
            for (offset, photo) in photos.enumerated() {
                let data = (try? await photo.loadTransferable(type: Data.self)) ?? Data()
                images.append((String(localized: "Photo \(offset + 1)"), data))
            }
            model.insertPages(fromImageData: images)
        }
    }
    #endif
}

/// The panels of a window (sheets, file panels, pickers) that a feature opens by setting a value
/// of the model. They open only on the view that is on top (`isOnTop`): on an iPhone the sidebar
/// sheet covers the window, and a panel under a sheet cannot open. A second panel on the same view
/// would be ignored, so each sits on a background of its own, as `windowSheet` puts it.
@MainActor
protocol WindowPanels: ViewModifier {
    var model: ViewerModel { get }
    var isOnTop: Bool { get }
}

extension WindowPanels {
    /// A panel's presentation: shown while it is wanted and its view is on top; closing it runs `close`.
    func shown(_ isWanted: Bool, close: @escaping @MainActor () -> Void) -> Binding<Bool> {
        let isOnTop = isOnTop
        return Binding(get: { isOnTop && isWanted }, set: { if !$0 { close() } })
    }

    /// A panel shown while the model's flag is set; closing it clears the flag.
    func shown(_ flag: ReferenceWritableKeyPath<ViewerModel, Bool>) -> Binding<Bool> {
        let model = model
        return shown(model[keyPath: flag]) { model[keyPath: flag] = false }
    }

    /// A sheet shown for the model's item (its options) while there is one; closing it clears the item.
    func shown<Item>(_ item: ReferenceWritableKeyPath<ViewerModel, Item?>) -> Binding<Item?> {
        let model = model
        let isOnTop = isOnTop
        return Binding(get: { isOnTop ? model[keyPath: item] : nil }, set: { model[keyPath: item] = $0 })
    }
}

extension View {
    /// A sheet of the window with input of the person's own (InputPanels.swift), open while `isShown`.
    func windowSheet(_ isShown: Binding<Bool>, @ViewBuilder sheet: @escaping () -> some View) -> some View {
        background {
            Color.clear.sheet(isPresented: isShown) { sheet().holdsInput() }
        }
    }

    /// The same for a sheet that works on `item`, open while there is one.
    func windowSheet<Item: Identifiable>(_ item: Binding<Item?>, onDismiss: (() -> Void)? = nil,
                                         @ViewBuilder sheet: @escaping (Item) -> some View) -> some View {
        background {
            Color.clear.sheet(item: item, onDismiss: onDismiss) { sheet($0).holdsInput() }
        }
    }

    /// An alert that tells the message with an OK button, open while there is a message (and,
    /// for a window's panels, while its view is on top); OK or closing it clears the message.
    func noticeAlert(_ title: LocalizedStringKey, message: Binding<String?>, isOnTop: Bool = true) -> some View {
        alert(title, isPresented: Binding(get: { isOnTop && message.wrappedValue != nil },
                                          set: { if !$0 { message.wrappedValue = nil } })) {
            Button("OK") { message.wrappedValue = nil }
        } message: {
            Text(message.wrappedValue ?? "")
        }
    }
}

#if os(iOS)
extension View {
    /// Keeps `isShown` true from when the keyboard on the screen begins to come up until it begins to go.
    func tellsWhetherKeyboardIsShown(_ isShown: Binding<Bool>) -> some View {
        onReceive(NotificationCenter.default.publisher(for: UIResponder.keyboardWillShowNotification)) { _ in
            isShown.wrappedValue = true
        }
        .onReceive(NotificationCenter.default.publisher(for: UIResponder.keyboardWillHideNotification)) { _ in
            isShown.wrappedValue = false
        }
    }
}

/// Whether this window's undo manager has something to undo or redo, for the iOS page menu's
/// Undo and Redo. UndoManager is not observable, so its notifications refresh the two flags.
private struct UndoAvailability: ViewModifier {
    let undoManager: UndoManager?
    @Binding var canUndo: Bool
    @Binding var canRedo: Bool

    func body(content: Content) -> some View {
        content
            .onAppear(perform: refresh)
            .onChange(of: undoManager) { _, _ in refresh() }
            .modifier(ChangeObserver(undoManager: undoManager, documentChanged: refresh))
    }

    private func refresh() {
        canUndo = undoManager?.canUndo ?? false
        canRedo = undoManager?.canRedo ?? false
    }
}
#endif

#if os(iOS)
/// Points the menu bar (and its hardware-keyboard shortcuts) at this window's document while
/// the window is key, and away from it when the window stops being key or the document closes.
private struct MenuBarTarget: ViewModifier {
    let model: ViewerModel

    func body(content: Content) -> some View {
        content
            .background(KeyWindowObserver { isKey in
                let target = KeyDocumentWindow.shared
                // Another window resigning must not take the menus from the one now key, so a
                // window only clears the target when it still points at its own document.
                if isKey {
                    target.model = model
                } else if target.model === model {
                    target.model = nil
                }
            })
            // Back to the document browser: no document is left for the menus to act on.
            .onDisappear {
                if KeyDocumentWindow.shared.model === model {
                    KeyDocumentWindow.shared.model = nil
                }
            }
    }
}

/// An invisible view that reports when the window it sits in becomes or stops being key.
private struct KeyWindowObserver: UIViewRepresentable {
    let onKeyChange: (Bool) -> Void

    func makeUIView(context: Context) -> KeyWindowObservingView {
        let view = KeyWindowObservingView()
        view.isUserInteractionEnabled = false
        view.onKeyChange = onKeyChange
        return view
    }

    func updateUIView(_ view: KeyWindowObservingView, context: Context) {
        view.onKeyChange = onKeyChange
    }
}

/// The UIKit side of KeyWindowObserver: listens to its own window's key notifications.
private final class KeyWindowObservingView: UIView {
    var onKeyChange: (Bool) -> Void = { _ in }
    private var observers: [NSObjectProtocol] = []

    /// Moves the listening to the new window (or stops it when the view leaves its window), and
    /// reports a window that is already key, as it is when a document opens.
    override func didMoveToWindow() {
        super.didMoveToWindow()
        observers.forEach(NotificationCenter.default.removeObserver)
        observers = []
        guard let window else { return }
        let changes = [(UIWindow.didBecomeKeyNotification, true), (UIWindow.didResignKeyNotification, false)]
        for (name, isKey) in changes {
            observers.append(NotificationCenter.default.addObserver(
                forName: name, object: window, queue: .main
            ) { [weak self] _ in
                // Posted on the main queue, as the queue argument asks.
                MainActor.assumeIsolated { self?.onKeyChange(isKey) }
            })
        }
        if window.isKeyWindow {
            onKeyChange(true)
        }
    }
}
#endif
