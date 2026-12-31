import PDFKit
import SwiftUI
import UniformTypeIdentifiers

/// State of one open PDF window: the parsed document, the page shown, and the find results.
/// The PDFView does the drawing; this model drives it and mirrors what the UI needs to show.
@MainActor
@Observable
final class ViewerModel {
    /// The parsed PDF; page edits change it in place.
    let document: PDFDocument
    /// True while an encrypted document waits for its password.
    private(set) var isLocked: Bool
    /// True when the document asked for a password as it opened.
    let wasOpenedWithPassword: Bool
    /// What the document allowed when it was first opened, before any permissions password
    /// widened the rights; the Password Protection sheet starts from it. Nil while locked.
    @ObservationIgnored private(set) var permissionsAsOpened: PasswordSettings?
    /// A notice about how Save will keep the document's protection; see showProtectionNoticeIfNeeded.
    var protectionNotice: String?
    /// A notice that Save will write the whole file anew; see showSavingNoticeIfNeeded.
    var savingNotice: String?
    private var savingNoticeWasShown = false
    /// A notice that the PDF is digitally signed; see showDigitalSignatureNoticeIfNeeded.
    var digitalSignatureNotice: String?
    /// What this PDF has that would be lost if the whole file were written anew, as it was when it opened.
    private(set) var saveLosses: [SaveLoss] = []
    #if os(macOS)
    /// True once the notices about the file were asked for, as its tab was first shown.
    @ObservationIgnored var hasShownOpeningNotices = false
    #endif
    /// What Save does about passwords; the window's file holds the same object.
    @ObservationIgnored let passwordProtectionSetting: PasswordProtectionSetting
    /// Zero-based index of the page at the top of the view.
    private(set) var currentPageIndex = 0
    #if os(iOS)
    /// The search of the Lounge while it is over the document, for Find (⌘F).
    @ObservationIgnored var loungeSearch: LoungeSearch?
    #endif
    /// Text typed into the Find field.
    var findText = ""
    /// Whether a search is open. It stays true after a search is run, while the cursor is elsewhere.
    var isFindFieldOpen = false
    /// Counts the uses of Find (⌘F) while the search is already open; each one puts the cursor back
    /// in the Find field.
    private(set) var findFieldFocusRequests = 0
    #if os(macOS)
    /// Counts the uses of the Sidebar button in the horizontal toolbar; each one shows or hides the sidebar.
    var sidebarToggleRequests = 0
    #endif
    /// Every match of the last search, in document order.
    private(set) var findMatches: [PDFSelection] = []
    /// Index into `findMatches` of the match shown as current.
    private(set) var currentMatchIndex: Int?
    /// The query the current results belong to; nil until a search runs.
    private(set) var searchedText: String?

    /// The document's bookmarks (outline), read once the document is unlocked.
    private(set) var bookmarks: [BookmarkItem] = []

    /// The tool picked in the Annotate menu; anything but Select Text turns the page into a drawing area.
    var annotationTool: AnnotationTool = .selectText {
        didSet {
            // One tool at a time; `pick` puts one of the vertical toolbar's in its place.
            pageObjectTool = nil
            // Another tool than Select Annotation starts with nothing selected (what it then places
            // is, see `selectPlaced`), and only a picture's own tool keeps the picture waiting for its place.
            if annotationTool != .selectAnnotation {
                selectedAnnotation = nil
                returnsToSelectText = false
            }
            if annotationTool != pictureToPlace?.kind.tool { pictureToPlace = nil }
        }
    }
    /// The tool picked in the vertical toolbar (PageObjectTools.swift); nil while the Annotate menu's is in use.
    var pageObjectTool: PageObjectTool? { didSet { if pageObjectTool != .measure { measurement = nil } } }
    /// The colors, stroke width and so on of the next page object, or those of the selected one.
    var pageObjectStyle = PageObjectStyle()
    /// What the sheet of the text tools is open for, or nil while it is closed.
    var pageObjectTextEntry: PageObjectTextEntry?
    /// The distance Measure shows.
    var measurement: PageMeasurement?
    /// The wait before the selected object gets the style chosen.
    @ObservationIgnored var restylingObject: Task<Void, Never>?
    /// The signature or seal waiting to be drawn where the person says; see placePictureOnCurrentPage.
    var pictureToPlace: FillInPicture?
    /// The text being typed for Fit Text on One Line or in Boxes, or nil when the sheet is closed.
    var fillInTextEntry: FillInTextEntry?
    /// What the sheet of Insert Text or Replace Text is open for, or nil while it is closed (Proofreading.swift).
    var proofreadingEntry: ProofreadingEntry?
    /// The search for the printed lines around the area just dragged over, before that sheet opens;
    /// see askForFillInText.
    @ObservationIgnored var printedLinesSearch: Task<Void, Never>?
    /// How long the sheet waits for it at most. Only tests change it.
    @ObservationIgnored var longestPrintedLinesSearch = Duration.seconds(1)
    /// The color new annotations get, picked in the Annotate menu.
    var annotationColor: AnnotationColor = .standard
    /// The size new paper sticky notes get, picked with the tool.
    var paperStickyNoteSize = PaperStickyNote.Size.mm76x76
    /// The color new sticky notes of every kind get.
    var stickyNoteColor = StickyNoteColor.yellow
    /// The pattern new arrow sticky notes get.
    var arrowStickyNotePattern = ArrowStickyNote.Pattern.plain
    /// The arrow a press on its tab went to, while a ring shows which it is.
    var arrowGoneTo: PlacedAnnotation?
    @ObservationIgnored var hidingArrowGoneTo: Task<Void, Never>?
    /// The annotation picked with Select Annotation, to move, resize, recolor or delete, or the one
    /// a drawing tool has just placed, to recolor or delete.
    var selectedAnnotation: PlacedAnnotation? { didSet { takeStyleOfSelectedObject() } }
    /// Whether Select Annotation came from a click with Select Text (`selectWithClick`), which
    /// comes back once nothing is selected any more.
    @ObservationIgnored var returnsToSelectText = false
    /// True while text is selected in the page view, so Highlight, Underline, Replace Text and Delete Text apply.
    private(set) var hasTextSelection = false
    /// The comment open in the comment editor, or nil when it is closed.
    var editingComment: CommentEditing?

    /// Viewing, Reviewing or Editing: what may be done to the document; see DocumentMode.swift.
    /// A document opens in Viewing.
    var documentMode: DocumentMode = .viewing { didSet { leaveWhatModeDisallows() } }
    /// True in Focus: only the pages are shown; see Focus.swift.
    var isInFocus = false
    /// One page per row or two side by side; see PageDisplay.swift.
    var pageLayout: PageLayout = .singlePage { didSet { applyPageDisplay() } }
    /// True to scroll through all pages; false to show one page (or spread) at a time.
    var isContinuousScrolling = true { didSet { applyPageDisplay() } }
    /// True to show the first page on its own in a spread, as a book's cover is.
    var showsCoverPageAlone = false { didSet { applyPageDisplay() } }
    /// True to show the pages without the blank margins around them; see HiddenMargins.swift.
    var hidesMargins = false { didSet { if hidesMargins != oldValue { applyHidesMargins() } } }
    /// The width Zoom to Fit fits while the margins are hidden and some page is wider than the
    /// others; nil when PDFKit's own fitting does.
    @ObservationIgnored var commonWidthToFit: CGFloat?
    /// The measuring of the pages' margins, while it runs.
    @ObservationIgnored var measuringMargins: Task<Void, Never>?
    /// The page the last layout change went to; see applyPageDisplay().
    @ObservationIgnored var pageDisplayAnchor: PDFPage?
    /// The page the person last went to by name (page field, thumbnail, bookmark, Next Page) and
    /// how much of it showed on arrival, until it is scrolled away; see `shownPage(in:pdfKitPage:)`.
    @ObservationIgnored private var navigated: (page: PDFPage, shareOnArrival: CGFloat)?
    /// Counts the times a page was gone to, so the page view can tell whether one was since.
    @ObservationIgnored private(set) var navigationCount = 0

    @ObservationIgnored private(set) weak var pdfView: PDFView?
    @ObservationIgnored private var pageChangeObserver: NSObjectProtocol?
    @ObservationIgnored private var selectionObserver: NSObjectProtocol?
    /// Watches the page view scroll and zoom; see `scrollPosition`.
    @ObservationIgnored private var scrollObservers: [Any] = []
    /// Counts each scroll or zoom of the page view, so the selected annotation's outline and
    /// bar are placed again where the annotation now is. The PDFView itself is not observable.
    private(set) var scrollPosition = 0
    /// How large the pages are shown, in percent of their printed size, for the status bar's
    /// zoom. Follows the page view, whichever way it was zoomed (pinch, menu, slider).
    private(set) var zoomPercent = 100

