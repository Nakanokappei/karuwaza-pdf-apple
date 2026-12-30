import PDFKit
import SwiftUI

/// How the pages are laid out across the view: one at a time, or two side by side.
enum PageLayout: String, CaseIterable, Identifiable {
    case singlePage = "Single Page"
    case twoPages = "Two Pages"

    var id: Self { self }
    var title: LocalizedStringKey { LocalizedStringKey(rawValue) }
    var systemImage: String {
        switch self {
        case .singlePage: "rectangle.portrait"
        case .twoPages: "book"
        }
    }
}

extension ViewerModel {
    /// PDFKit's display mode for the chosen layout and scrolling.
    var displayMode: PDFDisplayMode {
        switch (pageLayout, isContinuousScrolling) {
        case (.singlePage, true): .singlePageContinuous
        case (.singlePage, false): .singlePage
        case (.twoPages, true): .twoUpContinuous
        case (.twoPages, false): .twoUp
        }
    }

    /// Lays the pages out as chosen and goes back to the page that was shown: PDFKit keeps the
    /// scroll offset instead, which lands on another page once the rows change height.
    func applyPageDisplay() {
        guard let view = pdfView else { return }
        let isFitted = view.isFittedToWidth
        var shownPage = document.page(at: currentPageIndex)
        // In a spread PDFKit may call the neighbouring page current, so switching back and
        // forth would drift a page each time. While the page the last change went to is still
        // on screen, the reader is still there.
        if let anchor = pageDisplayAnchor, view.visiblePages.contains(anchor) { shownPage = anchor }
        view.displayMode = displayMode
        // The cover stands alone only in a spread; with one page per row it means nothing.
        view.displaysAsBook = pageLayout == .twoPages && showsCoverPageAlone
        levelLastSpread(in: view)
        guard let shownPage else { return }
        pageDisplayAnchor = shownPage
        // PDFKit finishes the new layout after this call and puts the old scroll offset back,
        // so go to the page once it has, with the top of the page at the top of the view.
        DispatchQueue.main.async { [weak self, weak view] in
            guard let self, let view else { return }
            #if os(iOS)
            (view as? KeyboardlessPDFView)?.reapplyZoom()
            #endif
            // The width the pages share is fitted by the app, for as many pages as a row now has.
            if isFitted, hidesMargins { zoomToFit() }
            let top = CGPoint(x: 0, y: shownPage.bounds(for: view.displayBox).maxY)
            navigate(to: shownPage) { $0.go(to: PDFDestination(page: shownPage, at: top)) }
            #if os(iOS)
            // Settle the new layout first, so the scrollable area is already the new one.
            view.layoutIfNeeded()
            self.scroll(view, toPutTopOf: shownPage.bounds(for: view.displayBox), on: shownPage, at: view.safeAreaInsets.top)
            #endif
            (view as? LinkCheckingPDFView)?.centerPagesInCommonWidth()
        }
    }

    /// Keeps the two pages of the last spread level.
    ///
    /// When spreads scroll continuously and the last one holds two pages, PDFKit (seen on iOS
    /// 26.2 and on macOS) puts its left page lower by the margin above a page. So that margin is
    /// moved below the pages there, which leaves the spreads as far apart as before. Every other
    /// display gets PDFKit's own even split back, as a page shown whole is centered with it.
    private func levelLastSpread(in view: PDFView) {
        var margins = view.pageBreakMargins
        let total = margins.top + margins.bottom
        margins.top = displayMode == .twoUpContinuous ? 0 : total / 2
        margins.bottom = total - margins.top
        view.pageBreakMargins = margins
    }

    /// Shows the pages at their printed size: one PDF point per screen point.
    func zoomToActualSize() { setZoom(percent: 100) }

    /// The zoom the status bar offers, in percent, as Word's: from a tenth to five times the
    /// printed size.
    nonisolated static let zoomPercentRange: ClosedRange<Double> = 10...500

    /// Shows the pages at this percent of their printed size (the status bar's slider and typed
    /// zoom, and Actual Size). The page width no longer follows the window until Zoom to Fit.
    func setZoom(percent: Double) {
        guard let view = pdfView else { return }
        let percent = min(max(percent, Self.zoomPercentRange.lowerBound), Self.zoomPercentRange.upperBound)
        let zoom = {
            view.autoScales = false
            view.scaleFactor = percent / 100
        }
        #if os(iOS)
        // The place on the page that was shown stays in view, as with a pinch.
        if let view = view as? KeyboardlessPDFView { return view.keepingPlace(whileZooming: zoom) }
        #endif
        zoom()
    }

    /// A page view's scale as a whole percent, as the status bar shows it.
    static func percent(ofScale scale: CGFloat) -> Int {
        Int((scale * 100).rounded())
    }
}

/// Where the status bar's zoom slider stands for a zoom, as Word's slider: 100% in the middle,
/// the left half from 10% up to 100%, the right half from 100% up to 500%. So the sizes read
/// most, around the printed size, get as much of the slider as the large ones.
enum ZoomSliderScale {
    /// The zoom in percent at a place on the slider, from 0 (left end) to 1 (right end).
    static func percent(at position: Double) -> Double {
        let range = ViewerModel.zoomPercentRange
        let position = min(max(position, 0), 1)
        if position <= 0.5 {
            return range.lowerBound + (100 - range.lowerBound) * position * 2
        }
        return 100 + (range.upperBound - 100) * (position - 0.5) * 2
    }

    /// The place on the slider, from 0 to 1, of a zoom in percent; zooms past the ends sit at them.
    static func position(of percent: Double) -> Double {
        let range = ViewerModel.zoomPercentRange
        let percent = min(max(percent, range.lowerBound), range.upperBound)
        if percent <= 100 {
            return (percent - range.lowerBound) / (100 - range.lowerBound) / 2
        }
        return 0.5 + (percent - 100) / (range.upperBound - 100) / 2
    }
}

/// The layout choices, scrolling, cover, margin and ruler options; shared by the View menu, the status bar
/// and the iPhone's page menu.
struct PageDisplayOptions: View {
    @Bindable var model: ViewerModel
    @AppStorage(ViewerModel.showsRulerKey) private var showsRuler = false

    var body: some View {
        // The page view is hidden in Organizing.
        Group { options }.disabled(model.showsPageGrid)
    }

    @ViewBuilder
    private var options: some View {
        Picker("Page Layout", selection: $model.pageLayout) {
            ForEach(PageLayout.allCases) { layout in
                Label(layout.title, systemImage: layout.systemImage).tag(layout)
            }
        }
        .pickerStyle(.inline)
        Toggle("Continuous Scrolling", isOn: $model.isContinuousScrolling)
        Toggle("Show Cover Page Alone", isOn: $model.showsCoverPageAlone)
            .disabled(model.pageLayout != .twoPages)
        Toggle("Hide Margins", isOn: $model.hidesMargins)
            .disabled(model.isLocked)
        Toggle("Show Ruler", isOn: $showsRuler)
    }
}
