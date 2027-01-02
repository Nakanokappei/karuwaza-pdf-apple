import PDFKit
import SwiftUI

/// Hosts PDFKit's PDFView in SwiftUI on both macOS and iOS.
struct PDFKitView {
    let model: ViewerModel
    #if os(iOS)
    /// Height of the bar of page controls that floats over the bottom of the pages.
    var touchControlBarHeight: CGFloat = 0
    #endif

    /// Builds the PDFView with the reading defaults: continuous scrolling, width fitted to the window.
    @MainActor
    private func makePDFView() -> PDFView {
        MarkupLineFix.install()
        HighlightOpacityFix.install()
        FormFieldTextFix.install()
        #if os(iOS)
        let view = KeyboardlessPDFView()
        #else
        let view = PlaceKeepingPDFView()
        #endif
        view.model = model
        view.displayMode = .singlePageContinuous
        view.displaysPageBreaks = true
        view.autoScales = true
        view.document = model.document
        model.attach(view)
        return view
    }
}

#if os(macOS)
extension PDFKitView: NSViewRepresentable {
    func makeNSView(context: Context) -> PDFView {
        let view = makePDFView()
        context.coordinator.start(for: view)
        return view
    }
    func updateNSView(_ nsView: PDFView, context: Context) {}
    func makeCoordinator() -> ScrollWheelForwarder { ScrollWheelForwarder() }
    static func dismantleNSView(_ nsView: PDFView, coordinator: ScrollWheelForwarder) { coordinator.stop() }
}

/// The Mac's page view: the place read stays at the top of the view while the view changes its
/// size, as going into Focus and out of it, zooming or resizing the window, or showing the sidebar
/// does.
///
/// Left to itself, PDFKit on macOS (seen on 26) moves the pages while its size is set: fitted to
/// the width it goes by a scroll offset from before the new zoom, and at a fixed zoom it keeps the
/// middle of the view. Coming back it does not undo that, so each change of size led further away.
/// All its moves are over when the size is set, so the pages are put back right then.
final class PlaceKeepingPDFView: LinkCheckingPDFView {
    /// The place kept through the last change of size, and what that left at the top of the view.
    /// The two differ where the pages cannot scroll as far as the place needs: at the end of the
    /// document, or while a page is shown whole.
    private var placeKept: (wanted: ReadingPlace.Spot, landed: ReadingPlace.Spot, zoom: CGFloat)?

    override func setFrameSize(_ newSize: NSSize) {
        // Before the first layout there is no place to keep.
        guard newSize != frame.size, !bounds.isEmpty, let model, let place = placeToKeep else {
            return super.setFrameSize(newSize)
        }
        super.setFrameSize(newSize)
        fitCommonWidthAgain()
        guard !bounds.isEmpty, let page = model.document.page(at: place.pageIndex) else { return }
        model.scroll(self, toPutAtTop: place.point, on: page)
        placeKept = model.spotAtTop(of: self).map { (place, $0, scaleFactor) }
    }

    /// The place read now. While the view is as the last change of size left it, that is the place
    /// kept then, so that going into Focus and out of it, or a window that grows step by step, does
    /// not lose it. Once the person has scrolled, zoomed or turned the page, it is what is at the top.
    private var placeToKeep: ReadingPlace.Spot? {
        guard let current = model?.spotAtTop(of: self) else { return nil }
        guard let placeKept, placeKept.zoom == scaleFactor, placeKept.landed.pageIndex == current.pageIndex,
              abs(placeKept.landed.point.x - current.point.x) * scaleFactor < 1,
              abs(placeKept.landed.point.y - current.point.y) * scaleFactor < 1 else { return current }
        return placeKept.wanted
    }
}

/// Passes the scroll wheel and trackpad scrolling over the page view on to its scroll view
/// while a SwiftUI layer lies on top of it (Select Annotation, or a drawing tool). The layer
/// takes clicks and drags but has nothing to scroll, and AppKit sends a scroll to the view
/// under the pointer only, so without this the pages would not move.
@MainActor
final class ScrollWheelForwarder {
    private var monitor: Any?

    /// Watches the app's scroll events for the rest of the page view's life.
    func start(for pdfView: PDFView) {
        monitor = NSEvent.addLocalMonitorForEvents(matching: .scrollWheel) { [weak pdfView] event in
            // AppKit calls a local monitor on the main thread with the event it is about to
            // send, but the handler is not marked as main-actor and NSEvent is not Sendable, so
            // the event is handed into the main actor unchecked.
            nonisolated(unsafe) let event = event
            let isForwarded = MainActor.assumeIsolated {
                guard let pdfView, Self.isCoveredScroll(event, over: pdfView),
                      let scrollView = pdfView.documentView?.enclosingScrollView else { return false }
                scrollView.scrollWheel(with: event)
                return true
            }
            // A forwarded scroll is used up; any other goes on as usual.
            return isForwarded ? nil : event
        }
    }