    init(document: PDFDocument, passwordProtection: PasswordProtectionSetting = PasswordProtectionSetting()) {
        self.document = document
        passwordProtectionSetting = passwordProtection
        isLocked = document.isLocked
        wasOpenedWithPassword = document.isLocked
        // A new document has no pages to read yet: it starts in Editing, to put pages in.
        if !document.isLocked && document.pageCount == 0 { documentMode = .editing }
        // An encrypted outline cannot be read until the password is given.
        if !isLocked {
            loadBookmarks()
            permissionsAsOpened = PasswordSettings(permissionsOf: document)
            rememberProtectionAsOpened(openPassword: "")
        }
        // Most is said with the edit already. Whatever was not foreseen is said once it has happened.
        document.fileAsRead?.wasWrittenAnew = { [weak self] in
            guard let self, !isTypingInFormField else { return }
            showSavingNoticeIfNeeded { $0.obstacle(toSaving: self.document) }
        }
    }

    /// Reads `revision` so views listing pages refresh after a page edit.
    var pageCount: Int {
        _ = revision
        return document.pageCount
    }

    /// The current page's 1-based position. PDFKit's page labels stay with a page when it is
    /// moved, so positions are shown instead, matching what the page field jumps to.
    var currentPageNumber: String { String(currentPageIndex + 1) }

    // MARK: - Connecting the view

