import PDFKit

// Hide Margins: the pages are shown without the blank
// margins around them, so what is on them is larger. Only the view changes. The file, printing and
// exports keep the pages as they are, and the document does not count as edited.
//
// PDFKit lays pages out, draws them and converts places on them by the box its view is told to
// display. So the view is told to display the art box, and each page answers with the area to show
// when asked for that box. Everything else (find, selection, annotations, forms) follows by itself.
//
// In this file: where the content of a page is (`PageContent`), which area of each page to show
// (`HiddenMargins`), the page and document that answer the view without telling the file
// (`MarginHidingPage`, `MarginHidingDocument`), and the model's part.

/// Finds what is on a page by drawing it small and looking for anything that is not bare paper.
/// Text alone would miss pictures, rules and scanned pages.
enum PageContent {
    /// The longer side of the small drawing, in pixels: enough for thin pale letters to leave a
    /// trace, as a page number in light gray.
    private static let longSide: CGFloat = 600
    /// How far a color channel (0 to 255) may be off the paper's color and still be paper, for
    /// the noise of a compressed picture.
    private static let paperTolerance = 10

    /// The area of `box` that holds everything drawn on the page, in the page's own space, or nil
    /// for a blank page. The paper's color is the one most of the edge has, so a page on a colored
    /// ground works like a white one. When the page cannot be drawn, all of it counts as content.
    static func area(of drawing: CGPDFPage?, in box: CGRect) -> CGRect? {
        let scale = longSide / max(box.width, box.height)
        guard let drawing, scale.isFinite,
              let context = CGContext.paper(width: max(Int((box.width * scale).rounded()), 1),
                                            height: max(Int((box.height * scale).rounded()), 1)) else { return box }
        context.scaleBy(x: scale, y: scale)
        context.translateBy(x: -box.minX, y: -box.minY)
        context.drawPDFPage(drawing)
        guard let pixels = context.data?.assumingMemoryBound(to: UInt8.self) else { return box }

        let width = context.width, height = context.height, bytesPerRow = context.bytesPerRow
        let paper = paperColor(pixels, width: width, height: height, bytesPerRow: bytesPerRow)
        func isContent(_ x: Int, _ y: Int) -> Bool {
            let pixel = pixels + y * bytesPerRow + x * 4
            return abs(Int(pixel[0]) - paper.0) > paperTolerance || abs(Int(pixel[1]) - paper.1) > paperTolerance
                || abs(Int(pixel[2]) - paper.2) > paperTolerance
        }
        // From each edge inward until something is met, so only the margins are read.
        guard let top = (0..<height).first(where: { y in (0..<width).contains { isContent($0, y) } }),
              let bottom = (top..<height).last(where: { y in (0..<width).contains { isContent($0, y) } }),
              let left = (0..<width).first(where: { x in (top...bottom).contains { isContent(x, $0) } }),
              let right = (left..<width).last(where: { x in (top...bottom).contains { isContent(x, $0) } })
        else { return nil }
        // The bitmap's rows go down while the page's space goes up. A pixel more on each side
        // takes in what was too faint at the very edge.
        let inPixels = CGRect(x: left - 1, y: height - bottom - 2, width: right - left + 3, height: bottom - top + 3)
        return inPixels.applying(CGAffineTransform(scaleX: 1 / scale, y: 1 / scale))
            .offsetBy(dx: box.minX, dy: box.minY)
            .intersection(box)
    }

    /// The color in the middle of those along the four edges, channel by channel.
    private static func paperColor(_ pixels: UnsafePointer<UInt8>, width: Int, height: Int,
                                   bytesPerRow: Int) -> (Int, Int, Int) {
        var edge: [Int] = []
        for x in 0..<width { edge += [x * 4, (height - 1) * bytesPerRow + x * 4] }
        for y in 0..<height { edge += [y * bytesPerRow, y * bytesPerRow + (width - 1) * 4] }
        func middle(_ channel: Int) -> Int { Int(edge.map { pixels[$0 + channel] }.sorted()[edge.count / 2]) }
        return (middle(0), middle(1), middle(2))
    }
}

