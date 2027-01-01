import Combine
import PDFKit
import SwiftUI

/// Whether a document holds changes that whoever wrote its file last cannot have seen.
struct UnsavedChanges {
    /// How long after a save the file can still be replaced by someone who has not seen that save.
    /// On the Mac an app about to write a file that is open here makes this app save it first
    /// (file coordination), and then writes over it in the same second.
    static let timeToSeeSave: TimeInterval = 2

    private(set) var hasChangedSinceSave = false
    /// When changes were last saved; nil while there have been none.
    private var changesSavedAt: Date?

    /// The person changed the document.
    mutating func wereMade() { hasChangedSinceSave = true }

    /// Save took what the document holds.
    mutating func wereSaved(at time: Date = .now) {
        guard hasChangedSinceSave else { return }
        hasChangedSinceSave = false
        changesSavedAt = time
    }

    /// True when a file written elsewhere at this moment would lose changes made here.
    func wouldBeLost(at time: Date = .now) -> Bool {
        if hasChangedSinceSave { return true }
        guard let changesSavedAt else { return false }
        return time.timeIntervalSince(changesSavedAt) < Self.timeToSeeSave
    }
}

/// What the person can choose when the open file was changed elsewhere.
enum ChangedFileAnswer {
    /// Keep My Changes, or Use Changed File.
    case keepMine, useChangedFile
    /// Keep This Version or Not Now, about a file that can no longer be read.
    case keepOverUnreadableFile, notNow
}

/// Tells when the person changed the document, undoing and redoing included. Every change goes
/// through the window's undo manager. Text typed into a form field gets there late: on iOS only
/// when the field ends editing, so see `ViewerModel.finishTypingInFormField()` for that.
struct ChangeObserver: ViewModifier {
    let undoManager: UndoManager?
    let documentChanged: () -> Void

    func body(content: Content) -> some View {
        // Listen to this window's undo manager only; other windows have their own.
        content.onReceive(Publishers.MergeMany(UndoManager.changes.map {
            NotificationCenter.default.publisher(for: $0, object: undoManager)
        })) { _ in documentChanged() }
    }
}

#if os(iOS)
/// Reads the open file again when UIKit has missed that another app, or another window, saved it.
///
/// UIKit stops the editing while someone else writes the file, and normally reads the file again
/// before the editing goes on. After a save of its own, though, it lets the next such write pass
/// (seen on iPadOS 26.2, from another process too): the window went on with the old pages, and its
/// next save wrote them over the other version. The writes after that one are noticed again.
struct MissedChangeReader: ViewModifier {
    /// The window's undo manager, which is the one of its document.
    let undoManager: UndoManager?
    @State private var wasEditingStopped = false
    @State private var isReadingAgain = false
    @State private var openDocument = OpenDocument()

    func body(content: Content) -> some View {
        content.onReceive(NotificationCenter.default.publisher(for: UIDocument.stateChangedNotification)) { change in
            // Another window may have the same file open; each window looks after its own document.
            guard let document = change.object as? UIDocument, let undoManager,
                  document.undoManager === undoManager else { return }
            if document.documentState.contains(.editingDisabled) {
                wasEditingStopped = true
                return
            }
            // Only the end of a stop tells of a write elsewhere: around a save of its own UIKit
            // also reports a change of state, with a date it has not brought up to date yet.
            guard wasEditingStopped else { return }
            wasEditingStopped = false
            guard !isReadingAgain, Self.hasMissedChange(document) else { return }
            isReadingAgain = true
            // Started at once, before the next automatic save can write over the other version.
            document.revert(toContentsOf: document.fileURL) { _ in
                Task { @MainActor in isReadingAgain = false }
            }
        }
        // UIKit stops the document watching its file while the app is not in front, and it can only
        // be found while it watches: it is looked up before that, and kept for the return.
        .onReceive(NotificationCenter.default.publisher(for: UIApplication.willResignActiveNotification)) { _ in
            openDocument.document = UIDocument.open(with: undoManager) ?? openDocument.document
            openDocument.wentAwayAt = .now
        }
        // UIKit compares the dates after this notification, once it has the main thread again.
        .onReceive(NotificationCenter.default.publisher(for: UIApplication.didBecomeActiveNotification)) { _ in
            guard let document = openDocument.document else { return }
            document.forgetRememberedFileDate()
            // UIKit saves the changes as the app goes away. A version written meanwhile cannot
            // have seen them, so they count as at stake when UIKit reads that version.
            if Self.hasMissedChange(document), let wentAwayAt = openDocument.wentAwayAt {
                PDFFileDocument.fileMayHaveChanged(named: document.fileURL.lastPathComponent, since: wentAwayAt)
            }
        }
    }

