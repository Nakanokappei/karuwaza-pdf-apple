import SwiftUI

// Developer Community in the Lounge: Release Notes and Discussions. They come after the documents, as the last
// sections of its list, so that the Lounge is also where one sees what others do with the app.

extension LoungeView {
    /// Release Notes and Discussions, under a heading that sets them apart from the person's documents. Its
    /// words and its sign for code also tell those who only want to use the app that they can stop here. They
    /// make room while there is a search.
    @ViewBuilder
    var communitySections: some View {
        if !isSearching && (showsReleaseNotes || showsDiscussions) {
            // A section of its own, or on macOS the heading would belong to the files above it.
            Section {
                communityHeading
                    .listRowBackground(Color.clear)
                    .listRowSeparator(.hidden)
                    // The list selects files.
                    .selectionDisabled()
            }
            if showsReleaseNotes { ReleaseNotesSection() }
            if showsDiscussions { DiscussionsSection() }
        }
    }

    /// In the form of the Lounge's own name: the words, then a picture in the regular weight. It ranks below
    /// that name and above the headings of the two lists.
    private var communityHeading: some View {
        VStack(alignment: .leading, spacing: 16) {
            Divider()
            HStack(spacing: 8) {
                Text("Developer Community")
                    .accessibilityAddTraits(.isHeader)
                Image(systemName: "chevron.left.forwardslash.chevron.right")
                    .fontWeight(.regular)
                    .accessibilityHidden(true)
            }
            .font(.title2.bold())
        }
        .padding(.top, 16)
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
    /// Whether it also counts as shown while windows of other apps cover it (macOS).
    var countsWhileCovered = false
    let action: () -> Void

    #if os(macOS)
    func body(content: Content) -> some View {
        content.background { ShownActionView(countsWhileCovered: countsWhileCovered, action: action).accessibilityHidden(true) }
    }

    private struct ShownActionView: NSViewRepresentable {
        let countsWhileCovered: Bool
        let action: () -> Void

        func makeNSView(context: Context) -> ShownObserver { ShownObserver() }
        func updateNSView(_ view: ShownObserver, context: Context) {
            (view.countsWhileCovered, view.action) = (countsWhileCovered, action)
        }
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
    var countsWhileCovered = false
    var action: () -> Void = {}

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        let center = NotificationCenter.default
        center.removeObserver(self)
        guard let window else { return }
        // Also comes as a window first shows, and as one is uncovered.
        center.addObserver(self, selector: #selector(mayBeShown), name: NSWindow.didChangeOcclusionStateNotification, object: window)
        center.addObserver(self, selector: #selector(mayBeShown), name: NSWindow.didBecomeKeyNotification, object: window)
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
            guard let self, !isHiddenOrHasHiddenAncestor, let window,
                  countsWhileCovered ? window.isVisible : window.occlusionState.contains(.visible) else { return }
            action()
        }
    }
}
#endif