    func stop() {
        if let monitor { NSEvent.removeMonitor(monitor) }
        monitor = nil
    }

    /// Whether a scroll lands on the page view but would reach something drawn over it instead.
    private static func isCoveredScroll(_ event: NSEvent, over pdfView: PDFView) -> Bool {
        // Only scrolls in this page view's window, over the page view. A tab that is not chosen
        // lies hidden behind the chosen one, and must not take the scrolls meant for that one.
        guard let window = pdfView.window, event.window === window, !pdfView.isHiddenOrHasHiddenAncestor,
              pdfView.bounds.contains(pdfView.convert(event.locationInWindow, from: nil)) else { return false }
        // With nothing on top, the page view already gets the scroll itself. The content view's
        // hit test takes a point in its superview's space, which is the window's.
        guard let hit = window.contentView?.hitTest(event.locationInWindow) else { return false }
        return !hit.isDescendant(of: pdfView)
    }
}
#else
/// Takes the taps on the pages that are not for PDFKit. One on the tab of an arrow sticky note
/// goes to its arrow, and one on an annotation that can be changed selects it. Every other tap reaches PDFKit as before; PDFKit's own taps wait for this one
/// to give up. It is a delegate of
/// its own: the PDFView is already the delegate of PDFKit's gestures.
@MainActor
final class PageTapTaker: NSObject, UIGestureRecognizerDelegate {
    private let tap = UITapGestureRecognizer(target: nil, action: nil)
    private weak var pdfView: LinkCheckingPDFView?

    func attach(to view: LinkCheckingPDFView) {
        guard tap.view == nil else { return }
        pdfView = view
        tap.delegate = self
        tap.addTarget(self, action: #selector(takeTap))
        view.addGestureRecognizer(tap)
    }

    /// Goes to the arrow of the tab tapped, or selects the annotation tapped.
    @objc private func takeTap() {
        guard let pdfView, let model = pdfView.model else { return }
        let point = tap.location(in: pdfView)
        if let tab = model.pressableTab(at: point, in: pdfView) {
            model.goToArrow(ofTab: tab)
        } else if let placed = model.annotationToSelectWithClick(atView: point) {
            pdfView.clearSelection()
            model.selectWithClick(placed)
        }
    }

    func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer, shouldReceive touch: UITouch) -> Bool {
        guard let pdfView, let model = pdfView.model else { return false }
        let point = touch.location(in: pdfView)
        return model.pressableTab(at: point, in: pdfView) != nil
            || model.annotationToSelectWithClick(atView: point) != nil
    }

    func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer,
                           shouldBeRequiredToFailBy other: UIGestureRecognizer) -> Bool {
        // Only the taps: scrolling and zooming that start on a tab or an annotation go on as before.
        other is UITapGestureRecognizer && other !== tap
    }
}

extension UIScrollView {
    /// The offset up and down at which the end of the content is reached, clear of the bars.
    var offsetAtEnd: CGFloat {
        max(-adjustedContentInset.top, contentSize.height - bounds.height + adjustedContentInset.bottom)
    }
}

extension UIWindow {
    /// How far an iPad's minimized keyboard, the low bar of buttons left when the keyboard is made
    /// small, reaches up from the window's bottom edge, its margin below included.
    static let minimizedKeyboardHeight: CGFloat = 71

