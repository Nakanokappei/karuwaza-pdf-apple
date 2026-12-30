import SwiftUI

/// The Page menu in the menu bar, acting on the current page of the focused window, or on the
/// pages picked in its thumbnails.
struct PageCommands: Commands {
    @MenuViewerModel private var model

    var body: some Commands {
        CommandMenu("Page") {
            // Without a focused, unlocked document there is no page to act on.
            if let model, !model.isLocked {
                PageActions(model: model, pageIndices: model.pageIndicesForActions)
            } else {
                Button("Rotate Left") {}.disabled(true)
                Button("Rotate Right") {}.disabled(true)
            }
        }
    }
}

/// The page actions, shared by the Page menu, the thumbnails' context menu and the iOS page menu.
/// On iOS a menu shows only about eleven rows before it scrolls, so there the ways to insert
/// pages sit in an Insert submenu.
struct PageActions: View {
    let model: ViewerModel
    /// The pages the actions apply to, in page order: one page, or the pages picked in the thumbnails.
    let pageIndices: [Int]

    var body: some View {
        let hasPages = !pageIndices.isEmpty && pageIndices.allSatisfy { $0 < model.pageCount }
        let isOnePage = pageIndices.count == 1
        // Changing pages is Organizing's (`inOrganizing` asks for it in Editing); extracting and
        // exporting copies are not changes.
        let canChange = model.canChoosePageCommands
        Button("Rotate Left", systemImage: "rotate.left") { model.inOrganizing { model.rotateLeft(pagesAt: pageIndices) } }
            .keyboardShortcut("l", modifiers: .command)
            .disabled(!hasPages || !canChange)
        Button("Rotate Right", systemImage: "rotate.right") { model.inOrganizing { model.rotateRight(pagesAt: pageIndices) } }
            .keyboardShortcut("r", modifiers: .command)
            .disabled(!hasPages || !canChange)
        MacOnlyDivider()
        // Moving one step at a time makes sense for one page only; several are dragged instead.
        if isOnePage, let pageIndex = pageIndices.first {
            Button("Move Page Up", systemImage: "arrow.up") {
                model.inOrganizing { model.movePage(from: pageIndex, to: pageIndex - 1) }
            }
            .disabled(pageIndex == 0 || !hasPages || !canChange)
            Button("Move Page Down", systemImage: "arrow.down") {
                model.inOrganizing { model.movePage(from: pageIndex, to: pageIndex + 1) }
            }
            .disabled(pageIndex >= model.pageCount - 1 || !canChange)
            MacOnlyDivider()
        }
        TouchSubmenu("Insert", systemImage: "doc.badge.plus") {
            Button("Insert Pages…", systemImage: "doc.badge.plus") { model.inOrganizing { model.isChoosingPagesToInsert = true } }
                .keyboardShortcut("i", modifiers: [.command, .option])
                .disabled(!canChange)
            NewPageButtons(model: model)
        }
        // The same as a click on the page's top right corner, for the keyboard and for several
        // pages at once: pages that all have a bookmark lose it, otherwise those without get one.
        // The bookmark is named after its page and renamed in the Bookmarks sidebar.
        let areBookmarked = hasPages && pageIndices.allSatisfy { model.isBookmarked(pageAt: $0) }
        Group {
            if areBookmarked {
                Button(isOnePage ? LocalizedStringKey("Delete Bookmark") : LocalizedStringKey("Delete Bookmarks"), systemImage: "bookmark.slash") {
                    model.deleteBookmarks(forPagesAt: pageIndices)
                }
            } else {
                Button(isOnePage ? LocalizedStringKey("Add Bookmark") : LocalizedStringKey("Add Bookmarks"), systemImage: "bookmark") {
                    model.addBookmarks(forPagesAt: pageIndices)
                }
            }
        }
        .keyboardShortcut("d", modifiers: .command)
        // In every mode, unlike the other changes here.
        .disabled(!hasPages || !model.canChangePageBookmarks)
        Button(isOnePage ? LocalizedStringKey("Extract Page…") : LocalizedStringKey("Extract Pages…"), systemImage: "doc.badge.arrow.up") {
            model.extractPages(at: pageIndices)
        }
        .disabled(!hasPages)
        Button(isOnePage ? LocalizedStringKey("Export Page as Image…") : LocalizedStringKey("Export Pages as Images…"), systemImage: "photo") {
            model.requestImageExport(of: pageIndices)
        }
        .disabled(!hasPages || model.isLocked)
        Divider()
        Button(isOnePage ? LocalizedStringKey("Delete Page") : LocalizedStringKey("Delete Pages"), systemImage: "trash", role: .destructive) {
            model.inOrganizing { model.deletePages(at: pageIndices) }
        }
        .disabled(!model.canDeletePages(at: pageIndices) || !canChange)
    }
}

/// A divider shown on the Mac only. On an iPhone in portrait the Page Actions submenu ran about
/// 37 pt past the screen and scrolled; each divider row is about 21 pt, so the two between Rotate,
/// Move and Insert are dropped there. The one above Delete stays on every platform, to keep the
/// destructive action apart.
private struct MacOnlyDivider: View {
    var body: some View {
        #if os(macOS)
        Divider()
        #endif
    }
}

/// Menu items gathered into a submenu on iOS, and listed in place on the Mac.
private struct TouchSubmenu<Content: View>: View {
    let title: LocalizedStringKey
    let systemImage: String
    @ViewBuilder let content: Content

    init(_ title: LocalizedStringKey, systemImage: String, @ViewBuilder content: () -> Content) {
        self.title = title
        self.systemImage = systemImage
        self.content = content()
    }

    var body: some View {
        #if os(iOS)
        Menu(title, systemImage: systemImage) { content }
        #else
        content
        #endif
    }
}

/// Insert Pages from Images, Insert Pages from Photos (iOS) and Insert Blank Page: new pages that
/// do not come from a PDF. Shared by the page actions and the empty new document.
struct NewPageButtons: View {
    let model: ViewerModel

    var body: some View {
        Group {
            Button("Insert Pages from Images…", systemImage: "photo.badge.plus") { model.inOrganizing { model.isChoosingImagesToInsert = true } }
            #if os(iOS)
            // The photo library is where an iPhone keeps photos and camera scans.
            Button("Insert Pages from Photos…", systemImage: "photo.on.rectangle") { model.inOrganizing { model.isChoosingPhotosToInsert = true } }
            #endif
            Button("Insert Blank Page", systemImage: "doc") { model.inOrganizing { model.insertBlankPage() } }
        }
        // New pages are Organizing's.
        .disabled(!model.canChoosePageCommands)
    }
}
