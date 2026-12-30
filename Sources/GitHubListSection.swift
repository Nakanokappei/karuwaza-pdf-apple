import SwiftUI

/// What a list from GitHub says about itself in the Lounge.
struct GitHubListWords {
    let title: LocalizedStringKey
    /// Why there is nothing in it.
    let none: LocalizedStringKey
    /// When an earlier list was read, which is said when a newer one could not be.
    let readTime: (Date) -> LocalizedStringKey
    /// The button that shows all of them, with their number, and the one that shows a few again.
    let showAll: (Int) -> LocalizedStringKey
    let showFewer: LocalizedStringKey
}

/// The section that Release Notes and Discussions share in the Lounge's list: a few entries, or all once
/// they are asked for. It only shows what the list holds; `LoungeView` has it read from GitHub. If that
/// fails, the entries read before stay, with the reason above them, or the reason stands alone. A link to
/// the same list on GitHub is there in every case.
struct GitHubListSection<Item: Decodable & Sendable, Entry: Identifiable, Top: View, Row: View>: View {
    let words: GitHubListWords
    let list: GitHubList<Item>
    /// What of the list is shown, in its order. Nil while there is no list.
    let entries: [Entry]?
    /// How many are shown at first.
    let fewCount: Int
    /// The list for a browser.
    let webURL: URL
    /// What comes above the entries.
    @ViewBuilder var top: Top
    @ViewBuilder let row: (Entry) -> Row
    @State private var showsAll = false

    var body: some View {
        Section(words.title) {
            Group {
                if let failure = list.failure { notice(of: failure) }
                if let entries {
                    top
                    ForEach(showsAll ? entries : Array(entries.prefix(fewCount))) { row($0) }
                    if entries.isEmpty {
                        Text(words.none).foregroundStyle(.secondary)
                    } else if entries.count > fewCount {
                        Button(showsAll ? words.showFewer : words.showAll(entries.count)) { showsAll.toggle() }
                            .buttonStyle(.borderless)
                    }
                } else if list.failure == nil {
                    ProgressView()
                        .controlSize(.small)
                        .accessibilityLabel("Reading from GitHub")
                        .frame(maxWidth: .infinity)
                }
                Link("Open on GitHub", destination: webURL)
            }
            // The list selects files.
            .selectionDisabled()
        }
    }

    private func notice(of failure: GitHubFailure) -> some View {
        Label {
            VStack(alignment: .leading, spacing: 4) {
                Text(verbatim: failure.reason)
                if entries != nil, let time = list.readTime {
                    Text(words.readTime(time))
                }
            }
        } icon: {
            Image(systemName: "exclamationmark.triangle")
        }
        .foregroundStyle(.secondary)
        .accessibilityElement(children: .combine)
    }
}
