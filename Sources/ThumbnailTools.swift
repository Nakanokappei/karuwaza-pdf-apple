import SwiftUI

// The tools on the thumbnails: the circle that picks a page, the toolbar for the
// picked pages, the tools of the page under the pointer, and the button that inserts pages
// between two pages.

/// The circle to the left of a thumbnail that picks the page: empty until it is picked, then
/// filled with a check mark. The one mark for picking on the Mac, iPhone and iPad, in Select too.
struct PageCircle: View {
    let model: ViewerModel
    let pageIndex: Int
    /// Whether it lies on the accent color, where a filled circle of that color would not show.
    let isOnAccentColor: Bool

    /// The room it takes beside the page. A finger needs 44 points; a pointer is precise.
    static let width: CGFloat = {
        #if os(iOS)
        44
        #else
        26
        #endif
    }()
    private static let symbolSize: CGFloat = {
        #if os(iOS)
        22
        #else
        16
        #endif
    }()

    var body: some View {
        let isPicked = model.selectedPageIndices.contains(pageIndex)
        Button {
            model.selectedPageIndices.formSymmetricDifference([pageIndex])
        } label: {
            Image(systemName: isPicked ? "checkmark.circle.fill" : "circle")
                .font(.system(size: Self.symbolSize))
                .foregroundStyle(isPicked ? checkColor : outlineColor, isOnAccentColor ? .white : .accentColor)
                .frame(width: Self.width)
                .frame(minHeight: Self.width)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help(Self.actionTitle(isPicked: isPicked))
    }

    private var checkColor: Color { isOnAccentColor ? .accentColor : .white }
    private var outlineColor: Color { isOnAccentColor ? .white : .secondary }

    /// What a click does.
    static func actionTitle(isPicked: Bool) -> LocalizedStringKey {
        isPicked ? "Deselect" : "Select"
    }
}

/// How many pages are picked. The short form shows only the number beside a check mark, but
/// VoiceOver still reads the whole sentence ("3 Selected"), as in the long form.
struct PickedPagesCount: View {
    let count: Int
    let isShort: Bool

    var body: some View {
        // Shortened only when the long sentence does not fit beside the other controls.
        if isShort {
            Label { Text(verbatim: "\(count)") } icon: { Image(systemName: "checkmark.circle") }
                .labelStyle(.titleAndIcon)
                .accessibilityElement(children: .ignore)
                .accessibilityLabel(Text("\(count) Selected"))
        } else {
            Text("\(count) Selected")
        }
    }
}

/// Rotate Left, Rotate Right and Delete as icons, for the given pages; shared by the toolbar for
/// the picked pages and the tools of the page under the pointer.
private struct RotateAndDeleteButtons: View {
    let model: ViewerModel
    let pageIndices: [Int]

    var body: some View {
        Group {
            Button("Rotate Left", systemImage: "rotate.left") { model.inOrganizing { model.rotateLeft(pagesAt: pageIndices) } }
                .help("Rotate Left")
            Button("Rotate Right", systemImage: "rotate.right") { model.inOrganizing { model.rotateRight(pagesAt: pageIndices) } }
                .help("Rotate Right")
            let deleteTitle: LocalizedStringKey = pageIndices.count == 1 ? "Delete Page" : "Delete Pages"
            Button(deleteTitle, systemImage: "trash", role: .destructive) { model.inOrganizing { model.deletePages(at: pageIndices) } }
                .help(deleteTitle)
                .disabled(!model.canDeletePages(at: pageIndices))
        }
        .buttonStyle(ThumbnailToolButtonStyle())
        // Changing pages is Organizing's.
        .disabled(!model.canChoosePageCommands)
    }
}

/// The toolbar at the top of the thumbnails while pages are picked (floating over them on the
/// Mac, in the place of the Select button on iOS): how many, what can
/// be done with them, and a button that unpicks them all.
struct PickedPagesToolbar: View {
    let model: ViewerModel

    var body: some View {
        // The count shortens where the sidebar is too narrow for the whole sentence.
        ViewThatFits(in: .horizontal) {
            controls(isCountShort: false)
            controls(isCountShort: true)
        }
        .padding(.leading, 12)
        .padding(.trailing, 4)
        #if os(macOS)
        .padding(.vertical, 3)
        #endif
        .floatingToolBackground()
    }

    private func controls(isCountShort: Bool) -> some View {
        HStack(spacing: 0) {
            PickedPagesCount(count: model.selectedPageIndices.count, isShort: isCountShort)
                .font(.callout)
                .lineLimit(1)
            Spacer(minLength: 6)
            RotateAndDeleteButtons(model: model, pageIndices: model.selectedPageIndices.sorted())
            Button("Deselect All", systemImage: "xmark") { model.selectedPageIndices = [] }
                .help("Deselect All")
                .buttonStyle(ThumbnailToolButtonStyle())
        }
    }
}

/// The tools of the page under the pointer. They act on that page alone, whichever pages are
/// picked. They stand just right of the page where there is room, else over its bottom right
/// edge, clear of the bookmark corner; a page too small for that shows none (its menu has them).
struct PageHoverToolbar: View {
    let model: ViewerModel
    let pageIndex: Int
    /// The free width right of the page's picture.
    let roomBeside: CGFloat
    let pageHeight: CGFloat

