import PDFKit
import SwiftUI
import UniformTypeIdentifiers

/// The thumbnails of the sidebar and of Organize & Combine Pages, in as many columns as its width has room for, as large as the slider
/// above them says. The current page is highlighted (Mac) and kept in view. Pages are picked with
/// the circle to the left of each (also by Command- and Shift-click on the Mac, and Select on
/// iOS) for the page actions to act on together; while any is picked, a toolbar for them shows.
/// Under the pointer a page shows tools of its own, and the gap between two pages a button to
/// insert pages there. The parts are in ThumbnailTools.swift.
///
/// A grid of its own rather than a `List`, which has one column only: clicks, the arrow keys and
/// dragging pages into another order, which a list brings along, are done here.
struct ThumbnailList: View {
    let model: ViewerModel
    let isColumnShown: Bool
    let onChoose: () -> Void
    /// Whether these are the pages of Organize & Combine Pages, which have more room than a sidebar.
    let isPageGrid: Bool
    /// Takes files dropped among the pages into the gap they were dropped at. Without it only pages
    /// are taken. A drop target around the thumbnails would not do: it would take the pages' own drops.
    let dropFiles: (([AddedFile], Int) -> Void)?
    /// The page width chosen with the slider, the same in every window and kept for the next time;
    /// the sidebar and Organize & Combine Pages each have their own.
    @AppStorage private var thumbnailWidth: Double
    /// The page under the pointer, whose own tools are shown.
    @State private var hoveredPageIndex: Int?
    /// Whether the pointer is on the toolbar for the picked pages, so not on the page beneath it.
    @State private var isToolbarHovered = false
    /// The gap the pages being dragged would land in.
    @State private var dropGap: Int?
    /// The size of all pages laid out, by which the gap under a drag is found.
    @State private var gridSize = CGSize.zero
    #if os(iOS)
    /// Whether Select is on, so a tap anywhere on a thumbnail picks the page.
    @State private var isSelecting = false
    #else
    /// Whether the thumbnails have the keyboard: the arrow keys and Delete then act on pages.
    @State private var hasKeys = false
    /// When the hidden column last came back or the window last left full screen: the list may
    /// still change its height for a moment after that. Nil while the column is hidden.
    @State private var settlingSince: Date?
    #endif

    init(model: ViewerModel, isColumnShown: Bool = true, isPageGrid: Bool = false,
         dropFiles: (([AddedFile], Int) -> Void)? = nil, onChoose: @escaping () -> Void = {}) {
        self.model = model
        self.isColumnShown = isColumnShown
        self.isPageGrid = isPageGrid
        self.dropFiles = dropFiles
        self.onChoose = onChoose
        _thumbnailWidth = isPageGrid
            ? AppStorage(wrappedValue: ThumbnailLayout.defaultPageGridWidth, "pageGridThumbnailWidth")
            : AppStorage(wrappedValue: ThumbnailLayout.defaultWidth, "thumbnailWidth")
    }

    var body: some View {
        VStack(spacing: 0) {
            sizeSlider
                // Across a whole window the slider would be far longer than it is useful.
                .frame(maxWidth: isPageGrid ? 260 : nil)
                .padding(.top, isPageGrid ? 10 : 0)
            #if os(iOS)
            selectionBar
            #endif
            GeometryReader { geometry in
                pageGrid(ThumbnailLayout(chosenWidth: thumbnailWidth,
                                         availableWidth: geometry.size.width - Self.scrollBarWidth,
                                         pageCount: model.pageCount,
                                         keepsPagesApart: isPageGrid),
                         // The free room below the pages takes drops too, after the last one.
                         minimumHeight: isPageGrid ? geometry.size.height - Self.topMargin : 0)
            }
            #if os(iOS)
            .background(Color(.systemGroupedBackground))
            #endif
        }
        // Picked pages that can no longer be seen would make the page actions act on a surprise.
        .onDisappear { model.selectedPageIndices = [] }
        #if os(macOS)
        // The arrow keys and Delete act on the pages at once, without a click first.
        .task { if isPageGrid { hasKeys = true } }
        #endif
    }