    /// The top of an iPad's minimized keyboard in this window, or nil when the keyboard a
    /// keyboard notification tells of is not one.
    ///
    /// The frame the notification gives is not where the minimized keyboard is, so only its height
    /// is used to tell a minimized keyboard from one with keys, and the place comes from the window
    /// (seen on iPadOS 26.2): the bar sits at the bottom of the window, as wide as the window when
    /// the window is narrow. Minimizing a keyboard that is up reports it as much higher than it is
    /// (141 points upright and 185 sideways on an iPad mini, 148 in a narrow window on an iPad
    /// Air, 182 sideways on an iPad Air and 215 the first time it is minimized there), and in a
    /// narrow window then as a strip as wide as the screen at the bottom of the screen: 48.5 points
    /// high, or 12.5 points high and below the window in one that stops short of the screen's
    /// bottom (a 13-inch iPad Air). Raising the page controls by that last height, or dropping the
    /// room because the strip is below the window, left them under the minimized keyboard.
    func minimizedKeyboardTop(from notification: Notification) -> CGFloat? {
        // An iPhone's keyboard cannot be minimized, but on its side it is as low.
        guard traitCollection.userInterfaceIdiom == .pad,
              let onScreen = notification.userInfo?[UIResponder.keyboardFrameEndUserInfoKey] as? CGRect
        else { return nil }
        // A keyboard with keys is higher (337 points upright and 422 sideways on an iPad Air, 340
        // and 428 on an iPad mini). A hidden one is told of as wholly below the screen, so a low
        // keyboard still on the screen is the minimized one even when it is below the window.
        guard onScreen.height > 0, onScreen.height < 260, onScreen.minY < screen.bounds.maxY
        else { return nil }
        return bounds.maxY - Self.minimizedKeyboardHeight
    }

    /// Whether a keyboard notification gives the keyboard no size at all, which says nothing of
    /// where it is. In a window as wide as the screen it tells of the small round button of a
    /// minimized keyboard; in a narrow window it may come last after the keyboard is minimized,
    /// with the low bar of buttons still at the bottom of the window (seen on iPadOS 26.2 in a
    /// window 957 and 1024 points high, not in one 1162 points high).
    static func tellsOfKeyboardWithNoSize(_ notification: Notification) -> Bool {
        (notification.userInfo?[UIResponder.keyboardFrameEndUserInfoKey] as? CGRect)?.size == .zero
    }

    /// The room an iPad's minimized keyboard takes above the window's bottom safe area, or nil
    /// when the keyboard a keyboard notification tells of is not one.
    func minimizedKeyboardRoom(from notification: Notification) -> CGFloat? {
        minimizedKeyboardTop(from: notification).map { max(0, bounds.maxY - $0 - safeAreaInsets.bottom) }
    }
}

/// A PDFView that never takes first responder itself, so it never brings up the software keyboard.
///
/// Workaround for UIKit/PDFKit behaviour seen on iOS 26.2 (iPhone sheet and iPad sidebar column):
/// PDFKit makes its inner document view (`PDFDocumentView`) first responder. When a SwiftUI `Menu`
/// opens in another presentation context, such as the thumbnail sidebar's Page Actions menu,
/// UIKit's focus system makes that inner view resign, and UIKit hands first responder up the
/// chain to the PDFView. PDFView answers yes to UIKit's (private) "requires keyboard when first
/// responder" check, although it takes no typing, so the input views are reloaded and a software
/// keyboard appears with the menu; its keys go nowhere. Once the menu closes the keyboard goes
/// with the first responder, which is why only the first menu after the pages appear showed it.
/// Refusing first responder here leaves the inner document view, which PDFKit's text selection
/// and hardware keys use, as before; only that hand-up to the PDFView stops.
///
/// It also lets a hardware keyboard turn the pages on iPhone, as it does on iPad, lets the
/// end of the last page scroll clear of the floating bar of page controls, and has links inside
/// the document land where bookmarks do. Turning the device keeps the place read.
final class KeyboardlessPDFView: LinkCheckingPDFView {
    override var canBecomeFirstResponder: Bool { false }

    /// Takes a tap on an arrow sticky note's tab, or on an annotation to select.
    private let pageTapTaker = PageTapTaker()

    override func didMoveToSuperview() {
        super.didMoveToSuperview()
        pageTapTaker.attach(to: self)
    }

    /// Follows a tapped link inside the document the way its bookmarks and page buttons go.
    ///
    /// Left to itself, PDFKit on iOS stops too far when the link leads down, and the place it
    /// points at ends up behind the top bar. PDFKit sends every tapped link through here, also
    /// one that names its destination without an action (seen on iOS 26.2).
    override func perform(_ action: PDFAction) {
        // Without a model there is nobody to place the page, so PDFKit goes as it would, after
        // the link check.
        guard let model else { return super.perform(action) }
        if let destination = (action as? PDFActionGoTo)?.destination {
            return model.go(to: destination)
        }
        // A link may also say Next Page and the like instead of naming a place. Web addresses
        // and everything else go through the link check to PDFKit.
        switch (action as? PDFActionNamed)?.name {
        case .nextPage: model.goToNextPage()
        case .previousPage: model.goToPreviousPage()
        case .firstPage: model.goToFirstPage()
        case .lastPage: model.goToLastPage()
        default: super.perform(action)
        }
    }