    /// Called once the PDFView exists, so navigation and find can act on it.
    func attach(_ view: PDFView) {
        pdfView = view
        // Mirror the view's page whenever the person scrolls or a link jumps.
        pageChangeObserver = NotificationCenter.default.addObserver(
            forName: .PDFViewPageChanged, object: view, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.syncCurrentPage() }
        }
        // Track whether text is selected, which enables the text markup commands.
        selectionObserver = NotificationCenter.default.addObserver(
            forName: .PDFViewSelectionChanged, object: view, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.syncTextSelection() }
        }
        observeScrolling(of: view)
        syncCurrentPage()
    }

    /// Gives the keyboard back to the pages after a click or tap elsewhere took it.
    ///
    /// On macOS, Select Annotation and the drawing tools lay a SwiftUI layer over the page view,
    /// and a click on that layer moves no first responder: the keyboard stayed with whatever had it before, the
    /// thumbnails or the page number field. The Delete key then went there instead of to the
    /// selected annotation's Delete Comment, and deleted the page or the typed page number
    /// (check round A6, B23). Making the page view first responder, as a click on the page view
    /// itself does, lets the key reach the annotation. It waits for the click to finish, like iOS.
    ///
    /// On iOS PDFKit turns pages with Page Down and the other keys through its inner document view,
    /// which it makes first responder. Tapping a thumbnail's Select circle has UIKit select the
    /// row and move keyboard focus to it, and the first responder goes; Page Down then reached the
    /// row and scrolled the thumbnail list instead. SwiftUI's `focusable(false)` and the
    /// collection view's `allowsFocus` did not stop the focus moving. Making the document view
    /// first responder again does, and is how the pages hold the keyboard after they appear. It
    /// waits for the tap to finish, since the focus moves only after the selection is set. The
    /// PDFView itself is not asked: it refuses first responder (`KeyboardlessPDFView`), so no
    /// software keyboard comes up.
    func returnKeysToPages() {
        DispatchQueue.main.async { [weak self] in
            guard let pdfView = self?.pdfView else { return }
            #if os(macOS)
            guard let window = pdfView.window else { return }
            // From a floating panel or toolbar reached with the keyboard.
            if NSApp.keyWindow is FloatingPanel { window.makeKey() }
            // Only when something outside the page view holds the keys: a form field being typed
            // in on the page keeps them.
            guard !((window.firstResponder as? NSView)?.isDescendant(of: pdfView) ?? false) else { return }
            window.makeFirstResponder(pdfView)
            #else
            _ = pdfView.documentView?.becomeFirstResponder()
            #endif
        }
    }

    /// Bumps `scrollPosition` whenever the pages move under the view: a scroll, a zoom, or a
    /// window resize that lays them out again.
    private func observeScrolling(of view: PDFView) {
        // Zooming is announced by PDFKit itself on both platforms.
        scrollObservers.append(NotificationCenter.default.addObserver(
            forName: .PDFViewScaleChanged, object: view, queue: .main
        ) { [weak self, weak view] _ in
            MainActor.assumeIsolated {
                self?.scrollPosition += 1
                if let view { self?.zoomPercent = Self.percent(ofScale: view.scaleFactor) }
            }
        })
        zoomPercent = Self.percent(ofScale: view.scaleFactor)
        #if os(macOS)
        // PDFKit scrolls with an NSScrollView, whose clip view reports each change of its bounds
        // once asked to.
        guard let clipView = view.documentView?.enclosingScrollView?.contentView else { return }
        clipView.postsBoundsChangedNotifications = true
        scrollObservers.append(NotificationCenter.default.addObserver(
            forName: NSView.boundsDidChangeNotification, object: clipView, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.scrollPosition += 1 }
        })
        #else
        // PDFKit scrolls with a UIScrollView among its subviews; its content offset is observable
        // through key-value observing, as UIKit documents for scroll views.
        guard let scrollView = view.subviews.lazy.compactMap({ $0 as? UIScrollView }).first else { return }
        scrollObservers.append(scrollView.observe(\.contentOffset) { [weak self] _, _ in
            MainActor.assumeIsolated {
                self?.scrollPosition += 1
                // A short scroll can hide the first whole page while PDFKit's own current page
                // stays the same and so is not announced.
                self?.syncCurrentPage()
            }
        })
        #endif
    }

    private func syncCurrentPage() {
        // Without a view or page there is nothing to mirror.
        guard let view = pdfView, let pdfKitPage = view.currentPage else { return }
        #if os(iOS)
        let page = shownPage(in: view, pdfKitPage: pdfKitPage)
        #else
        let page = pdfKitPage
        #endif
        // This runs on every step of a scroll, so views are told only of a real change.
        let index = document.index(for: page)
        if index != currentPageIndex { currentPageIndex = index }
    }

    /// The page the reader takes for the current one, where PDFKit on iOS names another.
    ///
    /// Once a document opens or is scrolled, PDFKit on iOS calls the page in the middle of the
    /// view current (seen on iOS 26.2; on macOS it is the page at the top). With pages small
    /// enough for two to fit, that is page 2 while page 1 is on screen from top to bottom, and
    /// Rotate Right or a signature went to page 2. So the first page that shows entirely is
    /// taken instead. A page gone to by name stays current although the page above it shows
    /// entirely too, as at the end of a document, until a scroll takes the reader elsewhere.
    func shownPage(in view: PDFView, pdfKitPage: PDFPage) -> PDFPage {
        // Still where the person went: about as much of that page is in view as on arrival, which
        // is not all of it when a bookmark points into the page, or when PDFKit, going down, stops
        // past its top. PDFKit's answer is no guide; after a bookmark it soon names the next page.
        // Gone to at its very bottom, little of it shows; then it stays while any of it is in view.
        if let navigated, navigated.page.document === document,
           visibleShare(of: navigated.page, in: view) > max(navigated.shareOnArrival - 0.1, 0) {
            return navigated.page
        }
        navigated = nil
        // Without Continuous Scrolling nothing lies above; PDFKit's choice is kept.
        guard view.displayMode == .singlePageContinuous || view.displayMode == .twoUpContinuous else { return pdfKitPage }
        // Walk back from PDFKit's page while the row above shows entirely. Within a row of Two
        // Pages both pages show, so if no row above does, PDFKit's choice of the two is kept.
        // `visiblePages` is not used: right after a move it can still leave out a page that is on
        // screen.
        var index = document.index(for: pdfKitPage)
        while let rowAbove = row(before: index, in: view),
              rowAbove.allSatisfy({ document.page(at: $0).map { visibleShare(of: $0, in: view) > 0.99 } ?? false }) {
            index = rowAbove.lowerBound
        }
        return document.page(at: index) ?? pdfKitPage
    }

    /// The page indices laid out side by side with a page: the page alone, or in Two Pages its
    /// spread, where the cover may stand alone.
    private func row(containing index: Int, in view: PDFView) -> Range<Int> {
        guard view.displayMode == .twoUp || view.displayMode == .twoUpContinuous else { return index..<index + 1 }
        // A cover shown alone takes the right half of a spread whose left half is empty.
        let emptyHalves = view.displaysAsBook ? 1 : 0
        let start = (index + emptyHalves) / 2 * 2 - emptyHalves
        return max(start, 0)..<min(start + 2, document.pageCount)
    }

    /// The row above a page's own, or nil in the first row.
    private func row(before index: Int, in view: PDFView) -> Range<Int>? {
        let start = row(containing: index, in: view).lowerBound
        return start > 0 ? row(containing: start - 1, in: view) : nil
    }

    /// The pages of which some part may be in the page view, where their bookmark marks are drawn.
    /// `visiblePages` is not used: right after a move it can still leave out a page on screen.
    var pageIndicesInView: Range<Int> {
        // PDFKit's layout is not observable; these change whenever it moves a page.
        _ = scrollPosition
        guard let view = pdfView, pageCount > 0 else { return 0..<0 }
        var indices = row(containing: min(currentPageIndex, pageCount - 1), in: view)
        // Without Continuous Scrolling only the current row is laid out.
        guard view.displayMode == .singlePageContinuous || view.displayMode == .twoUpContinuous else { return indices }
        func isRowInView(_ row: Range<Int>) -> Bool {
            row.contains { index in
                document.page(at: index)
                    .flatMap { viewRect(of: $0.bounds(for: view.displayBox), on: $0) }
                    .map { isInView($0) } ?? false
            }
        }
        // Outward from the current row, up and then down, as far as rows can be seen.
        while let above = row(before: indices.lowerBound, in: view), isRowInView(above) {
            indices = above.lowerBound..<indices.upperBound
        }
        while indices.upperBound < pageCount {
            let below = row(containing: indices.upperBound, in: view)
            guard isRowInView(below) else { break }
            indices = indices.lowerBound..<below.upperBound
        }
        return indices
    }

    /// How much of the page's height is in view and clear of the bars, from 0 to 1. PDFKit's
    /// layout rounds, so a page that shows entirely may come out a little under 1.
    private func visibleShare(of page: PDFPage, in view: PDFView) -> CGFloat {
        let frame = view.convert(page.bounds(for: view.displayBox), from: page)
        guard frame.height > 0 else { return 0 }
        var clearArea = view.bounds
        #if os(iOS)
        // The pages reach under the bars; what lies behind one is not seen.
        clearArea = clearArea.inset(by: view.safeAreaInsets)
        #endif
        return max(0, min(frame.maxY, clearArea.maxY) - max(frame.minY, clearArea.minY)) / frame.height
    }

    /// Goes to a page as the person asked, and keeps that page current once there. Without a
    /// page, as for Next Page, it is the one PDFKit went to.
    func navigate(to page: PDFPage? = nil, _ go: (PDFView) -> Void) {
        guard let view = pdfView else { return }
        navigationCount += 1
        go(view)
        if let arrived = page ?? view.currentPage {
            navigated = (arrived, visibleShare(of: arrived, in: view))
        }
        syncCurrentPage()
    }

    private func syncTextSelection() {
        let text = pdfView?.currentSelection?.string ?? ""
        hasTextSelection = !text.isEmpty
    }

    // MARK: - Password

    /// Tries the password; returns false when it does not open the document.
    func unlock(password: String) -> Bool {
        guard document.unlock(withPassword: password) else { return false }
        isLocked = false
        permissionsAsOpened = PasswordSettings(permissionsOf: document)
        rememberProtectionAsOpened(openPassword: password)
        document.fileAsRead?.wasUnlocked(with: password)
        showOpeningNotices()
        loadBookmarks()
        return true
    }

    /// Keeps the protection an AES-256 document opened with, so Save can write it again where
    /// PDFKit would drop it, and tells the person when that will take a new permissions password.
    private func rememberProtectionAsOpened(openPassword: String) {
        // PDFKit keeps every other kind of encryption by itself.
        guard document.isEncrypted, passwordProtectionSetting.isAES256 else { return }
        // Kept once per file. SwiftUI runs a window's model initializer again whenever it
        // re-creates the view, and that throwaway model finds the document already open,
        // without the password that opened it.
        guard passwordProtectionSetting.asOpened == nil else { return }
        // Opened with the permissions password itself, PDFKit keeps the protection too, and the
        // rights it reports are the owner's, not the file's restrictions.
        guard document.permissionsStatus != .owner else { return }
        passwordProtectionSetting.asOpened = ProtectionAsOpened(
            openPassword: openPassword, accessPermissions: document.accessPermissions.rawValue)
    }

    /// The notices about the file as it was opened: how Save keeps its protection, and that it is
    /// digitally signed. Called as the window appears and after the open password, the two places
    /// where the pages first show. What the file could lose is looked up here too, before it is changed.
    func showOpeningNotices() {
        showProtectionNoticeIfNeeded()
        showDigitalSignatureNoticeIfNeeded()
        saveLosses = SaveLoss.all(in: document)
    }

    /// Tells the person, once the window shows the pages, that a save that
    /// writes the whole file anew will encrypt an AES-256 document with AES-128, the strongest
    /// kind Quartz can write, and when its protection will be kept under a new permissions password. Called as the window appears and after the open
    /// password: an alert asked for before the window is on screen never shows.
    func showProtectionNoticeIfNeeded() {
        // While the document is locked there is nothing to save yet; it is told after the password.
        guard passwordProtectionSetting.isAES256, !isLocked else { return }
        let weakerEncryption = String(localized: "This PDF is encrypted with AES-256. When a change makes saving write the whole file anew, such as deleting a page, its encryption changes to AES-128, which is weaker but the strongest that Karuwaza PDF can write.")
        protectionNotice = weakerEncryption
        // A new permissions password matters only when the file restricts something, and not
        // once the original was entered.
        guard let asOpened = passwordProtectionSetting.asOpened, asOpened.permissionsPassword == nil,
              asOpened.restrictsAnything else { return }
        protectionNotice = weakerEncryption + "\n\n" + String(localized: "This PDF then stays protected, with the same restrictions, but under a new permissions password: the original permissions password will not lift the restrictions in the saved file. To keep the original, enter it in Password Protection before you save.")
    }

    /// Tells the person, with the first change that cannot be added to this file, that this is so: PDFKit
    /// then writes the whole file anew. Said once, and not when another edit already leads to that.
    func showSavingNoticeIfNeeded(_ obstacle: (FileAsRead) -> FileAsRead.Obstacle?) {
        guard !savingNoticeWasShown, let file = document.fileAsRead, !file.hasOtherChanges, let obstacle = obstacle(file) else { return }
        savingNoticeWasShown = true
        let reason = switch obstacle {
        case .structure: String(localized: "The structure of this PDF does not allow changes to be added to it, so saving writes the whole file anew.")
        case .removal: String(localized: "So that nothing you removed stays readable in the file, saving writes the whole file anew.")
        case .insertedFields: String(localized: "The inserted pages have form fields, which cannot be added to this PDF, so saving writes the whole file anew.")
        }
        savingNotice = [reason, lossesOfWritingAnew, String(localized: "To keep the original, save under another name.")].joined(separator: "\n\n")
    }

    // MARK: - Bookmarks

    /// Reads the bookmarks again; page edits that swap pages call this to follow them.
    func loadBookmarks() {
        // Copy the PDFOutline tree into value items SwiftUI's outline list can show; each
        // remembers its path so the bookmark edits can find it again.
        func items(under outline: PDFOutline, at parentPath: [Int]) -> [BookmarkItem] {
            (0..<outline.numberOfChildren).compactMap { index in
                guard let child = outline.child(at: index) else { return nil }
                let path = parentPath + [index]
                let children = items(under: child, at: path)
                // A bookmark may point at its page directly or through a Go To action.
                let destination = child.destination ?? (child.action as? PDFActionGoTo)?.destination
                return BookmarkItem(path: path,
                                    title: child.label ?? "",
                                    destination: destination,
                                    children: children.isEmpty ? nil : children)
            }
        }
        bookmarks = document.outlineRoot.map { items(under: $0, at: []) } ?? []
    }

    /// Jumps to where a bookmark points; bookmarks without a destination, or whose page
    /// was deleted, do nothing.
    func go(to bookmark: BookmarkItem) {
        if let destination = bookmark.destination { go(to: destination) }
    }

    /// Jumps to the place a bookmark, or on iOS a link in the document, points at; one whose
    /// page was deleted does nothing.
    func go(to destination: PDFDestination) {
        guard let page = destination.page, page.document === document else { return }
        navigate(to: page) { view in
            view.go(to: destination)
            #if os(iOS)
            // Going down, PDFKit on iOS stops too far and leaves the heading behind the top bar,
            // so the place pointed at is put right below the bar, as going up already does.
            let place = Self.place(of: destination, in: page.bounds(for: view.displayBox))
            scroll(view, toPutTopOf: place, on: page, at: view.safeAreaInsets.top)
            #endif
        }
    }

    /// The part of the page a destination points at, whose top belongs at the top of the view.
    /// A destination may leave out either coordinate (one made to fit the whole page leaves out
    /// both); the page's full extent stands in for it, which is right for a turned page too.
    static func place(of destination: PDFDestination, in pageBox: CGRect) -> CGRect {
        var place = pageBox
        let point = destination.point
        // A point outside the page, as some files have, counts as the nearest edge.
        if point.x != kPDFDestinationUnspecifiedValue {
            place.origin.x = min(max(point.x, pageBox.minX), pageBox.maxX)
            place.size.width = 0
        }
        if point.y != kPDFDestinationUnspecifiedValue {
            place.origin.y = min(max(point.y, pageBox.minY), pageBox.maxY)
            place.size.height = 0
        }
        return place
    }

    // MARK: - Page navigation

    // Derived from the observed page index so buttons and menus refresh as pages change.
    var canGoToPreviousPage: Bool { currentPageIndex > 0 }
    /// In Two Pages the last spread has no next page, whichever of its pages is current; Next
    /// Page used to stay enabled on its left page and do nothing (check round C4).
    var canGoToNextPage: Bool {
        guard let view = pdfView else { return currentPageIndex < pageCount - 1 }
        // The rows come from the view's layout, which these settings change, so they are read
        // here for the buttons and menus to refresh with them.
        _ = (pageLayout, showsCoverPageAlone)
        return row(containing: currentPageIndex, in: view).upperBound < pageCount
    }

    func goToPreviousPage() {
        guard let view = pdfView else { return }
        if isShowingPDFKitPage {
            turnPage { $0.goToPreviousPage(nil) }
        } else if let rowAbove = row(before: currentPageIndex, in: view) {
            goToPage(index: rowAbove.lowerBound)
        }
    }
    func goToNextPage() {
        guard let view = pdfView else { return }
        if isShowingPDFKitPage {
            turnPage { $0.goToNextPage(nil) }
        } else {
            goToPage(index: row(containing: currentPageIndex, in: view).upperBound)
        }
    }
    func goToFirstPage() { turnPage { $0.goToFirstPage(nil) } }
    func goToLastPage() { turnPage { $0.goToLastPage(nil) } }

    /// Goes to a page with its top right below the top bar. Without a page, as for Next Page, it
    /// is the one PDFKit went to.
    private func turnPage(to page: PDFPage? = nil, _ go: (PDFView) -> Void) {
        navigate(to: page) { view in
            go(view)
            #if os(iOS)
            // Going down, PDFKit on iOS stops too far and leaves the top of the page behind the
            // top bar. Zoomed into Two Pages, it also shows the left page of the spread, which
            // leaves a right page out of view (check round C3), so the page is brought in sideways
            // too: in the middle, or with its left edge at the left when it is wider than the view.
            guard let arrived = page ?? view.currentPage else { return }
            let pageBox = arrived.bounds(for: view.displayBox)
            let pageWidth = view.convert(pageBox, from: arrived).width
            let clearWidth = view.bounds.width - view.safeAreaInsets.left - view.safeAreaInsets.right
            let middle = pageWidth < clearWidth ? view.bounds.midX : view.safeAreaInsets.left + pageWidth / 2
            scroll(view, toPutTopOf: pageBox, on: arrived, at: view.safeAreaInsets.top, middleAt: middle)
            #else
            // On macOS too a right page of a zoomed spread stays out of view (C3).
            guard let arrived = page ?? view.currentPage else { return }
            scrollSideways(view, toShow: arrived.bounds(for: view.displayBox), on: arrived)
            #endif
            (view as? LinkCheckingPDFView)?.centerPagesInCommonWidth()
        }
    }

    /// Whether PDFKit's current page is the one shown as current. PDFKit's own Next Page and
    /// Previous Page step from its page, which would skip one when the two differ.
    private var isShowingPDFKitPage: Bool {
        pdfView?.currentPage === document.page(at: currentPageIndex)
    }

    /// Jumps to a 1-based page number, as typed in the page field; out-of-range numbers are ignored.
    func goToPage(number: Int) {
        guard (1...max(pageCount, 1)).contains(number),
              let page = document.page(at: number - 1) else { return }
        turnPage(to: page) { $0.go(to: page) }
    }

    /// Jumps to a zero-based page index, as chosen in the thumbnails.
    func goToPage(index: Int) {
        guard let page = document.page(at: index) else { return }
        // Organize & Combine Pages has thumbnails only, where the page gone to is just marked.
        guard pdfView != nil else { return currentPageIndex = index }
        turnPage(to: page) { $0.go(to: page) }
    }

    // MARK: - Zoom

    func zoomIn() { pdfView?.zoomIn(nil) }
    func zoomOut() { pdfView?.zoomOut(nil) }

    /// Fits the page width to the window again, as when the document opened.
    func zoomToFit() {
        if let view = pdfView as? LinkCheckingPDFView { view.fitToWidth() } else { pdfView?.autoScales = true }
    }

    // MARK: - Find

    /// Searches the whole document for `findText` and shows the first match, or the first one from
    /// the page given on, or one further down that page.
    func find(fromPageAt pageIndex: Int = 0, skipping skippedCount: Int = 0) {
        let query = findText.trimmingCharacters(in: .whitespacesAndNewlines)
        // An empty query clears the previous results instead of matching everything.
        if query.isEmpty {
            clearFind()
            return
        }
        searchedText = query
        findMatches = document.findMatches(for: query)
        pdfView?.highlightedSelections = findMatches
        currentMatchIndex = findMatches.isEmpty ? nil : findMatches.firstIndex { match in
            match.pages.first.map { document.index(for: $0) >= pageIndex } ?? false
        } ?? 0
        if skippedCount > 0, let first = currentMatchIndex, findMatches.indices.contains(first + skippedCount),
           findMatches[first + skippedCount].pages.first == findMatches[first].pages.first {
            currentMatchIndex = first + skippedCount
        }
        showCurrentMatch()
        announceFindStatus()
    }

    /// Where the match last shown stands. It outlasts the search, as closing the Find field ends the
    /// search before the pages get the field's room. A page edit forgets it.
    @ObservationIgnored private(set) var matchShown: (page: PDFPage, bounds: CGRect)?

    /// Opens the Find field, if it is not open yet, and puts the cursor in it.
    func openFindField() {
        // Opening it brings the cursor along. Asking for the cursor as well at that moment made the
        // Mac's field sometimes close again at once, so that is only for a field already open.
        if isFindFieldOpen {
            findFieldFocusRequests += 1
        } else {
            isFindFieldOpen = true
        }
    }

    /// Return in the Find field: searches for the text typed, or goes on to the next match when that
    /// text is what is shown as found already.
    func findOrGoToNextMatch() {
        if currentMatchIndex != nil, findText.trimmingCharacters(in: .whitespacesAndNewlines) == searchedText {
            findNext()
        } else {
            find()
        }
    }

    func findNext() { stepMatch(by: 1) }
    func findPrevious() { stepMatch(by: -1) }

    func clearFind() {
        searchedText = nil
        findMatches = []
        currentMatchIndex = nil
        pdfView?.highlightedSelections = nil
        pdfView?.clearSelection()
    }

    /// The find results that outlast a page edit, read before it is applied.
    private struct FindResultsKept {
        let searchedText: String
        /// The matches on each page the edit leaves as it is; pages without any are in it too.
        let matchesByPage: [PDFPage: [PDFSelection]]
        /// Where the current match stands: its page, that page's index, and its place among the
        /// matches of the page. Nil when nothing was found.
        let current: (page: PDFPage, pageIndex: Int, placeOnPage: Int)?
    }

    /// Reads what an edit leaves of the find results, or nil while no search is shown.
    private func findResultsKept(through edit: PageEdit) -> FindResultsKept? {
        guard let searchedText else { return nil }
        var matchesByPage = Dictionary(grouping: findMatches) { $0.pages.first }
        let current = currentMatchIndex.flatMap { index in
            findMatches[index].pages.first.map { page in
                (page: page, pageIndex: document.index(for: page),
                 placeOnPage: findMatches[..<index].count { $0.pages.first === page })
            }
        }
        var kept: [PDFPage: [PDFSelection]] = [:]
        for index in 0..<document.pageCount {
            guard let page = document.page(at: index) else { continue }
            kept[page] = matchesByPage.removeValue(forKey: page) ?? []
        }
        // Turned or moved pages are read again, as a match keeps the place it was found at. Pages
        // the edit brings are not in the document yet, so they are read too.
        let changedIndices: [Int] = switch edit {
        case let .rotate(indices, _): indices
        case let .move(sources, _): sources
        case .remove, .insert, .replace: []
        }
        for index in changedIndices { document.page(at: index).map { kept[$0] = nil } }
        return FindResultsKept(searchedText: searchedText, matchesByPage: kept, current: current)
    }

    /// Shows the find results again after a page edit, without those on pages that are gone and
    /// with those on pages that came. The view stays where the edit puts it. The current match
    /// stays the same one, or is the next one after it when it is gone.
    private func bringFindUpToDate(from before: FindResultsKept) {
        let matches = document.findMatches(for: before.searchedText, known: before.matchesByPage)
        var matchIndex = 0
        if let current = before.current {
            // A page that is gone, or was swapped for another, leaves its index behind.
            let indexNow = document.index(for: current.page)
            let pageIndex = indexNow < document.pageCount ? indexNow : current.pageIndex
            let pageIndices = matches.map { $0.pages.first.map { document.index(for: $0) } ?? 0 }
            if let firstFromPage = pageIndices.firstIndex(where: { $0 >= pageIndex }) {
                let countOnPage = pageIndices.count { $0 == pageIndex }
                matchIndex = firstFromPage + min(current.placeOnPage, countOnPage)
            } else {
                matchIndex = matches.count - 1
            }
        }
        setFindResults(matches, currentMatch: matchIndex)
    }

    /// Repeats a search in a document whose file was read again, with the match of the same number
    /// as the current one.
    func findAgain(_ text: String, currentMatch matchIndex: Int?) {
        searchedText = text
        setFindResults(document.findMatches(for: text), currentMatch: matchIndex ?? 0)
    }

    /// Puts other results in place of the ones shown, without going to the current match as
    /// `find()` does: the person may have moved on. There may be fewer matches than before, or
    /// none, so the last one is taken when there is none of that number.
    func setFindResults(_ matches: [PDFSelection], currentMatch matchIndex: Int) {
        findMatches = matches
        currentMatchIndex = matches.isEmpty ? nil : min(matchIndex, matches.count - 1)
        pdfView?.highlightedSelections = matches
        guard let currentMatchIndex else { return }
        refreshMatch(at: currentMatchIndex)
        pdfView?.setCurrentSelection(findMatches[currentMatchIndex], animate: false)
    }

    private func stepMatch(by offset: Int) {
        // Wrap around at either end, like Find Next in other apps.
        guard let index = currentMatchIndex, !findMatches.isEmpty else { return }
        currentMatchIndex = (index + offset + findMatches.count) % findMatches.count
        showCurrentMatch()
        announceFindStatus()
    }

    /// The find result in words, as the bar's count is read: which match of how many, or none.
    var findStatusDescription: String? {
        // Nothing to say before a search has run.
        guard searchedText != nil else { return nil }
        guard let index = currentMatchIndex else { return String(localized: "No matches") }
        return String(localized: "Match \(index + 1) of \(findMatches.count)")
    }

    /// Reads the find result out, as VoiceOver's focus stays in the Find field or on the match
    /// buttons while the count changes elsewhere in the bar.
    private func announceFindStatus() {
        if let status = findStatusDescription { announce(status) }
    }

    /// Reads a short message out with VoiceOver without moving its focus, for a change that
    /// happens away from where the person is (find results, the end of Recognize Text).
    func announce(_ message: String) {
        AccessibilityNotification.Announcement(message).post()
    }

    /// Selects a match anew where it stands when it no longer stands for the text searched. PDFKit
    /// can put the text of a page in another order a moment after the page is shown (see
    /// `SelectionPlaces`). A match found before that keeps its place, but stands for other text,
    /// which Highlight would mark.
    private func refreshMatch(at index: Int) {
        guard let searchedText, let page = findMatches[index].pages.first,
              FindableText(findMatches[index].string ?? "").ranges(of: FindableText(searchedText)).isEmpty,
              let current = page.selection(inside: findMatches[index].bounds(for: page)) else { return }
        findMatches[index] = FindMatch(current, on: page, places: SelectionPlaces())
    }

    /// Selects the current match and scrolls it into view a little below the top edge.
    /// Going straight to the selection puts its line at the very top of the view, where the
    /// iOS navigation bar floats over the page and hides part of it; see `go(_:toShow:on:)`.
    func showCurrentMatch() {
        guard let index = currentMatchIndex else { return }
        refreshMatch(at: index)
        let match = findMatches[index]
        pdfView?.setCurrentSelection(match, animate: true)
        // A match always lies on a page; the fallback only keeps the old behaviour if not.
        guard pdfView != nil, let page = match.pages.first else {
            pdfView?.go(to: match)
            return
        }
        // Where the match stands on the page cannot always be told; its page is then shown.
        guard let bounds = SelectionPlaces().place(of: match, on: page) else {
            navigate(to: page) { $0.go(to: page) }
            return
        }
        matchShown = (page, bounds)
        // The match's page becomes the current one, also when its top is out of view and the page
        // below shows entirely, as on an iPhone with the keyboard up.
        navigate(to: page) { view in
            go(view, toShow: bounds, on: page)
        }
    }

    /// Scrolls a match or a comment into view a little below the top edge, so that what stands
    /// before it on the page can be read and the top bar hides none of it. `go(to:on:)` alone puts
    /// the rect's top at the very top of the view, where a note's icon loses its top points on
    /// macOS; scrolling instead to a rect that reaches a quarter of the view's height above it
    /// leaves it in clear view.
    func go(_ pdfView: PDFView, toShow bounds: CGRect, on page: PDFPage) {
        let pageBox = page.bounds(for: pdfView.displayBox)
        // The room above the rect is added in the view's space, where "above" is above as the page
        // is shown: in page space it lies sideways on a page turned 90° or 270° and below on one
        // turned 180°, and the rect then landed at the very top of the view. Back in page space it
        // is kept within the page.
        var shown = pdfView.convert(bounds, from: page)
        let headroom = pdfView.bounds.height / 4
        #if os(iOS)
        let isFlipped = true
        #else
        let isFlipped = pdfView.isFlipped
        #endif
        // A flipped view grows downward, so the room goes before the rect's top.
        if isFlipped { shown.origin.y -= headroom }
        shown.size.height += headroom
        let target = pdfView.convert(shown, to: page).intersection(pageBox)
        // A rect from the file may lie outside the page; it is then gone to as it is.
        pdfView.go(to: target.isNull ? bounds : target, on: page)
        #if os(iOS)
        // Going down, PDFKit on iOS stops too far and leaves the rect behind the top bar.
        scroll(pdfView, toShow: bounds, on: page)
        #else
        scrollSideways(pdfView, toShow: bounds, on: page)
        #endif
    }

    #if os(macOS)
    /// Scrolls sideways so a rect stands in the middle of the view, or, when it is wider than the
    /// view, so its left edge is at the view's left; as near as the pages' edges allow. Zoomed in
    /// until the pages are wider than the view, `go(to:)` on macOS leaves a match against the
    /// view's left edge, where what stands before it cannot be read (check round C14), and a
    /// right page of Two Pages out of view to the right of its spread's left page (C3). This
    /// works in the view's own space, so a turned page is right too.
    func scrollSideways(_ pdfView: PDFView, toShow bounds: CGRect, on page: PDFPage) {
        guard let documentView = pdfView.documentView,
              let scrollView = documentView.enclosingScrollView else { return }
        let clipView = scrollView.contentView
        // Pages narrower than the view are centered by PDFKit and do not scroll sideways.
        guard documentView.frame.width > clipView.bounds.width else { return }
        let rect = clipView.convert(pdfView.convert(bounds, from: page), from: pdfView)
        // A comment's rect comes from the file, and an offset that is not a number is refused.
        guard rect.minX.isFinite, rect.maxX.isFinite else { return }
        let left = rect.width < clipView.bounds.width ? rect.midX - clipView.bounds.width / 2 : rect.minX
        var origin = clipView.bounds.origin
        origin.x = min(max(left, documentView.frame.minX), documentView.frame.maxX - clipView.bounds.width)
        clipView.scroll(to: origin)
        // The scroll bars follow the clip view only when told.
        scrollView.reflectScrolledClipView(clipView)
    }
    #endif

    #if os(iOS)
    /// Puts a match or a comment a quarter of the way down the part of the view that is clear of
    /// the bars, so what stands before it on the page can be read too.
    func scroll(_ pdfView: PDFView, toShow bounds: CGRect, on page: PDFPage) {
        let insets = pdfView.safeAreaInsets
        let visibleHeight = pdfView.bounds.height - insets.top - insets.bottom
        scroll(pdfView, toPutTopOf: bounds, on: page, at: insets.top + visibleHeight / 4)
    }

    /// Moves the page view up or down so the top of a rect on a page sits at the given height in
    /// the view. On iOS, `go(to:on:)` lands a rect where it should only when it scrolls up:
    /// scrolling down it ends higher by the view's bottom safe-area inset (the floating bar, or
    /// the keyboard right after a search is typed), which on an iPhone pushes a match above the
    /// top edge; and to a destination on the page already shown without Continuous Scrolling it
    /// does not move up or down at all. PDFView has no scrolling API of its own, so this sets the
    /// offset of the scroll view PDFKit places inside it; without one the place PDFKit went to is
    /// kept. With a wanted middle, the rect's middle goes there sideways too.
    func scroll(_ pdfView: PDFView, toPutTopOf bounds: CGRect, on page: PDFPage, at wantedTop: CGFloat,
                middleAt wantedMiddle: CGFloat? = nil, animated: Bool = false) {
        guard let scrollView = pdfView.subviews.lazy.compactMap({ $0 as? UIScrollView }).first else { return }
        let current = pdfView.convert(bounds, from: page)
        // An offset that is not a number crashes the app; a comment's rect comes from the file.
        guard current.minY.isFinite, current.midX.isFinite else { return }
        // The offset stays within the document, so a rect near its start or end lands as close
        // to the wanted place as scrolling allows.
        let lowest = -scrollView.adjustedContentInset.top
        var offset = scrollView.contentOffset
        offset.y = min(max(offset.y + current.minY - wantedTop, lowest), scrollView.offsetAtEnd)
        // Sideways only while the pages are wider than the view; narrower ones PDFKit centers.
        if let wantedMiddle, scrollView.contentSize.width > scrollView.bounds.width {
            let leftmost = -scrollView.adjustedContentInset.left
            let rightmost = max(leftmost, scrollView.contentSize.width - scrollView.bounds.width
                                + scrollView.adjustedContentInset.right)
            offset.x = min(max(offset.x + current.midX - wantedMiddle, leftmost), rightmost)
        }
        scrollView.setContentOffset(offset, animated: animated)
    }
    #endif

    // MARK: - Page organizing

    /// The window's undo manager; registering an undo also marks the document as edited.
    @ObservationIgnored var undoManager: UndoManager?
    /// Counts page and annotation edits, so views that list or draw pages know to refresh.
    var revision = 0
    /// Whether the pages hold form fields, remembered for the revision it was worked out at.
    @ObservationIgnored var formFieldCache: (revision: Int, hasFields: Bool)?
    /// Whether the document is digitally signed, read once it is open; see isDigitallySigned.
    @ObservationIgnored var digitalSignatureCache: Bool?
    /// True while the file picker for Insert Pages is open.
    var isChoosingPagesToInsert = false
    /// True while the file picker for Insert from File, between two thumbnails, is open.
    var isChoosingFilesToInsert = false
    /// The gap between pages those files go into: the index their first page will have.
    @ObservationIgnored var gapForChosenFiles = 0
    /// True while the file picker for Insert Pages from Images is open.
    var isChoosingImagesToInsert = false
    /// True while the photo picker for Insert Pages from Photos (iOS) is open.
    var isChoosingPhotosToInsert = false
    /// The file waiting for the save panel of Extract Page or Export Text, or nil when it is closed.
    var exportedFile: ExportedFile?
    /// Why Export Text left pages out, shown once its file has been saved.
    @ObservationIgnored var pendingTextExportNotice: String?
    /// The notice of Export Text, shown in an alert until dismissed.
    var textExportNotice: String?
    /// The options sheet of Export Page as Image, or nil when it is closed.
    var imageExportOptions: ImageExportOptions?
    /// Images prepared in the options sheet, held until it has closed.
    @ObservationIgnored var pendingPageImages: [PageImageFile] = []
    /// The page images waiting for the save panel of Export Page as Image (empty when it is closed).
    var exportedPageImages: [PageImageFile] = []
    /// The options sheet of Split File, or nil when it is closed.
    var splitFileOptions: SplitFileOptions?
    /// Parts prepared in the Split File sheet, held until it has closed.
    @ObservationIgnored var pendingSplitFiles: [ExportedFile] = []
    /// The parts waiting for the folder panel of Split File (empty when it is closed).
    var splitFiles: [ExportedFile] = []
    /// The sheet of Page Numbers & Watermark, or nil when it is closed.
    var pageNumbersAndWatermarkOptions: PageNumbersAndWatermarkOptions?
    /// The areas marked for Black Out while marking, or nil when not marking; see BlackOut.swift.
    var blackOutAreas: [BlackOutArea]?
    /// True while the warning before Black Out is shown.
    var isConfirmingBlackOut = false
    #if os(iOS)
    /// True while the sheet of the OCR dialog is open; on the Mac it is a window (OCRDialog.swift).
    var isShowingOCR = false
    /// The same for Organize & Combine Pages (OrganizePagesDialog.swift).
    var isOrganizingPages = false
    /// The same for Compress PDF (CompressPDFDialog.swift).
    var isCompressing = false
    #endif
    /// How far Recognize Text has got, while it runs.
    var textRecognitionProgress: PageProgress?
    /// Why Recognize Text did not change anything, shown in an alert.
    var textRecognitionNotice: String?
    /// The running Recognize Text, kept so Cancel can stop it.
    @ObservationIgnored var textRecognitionTask: Task<Void, Never>?
    /// Why the last page edit failed, shown in an alert until dismissed.
    var editFailure: String?
    /// Why a clicked link was not opened (see LinkPolicy), shown in an alert until dismissed.
    var linkNotice: String?
    /// True while the Document Info sheet is open.
    var isShowingDocumentInfo = false
    /// True while the Password Protection sheet is open.
    var isShowingPasswordProtection = false
    /// True while the Add Signature sheet is open; see Signature.swift.
    var isShowingSignature = false
    /// True while the Add Stamp sheet is open; see SealSheet.swift.
    var isShowingSeals = false
    /// Where the window's file is saved, or nil for a new document; Document Info reads its size.
    @ObservationIgnored var fileURL: URL?

    /// The pages picked in the thumbnails (zero-based), by their circles, Command- or
    /// Shift-clicks, or Select on iOS. None means the current page.
    var selectedPageIndices: Set<Int> = []
    /// False for the pages laid out in Organize & Combine Pages: the PDF made of them gets its
    /// bookmarks from the files they came from.
    @ObservationIgnored var hasPageBookmarks = true

    /// The pages the page actions apply to, in page order: the picked pages, or the current page
    /// when none is picked.
    var pageIndicesForActions: [Int] {
        selectedPageIndices.isEmpty ? [currentPageIndex] : selectedPageIndices.sorted()
    }

    /// Picks a page, or unpicks it (Command-click). The first page picked this way brings the page
    /// shown along, as the highlighted one in the Finder.
    /// - Returns: Whether the page is picked now.
    func togglePick(ofPageAt index: Int) -> Bool {
        if selectedPageIndices.remove(index) != nil { return false }
        if selectedPageIndices.isEmpty { selectedPageIndices = [currentPageIndex] }
        selectedPageIndices.insert(index)
        return true
    }

    /// Picks every page from the one shown to this one (Shift-click), besides those picked before.
    func pickPages(through index: Int) {
        selectedPageIndices.formUnion(min(currentPageIndex, index)...max(currentPageIndex, index))
    }

    /// Whether these pages can be deleted: at least one page must stay.
    func canDeletePages(at indices: [Int]) -> Bool {
        !indices.isEmpty && indices.count < pageCount && indices.allSatisfy { (0..<pageCount).contains($0) }
    }

    func rotateLeft(pagesAt indices: [Int]) {
        apply(.rotate(pageIndices: indices, degrees: -90), actionName: String(localized: "Rotate Left"))
    }

    func rotateRight(pagesAt indices: [Int]) {
        apply(.rotate(pageIndices: indices, degrees: 90), actionName: String(localized: "Rotate Right"))
    }

    /// Deletes the pages in one step; the last remaining page cannot be deleted.
    func deletePages(at indices: [Int]) {
        guard canDeletePages(at: indices) else { return }
        let actionName = indices.count == 1 ? String(localized: "Delete Page") : String(localized: "Delete Pages")
        apply(.remove(pageIndices: Array(Set(indices)).sorted()), actionName: actionName)
    }

    /// Moves a page so that it ends up at `destination` (both zero-based).
    func movePage(from source: Int, to destination: Int) {
        guard source != destination, (0..<pageCount).contains(source),
              (0..<pageCount).contains(destination) else { return }
        apply(.move(from: [source], to: [destination]), actionName: String(localized: "Move Page"))
    }

    /// Moves pages together into a gap between pages, keeping their order, as one undo step.
    /// The gap is the index of the page after it (`pageCount` for the end), counted before the move.
    func movePages(at indices: [Int], toGap gap: Int) {
        let sources = Set(indices).filter { (0..<pageCount).contains($0) }.sorted()
        // Pages taken from before the gap make it slide forward.
        let start = gap - sources.count { $0 < gap }
        let destinations = Array(start..<start + sources.count)
        // Dropped where they already are, the pages leave nothing to undo.
        guard !sources.isEmpty, (0...pageCount).contains(gap), destinations != sources else { return }
        let actionName = sources.count == 1 ? String(localized: "Move Page") : String(localized: "Move Pages")
        apply(.move(from: sources, to: destinations), actionName: actionName)
    }

    /// Inserts every page of the chosen PDF files after the current page, in the order chosen.
    func insertPages(from urls: [URL]) {
        var pages: [PDFPage] = []
        var unreadable: [String] = []
        for url in urls {
            // Locked files are skipped: their pages cannot be copied without the password.
            guard let source = url.withSecurityScopedAccess({ PDFDocument(url: url) }), !source.isLocked else {
                unreadable.append(url.lastPathComponent)
                continue
            }
            pages += source.pageCopies
        }
        if !unreadable.isEmpty {
            editFailure = UnreadablePDFsError(fileNames: unreadable).localizedDescription
        }
        insertAfterCurrentPage(pages, actionName: String(localized: "Insert Pages"))
    }

    /// Inserts new pages after the current page as one undo step; shared by Insert Pages,
    /// Insert Pages from Images and Insert Blank Page.
    func insertAfterCurrentPage(_ pages: [PDFPage], actionName: String) {
        // An empty document takes the pages at the start; otherwise they follow the current page.
        insert(pages, inGap: pageCount == 0 ? 0 : currentPageIndex + 1, actionName: actionName)
    }

    /// Inserts new pages into a gap between pages (the index of the page after it) as one undo step.
    func insert(_ pages: [PDFPage], inGap gap: Int, actionName: String) {
        guard !pages.isEmpty else { return }
        // Pages may have gone while a file picker was open, so the gap is kept within the document.
        let insertionIndex = min(max(gap, 0), pageCount)
        let insertionIndices = Array(insertionIndex..<insertionIndex + pages.count)
        apply(.insert(pages: pages, at: insertionIndices), actionName: actionName)
    }

    /// Prepares the pages, in page order, as a PDF of their own and opens the save panel for it.
    func extractPages(at indices: [Int]) {
        guard !indices.isEmpty else { return }
        guard let data = pdfData(ofPagesAt: indices) else {
            editFailure = String(localized: "The pages could not be extracted.")
            return
        }
        // One page is named after its number; several after how many there are.
        let name = indices.count == 1 ? String(localized: "Page \(indices[0] + 1)")
                                      : String(localized: "\(indices.count) Pages")
        exportedFile = ExportedFile(data: data, name: name, contentType: .pdf)
    }

    /// The pages, in page order, as the bytes of a PDF of their own, keeping each page's
    /// rotation, comments and form entries; shared by Extract Page and Split File.
    /// Nil when no page is left or PDFKit cannot write them.
    func pdfData(ofPagesAt indices: [Int]) -> Data? {
        // Copies, because a page belongs to one document at a time.
        let pages = indices.sorted().compactMap { document.page(at: $0)?.copy() as? PDFPage }
        guard !pages.isEmpty else { return nil }
        let copy = PDFDocument()
        for (offset, page) in pages.enumerated() { copy.insert(page, at: offset) }
        return copy.dataRepresentation().map { PageObjectFile.drawnIntoPages($0) }
    }

    /// Whether the document's permissions let its pages be rotated, inserted, removed or moved;
    /// when they do not, the reason is shown. Page edits and Recognize Text (before it starts
    /// reading) ask here, so the two refuse with the same words.
    func permitsChangingPages() -> Bool {
        // Only Editing changes pages; the menus are off in the other modes, and this refuses
        // what comes another way (a key, a drag), without a word.
        guard modePermitsEditingDocument() else { return false }
        // The permissions password, entered in Password Protection, lifts the restriction.
        // The check and its words are shared with the Shortcuts actions (PageEdit.checkAllowed).
        do {
            try PageEdit.checkAllowed(in: document)
            return true
        } catch {
            editFailure = error.localizedDescription
            return false
        }
    }

    /// Registers how to take back an edit that was just made, names it for the Edit menu, and
    /// counts the edit so views that list or draw pages refresh. Every undoable edit (pages,
    /// annotations, bookmarks, Document Info, Password Protection, Clear Form) comes through
    /// here. The undo usually makes the opposite edit through the same function, which
    /// registers its own undo in turn, so Redo walks forward again. Save takes every edit for one
    /// that PDFKit has to write, except one that says Save adds it to the file (FileAsRead.swift).
    func registerUndo(actionName: String, isAddedToFile: Bool = false,
                      _ undo: @escaping @MainActor (ViewerModel) -> Void) {
        undoManager?.registerUndo(withTarget: self) { model in
            // The undo manager runs undos on the main thread, where the window's edits are made.
            MainActor.assumeIsolated { undo(model) }
        }
        undoManager?.setActionName(actionName)
        if !isAddedToFile { document.fileAsRead?.otherChangeWasMade() }
        revision += 1
    }

    /// Applies a page edit and registers its inverse, so Undo and Redo walk back and forth.
    /// A document whose permissions do not allow assembly (rotating, inserting, removing or
    /// moving pages) is left as it is and the reason is shown: PDFKit refuses such changes
    /// without telling the caller, so the edit would otherwise become an undo step that did
    /// nothing and mark the document as changed.
    func apply(_ edit: PageEdit, actionName: String) {
        guard permitsChangingPages() else { return }
        applyPermitted(edit, actionName: actionName)
    }

    /// Puts a page with a mark, text or signature drawn in where its original is. The only change to a
    /// page that Viewing makes: every other one is Editing's and comes through `apply`. Its undo
    /// does too, as Undo and Redo work in every mode.
    func replaceFilledInPage(_ filledIn: PageRedraw.Result, for original: PDFPage, actionName: String) {
        guard fillInPlacement == .page, let page = filledIn.pages.first else { return }
        document.keepAlive(filledIn.holder)
        applyPermitted(.replace([PageReplacement(old: original, new: page)]), actionName: actionName)
    }

    /// Makes a page edit that the mode and the permissions were found to allow.
    private func applyPermitted(_ edit: PageEdit, actionName: String) {
        let shownIndex = currentPageIndex
        // Swapped pages take the place of the old ones, so where the view was scrolled to is
        // read now and put back afterwards.
        let scrolledTo: CGPoint? = if case .replace = edit { pageScrollOffset } else { nil }
        let findBefore = findResultsKept(through: edit)
        let pickedPages = selectedPageIndices.compactMap { document.page(at: $0) }
        let replaced: [PageReplacement] = if case let .replace(replacements) = edit { replacements } else { [] }
        document.fileAsRead?.pagesWillChange(in: document, replaced: replaced)
        let inverse = edit.apply(to: document)
        showSavingNoticeIfNeeded { $0.obstacle(toPagesOf: document) }
        registerUndo(actionName: actionName, isAddedToFile: true) { $0.apply(inverse, actionName: actionName) }
        // Picked pages stay picked under their new numbers; those removed are no longer picked.
        switch edit {
        case .rotate, .replace: break
        case .remove, .insert, .move:
            selectedPageIndices = Set(pickedPages.map { document.index(for: $0) }.filter { (0..<pageCount).contains($0) })
        }
        // Neither the highlights nor the selection may point at a page that is gone while PDFKit
        // lays the pages out anew; the matches still there are then shown again.
        pdfView?.highlightedSelections = nil
        pdfView?.clearSelection()
        matchShown = nil
        hideMarginsOfChangedPages()
        pdfView?.layoutDocumentView()
        if let findBefore { bringFindUpToDate(from: findBefore) }
        // Swapped pages take the bookmarks along, so the list is read again.
        if case .replace = edit { loadBookmarks() }
        // Swapping pages in place keeps the view exactly where it was. Going to the shown page
        // instead moved it: on an iPhone PDFKit may call the next page shown while a short page
        // above it fills most of the screen, and going there scrolled that page away.
        if let scrolledTo {
            setPageScrollOffset(scrolledTo)
            currentPageIndex = shownIndex
            return
        }
        // Show the page the edit touched, so Undo and Redo also bring it into view, and keep it
        // current: after a rotation PDFKit may report the next page, which a short page lets in.
        let affectedIndex = min(edit.affectedPageIndex ?? shownIndex, pageCount - 1)
        goToPage(index: affectedIndex)
        currentPageIndex = max(affectedIndex, 0)
    }

    /// How far the page view is scrolled, in its scroll view's own coordinates, or nil without one.
    private var pageScrollOffset: CGPoint? {
        #if os(macOS)
        pdfView?.documentView?.enclosingScrollView?.contentView.bounds.origin
        #else
        pdfView?.subviews.lazy.compactMap { $0 as? UIScrollView }.first?.contentOffset
        #endif
    }

    /// Scrolls the page view back to an offset read from `pageScrollOffset`.
    private func setPageScrollOffset(_ offset: CGPoint) {
        #if os(macOS)
        guard let scrollView = pdfView?.documentView?.enclosingScrollView else { return }
        scrollView.contentView.scroll(to: offset)
        // The scroll bars follow the clip view only when told.
        scrollView.reflectScrolledClipView(scrollView.contentView)
        #else
        pdfView?.subviews.lazy.compactMap { $0 as? UIScrollView }.first?.setContentOffset(offset, animated: false)
        #endif
    }
}