    /// Keeps hold of the window's document without keeping it alive.
    private final class OpenDocument {
        weak var document: UIDocument?
        /// When the app last stopped being in front.
        var wentAwayAt: Date?
    }

    /// Whether the file is not the one the document last read or saved.
    private static func hasMissedChange(_ document: UIDocument) -> Bool {
        guard let known = document.fileModificationDate,
              let attributes = try? FileManager.default.attributesOfItem(atPath: document.fileURL.path),
              let current = attributes[.modificationDate] as? Date else { return false }
        return current != known
    }
}

extension UIDocument {
    /// Drops the file's date that the document's address remembers, so that UIKit asks the disk.
    ///
    /// When the app comes back to the front, UIKit watches the file again and reads it if its date
    /// is not the one it knows. It takes that date from the address, an `NSURL`, which goes on
    /// giving the date it once looked up (seen on iOS 26.2): a version saved elsewhere meanwhile
    /// was taken for the old one, and the next save here wrote over it.
    func forgetRememberedFileDate() {
        // `fileURL` gives Swift a copy; the remembered date is in the object the document holds.
        (value(forKey: #keyPath(UIDocument.fileURL)) as? NSURL)?.removeAllCachedResourceValues()
    }

    /// The open document of the window with this undo manager, which is the document's own.
    static func open(with undoManager: UndoManager?) -> UIDocument? {
        guard let undoManager else { return nil }
        return NSFileCoordinator.filePresenters.lazy.compactMap { $0 as? UIDocument }
            .first { $0.undoManager === undoManager }
    }
}
#endif

extension UndoManager {
    /// Everything that can change what Undo and Redo would do: an edit closing its undo
    /// group (SwiftUI groups each event), and undoing or redoing itself. Not the checkpoint
    /// notification: asking `canUndo` posts one, so listening to it would never stop.
    static let changes: [Notification.Name] = [
        .NSUndoManagerDidCloseUndoGroup,
        .NSUndoManagerDidUndoChange,
        .NSUndoManagerDidRedoChange,
    ]
}

extension ViewerModel {
    /// Whether the person is in a text field of the form on the page.
    var isTypingInFormField: Bool {
        guard let pdfView else { return false }
        #if os(macOS)
        // AppKit types into one shared text view, which it puts inside the field being edited.
        guard let typing = pdfView.window?.firstResponder as? NSTextView else { return false }
        return typing.isDescendant(of: pdfView)
        #else
        // The document view is first responder while nothing is typed, for text selection and keys.
        guard let typing = pdfView.firstResponderInside else { return false }
        return typing !== pdfView.documentView && typing is UITextInput
        #endif
    }

    /// Puts what is being typed into a form field into the document, and tells whether that
    /// changed it. A field that was only tapped, or whose text is saved already, changes nothing.
    func finishTypingInFormField() async -> Bool {
        guard let pdfView else { return false }
        // A field being typed into is on screen, so the other pages need no look.
        let pages = pdfView.visiblePages
        let textsBefore = Self.formFieldTexts(on: pages)
        await pdfView.finishTyping()
        return Self.formFieldTexts(on: pages) != textsBefore
    }

    /// What the text and choice fields on the pages hold.
    static func formFieldTexts(on pages: [PDFPage]) -> [String] {
        pages.flatMap(\.annotations).filter { $0.type == "Widget" }.map { $0.widgetStringValue ?? "" }
    }
}

#if os(iOS)
extension UIView {
    /// The view among this one and those inside it that takes the typing.
    var firstResponderInside: UIView? {
        if isFirstResponder { return self }
        return subviews.lazy.compactMap(\.firstResponderInside).first
    }
}
#endif

/// How the person was reading a document: kept when its file changed elsewhere and was read again.
struct ReadingPlace {
    let pageIndex: Int
    let pageLayout: PageLayout
    let isContinuousScrolling: Bool
    let showsCoverPageAlone: Bool
    let hidesMargins: Bool
    let annotationTool: AnnotationTool
    let annotationColor: AnnotationColor
    let paperStickyNoteSize: PaperStickyNote.Size
    let stickyNoteColor: StickyNoteColor
    let arrowStickyNotePattern: ArrowStickyNote.Pattern
    /// The zoom, or nil while the pages are fitted to the window.
    let zoom: CGFloat?
    /// What stood in the middle of the view's top edge. It need not be on the current page: at the
    /// end of a document an earlier one is at the top.
    let top: Spot?
    let find: Find

    /// A point on a page, in the page's own space.
    struct Spot {
        let pageIndex: Int
        let point: CGPoint
    }

    /// The search: what the Find field holds, what was searched for, and the match shown.
    struct Find {
        let text: String
        let isFieldOpen: Bool
        let searchedText: String?
        let matchIndex: Int?
    }
}

extension ViewerModel {
    /// Where the person is and how the pages are shown, to hand to the model that takes over.
    var readingPlace: ReadingPlace {
        ReadingPlace(pageIndex: currentPageIndex, pageLayout: pageLayout,
                     isContinuousScrolling: isContinuousScrolling, showsCoverPageAlone: showsCoverPageAlone,
                     hidesMargins: hidesMargins,
                     annotationTool: annotationTool, annotationColor: annotationColor,
                     paperStickyNoteSize: paperStickyNoteSize, stickyNoteColor: stickyNoteColor,
                     arrowStickyNotePattern: arrowStickyNotePattern,
                     zoom: pdfView.flatMap { $0.isFittedToWidth ? nil : $0.scaleFactor },
                     top: pdfView.flatMap(spotAtTop),
                     find: .init(text: findText, isFieldOpen: isFindFieldOpen,
                                 searchedText: searchedText, matchIndex: currentMatchIndex))
    }

    /// Opens the Find field with its text as it was. Done before the window shows the pages, so the
    /// field is there from the start; the search itself is repeated in `go(to:)`.
    func openFindField(as find: ReadingPlace.Find) {
        findText = find.text
        isFindFieldOpen = find.isFieldOpen
    }

    /// Goes to the page the person last read, as the document opens from the Lounge.
    func goOnReading(atPage index: Int) {
        guard pdfView != nil, pageCount > 0 else { return }
        // The file may have fewer pages than when it was last read.
        let index = min(index, pageCount - 1)
        goToPage(index: index)
        // Once more, as in `go(to:)` below.
        oncePageViewHasSize { $0.goToPage(index: index) }
    }

    /// Goes to the place chosen in the Lounge as the document opens, or in the open document.
    func goOnReading(at place: OpenHistory.Place) {
        guard let text = place.foundText, pdfView != nil else { return goOnReading(atPage: place.pageIndex) }
        // As if searched for here, so that the words are marked and Find Next goes on from them. The
        // field is not opened: on iOS the keyboard would come up over the pages.
        findText = text
        find(fromPageAt: place.pageIndex, skipping: place.foundTextIndex)
        let matchPage = currentMatchIndex.flatMap { findMatches[$0].pages.first }
        guard let matchPage, document.index(for: matchPage) == place.pageIndex else {
            // The words of a scanned page are known to the Lounge only, so the page has to do.
            if findMatches.isEmpty {
                findText = ""
                clearFind()
            }
            return goOnReading(atPage: place.pageIndex)
        }
        oncePageViewHasSize { $0.showCurrentMatch() }
    }

    /// Puts the person back where they were. Without a page view (the file now asks for a
    /// password, or has no pages) the document is shown as when it is first opened.
    func go(to place: ReadingPlace) {
        guard pdfView != nil, pageCount > 0 else { return }
        // The page comes first, since a change of layout goes back to the page that is shown.
        // The file may have fewer pages than before.
        goToPage(index: min(place.pageIndex, pageCount - 1))
        // Each of these lays the pages out again, so only what differs is set.
        if pageLayout != place.pageLayout { pageLayout = place.pageLayout }
        if isContinuousScrolling != place.isContinuousScrolling { isContinuousScrolling = place.isContinuousScrolling }
        if showsCoverPageAlone != place.showsCoverPageAlone { showsCoverPageAlone = place.showsCoverPageAlone }
        hidesMargins = place.hidesMargins
        // A signature or seal waiting for its place belonged to the file as it was.
        annotationTool = place.annotationTool.placesPicture ? .selectText : place.annotationTool
        annotationColor = place.annotationColor
        paperStickyNoteSize = place.paperStickyNoteSize
        stickyNoteColor = place.stickyNoteColor
        arrowStickyNotePattern = place.arrowStickyNotePattern
        if let searchedText = place.find.searchedText {
            findAgain(searchedText, currentMatch: place.find.matchIndex)
        }
        // A change of layout goes to the top of the page a moment later (see `applyPageDisplay`),
        // so the exact place has to wait behind it. The page view may also not have its size yet,
        // and the page gone to above is then lost when PDFKit lays the pages out for it (seen on
        // iOS 26.2: page 2 instead of 4).
        oncePageViewHasSize { $0.goToZoomAndTop(of: place) }
    }

    /// Does something a moment later, when the page view of a window that just opened has its size.
    private func oncePageViewHasSize(_ work: @escaping @MainActor (ViewerModel) -> Void) {
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            #if os(iOS)
            if let view = pdfView, view.bounds.isEmpty { view.window?.layoutIfNeeded() }
            #endif
            work(self)
        }
    }

    /// Goes back to the zoom, and to the very part of the page that was at the top of the view.
    private func goToZoomAndTop(of place: ReadingPlace) {
        guard let view = pdfView else { return }
        if let zoom = place.zoom {
            view.autoScales = false
            view.scaleFactor = zoom
        }
        // Where the file has lost that page or the current one, the top of its last page will do.
        guard let top = place.top, let pageAtTop = document.page(at: top.pageIndex),
              let currentPage = document.page(at: place.pageIndex) else {
            return goToPage(index: min(place.pageIndex, pageCount - 1))
        }
        // Lay the pages out for the zoom first, so they can scroll as far as they should.
        #if os(macOS)
        // Changed to Two Pages at the end of the document, PDFKit (seen on macOS 26) leaves the
        // pages of the last spread a few points apart in height, whatever its margins say (see
        // `levelLastSpread`). Laid out once more they are level.
        view.layoutDocumentView()
        view.layoutSubtreeIfNeeded()
        #else
        view.layoutIfNeeded()
        #endif
        // The page that was current stays so, also where another one is at the top.
        navigate(to: currentPage) { scroll($0, toPutAtTop: top.point, on: pageAtTop) }
    }

    /// The middle of the view's top edge, clear of the bars.
    private func middleOfTop(of view: PDFView) -> CGPoint {
        #if os(macOS)
        CGPoint(x: view.bounds.midX, y: view.isFlipped ? view.bounds.minY : view.bounds.maxY)
        #else
        CGPoint(x: view.bounds.midX, y: view.safeAreaInsets.top)
        #endif
    }

    /// What is at the top of the view. Between two pages the nearer one counts, with a point
    /// outside its edge.
    func spotAtTop(of view: PDFView) -> ReadingPlace.Spot? {
        let top = middleOfTop(of: view)
        guard let page = view.page(for: top, nearest: true) else { return nil }
        let point = view.convert(top, to: page)
        // Before the first layout there is no place yet.
        guard point.x.isFinite, point.y.isFinite else { return nil }
        return .init(pageIndex: document.index(for: page), point: point)
    }

    /// Whether the top of the first page is in sight, or as good as: a document just opened can come to
    /// rest a few points further down (seen on macOS 26). With the pages small, the current page can be
    /// another one even so: PDFKit takes the one in the middle of the view.
    var isAtBeginning: Bool {
        guard let view = pdfView, let firstPage = document.page(at: 0), spotAtTop(of: view)?.pageIndex == 0 else { return false }
        let page = view.convert(firstPage.bounds(for: view.displayBox), from: firstPage), top = middleOfTop(of: view).y
        #if os(macOS)
        let hiddenHeight = view.isFlipped ? top - page.minY : page.maxY - top
        #else
        let hiddenHeight = top - page.minY
        #endif
        return hiddenHeight < page.height / 10
    }

    /// Whether the bottom of the last page is in sight, or as good as: the document is read to its end.
    /// The current page can be the one before even so, as with `isAtBeginning`.
    var isAtEnd: Bool {
        guard let view = pdfView, let lastPage = document.page(at: document.pageCount - 1),
              view.visiblePages.contains(lastPage) else { return false }
        let page = view.convert(lastPage.bounds(for: view.displayBox), from: lastPage)
        #if os(macOS)
        let hiddenHeight = view.isFlipped ? page.maxY - view.bounds.maxY : view.bounds.minY - page.minY
        #else
        let hiddenHeight = page.maxY - (view.bounds.maxY - view.safeAreaInsets.bottom)
        #endif
        return hiddenHeight < page.height / 10
    }

    /// Scrolls so that a point on a page comes to the middle of the view's top edge, or as near
    /// to it as the pages can scroll. `PDFView.go(to:)` keeps a margin, and so ends elsewhere.
    func scroll(_ view: PDFView, toPutAtTop point: CGPoint, on page: PDFPage) {
        let top = middleOfTop(of: view)
        #if os(macOS)
        guard let pages = view.documentView, let clipView = pages.enclosingScrollView?.contentView else { return }
        let current = view.convert(view.convert(point, from: page), to: pages)
        let wanted = view.convert(top, to: pages)
        guard current.x.isFinite, current.y.isFinite else { return }
        let moved = clipView.bounds.offsetBy(dx: current.x - wanted.x, dy: current.y - wanted.y)
        clipView.scroll(to: clipView.constrainBoundsRect(moved).origin)
        clipView.enclosingScrollView?.reflectScrolledClipView(clipView)
        #else
        scroll(view, toPutTopOf: CGRect(origin: point, size: .zero), on: page, at: top.y, middleAt: top.x)
        #endif
    }
}