    // UIKit and SwiftUI may resize a view through either property, so both are watched.
    override var frame: CGRect {
        get { super.frame }
        set { keepingPlace(whileResizingTo: newValue.size) { super.frame = newValue } }
    }
    override var bounds: CGRect {
        get { super.bounds }
        set { keepingPlace(whileResizingTo: newValue.size) { super.bounds = newValue } }
    }

    /// Keeps the current page's topmost place in view where it is while the view changes its
    /// size, as when an iPhone is turned on its side.
    ///
    /// PDFKit on iOS (seen on 26.2) lays the pages out for the new size while the size is set,
    /// and keeps what was in the middle of the view in the middle. Reading starts at the top, so
    /// on its side an iPhone hid the top of the page behind the bar, and upright again it showed
    /// the end of the page before. The current page is followed rather than whatever is at the
    /// top, which can be the end of the page before, as it is once the last page is reached. A
    /// page that begins further down stays as far down for the new height, so showing or hiding
    /// the iPad sidebar does not make it jump to the top.
    ///
    /// Zoomed in, the middle is kept sideways. Where the wider view reaches the edge of the page
    /// the middle has to give way, so it is remembered until the person moves the pages sideways:
    /// turned back, the view is where it was. The same goes up and down for the end of the
    /// document, which cannot always scroll as far up as the place needs: opening the Find field
    /// makes the view taller, and measured anew when it closes, the pages would stay too low.
    ///
    /// A match of Find that shows stays in view when the Find field closes and takes its room
    /// from the height: on the last lines of the document it would end up behind the bar.
    private func keepingPlace(whileResizingTo newSize: CGSize, _ resize: () -> Void) {
        // Before the first layout there is no place to keep, and a mere move keeps it anyway.
        guard newSize != bounds.size, !bounds.isEmpty,
              let model, let page = model.document.page(at: model.currentPageIndex) else { return resize() }
        func resizeAndFit() {
            resize()
            fitCommonWidthAgain()
        }
        // A new width lays the lines out elsewhere, and there the top of what is read counts.
        let match = newSize.width == bounds.width ? matchInView : nil
        // Not moved since the last change of size: the place kept then is still the one, also
        // where the pages could not scroll all the way to it.
        if let kept = placeKeptUntouched {
            resizeAndFit()
            return place(kept.point, on: kept.page, distanceDown: kept.distanceDown, match: kept.match ?? match)
        }
        // Where the page begins below the bar, its top is the place; else what is right below it.
        let pageFrame = convert(page.bounds(for: displayBox), from: page)
        let sidewaysOffset = (documentView?.superview as? UIScrollView)?.contentOffset.x ?? 0
        let middle = placeKept.flatMap { kept in
            // Any sideways move or zoom since then means the person looks elsewhere now.
            kept.page.document === model.document && kept.zoom == scaleFactor
                && abs(kept.offset.x - sidewaysOffset) < 1
                ? kept : nil
        }
        let (point, distanceDown) = topmostPlace(on: page, shownIn: pageFrame,
                                                 x: middle.map { convert($0.point, from: $0.page).x } ?? bounds.midX)
        resizeAndFit()
        place(point, on: page, distanceDown: distanceDown, match: match)
    }

    /// Zooms with the current page's topmost place in view kept where it is.
    ///
    /// PDFKit keeps the middle of the view instead. With small pages, as in Two Pages on an
    /// iPhone, the middle is in the spread below, and so the zoom left the current page.
    func keepingPlace(whileZooming zoom: () -> Void) {
        guard let model, let page = model.document.page(at: model.currentPageIndex) else { return zoom() }
        let pageFrame = convert(page.bounds(for: displayBox), from: page)
        // Sideways too the current page is the one to see, so its own middle stands in when the
        // middle of the view lies beside it.
        let isMiddleOnPage = (pageFrame.minX...pageFrame.maxX).contains(bounds.midX)
        let (point, distanceDown) = topmostPlace(on: page, shownIn: pageFrame, x: isMiddleOnPage ? bounds.midX : pageFrame.midX)
        zoom()
        // The scrollable area has to be the new one already.
        layoutIfNeeded()
        place(point, on: page, distanceDown: distanceDown, match: nil)
    }