    private static let width = ThumbnailToolButtonStyle.size + 4
    private static let height = ThumbnailToolButtonStyle.size * 3 + 4

    var body: some View {
        let isBeside = roomBeside >= Self.width + 4
        if isBeside || pageHeight >= Self.height + PageBookmarkMark.clickArea {
            VStack(spacing: 0) {
                RotateAndDeleteButtons(model: model, pageIndices: [pageIndex])
            }
            .padding(2)
            .floatingToolBackground()
            .fixedSize()
            .offset(x: isBeside ? Self.width + 4 : 0)
            .frame(maxHeight: .infinity, alignment: isBeside ? .center : .bottom)
        }
    }
}

/// The gap between two thumbnails: under a page in one column, to its left in several. Under the
/// pointer it shows a line with a plus button, whose menu inserts pages right there, and while
/// pages are dragged a line where they would land. Without a pointer (iPhone) there is only a
/// little space, and pages are inserted from the page actions.
struct InsertionGap: View {
    let model: ViewerModel
    /// The index the first inserted page gets.
    let gap: Int
    /// Whether the gap runs up and down, between pages side by side.
    let isVertical: Bool
    /// Whether the pages being dragged would land here.
    let isDropTarget: Bool
    @State private var isHovering = false
    /// Whether the clipboard had anything to insert when the pointer came. Asked only for the gap
    /// pointed at, and kept when the pointer goes on from the button into its open menu.
    @State private var clipboardHasPages = false

    /// The room between two pages.
    static var thickness: CGFloat { isPointerExpected ? 22 : 8 }

    var body: some View {
        ZStack {
            Color.clear
            Capsule().fill(Color.accentColor)
                .frame(width: isVertical ? 2 : nil, height: isVertical ? nil : 2)
                .opacity(isDropTarget || isShowingMenu ? 1 : 0)
            if Self.isPointerExpected {
                // Hidden rather than left out, so the button stays while its menu is open. Hidden, it
                // takes no touches either, so a finger on an iPad cannot open a button it cannot see.
                // Not by `allowsHitTesting`: turning that off closes the open menu on iPadOS 17.
                menu.opacity(isShowingMenu ? 1 : 0)
            }
        }
        .frame(width: isVertical ? Self.thickness : nil, height: isVertical ? nil : Self.thickness)
        .contentShape(Rectangle())
        .onHover { isInside in
            if isInside { clipboardHasPages = ClipboardPages().hasPages }
            isHovering = isInside
        }
        // The Page menu has the same for VoiceOver, without a button between every two pages.
        .accessibilityHidden(true)
    }

    /// Pages are inserted in Organizing only; the gap keeps its size in the other modes.
    private var isShowingMenu: Bool { Self.isPointerExpected && isHovering && model.canOrganizePages }

    private var menu: some View {
        Menu {
            Button("Insert from File…", systemImage: "doc.badge.plus") { model.chooseFilesToInsert(inGap: gap) }
            Button("Insert Blank Page", systemImage: "doc") { model.insertBlankPage(inGap: gap) }
            Button("Insert from Clipboard", systemImage: "doc.on.clipboard") { model.insertPagesFromClipboard(inGap: gap) }
                .disabled(!clipboardHasPages)
        } label: {
            Image(systemName: "plus.circle.fill")
                .font(.system(size: 18))
                .foregroundStyle(.white, Color.accentColor)
        }
        .menuStyle(.button)
        .buttonStyle(.plain)
        .menuIndicator(.hidden)
        .fixedSize()
        .help("Insert Pages Here")
    }

    private static var isPointerExpected: Bool {
        #if os(iOS)
        UIDevice.current.userInterfaceIdiom == .pad
        #else
        true
        #endif
    }
}

/// The icon buttons of the thumbnails' toolbars: shaded under the pointer and when pressed.
private struct ThumbnailToolButtonStyle: ButtonStyle {
    /// A finger needs 44 points; on the Mac four of them must fit beside the count.
    static let size: CGFloat = {
        #if os(iOS)
        44
        #else
        26
        #endif
    }()

    func makeBody(configuration: Configuration) -> some View {
        ToolButton(configuration: configuration)
    }

    private struct ToolButton: View {
        let configuration: Configuration
        @Environment(\.isEnabled) private var isEnabled
        @State private var isHovering = false

        var body: some View {
            configuration.label
                .labelStyle(.iconOnly)
                .font(.system(size: 13))
                .foregroundStyle(isEnabled ? .primary : .tertiary)
                .frame(width: ThumbnailToolButtonStyle.size, height: ThumbnailToolButtonStyle.size)
                .background(Circle().fill(Color.primary.opacity(
                    configuration.isPressed ? 0.16 : isHovering && isEnabled ? 0.09 : 0)))
                .contentShape(Rectangle())
                .onHover { isHovering = $0 }
        }
    }
}

private extension View {
    /// The capsule a floating toolbar lies on: Liquid Glass where the system has it.
    @ViewBuilder
    func floatingToolBackground() -> some View {
        if #available(macOS 26, iOS 26, *) {
            glassEffect(.regular, in: .capsule)
        } else {
            background(.regularMaterial, in: .capsule)
                .shadow(color: .black.opacity(0.2), radius: 3, y: 1)
        }
    }
}