/// Decides how much of each page to show: pages of one size all lose the same margins, so the text
/// stays in place and as large from page to page. A page with something beyond them, as a cover
/// printed to its edges, is shown as far as that reaches. Nothing on a page is ever hidden.
struct HiddenMargins {
    /// A page as it is shown (turned, its origin at the bottom left): its size and where its content is.
    struct Page {
        let size: CGSize
        /// Nil for a blank page.
        let content: CGRect?
    }

    /// The area to show of each page, in the order given.
    let areas: [CGRect]
    /// The widest area the pages share, which Zoom to Fit fits to the window.
    let commonWidth: CGFloat
    /// Whether some page is shown wider than that.
    var hasWiderPage: Bool { areas.contains { $0.width > commonWidth + 0.5 } }

    /// Paper left around the content, in points, so that letters do not touch the edge.
    private static let gap: CGFloat = 6

    init(pages: [Page]) {
        // Pages of the same size, give or take a point, belong together.
        let groups = Dictionary(grouping: pages) { [Int($0.size.width.rounded()), Int($0.size.height.rounded())] }
            .mapValues(Self.commonArea)
        areas = pages.map { page in
            let whole = CGRect(origin: .zero, size: page.size)
            let common = groups[[Int(page.size.width.rounded()), Int(page.size.height.rounded())]] ?? whole
            guard let content = page.content else { return common.intersection(whole) }
            return common.union(content.insetBy(dx: -Self.gap, dy: -Self.gap)).intersection(whole)
        }
        commonWidth = groups.values.map(\.width).max() ?? 0
    }

    /// The area that holds the content of most of these pages, all of one size.
    private static func commonArea(of pages: [Page]) -> CGRect {
        let size = pages[0].size
        let contents = pages.compactMap(\.content)
        // Blank pages alone are shown whole.
        guard !contents.isEmpty else { return CGRect(origin: .zero, size: size) }
        func margin(_ margins: [CGFloat], of length: CGFloat) -> CGFloat {
            max(commonMargin(margins, of: length) - gap, 0)
        }
        let left = margin(contents.map(\.minX), of: size.width)
        let right = margin(contents.map { size.width - $0.maxX }, of: size.width)
        let bottom = margin(contents.map(\.minY), of: size.height)
        let top = margin(contents.map { size.height - $0.maxY }, of: size.height)
        return CGRect(x: left, y: bottom, width: size.width - left - right, height: size.height - bottom - top)
    }

    /// The margin on one side that most pages have. One page in ten, and one in any document of
    /// three pages or more, may have less, but only if leaving it out wins at least a fiftieth of
    /// the page: for less, no page has to be wider than the others.
    private static func commonMargin(_ margins: [CGFloat], of length: CGFloat) -> CGFloat {
        let sorted = margins.sorted()
        let leftOut = sorted.count < 3 ? 0 : max(sorted.count / 10, 1)
        return sorted[leftOut] - sorted[0] >= length / 50 ? sorted[leftOut] : sorted[0]
    }
}

/// A page that tells the page view which area of it to show, as its art box.
///
/// PDFKit writes what a page answers for a box into the file, and into a copy of the page. So while
/// a document is written or a page copied, the thread doing it gets the page's own boxes; it is the
/// only one that asks for that (seen on macOS 26 and iOS 26.2).
///
/// Pages come from many places (the file, other files, new and redrawn pages), so a page is given
/// this class when margins are first hidden instead of where it is made. The class adds no stored
/// property, which is what makes that possible.
final class MarginHidingPage: PDFPage {
    override func bounds(for box: PDFDisplayBox) -> CGRect {
        guard box == .artBox, !TrueBoxes.areAsked, let shownArea = areaWithoutMargins else { return super.bounds(for: box) }
        return shownArea
    }

    override func copy(with zone: NSZone? = nil) -> Any {
        TrueBoxes.asked { super.copy(with: zone) }
    }
}

/// The document of such pages, which writes them with their own boxes, whoever has it written.
final class MarginHidingDocument: PDFDocument {
    override func dataRepresentation() -> Data? {
        TrueBoxes.asked { super.dataRepresentation() }
    }
    override func dataRepresentation(options: [AnyHashable: Any] = [:]) -> Data? {
        TrueBoxes.asked { super.dataRepresentation(options: options) }
    }
    override func write(to url: URL) -> Bool {
        TrueBoxes.asked { super.write(to: url) }
    }
    override func write(to url: URL, withOptions options: [PDFDocumentWriteOption: Any]? = nil) -> Bool {
        TrueBoxes.asked { super.write(to: url, withOptions: options) }
    }
}