    /// The page's topmost place in view clear of the bar, at `x` in the view: the point on the page, and how
    /// far down the view it is, in parts of its height.
    private func topmostPlace(on page: PDFPage, shownIn pageFrame: CGRect, x: CGFloat) -> (point: CGPoint, distanceDown: CGFloat) {
        let top = CGPoint(x: x, y: max(pageFrame.minY, safeAreaInsets.top))
        return (convert(top, to: page), (top.y - safeAreaInsets.top) / bounds.height)
    }

    /// The match of Find last shown, while all of it is in view clear of the bars.
    private var matchInView: (page: PDFPage, bounds: CGRect)? {
        guard let match = model?.matchShown, match.page.document === document else { return nil }
        let frame = convert(match.bounds, from: match.page)
        return frame.minY >= safeAreaInsets.top && frame.maxY <= bounds.height - safeAreaInsets.bottom ? match : nil
    }

    /// Scrolls to the place being kept: as far down the view as given, in parts of its height,
    /// and in the middle sideways. It is remembered along with where that left the view. Where a
    /// match given would be hidden at the bottom, the pages go up as far as it needs.
    private func place(_ point: CGPoint, on page: PDFPage, distanceDown: CGFloat,
                       match: (page: PDFPage, bounds: CGRect)?) {
        // Pages that do not scroll are centered instead.
        guard let model, let scrollView = documentView?.superview as? UIScrollView,
              !showsWholeContent(of: scrollView) else { return }
        model.navigate(to: page) { _ in
            model.scroll(self, toPutTopOf: CGRect(origin: point, size: .zero), on: page,
                         at: safeAreaInsets.top + distanceDown * bounds.height, middleAt: bounds.midX)
            guard let match else { return }
            let frame = convert(match.bounds, from: match.page)
            let clearBottom = bounds.height - safeAreaInsets.bottom
            guard frame.maxY > clearBottom else { return }
            // Eight points leave the line clear of the bar's edge.
            model.scroll(self, toPutTopOf: match.bounds, on: match.page, at: clearBottom - frame.height - 8)
        }
        placeKept = KeptPlace(page: page, point: point, distanceDown: distanceDown, match: match,
                              offset: scrollView.contentOffset, zoom: scaleFactor,
                              navigationCount: model.navigationCount)
    }

    /// Scrolls to the kept place once more after the safe area changed.
    ///
    /// When an iPhone is turned upright, the safe area without the Find field is still the one at
    /// hand while the size is set (seen on iOS 26.2). The pages then cannot scroll as far up as
    /// they soon can, so near the end of the document the place ended up too low, with the last
    /// page behind the field.
    private func placeAgain() {
        guard let kept = placeKeptUntouched else { return }
        place(kept.point, on: kept.page, distanceDown: kept.distanceDown, match: kept.match)
    }

    /// The place last kept, as long as the view is as that left it: the person may have
    /// scrolled, zoomed or gone to another page since. The page number is no guide, as it can
    /// change with the safe area. Nor is it the person who scrolled when the keyboard goes: UIKit
    /// then scrolls back pages that went further up than they can without it.
    private var placeKeptUntouched: KeptPlace? {
        guard let kept = placeKept, let model, kept.page.document === model.document,
              let scrollView = documentView?.superview as? UIScrollView,
              kept.navigationCount == model.navigationCount, kept.zoom == scaleFactor,
              abs(kept.offset.x - scrollView.contentOffset.x) < 1,
              abs(min(kept.offset.y, scrollView.offsetAtEnd) - scrollView.contentOffset.y) < 1 else { return nil }
        return kept
    }

    /// A place kept through a change of size, how far down the view it belongs, and how that left
    /// the view: a later difference means the person looks elsewhere.
    private struct KeptPlace {
        let page: PDFPage
        let point: CGPoint
        let distanceDown: CGFloat
        /// The match of Find that stays in view as well.
        let match: (page: PDFPage, bounds: CGRect)?
        let offset: CGPoint
        let zoom: CGFloat
        let navigationCount: Int
    }

    private var placeKept: KeptPlace?

    /// Whether everything fits the height left clear of the bars, so there is nothing to scroll.
    private func showsWholeContent(of scrollView: UIScrollView) -> Bool {
        scrollView.contentSize.height <= scrollView.bounds.height - scrollView.adjustedContentInset.bottom
    }