    /// Makes the thumbnails smaller and larger.
    private var sizeSlider: some View {
        Slider(value: $thumbnailWidth, in: ThumbnailLayout.widthRange) {
            Text("Thumbnail Size")
        } minimumValueLabel: {
            Image(systemName: "photo").font(.system(size: 9)).accessibilityHidden(true)
        } maximumValueLabel: {
            Image(systemName: "photo").font(.system(size: 15)).accessibilityHidden(true)
        }
        // The label is for VoiceOver; macOS would draw it beside the slider.
        .labelsHidden()
        #if os(macOS)
        .controlSize(.small)
        #endif
        .foregroundStyle(.secondary)
        .help(Text("Thumbnail Size"))
        .padding(.horizontal, 12)
        .padding(.bottom, 8)
    }

    /// The width a scroll bar that is always shown takes from the pages (a setting of the Mac).
    private static var scrollBarWidth: CGFloat {
        #if os(macOS)
        NSScroller.preferredScrollerStyle == .legacy ? NSScroller.scrollerWidth(for: .regular, scrollerStyle: .legacy) : 0
        #else
        0
        #endif
    }

    /// The room kept above the first page.
    private static var topMargin: CGFloat {
        #if os(macOS)
        14
        #else
        0
        #endif
    }

    private func pageGrid(_ layout: ThumbnailLayout, minimumHeight: CGFloat) -> some View {
        ScrollViewReader { proxy in
            ScrollView {
                LazyVGrid(columns: Array(repeating: GridItem(.fixed(layout.columnWidth), spacing: 0), count: layout.columnCount),
                          spacing: 0) {
                    ForEach(0..<model.pageCount, id: \.self) { index in
                        cell(index, layout)
                    }
                }
                .onGeometryChange(for: CGSize.self) { $0.size } action: { gridSize = $0 }
                // Room for the gap after the last page, which stands outside its column.
                .padding(.trailing, layout.hasSeveralColumns ? InsertionGap.thickness : 0)
                .frame(minHeight: minimumHeight, alignment: .top)
                .contentShape(.rect)
                .onDrop(of: [.draggedPages] + (dropFiles == nil ? [] : DroppedFiles.types),
                        delegate: PageDrop(model: model, layout: layout, gridSize: gridSize, dropFiles: dropFiles, gap: $dropGap))
                .frame(maxWidth: .infinity)
                #if os(macOS)
                // The keyboard: arrow keys move the page shown, and Delete deletes the picked
                // pages, as in other page sidebars. A click on a thumbnail brings it here.
                .background {
                    ThumbnailKeys(hasKeys: $hasKeys) { direction, isShifted in
                        movePageShown(direction, picking: isShifted, columnCount: layout.columnCount)
                    } delete: {
                        model.deletePages(at: model.pageIndicesForActions)
                    }
                }
                #endif
            }
            #if os(macOS)
            // The toolbar for the picked pages lies over the list, so ticking a circle does not
            // push the pages away from under the pointer. The room kept here, with the gap before
            // the first page, lets that page be scrolled clear of it.
            .safeAreaInset(edge: .top, spacing: 0) { Color.clear.frame(height: Self.topMargin) }
            .overlay(alignment: .top) {
                if !model.selectedPageIndices.isEmpty {
                    PickedPagesToolbar(model: model)
                        .padding(.horizontal, 8)
                        .onHover { isToolbarHovered = $0 }
                        // Deselect All takes the toolbar away from under the pointer.
                        .onDisappear { isToolbarHovered = false }
                        .transition(.move(edge: .top).combined(with: .opacity))
                }
            }
            .animation(.snappy(duration: 0.2), value: model.selectedPageIndices.isEmpty)
            #endif
            .onAppear { proxy.scrollTo(model.currentPageIndex, anchor: .center) }
            // Another size or number of columns puts other pages in view; the page shown goes
            // back to the middle.
            .onChange(of: layout) { proxy.scrollTo(model.currentPageIndex, anchor: .center) }
            #if os(macOS)
            // Leaving full screen while the column is hidden (Focus, or the Sidebar button) can put
            // the list back at the first page, so a column that comes back goes to the page shown.
            .onChange(of: isColumnShown) { _, isShown in
                settlingSince = isShown ? .now : nil
            }
            // With the column shown, the list keeps its top as the window gets lower, which cuts
            // the last pages off at the bottom.
            .onReceive(NotificationCenter.default.publisher(for: NSWindow.didExitFullScreenNotification)) { note in
                guard isColumnShown, let window = note.object as? NSWindow, window === model.pdfView?.window else { return }
                settlingSince = .now
            }
            // The window may still be shrinking out of full screen in both cases, and nothing tells
            // when the list has taken its last height (a change of size is told before it has), so
            // the list is put to the page shown again and again until the window has had time to
            // settle. Later the person may have scrolled the list elsewhere, and resizing leaves it.
            .task(id: settlingSince) {
                guard let settlingSince else { return }
                while !Task.isCancelled, settlingSince.timeIntervalSinceNow > -1.5 {
                    proxy.scrollTo(model.currentPageIndex, anchor: .center)
                    try? await Task.sleep(for: .milliseconds(50))
                }
            }
            #else
            // Turning the device resizes the list but keeps its scroll offset, which would leave
            // other pages in view; the page shown goes back to the middle.
            .onGeometryChange(for: CGSize.self) { $0.size } action: { _ in
                proxy.scrollTo(model.currentPageIndex, anchor: .center)
            }
            #endif
            .onChange(of: model.currentPageIndex) { _, index in
                // Follow the page view as the person scrolls the document. A page under the
                // pointer moves only as far as it takes to be seen whole: its tools were just
                // clicked, and a second click must not land on another page.
                withAnimation { proxy.scrollTo(index, anchor: index == pageUnderPointer.wrappedValue ? nil : .center) }
            }
        }
    }