/// Whether the current thread is to get the pages' own boxes; see MarginHidingPage.
private enum TrueBoxes {
    private static let key = "KaruwazaPDF.TrueBoxes"

    static var areAsked: Bool { Thread.current.threadDictionary[key] != nil }

    static func asked<Result>(_ body: () -> Result) -> Result {
        // Writing a document may copy pages, so only the outermost call ends it.
        guard !areAsked else { return body() }
        Thread.current.threadDictionary[key] = true
        defer { Thread.current.threadDictionary.removeObject(forKey: key) }
        return body()
    }
}

extension PDFPage {
    nonisolated(unsafe) private static var areaKey: UInt8 = 0
    nonisolated(unsafe) private static var drawnAreaKey: UInt8 = 0

    /// The area shown while the margins are hidden, in the page's own space; nil otherwise.
    fileprivate(set) var areaWithoutMargins: CGRect? {
        get { (objc_getAssociatedObject(self, &Self.areaKey) as? NSValue)?.rect }
        set { objc_setAssociatedObject(self, &Self.areaKey, newValue.map(NSValue.init(area:)), .OBJC_ASSOCIATION_RETAIN) }
    }

    /// The part of the page the person sees: its crop box, or less while the margins are hidden.
    /// What is placed or moved on the page stays inside it.
    var shownArea: CGRect { areaWithoutMargins ?? bounds(for: .cropBox) }

    /// Where something is drawn on the page, once it has been measured; empty for a blank page.
    /// What a page draws never changes (an edit puts a new page in its place), so once is enough.
    fileprivate var drawnArea: CGRect? {
        get { (objc_getAssociatedObject(self, &Self.drawnAreaKey) as? NSValue)?.rect }
        set { objc_setAssociatedObject(self, &Self.drawnAreaKey, newValue.map(NSValue.init(area:)), .OBJC_ASSOCIATION_RETAIN) }
    }

    /// The area of the page's annotations that are to be seen, form fields included. A link shows
    /// nothing by itself, and a note's pop-up lies outside the page's content by design.
    fileprivate var annotationArea: CGRect {
        annotations.filter { $0.shouldDisplay && $0.type != "Link" && $0.type != "Popup" }
            .reduce(CGRect.null) { $0.union($1.bounds) }
            .intersection(bounds(for: .cropBox))
    }

    /// The page as HiddenMargins takes it; it must have been measured.
    fileprivate var measured: HiddenMargins.Page {
        let drawn = drawnArea.flatMap { $0.isEmpty ? nil : $0 } ?? .null
        let content = drawn.union(annotationArea)
        let toShown = PageRedraw.shownSpace(of: bounds(for: .cropBox), turnedBy: rotation).inverted()
        return .init(size: PageRedraw.shownSize(of: self), content: content.isNull ? nil : content.applying(toShown))
    }
}

private extension NSValue {
    #if os(macOS)
    convenience init(area: CGRect) { self.init(rect: area) }
    var rect: CGRect { rectValue }
    #else
    convenience init(area: CGRect) { self.init(cgRect: area) }
    var rect: CGRect { cgRectValue }
    #endif
}

// MARK: - The model's part

extension ViewerModel {
    /// Hides the margins or shows them again, as `hidesMargins` now says.
    func applyHidesMargins() {
        measuringMargins?.cancel()
        measuringMargins = nil
        if hidesMargins {
            measureMarginsThenHide()
        } else {
            layOutPagesKeepingPlace { view in
                commonWidthToFit = nil
                view.displayBox = .cropBox
                for page in pages { page.areaWithoutMargins = nil }
            }
        }
    }

    /// Goes on hiding margins after the pages changed. A few new pages are measured at once; many
    /// (inserted, or read by Recognize Text) are shown whole until they have been measured.
    /// The caller lays the pages out.
    func hideMarginsOfChangedPages() {
        guard hidesMargins, pdfView?.displayBox == .artBox else { return }
        let newPages = pages.filter { $0.drawnArea == nil }
        guard newPages.count <= 3 else {
            for page in newPages where answersForMargins(page) { page.areaWithoutMargins = page.bounds(for: .cropBox) }
            measuringMargins?.cancel()
            return measureMarginsThenHide()
        }
        for page in newPages {
            let box = page.bounds(for: .cropBox)
            page.drawnArea = PageContent.area(of: page.pageRef, in: box) ?? .zero
        }
        chooseAreasWithoutMargins()
    }

