#if os(macOS)
import AppKit

// Bringing the windows of tabs back after Quit: each window
// where it was and as large, with the files it had open, its tabs in the same order and the same
// tab chosen. AppKit's state restoration keeps the windows' places and sizes and calls this class
// back for each window at launch; what each window keeps of its own is the list of its tabs.
//
// AppKit's documents bring back one window per document, and only for the document whose tab was
// chosen (the one the window controller belongs to), so the windows are brought back by this class
// instead (`restorationClass`), and their documents are opened here.

extension TabbedWindowController: NSWindowRestoration {
    /// The identifier AppKit gives back for a window of tabs.
    static let restorationIdentifier = NSUserInterfaceItemIdentifier("TabbedWindow")
    /// Where a window's tabs are kept in its restorable state.
    private static let savedTabsKey = "savedTabs"

    /// Keeps the windows to bring back after Quit, unless the person said otherwise.
    ///
    /// macOS brings windows back only when "Close windows when quitting an application" is off in
    /// System Settings, which with no value set it is not. This registers the opposite as this
    /// app's own default, in the registration domain: a value the person sets in System Settings
    /// (the global domain) still comes first, as it is looked up before that domain.
    static func keepWindowsOnQuitByDefault() {
        UserDefaults.standard.register(defaults: ["NSQuitAlwaysKeepsWindows": true])
    }

    /// Makes an empty window again at launch; its tabs follow when its state is read
    /// (`window(_:didDecodeRestorableState:)`), and AppKit puts it back in its place.
    nonisolated static func restoreWindow(withIdentifier identifier: NSUserInterfaceItemIdentifier, state: NSCoder,
                                          completionHandler: @escaping (NSWindow?, (any Error)?) -> Void) {
        let window = MainActor.assumeIsolated {
            let controller = TabbedWindowController()
            openControllers.append(controller)
            return UncheckedWindow(window: controller.window)
        }
        completionHandler(window.window, nil)
    }

    /// Tells AppKit to write the window's state again whenever its tabs change: a tab added,
    /// taken out, moved, chosen, or its file renamed or moved. The tabs are watched rather than
    /// each place that changes them, so that a new way of changing them is not missed.
    func keepRestorableStateUpToDate() {
        withObservationTracking {
            _ = tabs.selectedTab
            for tab in tabs.fileTabs { _ = tab.fileURL }
        } onChange: { [weak self] in
            Task { @MainActor in
                guard let self else { return }
                self.window?.invalidateRestorableState()
                self.keepRestorableStateUpToDate()
            }
        }
    }

    // MARK: Writing and reading the tabs

    func window(_ window: NSWindow, willEncodeRestorableState state: NSCoder) {
        let fileTabs = tabs.fileTabs.compactMap { tab in SavedTab(tab).map { (tab, $0) } }
        let saved = SavedTabs(tabs: fileTabs.map(\.1),
                              chosen: fileTabs.firstIndex { $0.0 === tabs.selectedTab })
        guard let data = try? PropertyListEncoder().encode(saved) else { return }
        state.encode(data as NSData, forKey: Self.savedTabsKey)
    }

    func window(_ window: NSWindow, didDecodeRestorableState state: NSCoder) {
        guard let data = state.decodeObject(of: NSData.self, forKey: Self.savedTabsKey) as Data?,
              let saved = try? PropertyListDecoder().decode(SavedTabs.self, from: data) else { return }
        // All of them, even past the limit when the Finder opened a file first: a tab left out would
        // be lost, and with it a new document never saved.
        let opened = OpenFileLimit.withoutLimit { saved.tabs.map(reopen) }
        // The tab chosen, or the Lounge's if its file could not be opened again.
        select(saved.chosen.flatMap { opened.indices.contains($0) ? opened[$0] : nil })
    }

    /// Opens a tab's file again as a tab of this window. A file that cannot be found or read any
    /// more is left out without a word, and the other tabs still come back. A file that is open
    /// already (opened from the Finder at launch, say) stays in the tab it is in.
    private func reopen(_ saved: SavedTab) -> FileTab? {
        let controller = NSDocumentController.shared
        switch saved {
        case .file(let bookmark):
            guard let url = OpenHistory.resolve(bookmark)?.url, !OpenHistory.isInTrash(url),
                  controller.document(for: url) == nil else { return nil }
            let isAccessing = url.startAccessingSecurityScopedResource()
            guard let type = try? controller.typeForContents(of: url),
                  let document = try? controller.makeDocument(withContentsOf: url, ofType: type) as? TabbedDocument else {
                if isAccessing { url.stopAccessingSecurityScopedResource() }
                return nil
            }
            // Kept until the document closes, as for a file opened from the Lounge.
            if isAccessing { document.keepAccess(to: url) }
            return addReopened(document)
        case .newDocument(let path):
            // Never saved: its changes are in AppKit's autosave folder in the app's container.
            let contents = URL(fileURLWithPath: path)
            guard let type = try? controller.typeForContents(of: contents),
                  let document = try? controller.makeDocument(for: nil, withContentsOf: contents, ofType: type)
                    as? TabbedDocument else { return nil }
            return addReopened(document)
        }
    }

    private func addReopened(_ document: TabbedDocument) -> FileTab {
        NSDocumentController.shared.addDocument(document)
        // Before the tab's view is made, which notes the opening.
        document.tab.isReopenedAfterQuit = true
        add(document.tab)
        return document.tab
    }
}

/// A window's tabs as kept for after Quit, left to right, and which was chosen (nil: the Lounge's).
private struct SavedTabs: Codable {
    var tabs: [SavedTab]
    var chosen: Int?
}

/// One file tab as kept for after Quit.
private enum SavedTab: Codable {
    /// A saved file, by a security-scoped bookmark: the app's sandbox lets it open the file again
    /// with that, as the Lounge does.
    case file(bookmark: Data)
    /// A new document never saved, by where AppKit autosaved it.
    case newDocument(autosavedPath: String)

    /// Nil for a tab that cannot be kept: a new document with nothing written yet.
    @MainActor
    init?(_ tab: FileTab) {
        if let url = tab.document?.fileURL {
            guard let bookmark = OpenHistory.bookmark(for: url) else { return nil }
            self = .file(bookmark: bookmark)
        } else if let autosaved = tab.document?.autosavedContentsFileURL {
            self = .newDocument(autosavedPath: autosaved.path)
        } else {
            return nil
        }
    }
}

/// Carries a window made on the main actor to AppKit's completion handler.
private struct UncheckedWindow: @unchecked Sendable {
    let window: NSWindow?
}
#endif