    // MARK: - One page

    /// A page with the gap before it: above it in one column, to its left in several. The last
    /// page has the gap after it too.
    private func cell(_ index: Int, _ layout: ThumbnailLayout) -> some View {
        let isLast = index == model.pageCount - 1
        let isVertical = layout.hasSeveralColumns
        let arrangement = isVertical ? AnyLayout(HStackLayout(spacing: 0)) : AnyLayout(VStackLayout(spacing: 0))
        return arrangement {
            insertionGap(index, isVertical)
            thumbnail(index, layout)
            if isLast && !isVertical { insertionGap(index + 1, isVertical) }
        }
        .overlay(alignment: .trailing) {
            if isLast && isVertical {
                insertionGap(index + 1, isVertical).offset(x: InsertionGap.thickness)
            }
        }
    }

    private func insertionGap(_ gap: Int, _ isVertical: Bool) -> some View {
        InsertionGap(model: model, gap: gap, isVertical: isVertical, isDropTarget: dropGap == gap)
    }

    private func thumbnail(_ index: Int, _ layout: ThumbnailLayout) -> some View {
        let highlight = highlight(ofPageAt: index)
        return Thumbnail(model: model, pageIndex: index, layout: layout, isPicking: isPicking,
                         isOnAccentColor: highlight == .focused, hoveredPageIndex: pageUnderPointer)
            .padding(.vertical, 4)
            .frame(maxWidth: .infinity)
            .background {
                Group {
                    switch highlight {
                    case .none: EmptyView()
                    case .unfocused: RoundedRectangle(cornerRadius: 6).fill(Color.secondary.opacity(0.25))
                    case .focused: RoundedRectangle(cornerRadius: 6).fill(Color.accentColor)
                    }
                }
                // A single column is as wide as the sidebar, whose edges stay clear.
                .padding(.horizontal, layout.hasSeveralColumns ? 0 : 6)
            }
            .contentShape(Rectangle())
            .onTapGesture { click(index) }
            .accessibilityAction { click(index) }
            // The page shown is the selected one; while selecting, the picked ones are.
            .accessibilityAddTraits(isPicking ? [] : .isButton)
            .accessibilityAddTraits((isPicking ? model.selectedPageIndices.contains(index) : index == model.currentPageIndex) ? .isSelected : [])
            .modifier(PageDragSource(model: model, pageIndex: index))
            .contextMenu { PageActions(model: model, pageIndices: pagesForContextMenu(at: index)) }
    }

    private enum Highlight { case none, unfocused, focused }

    /// The Mac marks the page shown, in the accent color while the keyboard is here, where Delete
    /// would delete it. On iOS only the grid of Organize & Combine Pages marks it, as the page of
    /// its preview.
    private func highlight(ofPageAt index: Int) -> Highlight {
        #if os(macOS)
        index != model.currentPageIndex ? .none : hasKeys ? .focused : .unfocused
        #else
        isPageGrid && index == model.currentPageIndex ? .unfocused : .none
        #endif
    }

    /// The page whose own tools are shown: the one under the pointer, unless the toolbar for the
    /// picked pages lies between them.
    private var pageUnderPointer: Binding<Int?> {
        Binding(get: { isToolbarHovered ? nil : hoveredPageIndex }, set: { hoveredPageIndex = $0 })
    }