    /// Height of the floating bar of page controls, with the tool strip while it is above the bar
    /// and the status bar where there is one below. The pages are kept clear of them all.
    var touchControlBarHeight: CGFloat = 0 {
        didSet {
            guard touchControlBarHeight != oldValue else { return }
            // While a tool is picked one finger draws and does not scroll, so the end of the document
            // would seem stuck behind the tool strip that came up with it. The insets of the
            // scroll view are still the ones from before. Without a tool, as when the bars come up
            // with a document just opened, the pages stay where they are.
            if model?.toolStripCategory != nil, touchControlBarHeight > oldValue,
               let scrollView = documentView?.superview as? UIScrollView,
               scrollView.contentOffset.y >= scrollView.offsetAtEnd - 1 {
                staysAtEnd = true
            }
            // UIKit tells of a changed safe area only when it changed it itself.
            safeAreaInsetsDidChange()
        }
    }

    /// Whether the pages were at their end before the bars grew, and follow it for the new height.
    private var staysAtEnd = false

    /// The room of an iPad's minimized keyboard, which raises the bar of page controls.
    ///
    /// The pages reach under the bar and the minimized keyboard, so the end of the last page has to
    /// be kept clear of both. UIKit adds a keyboard's height to the room below the pages only while
    /// it reports the keyboard where it is: after a keyboard that is up is minimized it did not, the
    /// pages could not scroll on, and the last form field stayed behind the bar (seen on iPadOS 26.2
    /// in a narrow window).
    private var minimizedKeyboardRoom: CGFloat = 0 {
        didSet {
            guard minimizedKeyboardRoom != oldValue else { return }
            safeAreaInsetsDidChange()
        }
    }

    /// The room added below the last page so that a form field can be scrolled above a keyboard
    /// that has just come up. UIKit adds the keyboard's height to that room itself, but after a
    /// minimized keyboard was brought back up it had added only part of it when the keyboard said
    /// it did show, the pages could not scroll on, and the last form field stayed behind the
    /// keyboard (seen on iPadOS 26.2 in a narrow window 1024 points high). It is taken back when
    /// the keyboard goes.
    private var roomAddedForFormField: CGFloat = 0

    /// The safe area with the floating bar of page controls counted in. SwiftUI's
    /// `safeAreaInset`, which places the bar, does not reach the safe area of a UIKit view (seen
    /// on iOS 26.2: only the Find field and the home indicator are in it). PDFKit fits a page
    /// shown whole to the height this leaves, and its scroll view takes it over as the room below
    /// the last page, so without the bar in it the pages end up behind the bar.
    override var safeAreaInsets: UIEdgeInsets {
        var insets = super.safeAreaInsets
        insets.bottom += touchControlBarHeight + minimizedKeyboardRoom
        return insets
    }

    /// Listens for the keyboard while the view is in a window.
    override func didMoveToWindow() {
        super.didMoveToWindow()
        NotificationCenter.default.removeObserver(self, name: UIResponder.keyboardDidShowNotification, object: nil)
        NotificationCenter.default.removeObserver(self, name: UIResponder.keyboardWillHideNotification, object: nil)
        NotificationCenter.default.removeObserver(self, name: UIResponder.keyboardWillChangeFrameNotification, object: nil)
        guard window != nil else { return }
        NotificationCenter.default.addObserver(self, selector: #selector(keepRoomForMinimizedKeyboard(_:)),
                                               name: UIResponder.keyboardWillChangeFrameNotification, object: nil)
        NotificationCenter.default.addObserver(self, selector: #selector(showFormFieldAboveBar(_:)),
                                               name: UIResponder.keyboardDidShowNotification, object: nil)
        NotificationCenter.default.addObserver(self, selector: #selector(dropRoomLeftByKeyboard),
                                               name: UIResponder.keyboardWillHideNotification, object: nil)
    }

    /// Keeps the end of the pages clear of a minimized keyboard, as the bar of page controls is.
    /// Only a change of frame tells of it every time, as in `DismissedKeyboardFix`.
    @objc private func keepRoomForMinimizedKeyboard(_ notification: Notification) {
        let wasMinimized = minimizedKeyboardRoom > 0
        // A keyboard of no size after a minimized one does not move it, and the room stays.
        if wasMinimized, UIWindow.tellsOfKeyboardWithNoSize(notification) { return }
        minimizedKeyboardRoom = window?.minimizedKeyboardRoom(from: notification) ?? 0
        // Minimizing a keyboard that is up in a window as wide as the screen is not told of as
        // shown again, so the field typed in is brought out from behind the raised bar here too
        // (seen on iPadOS 26.2). Where it is told of, the field is already in view by then.
        if minimizedKeyboardRoom > 0, !wasMinimized { showFormFieldAboveBar(notification) }
    }

