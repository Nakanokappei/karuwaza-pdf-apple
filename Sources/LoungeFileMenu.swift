import SwiftUI

// What can be done with a file of the Lounge: its menu, and the same on iOS by sliding its row.

/// One thing that can be done with files of the Lounge, as a button and as an item of a UIKit menu.
struct LoungeFileAction: View {
    let title: LocalizedStringResource
    let symbol: String
    var isDestructive = false
    var isEnabled = true
    let perform: () -> Void

    var body: some View {
        Button(role: isDestructive ? .destructive : nil, action: perform) {
            Label { Text(title) } icon: { Image(systemName: symbol) }
        }
        .disabled(!isEnabled)
    }

    #if os(iOS)
    @MainActor
    var menuItem: UIAction {
        var attributes: UIMenuElement.Attributes = []
        if isDestructive { attributes.insert(.destructive) }
        if !isEnabled { attributes.insert(.disabled) }
        return UIAction(title: String(localized: title), image: UIImage(systemName: symbol), attributes: attributes) { _ in perform() }
    }
    #endif
}

#if os(macOS)
/// Where files or folders of the Lounge are: shown in the Finder, or as their paths to be pasted.
@MainActor
struct PlaceActions {
    let count: Int
    var isEnabled = true
    /// Where the items are now, looked up when an action is chosen; empty when none is found.
    let locations: () -> [URL]

    var showInFinder: LoungeFileAction {
        LoungeFileAction(title: "Show in Finder", symbol: "folder", isEnabled: isEnabled) {
            withLocations { NSWorkspace.shared.activateFileViewerSelecting($0) }
        }
    }

    var copyPath: LoungeFileAction {
        LoungeFileAction(title: count > 1 ? "Copy \(count) Paths" : "Copy Path", symbol: "doc.on.clipboard", isEnabled: isEnabled) {
            withLocations { urls in
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(urls.map(\.path).joined(separator: "\n"), forType: .string)
            }
        }
    }

    private func withLocations(_ perform: ([URL]) -> Void) {
        let urls = locations()
        if !urls.isEmpty {
            perform(urls)
        } else {
            // Gone since the rows were last looked at: the row now says so.
            Task { await OpenHistory.shared.followMovedFiles() }
        }
    }
}

/// Both of them, as the menu of a folder has them.
struct PlaceButtons: View {
    let location: URL

    var body: some View {
        let actions = PlaceActions(count: 1) { [location] }
        actions.showInFinder
        actions.copyPath
    }
}
#endif

/// What can be done with files of the Lounge besides opening them: the same on a row, on the shelves
/// and for the files selected.
@MainActor
struct LoungeFileActions {
    private let history = OpenHistory.shared
    let files: [OpenedFile]
    let commands: LoungeFileCommands

    init(files: [OpenedFile], commands: LoungeFileCommands) {
        self.files = files
        self.commands = commands
    }

    /// The files that the marks, the memo and the removing are for: the history keeps nothing of the others.
    private var filesInHistory: [OpenedFile] { files.filter(\.isInHistory) }
    var isAnyInHistory: Bool { !filesInHistory.isEmpty }

    /// Whether any of the files is there to be looked at or handed on.
    var isAnyFound: Bool { !history.missingFiles.isSuperset(of: files.map(\.id)) }

    var quickLook: LoungeFileAction {
        LoungeFileAction(title: "Quick Look", symbol: "eye", isEnabled: isAnyFound) { commands.preview(files) }
    }

    var share: LoungeFileAction {
        LoungeFileAction(title: "Share…", symbol: "square.and.arrow.up", isEnabled: isAnyFound) { commands.share(files) }
    }

    var star: LoungeFileAction {
        let files = filesInHistory
        let isSet = !files.isEmpty && files.allSatisfy(\.isStarred)
        return LoungeFileAction(title: isSet ? "Remove Star" : "Add Star", symbol: isSet ? "star.slash" : "star", isEnabled: isAnyInHistory) {
            history.toggleMark(\.isStarred, on: files)
        }
    }

    var pin: LoungeFileAction {
        let files = filesInHistory
        let isSet = !files.isEmpty && files.allSatisfy(\.isPinned)
        return LoungeFileAction(title: isSet ? "Unpin" : "Pin", symbol: isSet ? "pin.slash" : "pin", isEnabled: isAnyInHistory) {
            history.toggleMark(\.isPinned, on: files)
        }
    }

    /// Nil unless it is one file that is not found.
    var chooseAgain: LoungeFileAction? {
        guard files.count == 1, let file = files.first, history.missingFiles.contains(file.id) else { return nil }
        return LoungeFileAction(title: "Choose File Again…", symbol: "doc.viewfinder") { commands.chooseAgain(file) }
    }