    /// Whether taps on the thumbnails pick pages now (Select on iOS).
    private var isPicking: Bool {
        #if os(iOS)
        isSelecting
        #else
        false
        #endif
    }

    /// A page's context menu acts on the picked pages when it is one of them, otherwise on that
    /// page alone, as in the Finder.
    private func pagesForContextMenu(at index: Int) -> [Int] {
        let picked = model.pageIndicesForActions
        return picked.contains(index) ? picked : [index]
    }

    // MARK: - Clicks and keys

    private func choose(_ index: Int) {
        model.goToPage(index: index)
        onChoose()
    }

    #if os(macOS)
    /// A click shows the page. Command- and Shift-click pick pages, and the view follows the page
    /// added; picked pages are marked by their circles, so looking at another page does not
    /// unpick them.
    private func click(_ index: Int) {
        hasKeys = true
        let modifiers = NSEvent.modifierFlags
        if modifiers.contains(.command) {
            if model.togglePick(ofPageAt: index) { choose(index) }
        } else if modifiers.contains(.shift) {
            model.pickPages(through: index)
            choose(index)
        } else {
            choose(index)
        }
    }

    /// Left and right go to the page before and after, up and down to the one above and below.
    /// With Shift the pages passed are picked.
    private func movePageShown(_ direction: MoveCommandDirection, picking: Bool, columnCount: Int) {
        let step = switch direction {
        case .left: -1
        case .right: 1
        case .up: -columnCount
        case .down: columnCount
        @unknown default: 0
        }
        let index = model.currentPageIndex + step
        guard step != 0, (0..<model.pageCount).contains(index) else { return }
        if picking { model.pickPages(through: index) }
        choose(index)
    }
    #else
    /// A tap shows the page, or picks it while Select is on.
    private func click(_ index: Int) {
        if isSelecting {
            model.selectedPageIndices.formSymmetricDifference([index])
        } else {
            choose(index)
        }
    }

    // MARK: - Select (iOS)

    /// Select turns picking on; while it is on, the bar says how many pages are picked and offers
    /// the page actions for them. Cancel turns it off and forgets the picked pages.
    private var selectionBar: some View {
        HStack {
            if isSelecting {
                // The iPad's sidebar column (280 points) is too narrow for every word, as is any
                // width at the larger text sizes. ViewThatFits takes the first arrangement whose
                // natural width fits the line, so the bar folds only as far as it has to and never
                // wraps: first the Page Actions title goes (its icon stays), then the count
                // shortens to a number beside a check mark.
                ViewThatFits(in: .horizontal) {
                    selectingControls(fold: .none)
                    selectingControls(fold: .pageActionsIcon)
                    selectingControls(fold: .shortCount)
                }
            } else if !model.selectedPageIndices.isEmpty {
                // Pages picked by their circles, without Select. In the place of its button,
                // so the pages do not move.
                PickedPagesToolbar(model: model)
            } else {
                Spacer()
                Button { isSelecting = true } label: { Text("Select").touchTarget() }
            }
        }
        .padding(.horizontal, 12)
        .padding(.bottom, 8)
    }

    /// How far the bar folds to fit its width; each case also folds what the one before it did.
    private enum SelectionBarFold: Int {
        case none, pageActionsIcon, shortCount
    }

    /// The bar's controls while Select is on: the page actions for the picked pages, how many
    /// are picked, and Cancel, folded as `fold` says.
    private func selectingControls(fold: SelectionBarFold) -> some View {
        let picked = model.selectedPageIndices.sorted()
        // The Spacers alone keep the controls apart: the stack's own spacing would add a further
        // gap on each side of them, and on an iPhone in Japanese that is enough to fold the bar.
        return HStack(spacing: 0) {
            Menu {
                PageActions(model: model, pageIndices: picked)
                // The page menu cannot be reached while the sidebar covers it, and closing the
                // sidebar forgets the picked pages, so Recognize Text is offered here too.
                Divider()
                RecognizeTextButton(model: model)
            } label: {
                pageActionsLabel(iconOnly: fold.rawValue >= SelectionBarFold.pageActionsIcon.rawValue)
            }
            .disabled(picked.isEmpty)
            Spacer(minLength: 8)
            PickedPagesCount(count: picked.count, isShort: fold.rawValue >= SelectionBarFold.shortCount.rawValue)
                .font(.callout)
                .foregroundStyle(.secondary)
                .lineLimit(1)
            Spacer(minLength: 8)
            // Not "Done", which the sidebar sheet already shows beside it.
            Button {
                model.selectedPageIndices = []
                isSelecting = false
            } label: {
                Text("Cancel").lineLimit(1).touchTarget()
            }
        }
    }

