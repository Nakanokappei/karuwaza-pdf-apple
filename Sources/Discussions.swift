import SwiftUI

/// A discussion about the app on GitHub, as the list shows it. What it says is read in the browser.
///
/// Only the number and the title must be there. The rest may be missing without the list being lost:
/// GitHub gives no author, for one, when the account is gone.
struct Discussion: Decodable, Identifiable, Equatable, Sendable {
    struct Category: Decodable, Equatable, Sendable {
        let name: String
    }

    struct Author: Decodable, Equatable, Sendable {
        let login: String
    }

    let number: Int
    /// Written by anybody, so it is shown as plain text and never read as Markdown.
    let title: String
    let category: Category?
    let author: Author?
    let commentCount: Int?
    let updatedTime: Date?

    var id: Int { number }

    private enum CodingKeys: String, CodingKey {
        case number, title, category
        case author = "user"
        case commentCount = "comments"
        case updatedTime = "updated_at"
    }

    /// Its page for a browser. It is made from the number, inside the app's own repository, and not taken
    /// from the answer's `html_url`: that way no answer can send the person anywhere else, and the page is
    /// still found, by GitHub's redirect, if the repository is ever renamed.
    var webURL: URL { GitHubRepository.discussionsURL.appending(path: String(number)) }
}

extension GitHubRepository {
    static let discussionsURL = webURL.appending(path: "discussions")
    /// Where GitHub asks for the category of a new discussion, after signing in.
    static let newDiscussionURL = discussionsURL.appending(path: "new/choose")
}

extension GitHubList where Item == Discussion {
    /// The list the app uses. GitHub gives the oldest first and does not follow a wish for another order
    /// (tried in December 2026), so as many as it gives at once are asked for. Past 100 discussions the
    /// newest would be missing here.
    static let discussions = GitHubList("discussions", itemsPerPage: 100)

    /// The discussions, the one updated last first.
    var discussions: [Discussion]? {
        items?.sorted { ($0.updatedTime ?? .distantPast, $0.number) > ($1.updatedTime ?? .distantPast, $1.number) }
    }
}

/// Discussions: what people write about the app on GitHub, as a list. Reading one and writing a new one
/// happen in the browser.
struct DiscussionsSheet: View {
    var list = GitHubList.discussions

    private static let words = GitHubListWords(
        title: "Discussions", symbol: "bubble.left.and.bubble.right",
        notAvailable: "Discussions Not Available",
        none: "No Discussions", noneReason: "Nobody has started a discussion on GitHub yet.",
        readTime: { "This list was read on \($0.formatted(date: .abbreviated, time: .shortened))." })

    var body: some View {
        GitHubListSheet(words: Self.words, list: list, entries: list.discussions, webURL: GitHubRepository.discussionsURL) { discussions in
            // Above the list, which can be long.
            Section {
                Link(destination: GitHubRepository.newDiscussionURL) {
                    Label("New Discussion", systemImage: "square.and.pencil")
                }
            }
            Section {
                ForEach(discussions) { DiscussionRow(discussion: $0) }
            }
        }
    }
}

/// A discussion in the list. Choosing it opens its page in the browser.
private struct DiscussionRow: View {
    let discussion: Discussion
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    var body: some View {
        Link(destination: discussion.webURL) {
            HStack(spacing: 12) {
                VStack(alignment: .leading, spacing: 4) {
                    Text(verbatim: discussion.title)
                        .foregroundStyle(Color.primary)
                    // On one line where it fits, as on the Mac, else on two, and at the largest text sizes
                    // one below the other.
                    ViewThatFits(in: .horizontal) {
                        HStack(spacing: 12) { origin; activity }
                        VStack(alignment: .leading, spacing: 2) {
                            HStack(spacing: 12) { origin }
                            HStack(spacing: 12) { activity }
                        }
                        VStack(alignment: .leading, spacing: 2) { origin; activity }
                    }
                    .font(.callout)
                    .foregroundStyle(Color.secondary)
                }
                .multilineTextAlignment(.leading)
                Spacer(minLength: 0)
                // At the largest text sizes the words need its room.
                if !dynamicTypeSize.isAccessibilitySize {
                    Image(systemName: "arrow.up.forward")
                        .foregroundStyle(Color.secondary)
                        .accessibilityHidden(true)
                }
            }
            // The empty part of the row opens it as well.
            .contentShape(Rectangle())
        }
        .accessibilityElement(children: .combine)
    }

    @ViewBuilder
    private var origin: some View {
        // Read aloud after the title, the bare names would not tell what they are.
        if let category = discussion.category {
            Text(verbatim: category.name).accessibilityLabel("Category: \(category.name)")
        }
        if let author = discussion.author {
            Text(verbatim: author.login).accessibilityLabel("Author: \(author.login)")
        }
    }

    @ViewBuilder
    private var activity: some View {
        if let count = discussion.commentCount { Text("\(count) comments") }
        if let time = discussion.updatedTime {
            Text("Updated \(time.formatted(date: .abbreviated, time: .omitted))")
        }
    }
}