    /// Nil unless it is one file that is there.
    var rename: LoungeFileAction? {
        guard files.count == 1, let file = files.first, isAnyFound else { return nil }
        return LoungeFileAction(title: "Rename…", symbol: "pencil") { commands.rename(file) }
    }

    /// Nil unless it is one file. One that is not found has been opened too, which it tells of.
    var info: LoungeFileAction? {
        guard files.count == 1, let file = files.first else { return nil }
        return LoungeFileAction(title: "File Info…", symbol: "info.circle") { commands.showInfo(file) }
    }

    var move: LoungeFileAction {
        LoungeFileAction(title: "Move To…", symbol: "folder", isEnabled: isAnyFound) { commands.move(files) }
    }

    var duplicate: LoungeFileAction {
        LoungeFileAction(title: "Duplicate", symbol: "plus.square.on.square", isEnabled: isAnyFound) { commands.duplicate(files) }
    }

    /// Nil unless there are several files.
    var combine: LoungeFileAction? {
        guard files.count > 1 else { return nil }
        return LoungeFileAction(title: "Combine into One PDF…", symbol: "rectangle.stack", isEnabled: isAnyFound) { commands.combine(files) }
    }

    /// Unlike `remove`, for the files themselves.
    var putInTrash: LoungeFileAction {
        #if os(macOS)
        let title: LocalizedStringResource = files.count > 1 ? "Move \(files.count) Files to Trash" : "Move to Trash"
        #else
        let title: LocalizedStringResource = files.count > 1 ? "Delete \(files.count) Files" : "Delete File"
        #endif
        return LoungeFileAction(title: title, symbol: "trash", isDestructive: true, isEnabled: isAnyFound) { commands.putInTrash(files) }
    }

    /// Nil unless it is one file. One that is not found can have a memo too, as it is not written into it.
    var writeMemo: LoungeFileAction? {
        guard files.count == 1, let file = filesInHistory.first else { return nil }
        return LoungeFileAction(title: file.memo.isEmpty ? "Add Memo…" : "Edit Memo…", symbol: "note.text") { commands.writeMemo(file) }
    }

    /// Nil unless it is one file with a memo.
    var removeMemo: LoungeFileAction? {
        guard files.count == 1, let file = files.first, !file.memo.isEmpty else { return nil }
        return LoungeFileAction(title: "Remove Memo", symbol: "xmark.square") { commands.removeMemo(file) }
    }

    /// Nil for files that are not on the shelf "Continue Reading".
    var takeOffContinueReading: LoungeFileAction? {
        let files = files.filter(\.isToContinue)
        guard !files.isEmpty else { return nil }
        return LoungeFileAction(title: "Remove from Continue Reading", symbol: "book.closed") {
            commands.takeOffContinueReading(files)
        }
    }

    var remove: LoungeFileAction {
        let files = filesInHistory
        return LoungeFileAction(title: files.count > 1 ? "Remove \(files.count) Files from History" : "Remove from History",
                                symbol: "clock.badge.xmark", isDestructive: true, isEnabled: isAnyInHistory) { commands.remove(files) }
    }

    /// For files that would embarrass the person, were they seen in the history: nothing is kept of the folder they
    /// are in, now or later.
    var stopKeeping: LoungeFileAction {
        let folders = Set(filesInHistory.map(\.folder))
        let title: LocalizedStringResource = folders.count == 1 ? "Don’t Keep “\(folders.first?.name ?? "")” in History"
            : "Don’t Keep \(folders.count) Folders in History"
        return LoungeFileAction(title: title, symbol: "eye.slash", isDestructive: true, isEnabled: isAnyInHistory) {
            commands.stopKeeping(folders)
        }
    }

    /// The menu, in groups with a line between them. What is done all the time comes first. What changes the file
    /// itself, or only tells of it, is one step further, or the menu would be too long to find anything in. The
    /// Trash is not: next to the history it is seen that the two are not the same.
    var menuGroups: [MenuGroup] {
        var opening: [LoungeFileAction] = [], inside = [info, rename, move, duplicate]
        var handingOn = [quickLook, share]
        #if os(macOS)
        // A single file is opened by a double click.
        if files.count > 1 {
            opening.append(LoungeFileAction(title: "Open \(files.count) Files", symbol: "doc.on.doc") { commands.openAll(files) })
        }
        opening.append(LoungeFileAction(title: files.count > 1 ? "Open \(files.count) Files in New Window" : "Open in New Window",
                                        symbol: "macwindow.badge.plus", isEnabled: isAnyFound) { commands.openAllInNewWindow(files) })
        let place = PlaceActions(count: files.count, isEnabled: isAnyFound) { files.compactMap(OpenHistory.location) }
        handingOn.append(place.showInFinder)
        inside.append(place.copyPath)
        #endif
        let marks = isAnyInHistory ? [star, pin, writeMemo, removeMemo] : []
        let groups = [
            MenuGroup(actions: opening),
            MenuGroup(actions: handingOn + [combine].compactMap { $0 }),
            MenuGroup(actions: [chooseAgain].compactMap { $0 }),
            MenuGroup(actions: marks.compactMap { $0 }, fileActions: inside.compactMap { $0 }),
            MenuGroup(actions: [takeOffContinueReading, isAnyInHistory ? remove : nil, isAnyInHistory ? stopKeeping : nil, putInTrash].compactMap { $0 }),
        ]
        return groups.filter { !$0.actions.isEmpty || !$0.fileActions.isEmpty }
    }

