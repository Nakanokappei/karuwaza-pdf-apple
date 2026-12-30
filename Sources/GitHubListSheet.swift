import SwiftUI

/// What a sheet with a list from GitHub says about its own list.
struct GitHubListWords {
    let title: LocalizedStringKey
    /// The symbol of the button that opens the sheet, shown again where there is no list.
    let symbol: String
    /// The title while the list cannot be read, and the one while there is nothing in it, with the reason.
    let notAvailable: LocalizedStringKey
    let none: LocalizedStringKey
    let noneReason: LocalizedStringKey
    /// When an earlier list was read, which is said when a newer one could not be.
    let readTime: (Date) -> LocalizedStringKey
}

/// The sheet that Release Notes and Discussions share. Opening it is what reads the list from GitHub.
/// If that fails, the list read before is shown with the reason, or the reason alone; a link to the
/// same list on GitHub is there in every case.
struct GitHubListSheet<Item: Decodable & Sendable, Entry, Sections: View>: View {
    let words: GitHubListWords
    let list: GitHubList<Item>
    /// What of the list is shown, in its order. Nil while there is no list.
    let entries: [Entry]?
    /// The list for a browser.
    let webURL: URL
    /// The entries as sections of a form.
    @ViewBuilder let sections: ([Entry]) -> Sections
    /// Whether the list has been looked for since the sheet opened.
    @State private var isLoaded = false
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        SheetFrame(words.title, confirm: "Done", minimumSize: CGSize(width: 480, height: 480), hasCancel: false) {
            dismiss()
        } content: {
            if let entries, !entries.isEmpty {
                Form {
                    // Above the entries: they may be older than what is on GitHub by now.
                    if let failure = list.failure, isLoaded {
                        Section { notice(of: failure) }
                    }
                    sections(entries)
                    Section { linkToGitHub }
                }
                .formStyle(.grouped)
            } else if let failure = list.failure, isLoaded {
                unavailable(words.notAvailable, reason: Text(verbatim: failure.reason))
            } else if isLoaded {
                unavailable(words.none, reason: Text(words.noneReason))
            } else {
                ProgressView()
                    .accessibilityLabel("Reading from GitHub")
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .task {
            await list.load()
            isLoaded = true
            // Said aloud, as the reason comes after the sheet has opened, and above an earlier list.
            if let failure = list.failure { AccessibilityNotification.Announcement(failure.reason).post() }
        }
    }

    private func notice(of failure: GitHubFailure) -> some View {
        Label {
            VStack(alignment: .leading, spacing: 4) {
                Text(verbatim: failure.reason)
                if let time = list.readTime {
                    Text(words.readTime(time))
                        .foregroundStyle(.secondary)
                }
            }
        } icon: {
            Image(systemName: "exclamationmark.triangle")
        }
        .accessibilityElement(children: .combine)
    }

    private func unavailable(_ title: LocalizedStringKey, reason: Text) -> some View {
        ContentUnavailableView {
            Label(title, systemImage: words.symbol)
        } description: {
            reason
        } actions: {
            linkToGitHub
        }
        // Or the Mac's sheet, taller than this, would have its title in the middle.
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private var linkToGitHub: some View {
        Link("Open on GitHub", destination: webURL)
    }
}