    /// Shows more of a page when an annotation now lies in its hidden margins, as one that Undo
    /// brings back. Pages do not get smaller while annotations are edited, so nothing jumps.
    func showAnnotationsInHiddenMargins(of changedPages: [PDFPage]) {
        let grown = changedPages.compactMap { page -> (PDFPage, CGRect)? in
            guard let area = page.areaWithoutMargins else { return nil }
            let needed = area.union(page.annotationArea)
            return needed == area ? nil : (page, needed)
        }
        guard !grown.isEmpty else { return }
        layOutPagesKeepingPlace { _ in
            for (page, area) in grown { page.areaWithoutMargins = area }
        }
    }

    private var pages: [PDFPage] { (0..<document.pageCount).compactMap { document.page(at: $0) } }

    /// Measures the pages not measured yet, apart from the main thread, then hides the margins of
    /// all at once, so the pages move only one time.
    private func measureMarginsThenHide() {
        measuringMargins = Task { [weak self] in
            // Again if pages came in meanwhile.
            while let toMeasure = self?.pages.filter({ $0.drawnArea == nil }), !toMeasure.isEmpty {
                let drawings = toMeasure.map { Drawing(page: $0.pageRef, box: $0.bounds(for: .cropBox)) }
                let measuring = Task.detached(priority: .userInitiated) {
                    var areas: [CGRect] = []
                    for drawing in drawings where !Task.isCancelled {
                        areas.append(autoreleasepool { PageContent.area(of: drawing.page, in: drawing.box) ?? .zero })
                    }
                    return areas
                }
                let areas = await withTaskCancellationHandler { await measuring.value } onCancel: { measuring.cancel() }
                guard !Task.isCancelled else { return }
                for (page, area) in zip(toMeasure, areas) { page.drawnArea = area }
            }
            guard let self, !Task.isCancelled, hidesMargins else { return }
            measuringMargins = nil
            layOutPagesKeepingPlace { view in
                guard chooseAreasWithoutMargins() else { return }
                view.displayBox = .artBox
            }
        }
    }

    /// A page's drawing handed to another thread. CGPDFPage is not marked Sendable, but it never
    /// changes, and PDFKit's own threads draw from it too.
    private struct Drawing: @unchecked Sendable {
        let page: CGPDFPage?
        let box: CGRect
    }

    /// Gives every page the area to show. False when the pages cannot be made to answer with it.
    @discardableResult
    private func chooseAreasWithoutMargins() -> Bool {
        let pages = pages
        guard !pages.isEmpty, writesPagesOwnBoxes(), pages.allSatisfy(answersForMargins) else { return false }
        let hidden = HiddenMargins(pages: pages.map(\.measured))
        for (page, area) in zip(pages, hidden.areas) {
            page.areaWithoutMargins = area.applying(PageRedraw.shownSpace(of: page))
        }
        commonWidthToFit = hidden.hasWiderPage ? hidden.commonWidth : nil
        return true
    }

    /// Makes a page answer the view with the area to show. Only PDFKit's own class is changed: of
    /// any other it is not known what the change would do.
    private func answersForMargins(_ page: PDFPage) -> Bool {
        if object_getClass(page) === PDFPage.self { object_setClass(page, MarginHidingPage.self) }
        return page is MarginHidingPage
    }

    /// Makes the document write its pages with their own boxes.
    private func writesPagesOwnBoxes() -> Bool {
        if object_getClass(document) === PDFDocument.self { object_setClass(document, MarginHidingDocument.self) }
        return document is MarginHidingDocument
    }