/// One change to the document's pages. Applying it returns the change that undoes it.
enum PageEdit {
    case rotate(pageIndices: [Int], degrees: Int)
    /// Removes the pages at these indices, given in ascending order.
    case remove(pageIndices: [Int])
    /// Puts each page at the index beside it, given in ascending order: where it ends up.
    case insert(pages: [PDFPage], at: [Int])
    /// Moves the page at each index in `from` to the index beside it in `to`: where it ends up.
    /// Both are in ascending order, so the moved pages keep their order.
    case move(from: [Int], to: [Int])
    /// Puts each new page where its old page is, as Recognize Text does.
    case replace([PageReplacement])

    /// The page to show after the edit: where it rotated, removed, inserted or moved to.
    /// Swapping pages in place moves nothing, so the view stays where it was scrolled to (nil).
    var affectedPageIndex: Int? {
        switch self {
        case .replace: nil
        case let .rotate(indices, _): indices.first
        case let .remove(indices): indices.first
        case let .insert(_, indices): indices.first
        case let .move(_, destinations): destinations.first
        }
    }

    /// Applies the edit when the document's permissions allow assembly (rotating, inserting,
    /// removing or moving pages) and returns its inverse; otherwise changes nothing and throws.
    /// Used by the Shortcuts actions; the window asks checkAllowed(in:) through
    /// ViewerModel.permitsChangingPages(), so both refuse alike: PDFKit refuses such changes
    /// without telling the caller.
    @MainActor
    func applyIfAllowed(to document: PDFDocument) throws(PageEditError) -> PageEdit {
        try Self.checkAllowed(in: document)
        return apply(to: document)
    }

