import PDFKit
import SwiftUI

/// The bookmark mark at the top right corner of a page or its thumbnail: blue when the page has a
/// bookmark of its own, and nothing to see when it has none, as in Kindle. A click or tap in the
/// corner adds or deletes the bookmark either way. The mark is only drawn on screen; what is saved is the PDF's bookmark.
/// It works in every mode. Where the file's permissions forbid changing the document the mark is
/// only shown, and a click goes on to the page under it.
struct PageBookmarkMark: View {
    let model: ViewerModel
    let pageIndex: Int
    /// The height of the symbol, smaller on a thumbnail than on the page.
    let symbolSize: CGFloat

    /// The area that takes the click. A finger needs 44 points; a pointer is precise.
    static let clickArea: CGFloat = {
        #if os(iOS)
        44
        #else
        28
        #endif
    }()

    var body: some View {
        let isBookmarked = model.isBookmarked(pageAt: pageIndex)
        Button {
            model.toggleBookmark(forPageAt: pageIndex)
        } label: {
            Image(systemName: "bookmark.fill")
                .font(.system(size: symbolSize))
                .foregroundStyle(Color.blue)
                // Hidden rather than left out, so the corner keeps its place and takes the click.
                .opacity(isBookmarked ? 1 : 0)
                .padding(.trailing, 4)
                // In the corner itself, like a ribbon hanging from the page's top edge.
                .frame(width: Self.clickArea, height: Self.clickArea, alignment: .topTrailing)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .allowsHitTesting(model.canChangePageBookmarks)
        .help(Self.actionTitle(isBookmarked: isBookmarked))
        // Where it takes no clicks VoiceOver reads a mark, not a button, and nothing without one.
        .accessibilityLabel(model.canChangePageBookmarks ? Text(Self.actionTitle(isBookmarked: isBookmarked)) : Text("Bookmarked"))
        .accessibilityRemoveTraits(model.canChangePageBookmarks ? [] : .isButton)
        .accessibilityHidden(!model.canChangePageBookmarks && !isBookmarked)
        .accessibilityValue(Text("\(pageIndex + 1) of \(model.pageCount)"))
    }

    /// What a click does, by the names the Page menu uses.
    static func actionTitle(isBookmarked: Bool) -> LocalizedStringKey {
        isBookmarked ? "Delete Bookmark" : "Add Bookmark"
    }
}

/// Lies over the page view with a bookmark mark at the top right corner of every page in view.
/// Everywhere else clicks, selections and scrolling go on to the pages underneath.
struct PageBookmarkMarks: View {
    let model: ViewerModel

    var body: some View {
        // Scrolling, zooming and page edits move the pages under the view; read their places again.
        let _ = model.revision
        let _ = model.scrollPosition
        let pagesArea = model.areaBesideScrollBars ?? .zero
        GeometryReader { geometry in
            ForEach(Array(model.pageIndicesInView), id: \.self) { index in
                if let area = clickArea(onPageAt: index, besideBarsIn: pagesArea, viewWidth: geometry.size.width) {
                    PageBookmarkMark(model: model, pageIndex: index, symbolSize: 22)
                        // A mark partly scrolled out must not take clicks meant for the bar beside
                        // the pages; the layout rounds, so a point or two over still counts as in.
                        .allowsHitTesting(pagesArea.insetBy(dx: -2, dy: -2).contains(area))
                        .position(x: area.midX, y: area.midY)
                }
            }
        }
        // SwiftUI draws past a view's edges; keep marks scrolled out of sight off the bars, the
        // scroll bars included.
        .clipShape(Path(pagesArea))
    }

    /// The mark's area in view coordinates, in the page's top right corner as it is shown, which
    /// for a turned page is another corner of its own space. Where that corner lies under the
    /// scroll bar, as on a page a little wider than the view, the mark hangs beside the bar. It
    /// moves in by the bar's width at most: a corner scrolled further out takes its mark along.
    private func clickArea(onPageAt index: Int, besideBarsIn pagesArea: CGRect, viewWidth: CGFloat) -> CGRect? {
        guard let page = model.document.page(at: index),
              let frame = model.viewRect(of: page.shownArea, on: page) else { return nil }
        let side = PageBookmarkMark.clickArea
        let barWidth = max(0, viewWidth - pagesArea.maxX)
        let widthUnderBar = min(max(0, frame.maxX - pagesArea.maxX), barWidth)
        return CGRect(x: frame.maxX - widthUnderBar - side, y: frame.minY, width: side, height: side)
    }
}

extension ViewerModel {
    /// The part of the page view that shows pages, in the view's coordinates (top-left origin):
    /// all of it but the scroll bars that take up room of their own. Bars that only appear over
    /// the pages while scrolling take none. Nil while there is no page view.
    fileprivate var areaBesideScrollBars: CGRect? {
        guard let view = pdfView else { return nil }
        #if os(macOS)
        guard let clipView = view.documentView?.enclosingScrollView?.contentView else { return view.bounds }
        let area = view.convert(clipView.bounds, from: clipView).intersection(view.bounds)
        return view.isFlipped ? area : CGRect(x: area.minX, y: view.bounds.height - area.maxY,
                                              width: area.width, height: area.height)
        #else
        return CGRect(origin: .zero, size: view.bounds.size)
        #endif
    }
}
