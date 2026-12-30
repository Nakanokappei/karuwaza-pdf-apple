import SwiftUI

/// The documents in the menu of the app's icon: in the Dock on macOS, and under a finger that stays on the
/// icon on an iPhone and an iPad. They are those of the Lounge's shelf "Continue Reading" and the pinned
/// ones, and open where they were last read, as from the Lounge.
@MainActor
enum AppIconMenu {
    /// The shelf's documents, unless the person has put the shelf away.
    static func filesToContinueReading(in history: OpenHistory = .shared, defaults: UserDefaults = .standard) -> [OpenedFile] {
        defaults.object(forKey: "showsContinueReading") as? Bool ?? true ? history.filesToContinueReading() : []
    }

    /// As many of both as iOS has room for, each once: half of the places are for the pinned ones, if there
    /// are as many.
    static func files(toContinue: [OpenedFile], pinned: [OpenedFile], limit: Int) -> [OpenedFile] {
        let onlyPinned = pinned.filter { file in !toContinue.contains { $0.id == file.id } }
        let pinnedCount = min(onlyPinned.count, max(limit / 2, limit - toContinue.count))
        return Array(toContinue.prefix(limit - pinnedCount) + onlyPinned.prefix(pinnedCount))
    }

    /// The document chosen, with the place it is at now written down first, which otherwise only the Lounge
    /// does: opened from another place than the one known, it would be listed as a second document. On iOS
    /// every update of the app moves the app's own folder.
    private static func file(_ id: OpenedFile.ID) async -> OpenedFile? {
        let history = OpenHistory.shared, chosen = history.files.first { $0.id == id }
        await history.followMovedFiles()
        // Its entry may just have become one with another of the same file.
        return history.files.first { $0.id == id } ?? chosen
    }
}

#if os(macOS)
extension AppIconMenu {
    static func dockMenu(opening target: AnyObject, _ action: Selector) -> NSMenu {
        let menu = NSMenu(), history = OpenHistory.shared
        func add(_ title: String, _ files: [OpenedFile]) {
            guard !files.isEmpty else { return }
            menu.addItem(.sectionHeader(title: title))
            for file in files {
                let item = NSMenuItem(title: file.name, action: action, keyEquivalent: "")
                item.target = target
                item.representedObject = file.id
                menu.addItem(item)
            }
        }
        add(String(localized: "Continue Reading"), filesToContinueReading())
        add(String(localized: "Pinned"), history.pinnedFiles())
        return menu
    }

    /// Opens the document chosen, as a tab of the window in front.
    static func open(_ item: NSMenuItem) async {
        guard let id = item.representedObject as? OpenedFile.ID, let file = await file(id) else { return }
        guard let url = OpenHistory.location(of: file) else {
            let alert = NSAlert()
            alert.messageText = String(localized: "“\(file.name)” was not found")
            alert.informativeText = String(localized: "It may have been deleted, or the disk it is on may not be connected.")
            NSApp.activate()
            alert.runModal()
            return
        }
        OpenHistory.shared.goOnReading(file, at: url)
        NSApp.activate()
        MacAppDelegate.openDocument(at: url)
    }
}
#else
extension AppIconMenu {
    /// iOS shows no more than this.
    private static let limit = 4
    private static let type = "OpenFile"

    /// Puts the documents in the icon's menu. For when the person leaves the app, as the menu is not seen
    /// before.
    static func update() {
        // Before iOS 18 there is no way to open one from here (`DocumentWindowSwitch`).
        guard #available(iOS 18.0, *) else { return }
        fill()
        // Again without the files that are gone by now, if the system leaves the app the time.
        Task {
            await OpenHistory.shared.followMovedFiles()
            fill()
        }
    }

    private static func fill() {
        let toContinue = filesToContinueReading()
        UIApplication.shared.shortcutItems = files(toContinue: toContinue, pinned: OpenHistory.shared.pinnedFiles(), limit: limit).map { file in
            let isToContinue = toContinue.contains { $0.id == file.id }
            var pages: String?
            if isToContinue, let page = file.lastPageIndex, let count = file.pageCount {
                pages = String(localized: "Page \(page + 1) of \(count)")
            }
            return UIApplicationShortcutItem(type: type, localizedTitle: file.name, localizedSubtitle: pages,
                                             icon: UIApplicationShortcutIcon(systemImageName: isToContinue ? "book" : "pin"),
                                             userInfo: ["id": file.id.uuidString as NSString])
        }
    }

    /// Opens the document chosen, in the window that the system gives it.
    @available(iOS 18.0, *)
    static func open(_ item: UIApplicationShortcutItem, in scene: UIWindowScene) async {
        guard item.type == type, let id = (item.userInfo?["id"] as? String).flatMap(UUID.init),
              let file = await file(id) else { return }
        // The app may just be starting, with nothing in the window yet. Nobody tells when there is, so this
        // looks every 50 ms, for 10 seconds at most.
        for _ in 0..<200 where DocumentWindowSwitch.documentScreen(in: scene)?.viewIfLoaded?.window == nil {
            try? await Task.sleep(for: .milliseconds(50))
        }
        guard let screen = DocumentWindowSwitch.documentScreen(in: scene) else { return }
        guard let url = OpenHistory.location(of: file) else {
            DocumentWindowSwitch.tellNotFound(file.name, over: screen)
            return
        }
        OpenHistory.shared.goOnReading(file, at: url)
        await DocumentWindowSwitch.open(url, in: screen)
    }
}
#endif