    /// The Page Actions menu's label. Folded to its icon, it keeps "Page Actions" as the name
    /// VoiceOver reads, as `.iconOnly` hides the title only from sight.
    @ViewBuilder
    private func pageActionsLabel(iconOnly: Bool) -> some View {
        let label = Label("Page Actions", systemImage: "ellipsis.circle")
        // The two label styles are different types, so each gets its own branch.
        if iconOnly {
            label.labelStyle(.iconOnly).touchTarget()
        } else {
            label.labelStyle(.titleAndIcon).touchTarget()
        }
    }
    #endif
}

/// A page's circle, its picture with the bookmark mark in the top right corner, and its page
/// number underneath.
private struct Thumbnail: View {
    let model: ViewerModel
    let pageIndex: Int
    let layout: ThumbnailLayout
    /// While pages are being picked, a tap in the corner picks the page like the rest of it.
    let isPicking: Bool
    let isOnAccentColor: Bool
    @Binding var hoveredPageIndex: Int?
    @State private var image: Image?

    var body: some View {
        let isBookmarked = model.isBookmarked(pageAt: pageIndex)
        let isPicked = model.selectedPageIndices.contains(pageIndex)
        HStack(spacing: 0) {
            PageCircle(model: model, pageIndex: pageIndex, isOnAccentColor: isOnAccentColor)
            VStack(spacing: 4) {
                picture
                    .frame(width: layout.pageWidth, height: layout.pageHeight)
                    .overlay(alignment: .trailing) {
                        // Its tools all change the page, which is Editing's.
                        if hoveredPageIndex == pageIndex && !isPicking && model.canEditDocument {
                            PageHoverToolbar(model: model, pageIndex: pageIndex,
                                             roomBeside: layout.roomBesidePage, pageHeight: layout.pageHeight)
                        }
                    }
                Text(verbatim: String(pageIndex + 1))
                    .font(.caption)
                    .monospacedDigit()
                    .foregroundStyle(isOnAccentColor ? Color.white : .primary)
            }
        }
        // The whole width, so the pointer stays on the page on its way to the tools beside it.
        .frame(maxWidth: .infinity)
        .contentShape(Rectangle())
        .onHover { isHovering in
            // Leaving may be told after the next page was entered, which must not clear it.
            if isHovering {
                hoveredPageIndex = pageIndex
            } else if hoveredPageIndex == pageIndex {
                hoveredPageIndex = nil
            }
        }
        // Redraw when another page takes this place, the page was edited (e.g. rotated), or it is
        // shown larger than it was drawn for.
        .task(id: [pageIndex, model.revision, Int(drawnWidth)]) { image = renderThumbnail() }
        // One element per thumbnail, named "1 of 3": the name starts with the number shown under
        // the picture, so voice control can reach it by what is on screen, and the image trait
        // gives it a role (without one the Mac reports it as an unknown element).
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text("\(pageIndex + 1) of \(model.pageCount)"))
        .accessibilityAddTraits(.isImage)
        // The mark and the circle are part of this one element, so their states and clicks are
        // given here. While selecting, the selected trait and a tap do it.
        .accessibilityValue(Text(verbatim: [isPicked && !isPicking ? String(localized: "Selected") : nil,
                                            isBookmarked ? String(localized: "Bookmarked") : nil]
            .compactMap { $0 }.joined(separator: ", ")))
        .accessibilityAction(named: Text(PageCircle.actionTitle(isPicked: isPicked))) {
            model.selectedPageIndices.formSymmetricDifference([pageIndex])
        }
        .accessibilityActions {
            // Offered where the mark takes clicks.
            if model.canChangePageBookmarks {
                Button(PageBookmarkMark.actionTitle(isBookmarked: isBookmarked)) {
                    model.toggleBookmark(forPageAt: pageIndex)
                }
            }
        }
    }

    @ViewBuilder
    private var picture: some View {
        if let image {
            // On the picture itself, as a wide page does not fill the frame around it.
            // The page's shadow comes before the mark, which would get an edge from it.
            image.resizable().scaledToFit()
                .shadow(radius: 1)
                .overlay(alignment: .topTrailing) {
                    PageBookmarkMark(model: model, pageIndex: pageIndex, symbolSize: 18)
                        .allowsHitTesting(!isPicking)
                }
        } else {
            Color.secondary.opacity(0.1)
                .shadow(radius: 1)
        }
    }

    /// The width the picture is drawn for: a few steps, so that moving the slider does not draw
    /// every page again at each point.
    private var drawnWidth: CGFloat {
        let steps: [CGFloat] = [80, 120, 200]
        return steps.first { $0 >= layout.pageWidth } ?? ThumbnailLayout.widthRange.upperBound
    }

    /// Draws the page small; pages render only as they scroll into view.
    private func renderThumbnail() -> Image? {
        model.document.page(at: pageIndex)?.picture(within: CGSize(width: drawnWidth, height: drawnWidth * 4 / 3))
    }
}