    /// Throws when the document's permissions do not allow its pages to be changed; for work
    /// that should be refused before it starts, such as reading pages for Recognize Text.
    @MainActor
    static func checkAllowed(in document: PDFDocument) throws(PageEditError) {
        guard document.allowsDocumentAssembly else { throw .pagesCannotBeChanged }
    }

    @MainActor
    func apply(to document: PDFDocument) -> PageEdit {
        switch self {
        case let .rotate(indices, degrees):
            // Keep the rotation within 0..<360, as the PDF format expects.
            for index in indices {
                guard let page = document.page(at: index) else { continue }
                page.rotation = (page.rotation + degrees).withinFullTurn
            }
            return .rotate(pageIndices: indices, degrees: -degrees)
        case let .remove(indices):
            // Keep the removed pages so the inverse can put the same pages back.
            let removed = indices.compactMap { document.page(at: $0) }
            // From the back, so the pages still to be removed keep their indices.
            for index in indices.reversed() { document.removePage(at: index) }
            return .insert(pages: removed, at: indices)
        case let .insert(pages, indices):
            // From the front, so each page lands at its final index.
            for (page, index) in zip(pages, indices) {
                document.insert(page, at: index)
            }
            return .remove(pageIndices: indices)
        case let .move(sources, destinations):
            // All pages are taken out before any is put back, as when removing and inserting.
            let moved = sources.compactMap { document.page(at: $0) }
            for index in sources.reversed() { document.removePage(at: index) }
            for (page, index) in zip(moved, destinations) { document.insert(page, at: index) }
            return .move(from: destinations, to: sources)
        case let .replace(replacements):
            // A page no longer in the document (removed meanwhile) is left alone.
            let applied = replacements.filter { replacement in
                let index = document.index(for: replacement.old)
                return index != NSNotFound && index < document.pageCount
            }
            // Bookmarks and links move first: removing a page clears every destination that led to it.
            retargetDestinations(in: document, replacing: applied)
            for replacement in applied {
                let index = document.index(for: replacement.old)
                document.removePage(at: index)
                document.insertKeepingFieldNames(replacement.new, at: index)
            }
            return .replace(applied.map { PageReplacement(old: $0.new, new: $0.old) })
        }
    }