    /// What stands together in the menu.
    struct MenuGroup {
        let actions: [LoungeFileAction]
        /// Those in the menu "File Actions" after them. Without any there is no such menu.
        var fileActions: [LoungeFileAction] = []

        static let fileActionsTitle: LocalizedStringResource = "File Actions"
        static let fileActionsSymbol = "doc.badge.gearshape"
    }

    #if os(iOS)
    /// The same as `LoungeFileMenu`, for a view that has to be UIKit's.
    var menu: UIMenu {
        UIMenu(children: menuGroups.map { group in
            var items: [UIMenuElement] = group.actions.map(\.menuItem)
            if !group.fileActions.isEmpty {
                items.append(UIMenu(title: String(localized: MenuGroup.fileActionsTitle), image: UIImage(systemName: MenuGroup.fileActionsSymbol),
                                    children: group.fileActions.map(\.menuItem)))
            }
            return UIMenu(options: .displayInline, children: items)
        })
    }
    #endif
}

/// What the Lounge itself does with files that a row or a shelf asks for.
@MainActor
struct LoungeFileCommands {
    #if os(macOS)
    /// The Lounge sets these two, which iOS does not have, apart from the others (`LoungeView.commands`).
    var openAll: ([OpenedFile]) -> Void = { _ in }
    var openAllInNewWindow: ([OpenedFile]) -> Void = { _ in }
    #endif
    let preview: ([OpenedFile]) -> Void
    let showInfo: (OpenedFile) -> Void
    let share: ([OpenedFile]) -> Void
    let remove: ([OpenedFile]) -> Void
    let stopKeeping: (Set<OpenedFolder>) -> Void
    let takeOffContinueReading: ([OpenedFile]) -> Void
    let chooseAgain: (OpenedFile) -> Void
    let rename: (OpenedFile) -> Void
    let move: ([OpenedFile]) -> Void
    let duplicate: ([OpenedFile]) -> Void
    let combine: ([OpenedFile]) -> Void
    let putInTrash: ([OpenedFile]) -> Void
    let writeMemo: (OpenedFile) -> Void
    let removeMemo: (OpenedFile) -> Void
}

/// Asks for a file's memo.
struct LoungeMemoAlert: ViewModifier {
    /// The file whose memo is being written; nil while none is.
    @Binding var file: OpenedFile?
    @Binding var newMemo: String
    let write: (String, OpenedFile) -> Void

    func body(content: Content) -> some View {
        content.alert("Memo for “\(file?.name ?? "")”", isPresented: Binding(presenting: $file), presenting: file) { file in
            TextField("Memo", text: $newMemo)
            Button("Cancel", role: .cancel) {}
            Button("Save") { write(newMemo, file) }
        } message: { _ in
            Text("It is shown in the Lounge, and the search finds it. The PDF stays as it is.")
        }
    }
}

/// The menu of a file, or of all that are selected.
struct LoungeFileMenu: View {
    /// Asked for only when the menu opens: every row has one, and the selection can be long.
    let files: () -> [OpenedFile]
    let commands: LoungeFileCommands
    /// Whether everything is in one list, for VoiceOver, whose actions have no menus inside.
    var isFlat = false

    var body: some View {
        let groups = LoungeFileActions(files: files(), commands: commands).menuGroups
        ForEach(groups.indices, id: \.self) { index in
            if index > 0 && !isFlat { Divider() }
            list(groups[index].actions)
            if isFlat {
                list(groups[index].fileActions)
            } else if !groups[index].fileActions.isEmpty {
                Menu {
                    list(groups[index].fileActions)
                } label: {
                    Label { Text(LoungeFileActions.MenuGroup.fileActionsTitle) } icon: { Image(systemName: LoungeFileActions.MenuGroup.fileActionsSymbol) }
                }
            }
        }
    }

    private func list(_ actions: [LoungeFileAction]) -> some View {
        ForEach(actions.indices, id: \.self) { actions[$0] }
    }
}