extension PDFPage {
    /// A picture of the page to show no larger than `size`, in points.
    func picture(within size: CGSize) -> Image {
        // Rendered at twice the size so the picture stays sharp on Retina screens.
        let picture = thumbnail(of: CGSize(width: size.width * 2, height: size.height * 2), for: .cropBox)
        #if os(macOS)
        return Image(nsImage: picture)
        #else
        return Image(uiImage: picture)
        #endif
    }
}

// MARK: - Dragging pages into another order

extension UTType {
    /// Pages dragged within the thumbnails of one document (declared in project.yml).
    static let draggedPages = UTType(exportedAs: "com.nakanokappei.KaruwazaPDF.dragged-pages")
}

/// The pages being dragged and the document they belong to. What is dragged itself carries
/// nothing, so pages dropped anywhere else, in another window too, change nothing.
@MainActor
private struct PageDrag {
    weak var model: ViewerModel?
    let pageIndices: [Int]
    static var current: PageDrag?
}

/// Lets a page be dragged, in Editing only. Dragging one of the picked pages takes all of them
/// along, as in the Finder.
private struct PageDragSource: ViewModifier {
    let model: ViewerModel
    let pageIndex: Int

    func body(content: Content) -> some View {
        if model.canEditDocument {
            content.onDrag {
                let picked = model.selectedPageIndices
                PageDrag.current = PageDrag(model: model, pageIndices: picked.contains(pageIndex) ? picked.sorted() : [pageIndex])
                return NSItemProvider(item: Data() as NSData, typeIdentifier: UTType.draggedPages.identifier)
            }
        } else {
            content
        }
    }
}

/// Moves the dragged pages to the gap they are dropped nearest to, and has files put in there.
private struct PageDrop: DropDelegate {
    let model: ViewerModel
    let layout: ThumbnailLayout
    let gridSize: CGSize
    let dropFiles: (([AddedFile], Int) -> Void)?
    @Binding var gap: Int?

    func validateDrop(info: DropInfo) -> Bool {
        guard model.canEditDocument else { return false }
        return hasPages(info) ? PageDrag.current?.model === model : takesFiles(info)
    }

    private func hasPages(_ info: DropInfo) -> Bool { info.hasItemsConforming(to: [.draggedPages]) }

    private func takesFiles(_ info: DropInfo) -> Bool {
        dropFiles != nil && info.hasItemsConforming(to: DroppedFiles.types)
    }

    func dropEntered(info: DropInfo) { showGap(under: info) }

    func dropUpdated(info: DropInfo) -> DropProposal? {
        showGap(under: info)
        return DropProposal(operation: hasPages(info) ? .move : .copy)
    }

    func dropExited(info: DropInfo) { gap = nil }

    func performDrop(info: DropInfo) -> Bool {
        gap = nil
        if !hasPages(info), let dropFiles {
            let gap = gap(under: info)
            return DroppedFiles.take(info.itemProviders(for: DroppedFiles.types)) { dropFiles($0, gap) }
        }
        guard let drag = PageDrag.current, drag.model === model else { return false }
        PageDrag.current = nil
        model.movePages(at: drag.pageIndices, toGap: gap(under: info))
        return true
    }

    /// The Mac tells of the drag once more after the drop, when no line must come back.
    private func showGap(under info: DropInfo) {
        gap = PageDrag.current != nil || !hasPages(info) ? gap(under: info) : nil
    }

    private func gap(under info: DropInfo) -> Int {
        layout.gap(at: info.location, in: gridSize, pageCount: model.pageCount)
    }
}
