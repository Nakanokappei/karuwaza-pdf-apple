import PDFKit
import SwiftUI

/// The panels of the sidebar. On iOS they share one sidebar and a person switches between them; on the
/// Mac each is a panel of its own (SidebarPanels.swift). The names are kept with where the panels are.
enum SidebarPanel: String, CaseIterable, Identifiable, Codable {
    case thumbnails = "Thumbnails"
    case bookmarks = "Bookmarks"
    case comments = "Comments"

    var id: Self { self }
    var title: LocalizedStringKey { LocalizedStringKey(rawValue) }

    #if os(macOS)
    var localizedName: String { String(localized: String.LocalizationValue(rawValue)) }

    var systemImage: String {
        switch self {
        case .thumbnails: "square.grid.2x2"
        case .bookmarks: "bookmark"
        case .comments: "text.bubble"
        }
    }
    #endif
}

#if os(iOS)
/// Sidebar with page thumbnails, the document's bookmarks and its comments.
/// `onChoose` runs after a page, bookmark or comment is chosen (an iPhone closes its sheet there).
struct SidebarView: View {
    let model: ViewerModel
    var onChoose: () -> Void = {}
    @State private var panel: SidebarPanel = .thumbnails

    var body: some View {
        VStack(spacing: 0) {
            Picker("Sidebar", selection: $panel) {
                ForEach(SidebarPanel.allCases) { panel in
                    Text(panel.title).tag(panel)
                }
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .padding(8)

            SidebarPanelContent(model: model, panel: panel, onChoose: onChoose)
        }
    }
}
#endif

/// What one panel of the sidebar shows.
struct SidebarPanelContent: View {
    let model: ViewerModel
    let panel: SidebarPanel
    var onChoose: () -> Void = {}

    var body: some View {
        switch panel {
        case .thumbnails:
            ThumbnailList(model: model, onChoose: onChoose)
        case .bookmarks:
            BookmarkList(model: model, onChoose: onChoose)
                .modifier(SidebarListLook())
        case .comments:
            CommentList(model: model, onChoose: onChoose)
                .modifier(SidebarListLook())
                // Without comments the panel is an explanation, which on the Mac is only as tall
                // as its text. It must fill the height left, or the stack centers itself and
                // what is above leaves the top of the sidebar.
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }
}

/// A list on the Mac lies on the panel's own background. It is not in the system's sidebar style, whose rows
/// are dimmed in a window without the keys: with one panel floating, the others looked as if they could not
/// be used.
private struct SidebarListLook: ViewModifier {
    func body(content: Content) -> some View {
        #if os(macOS)
        content.listStyle(.inset).scrollContentBackground(.hidden)
        #else
        content
        #endif
    }
}

/// The document's bookmarks as an expandable tree: its table of contents, and under the Bookmarks
/// heading those added at the top right corner of a page or its thumbnail. Each bookmark's
/// context menu (long press on iOS) renames, moves or deletes it; bookmarks can also be dragged
/// among the bookmarks beside them (on iOS after Edit), and the Delete key or a swipe deletes.
private struct BookmarkList: View {
    let model: ViewerModel
    let onChoose: () -> Void
    @State private var selectedID: BookmarkItem.ID?
    /// The bookmark the Rename Bookmark alert is open for, or nil when it is closed.
    @State private var renamingPath: [Int]?
    @State private var renamingTitle = ""
    #if os(iOS)
    @State private var editMode: EditMode = .inactive
    #endif