    /// Points bookmarks and links that led to a swapped-out page at the page that took its place.
    @MainActor
    private func retargetDestinations(in document: PDFDocument, replacing replacements: [PageReplacement]) {
        let newPageFor = Dictionary(uniqueKeysWithValues: replacements.map { (ObjectIdentifier($0.old), $0.new) })
        guard !newPageFor.isEmpty else { return }
        // Bookmarks, at every depth; each may hold its destination directly or in a Go To action.
        func retargetBookmarks(under outline: PDFOutline) {
            for index in 0..<outline.numberOfChildren {
                guard let child = outline.child(at: index) else { continue }
                if let destination = child.destination?.retargeted(to: newPageFor) { child.destination = destination }
                if let goTo = child.action as? PDFActionGoTo, let destination = goTo.destination.retargeted(to: newPageFor) {
                    goTo.destination = destination
                    child.action = goTo
                }
                retargetBookmarks(under: child)
            }
        }
        if let root = document.outlineRoot { retargetBookmarks(under: root) }
        for pageIndex in 0..<document.pageCount { document.page(at: pageIndex)?.retargetLinks(to: newPageFor) }
    }
}

extension PDFDestination {
    /// The same place on the page that stands for the one it leads to, which has the same size and boxes.
    /// Nil when none does.
    fileprivate func retargeted(to newPageFor: [ObjectIdentifier: PDFPage]) -> PDFDestination? {
        guard let page, let newPage = newPageFor[ObjectIdentifier(page)] else { return nil }
        return PDFDestination(page: newPage, at: point)
    }
}

