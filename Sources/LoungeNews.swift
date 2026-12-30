import SwiftUI

// Release Notes and Discussions in the Lounge: they come after the documents, as the last sections of its
// list, so that the Lounge is also where one sees what others do with the app.

extension LoungeView {
    /// Release Notes and Discussions. They make room while there is a search.
    @ViewBuilder
    var newsSections: some View {
        if !isSearching {
            if showsReleaseNotes { ReleaseNotesSection() }
            if showsDiscussions { DiscussionsSection() }
        }
    }

    /// Has the two lists read from GitHub, each at most once an hour (`GitHubList`). One that is not shown is
    /// not asked for.
    func readNews() {
        if showsReleaseNotes { Task { await GitHubList.releaseNotes.load() } }
        if showsDiscussions { Task { await GitHubList.discussions.load() } }
    }
}

/// Does something each time the person has the view before them: when it comes on screen, and when they come
/// back to it from another app.
struct ShownAction: ViewModifier {
    let action: () -> Void

    #if os(macOS)
    func body(content: Content) -> some View {
        content.background { ShownActionView(action: action).accessibilityHidden(true) }
    }

    private struct ShownActionView: NSViewRepresentable {
        let action: () -> Void

        func makeNSView(context: Context) -> ShownObserver { ShownObserver() }
        func updateNSView(_ view: ShownObserver, context: Context) { view.action = action }
    }
    #else
    func body(content: Content) -> some View {
        content
            .onAppear(perform: action)
            .onReceive(NotificationCenter.default.publisher(for: UIApplication.didBecomeActiveNotification)) { _ in action() }
    }
    #endif
}

#if os(macOS)
/// Tells when it is shown. SwiftUI's `onAppear` is not enough on the Mac: every window has a Lounge from the
/// start, hidden behind the tab of a document, and there it appears without anybody seeing it.
final class ShownObserver: NSView {
    var action: () -> Void = {}

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        let center = NotificationCenter.default
        center.removeObserver(self)
        guard let window else { return }
        // Also comes as a window first shows, and as one is uncovered.
        center.addObserver(self, selector: #selector(mayBeShown), name: NSWindow.didChangeOcclusionStateNotification, object: window)
        center.addObserver(self, selector: #selector(mayBeShown), name: NSApplication.didBecomeActiveNotification, object: nil)
        mayBeShown()
    }

    override func viewDidUnhide() {
        super.viewDidUnhide()
        mayBeShown()
    }

    /// On the next turn: a window made for a document has its Lounge's tab chosen for a moment before.
    @objc private func mayBeShown() {
        DispatchQueue.main.async { [weak self] in
            guard let self, !isHiddenOrHasHiddenAncestor, window?.occlusionState.contains(.visible) == true else { return }
            action()
        }
    }
}
#endif