    /// Takes back the room for the keyboard that would stay below the last page without it.
    ///
    /// UIKit adds the keyboard's height to the insets of PDFKit's scroll view while a form field is
    /// typed in, and takes off what it added when the field stops being typed in as the keyboard
    /// goes. The keyboard's return key makes PDFKit hand the focus from the field to the pages
    /// before that, and then UIKit leaves the height in (seen on iOS 26.2): the end of the document
    /// stayed up with half the view empty. Nothing makes UIKit count the insets anew, so an inset
    /// of our own balances what it left. UIKit leaves more each time, so it is always measured.
    @objc private func dropRoomLeftByKeyboard() {
        takeBackRoomAddedForFormField()
        // With the field still typed in UIKit does it itself, but only after the keyboard is gone.
        guard let model, !model.isTypingInFormField,
              let scrollView = documentView?.superview as? UIScrollView else { return }
        let roomLeft = scrollView.adjustedContentInset.bottom - safeAreaInsets.bottom
        guard roomLeft > 1 else { return }
        // UIKit scrolls pages that are now past the end back to it, along with the keyboard.
        UIView.animate(withDuration: 0.25) { scrollView.contentInset.bottom -= roomLeft }
    }

    /// Takes the room added for a form field back out of the room below the last page.
    private func takeBackRoomAddedForFormField() {
        guard roomAddedForFormField != 0, let scrollView = documentView?.superview as? UIScrollView else { return }
        scrollView.contentInset.bottom -= roomAddedForFormField
        roomAddedForFormField = 0
    }

    /// Makes the room below the last page enough for the pages to scroll up by `distance`, adding
    /// to the room UIKit keeps for the keyboard what it lacks.
    private func makeRoomToScroll(by distance: CGFloat) {
        guard let scrollView = documentView?.superview as? UIScrollView else { return }
        // The farthest the pages can go, without the room added before.
        let farthest = scrollView.contentSize.height + scrollView.adjustedContentInset.bottom
            - roomAddedForFormField - scrollView.bounds.height
        let lacking = max(0, scrollView.contentOffset.y + distance - farthest)
        scrollView.contentInset.bottom += lacking - roomAddedForFormField
        roomAddedForFormField = lacking
    }

    /// Scrolls the form field being typed into out from behind the bar of page controls.
    ///
    /// UIKit scrolls a text view clear of the keyboard, but only when the keyboard itself covers
    /// it. The bar rises with the keyboard, and a field that only the bar covers was left behind
    /// it (seen on iOS 26.2). The keyboard also reports that it did show each time the person
    /// goes on to another field, and by then UIKit has done its own scrolling.
    ///
    /// The room is worked out from the keyboard's frame. The scroll view's insets add the Find
    /// field, which is behind the keyboard, on top of the keyboard's height: on an iPhone on its
    /// side that leaves less than a field, and the field ends up behind the top bar instead.
    @objc private func showFormFieldAboveBar(_ notification: Notification) {
        // The keyboard may be up for the Find field or the page number instead.
        guard let model, model.isTypingInFormField, let field = firstResponderInside, let window,
              let keyboardOnScreen = notification.userInfo?[UIResponder.keyboardFrameEndUserInfoKey] as? CGRect
        else { return }
        // The room for a minimized keyboard, told of just before, has to reach the scroll view
        // first, or the last pages cannot scroll up past the bar.
        layoutIfNeeded()
        let keyboard = convert(keyboardOnScreen, from: window.screen.coordinateSpace)
        // A keyboard that floats over the pages does not raise the bar.
        guard keyboard.maxY >= bounds.maxY else { return }
        // A minimized keyboard is not where its frame says, and the bar stands on its real top.
        let keyboardTop = window.minimizedKeyboardTop(from: notification)
            .map { convert(CGPoint(x: 0, y: $0), from: window).y } ?? keyboard.minY
        let clearTop = safeAreaInsets.top
        // The bar keeps 8 points from the keyboard, and the field as much from the bar.
        let clearBottom = min(keyboardTop, bounds.maxY - super.safeAreaInsets.bottom) - touchControlBarHeight - 8

        var place = field.convert(field.bounds, to: self)
        // A field taller than the room cannot be shown whole, so the line typed in is.
        if place.height > clearBottom - clearTop, let input = field as? UITextInput,
           let caret = input.selectedTextRange?.end {
            place = field.convert(input.caretRect(for: caret), to: self)
        }
        // A field in clear view stays where it is; another moves only as far as it has to.
        let wantedTop = max(min(place.minY, clearBottom - place.height), clearTop)
        guard abs(wantedTop - place.minY) > 1,
              let page = page(for: CGPoint(x: place.midX, y: place.midY), nearest: true) else { return }
        makeRoomToScroll(by: place.minY - wantedTop)
        model.scroll(self, toPutTopOf: convert(place, to: page), on: page, at: wantedTop, animated: true)
    }