extension PDFPage {
    /// Points the links on the page, as those of a table of contents, at the pages that stand for the ones
    /// they led to.
    fileprivate func retargetLinks(to newPageFor: [ObjectIdentifier: PDFPage]) {
        for link in annotations where link.type == "Link" {
            if let destination = link.destination?.retargeted(to: newPageFor) { link.destination = destination }
            if let goTo = link.action as? PDFActionGoTo, let destination = goTo.destination.retargeted(to: newPageFor) {
                goTo.destination = destination
                link.action = goTo
            }
        }
    }
}

/// Why a page edit was refused.
enum PageEditError: LocalizedError {
    /// The document's permissions do not allow assembly.
    case pagesCannotBeChanged

    var errorDescription: String? {
        switch self {
        case .pagesCannotBeChanged:
            String(localized: "This document's permissions do not allow its pages to be changed. To change them, enter the permissions password in Password Protection.")
        }
    }
}

/// Files that Insert Pages could not read as PDFs: not a PDF, or locked with a password.
struct UnreadablePDFsError: LocalizedError {
    let fileNames: [String]

    var errorDescription: String? {
        String(localized: "These files could not be read as PDFs: \(fileNames.joined(separator: ", "))")
    }
}

extension PDFDocument {
    /// Copies of every page, in order, for Insert Pages: a page belongs to one document at a time. The links
    /// from one to another lead to the copies; left alone they were saved as links to the first page.
    var pageCopies: [PDFPage] {
        let copies = (0..<pageCount).compactMap { index in
            page(at: index).flatMap { page in (page.copy() as? PDFPage).map { PageReplacement(old: page, new: $0) } }
        }
        let copyOf = Dictionary(uniqueKeysWithValues: copies.map { (ObjectIdentifier($0.old), $0.new) })
        copies.forEach { $0.new.retargetLinks(to: copyOf) }
        return copies.map(\.new)
    }
}