    /// Changes which part of the pages is shown, lays them out again and goes back to the place
    /// that was read: what was at the top of the view, or the top of the page when that was there.
    private func layOutPagesKeepingPlace(_ change: (PDFView) -> Void) {
        guard let view = pdfView else { return }
        let currentPage = document.page(at: currentPageIndex)
        let top = spotAtTop(of: view)
        let topPage = top.flatMap { document.page(at: $0.pageIndex) }
        // In the space of the page as shown, where the top is up also on a turned page.
        let wasAtPageTop = topPage.flatMap { page in
            top.map { spot in
                let box = page.bounds(for: view.displayBox)
                let shown = spot.point.applying(PageRedraw.shownSpace(of: box, turnedBy: page.rotation).inverted())
                return shown.y >= PageRedraw.shownSize(of: box.size, turnedBy: page.rotation).height - 2
            }
        } ?? true
        let isFitted = view.isFittedToWidth
        change(view)
        view.layoutDocumentView()
        // As in applyPageDisplay, PDFKit finishes the layout after this call.
        DispatchQueue.main.async { [weak self, weak view] in
            guard let self, let view else { return }
            #if os(iOS)
            (view as? KeyboardlessPDFView)?.reapplyZoom()
            #endif
            if isFitted { zoomToFit() }
            #if os(iOS)
            view.layoutIfNeeded()
            #endif
            guard let currentPage, currentPage.document === document else { return }
            navigate(to: currentPage) { view in
                // Without Continuous Scrolling only the current page is there to go to.
                view.go(to: currentPage)
                guard let topPage, let top, topPage.document === self.document else { return }
                let box = topPage.bounds(for: view.displayBox)
                let toPage = PageRedraw.shownSpace(of: box, turnedBy: topPage.rotation)
                let size = PageRedraw.shownSize(of: box.size, turnedBy: topPage.rotation)
                var place = top.point.applying(toPage.inverted())
                place.x = min(max(place.x, 0), size.width)
                place.y = wasAtPageTop ? size.height : min(max(place.y, 0), size.height)
                self.scroll(view, toPutAtTop: place.applying(toPage), on: topPage)
            }
            (view as? LinkCheckingPDFView)?.centerPagesInCommonWidth()
        }
    }
}

// MARK: - Fitting the width the pages share

extension PDFView {
    /// Whether the pages' width follows the window: by PDFKit, or by the app in Hide Margins.
    var isFittedToWidth: Bool { autoScales || (self as? LinkCheckingPDFView)?.isFittedToCommonWidth ?? false }
}

extension LinkCheckingPDFView {
    /// Whether the zoom is still the one that fits the common width; any other zoom ends it.
    var isFittedToCommonWidth: Bool { commonWidthZoom.map { abs($0 - scaleFactor) < 0.0001 } ?? false }

    /// Fits the pages to the window: to the width the pages share while the margins are hidden and
    /// some page is wider, else as PDFKit does it. With Continuous Scrolling PDFKit fits the widest
    /// page of the document, so that a single cover printed to its edges would keep every other
    /// page as small as with its margins.
    func fitToWidth() {
        guard let model, model.isContinuousScrolling, let commonWidth = model.commonWidthToFit else {
            commonWidthZoom = nil
            autoScales = true
            return
        }
        let pagesPerRow: CGFloat = model.pageLayout == .twoPages ? 2 : 1
        let rowWidth = pagesPerRow * (commonWidth + pageBreakMargins.left + pageBreakMargins.right)
        #if os(macOS)
        let clearWidth = documentView?.enclosingScrollView?.contentSize.width ?? bounds.width
        #else
        let clearWidth = bounds.width - safeAreaInsets.left - safeAreaInsets.right
        #endif
        guard clearWidth > 0 else { return }
        autoScales = false
        scaleFactor = clearWidth / rowWidth
        // Read back, as PDFKit keeps the zoom within its limits.
        commonWidthZoom = scaleFactor
    }

    /// Fits the common width to the view's new size, if it was fitted before.
    func fitCommonWidthAgain() {
        if isFittedToCommonWidth { fitToWidth() }
    }

    /// Scrolls sideways so the pages stand in the middle, where the shared width is in view and a
    /// wider page reaches past both sides alike.
    func centerPagesInCommonWidth() {
        guard isFittedToCommonWidth else { return }
        #if os(macOS)
        guard let documentView, let scrollView = documentView.enclosingScrollView else { return }
        let clipView = scrollView.contentView
        clipView.scroll(to: CGPoint(x: documentView.frame.midX - clipView.bounds.width / 2, y: clipView.bounds.minY))
        scrollView.reflectScrolledClipView(clipView)
        #else
        guard let scrollView = documentView?.superview as? UIScrollView else { return }
        scrollView.contentOffset.x = (scrollView.contentSize.width - scrollView.bounds.width) / 2
        #endif
    }
}