    var body: some View {
        VStack(spacing: 0) {
            #if os(iOS)
            if !model.bookmarks.isEmpty && canReorder { bookmarkBar }
            #endif
            // A document without an outline gets an explanation of how to add its first bookmark.
            if model.bookmarks.isEmpty {
                ContentUnavailableView {
                    Label("No Bookmarks", systemImage: "bookmark")
                } description: {
                    // Only where the corner takes the click.
                    if model.canChangePageBookmarks {
                        #if os(macOS)
                        Text("Click the top right corner of a page or its thumbnail to add a bookmark.")
                        #else
                        Text("Tap the top right corner of a page or its thumbnail to add a bookmark.")
                        #endif
                    }
                }
                // Fills the height left under the bar, for the same reason as the comments in
                // SidebarView. A frame there would not do: it would center the bar as well.
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                bookmarkTree
            }
        }
        .holdsInput(while: renamingPath != nil)
        // The heading of the pages' bookmarks shows them from the start, and again when it comes
        // or moves; the person may still close it.
        .onChange(of: model.bookmarksHeadingPath, initial: true) { _, path in
            if let path { model.expandedBookmarkPaths.insert(path) }
        }
        #if os(iOS)
        // Finish Editing goes away with the last bookmark that can be moved, as when Editing is
        // left and only a table of contents is there, so the reordering ends too.
        .onChange(of: canReorder) { _, canReorder in
            if !canReorder { editMode = .inactive }
        }
        .selectsWholeName(whileRenaming: renamingPath != nil)
        #endif
        // Inside the sidebar, so on iOS it opens over the sidebar sheet rather than under it.
        .alert("Rename Bookmark", isPresented: Binding(presenting: $renamingPath)) {
            TextField("Name", text: $renamingTitle)
            Button("Cancel", role: .cancel) {}
            Button("Rename") {
                if let path = renamingPath { model.renameBookmark(at: path, to: renamingTitle) }
            }
        }
    }

    private var bookmarkTree: some View {
        List(selection: $selectedID) {
            BookmarkRows(model: model, items: model.bookmarks, parentPath: [], expandedPaths: Bindable(model).expandedBookmarkPaths,
                         isEditing: isEditing, choose: choose, rename: startRenaming, edited: forgetSelection)
        }
        #if os(macOS)
        // The Delete key deletes the selected bookmark, as in the thumbnails.
        .onDeleteCommand {
            guard let path = selectedID else { return }
            model.deleteBookmark(at: path)
            forgetSelection()
        }
        #else
        .environment(\.editMode, $editMode)
        #endif
        .onChange(of: selectedID) { _, id in
            // Selecting a bookmark (click or arrow keys) jumps to its destination.
            if let id, let item = find(id, in: model.bookmarks) { choose(item) }
        }
    }

    #if os(iOS)
    /// Whether any bookmark can be dragged now: all in Editing, the pages' own in every mode.
    private var canReorder: Bool {
        model.canEditDocument || model.canChangePageBookmarks && model.bookmarksHeadingPath != nil
    }

    /// Edit, which shows the handles that drag bookmarks into another order.
    private var bookmarkBar: some View {
        HStack {
            // "Edit" and not "Done" when it ends, as the sidebar sheet already shows Done beside it.
            Button {
                editMode = isEditing ? .inactive : .active
            } label: {
                Text(isEditing ? "Finish Editing" : "Edit").touchTarget()
            }
            Spacer()
        }
        .padding(.horizontal, 12)
        .padding(.bottom, 8)
    }
    #endif

    private var isEditing: Bool {
        #if os(iOS)
        editMode.isEditing
        #else
        false
        #endif
    }

    private func startRenaming(_ path: [Int]) {
        renamingTitle = model.outline(at: path)?.label ?? ""
        renamingPath = path
    }

    /// After a move or delete the selected path names another bookmark, so nothing stays selected.
    private func forgetSelection() { selectedID = nil }

    private func choose(_ item: BookmarkItem) {
        model.go(to: item)
        onChoose()
    }

    /// Looks a bookmark up by id anywhere in the tree.
    private func find(_ id: BookmarkItem.ID, in items: [BookmarkItem]) -> BookmarkItem? {
        for item in items {
            if item.id == id { return item }
            if let match = find(id, in: item.children ?? []) { return match }
        }
        return nil
    }
}

/// The bookmarks under one parent, each with its nested bookmarks in a disclosure group. Dragging
/// and swipe-deleting act among these siblings; Indent and Outdent in a bookmark's menu move it
/// to another parent.
private struct BookmarkRows: View {
    let model: ViewerModel
    let items: [BookmarkItem]
    let parentPath: [Int]
    @Binding var expandedPaths: Set<[Int]>
    let isEditing: Bool
    let choose: (BookmarkItem) -> Void
    let rename: ([Int]) -> Void
    /// Runs after a bookmark is moved or deleted.
    let edited: () -> Void