/// A page and the page that takes its place.
struct PageReplacement {
    let old: PDFPage
    let new: PDFPage
}

/// One bookmark of the document, with its nested bookmarks (nil when it has none).
struct BookmarkItem: Identifiable {
    /// Child positions from the outline root down; see BookmarkEditing.swift.
    let path: [Int]
    var id: [Int] { path }
    let title: String
    let destination: PDFDestination?
    let children: [BookmarkItem]?
}

/// Lets menu commands reach the model of the focused window.
extension FocusedValues {
    @Entry var viewerModel: ViewerModel?
}

/// The model of the window the menu bar acts on, for the menu commands to read.
///
/// On iPadOS the focused scene value that DocumentView publishes never reaches the commands:
/// DocumentGroup shows each document in a DocumentViewController pushed onto a UIKit navigation
/// controller, so the commands' body is not evaluated again when a document opens and every item
/// stays disabled. There the model comes from KeyDocumentWindow, which DocumentView keeps pointing
/// at the key window's model.
///
/// On macOS one window holds several documents as tabs, each in a view of its own that stays while
/// another tab is chosen (`TabbedWindowController`); which of them is focused says nothing of the
/// tab chosen. The window controller points KeyDocumentWindow at the chosen tab's model instead.
@propertyWrapper
struct MenuViewerModel: DynamicProperty {
    @FocusedValue(\.viewerModel) private var focusedModel

    @MainActor var wrappedValue: ViewerModel? {
        #if os(iOS)
        // Prefer the focused value should a later iPadOS deliver it; otherwise the key window's.
        focusedModel ?? KeyDocumentWindow.shared.model
        #else
        KeyDocumentWindow.shared.model
        #endif
    }
}

/// The model of the document the menu bar acts on, observed by the menu commands: the key
/// window's on iPadOS, and the chosen tab's of the main window on macOS.
@MainActor
@Observable
final class KeyDocumentWindow {
    static let shared = KeyDocumentWindow()
    /// Nil while no document is open, e.g. on the document browser or the Lounge's tab.
    var model: ViewerModel?
    #if os(macOS)
    /// The search of the main window's Lounge, for Find (⌘F). Nil while a document's tab is chosen.
    var loungeSearch: LoungeSearch?
    #endif
}