    /// Centers a page shown whole again for the new safe area, and puts pages that scroll back at
    /// the place kept when the device was turned. PDFKit centers a page only when it lays
    /// the pages out at a zoom, so after the device is turned it would stay where the
    /// safe area of the moment, without the Find field, put it.
    override func safeAreaInsetsDidChange() {
        super.safeAreaInsetsDidChange()
        setNeedsLayout()
        // Wait for the layout under way, which may still bring another safe area.
        DispatchQueue.main.async { [weak self] in
            guard let self, let scrollView = documentView?.superview as? UIScrollView else { return }
            fitCommonWidthAgain()
            // Pages that scroll are not centered, and keep their place.
            if showsWholeContent(of: scrollView) {
                reapplyZoom()
            } else if staysAtEnd {
                scrollView.contentOffset.y = scrollView.offsetAtEnd
            } else {
                placeAgain()
            }
            staysAtEnd = false
        }
    }

    /// Makes PDFKit lay the pages out at their zoom again after a change of display.
    ///
    /// On iOS (seen on 26.2) PDFKit builds the new layout at actual size and leaves it there,
    /// while `scaleFactor` still gives the old zoom. The scrollable area is then too large, so a
    /// page without Continuous Scrolling sits too high, and Two Pages is not fitted to the width.
    /// Only a changed `scaleFactor` takes effect, so it is moved away and set again.
    func reapplyZoom() {
        // Read first: setting a zoom turns the fitting to the window off.
        let isFitted = autoScales
        let zoom = isFitted ? scaleFactorForSizeToFit : scaleFactor
        scaleFactor = zoom * 1.01
        scaleFactor = zoom
        autoScales = isFitted
    }

    /// Sets up PDFKit's scroll view: hardware-keyboard scrolling (Page Down, Page Up, Home,
    /// End) for the pages, and the safe area counted in even when there is nothing to scroll.
    ///
    /// PDFKit does not handle these keys itself: they reach the inner document view, pass to
    /// its next responder, PDFKit's scroll view, and UIKit's own keyboard scrolling of
    /// `UIScrollView` moves the pages. UIKit turns that on by default only on iPad, Mac and
    /// visionOS (`allowsKeyboardScrolling` defaults to false on iPhone, seen in iOS 26.2), so
    /// on iPhone the keys arrived and nothing moved. The scroll view is PDFKit's private
    /// subview; it is found as the document view's superview, which is how PDFKit 26.2 lays
    /// it out. If a later PDFKit lays it out differently, nothing is changed. This runs on
    /// every layout because PDFKit may build its scroll view again.
    override func layoutSubviews() {
        super.layoutSubviews()
        // PDFKit's document view gives NaN carets on some pages, which breaks text selection by
        // finger (check round A3); the fix is put on its class once it exists.
        if let documentView { CaretRectFix.install(on: documentView) }
        guard let scrollView = documentView?.superview as? UIScrollView else { return }
        // Only a scroll view that still has keyboard scrolling off needs the change.
        if !scrollView.allowsKeyboardScrolling {
            scrollView.allowsKeyboardScrolling = true
        }
        // By default a scroll view leaves its safe area out while its content fits, and PDFKit
        // then centers the page in the full height, partly behind the bars. Set only on a change,
        // as setting it can ask for another layout.
        if scrollView.contentInsetAdjustmentBehavior != .always {
            scrollView.contentInsetAdjustmentBehavior = .always
        }
    }
}

extension PDFKitView: UIViewRepresentable {
    func makeUIView(context: Context) -> PDFView { makePDFView() }
    /// Passes on the bar's height, which is known only once SwiftUI has laid the bar out.
    func updateUIView(_ uiView: PDFView, context: Context) {
        (uiView as? KeyboardlessPDFView)?.touchControlBarHeight = touchControlBarHeight
    }
}
#endif

extension PDFView {
    /// Has the pages drawn again although nothing of them changed. PDFKit keeps what it has drawn until the box
    /// shown changes, whatever it is told of the pages; a zoom changed and put back may bring back the old drawing
    /// (seen on macOS 26).
    func drawPagesAgain() {
        let box = displayBox
        displayBox = box == .mediaBox ? .trimBox : .mediaBox
        displayBox = box
    }
}