    var body: some View {
        ForEach(items) { item in
            // A bookmark with nested bookmarks expands to show them.
            if let children = item.children {
                DisclosureGroup(isExpanded: isExpanded(item.path)) {
                    BookmarkRows(model: model, items: children, parentPath: item.path, expandedPaths: $expandedPaths,
                                 isEditing: isEditing, choose: choose, rename: rename, edited: edited)
                } label: {
                    row(item)
                }
            } else {
                row(item)
            }
        }
        // The table of contents is changed in Editing only, the pages' own bookmarks in every mode.
        .onMove(perform: model.canChangeBookmarks(under: parentPath) ? { sources, destination in
            // SwiftUI gives the gap to drop into; the model wants the bookmark's final position.
            guard let source = sources.first else { return }
            model.moveBookmark(under: parentPath, from: source, to: destination > source ? destination - 1 : destination)
            edited()
        } : nil)
        .onDelete(perform: model.canChangeBookmarks(under: parentPath) ? { offsets in
            guard let index = offsets.first else { return }
            model.deleteBookmark(at: parentPath + [index])
            edited()
        } : nil)
    }

    /// Whether the bookmark at this path shows its nested bookmarks.
    private func isExpanded(_ path: [Int]) -> Binding<Bool> {
        Binding(
            get: { expandedPaths.contains(path) },
            set: { isOpen in
                if isOpen { expandedPaths.insert(path) } else { expandedPaths.remove(path) }
            })
    }

    private func row(_ item: BookmarkItem) -> some View {
        Text(item.title)
            .lineLimit(2)
            #if os(iOS)
            // iOS lists select only in edit mode, so outside it a tap chooses the bookmark.
            .frame(maxWidth: .infinity, alignment: .leading)
            .contentShape(Rectangle())
            .onTapGesture {
                guard !isEditing else { return }
                // The heading leads nowhere, so it opens or closes instead of closing the sheet.
                if item.path == model.bookmarksHeadingPath {
                    withAnimation { isExpanded(item.path).wrappedValue.toggle() }
                } else {
                    choose(item)
                }
            }
            // A tap goes to the bookmark, so VoiceOver offers it as a button.
            .accessibilityAddTraits(isEditing ? [] : .isButton)
            #endif
            .contextMenu { actions(for: item) }
    }

    /// Rename, Move Up and Move Down among the bookmarks beside it, Indent and Outdent to change
    /// its level, and Delete. Menu commands rather than drops onto rows, because the same menu
    /// works on macOS, iPhone, iPad and with VoiceOver's actions.
    @ViewBuilder
    private func actions(for item: BookmarkItem) -> some View {
        Group { changes(to: item) }
            // The table of contents is changed in Editing only, the pages' own bookmarks in every mode.
            .disabled(!model.canChangeBookmark(at: item.path))
    }

    @ViewBuilder
    private func changes(to item: BookmarkItem) -> some View {
        let index = item.path.last ?? 0
        Button("Rename Bookmark…", systemImage: "pencil") { rename(item.path) }
            .disabled(!model.canRenameBookmark(at: item.path))
        Divider()
        Button("Move Bookmark Up", systemImage: "arrow.up") {
            model.moveBookmark(under: parentPath, from: index, to: index - 1)
            edited()
        }
        .disabled(index == 0 || !model.canChangeBookmarks(under: parentPath))
        Button("Move Bookmark Down", systemImage: "arrow.down") {
            model.moveBookmark(under: parentPath, from: index, to: index + 1)
            edited()
        }
        .disabled(index >= items.count - 1 || !model.canChangeBookmarks(under: parentPath))
        // Indent goes into the bookmark above; Outdent comes out to below the parent.
        Button("Indent Bookmark", systemImage: "increase.indent") {
            // The bookmark it goes into opens, so the moved bookmark stays in sight.
            if let parentPath = model.indentBookmark(at: item.path) { expandedPaths.insert(parentPath) }
            edited()
        }
        .disabled(!model.canIndentBookmark(at: item.path) || !model.canChangeBookmarks(under: parentPath))
        Button("Outdent Bookmark", systemImage: "decrease.indent") {
            model.outdentBookmark(at: item.path)
            edited()
        }
        .disabled(!model.canOutdentBookmark(at: item.path))
        Divider()
        Button("Delete Bookmark", systemImage: "trash", role: .destructive) {
            model.deleteBookmark(at: item.path)
            edited()
        }
    }
}
