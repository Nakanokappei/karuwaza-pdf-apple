import SwiftUI

/// A version of the app as published on GitHub, with what changed in it.
struct Release: Decodable, Identifiable, Equatable, Sendable {
    let id: Int
    let tag: String
    /// Whether it is not published yet.
    let isDraft: Bool
    let publishedTime: Date?
    /// What changed, in Markdown.
    let notes: String?

    private enum CodingKeys: String, CodingKey {
        case id
        case tag = "tag_name"
        case isDraft = "draft"
        case publishedTime = "published_at"
        case notes = "body"
    }

    /// The version as the app itself says it: the tag "v0.3.0" is version 0.3.0.
    var version: String { tag.hasPrefix("v") ? String(tag.dropFirst()) : tag }

    /// Whether this is the version of the app that is running.
    func isInUse(appVersion: String? = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String) -> Bool {
        version == appVersion
    }
}

extension GitHubList where Item == Release {
    /// The list the app uses.
    static let releaseNotes = GitHubList("releases")

    /// The published versions, as GitHub orders them: newest first.
    var releases: [Release]? { items?.filter { !$0.isDraft } }
}

/// Release Notes: the versions of the app with their dates and changes, and a mark on the one in use.
struct ReleaseNotesSheet: View {
    var list = GitHubList.releaseNotes

    private static let words = GitHubListWords(
        title: "Release Notes", symbol: "newspaper",
        notAvailable: "Release Notes Not Available",
        none: "No Release Notes", noneReason: "No version has been published on GitHub yet.",
        readTime: { "These release notes were read on \($0.formatted(date: .abbreviated, time: .shortened))." })

    var body: some View {
        GitHubListSheet(words: Self.words, list: list, entries: list.releases, webURL: GitHubRepository.webURL.appending(path: "releases")) { releases in
            ForEach(releases) { release in
                Section {
                    VStack(alignment: .leading, spacing: 12) {
                        heading(of: release)
                        MarkdownText(release.notes ?? "")
                    }
                    .padding(.vertical, 4)
                }
            }
        }
    }

    private func heading(of release: Release) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            HStack(spacing: 8) {
                Text(verbatim: release.version)
                    .font(.title2.bold())
                if release.isInUse() {
                    Text("In Use")
                        .font(.caption.bold())
                        .padding(.horizontal, 8)
                        .padding(.vertical, 3)
                        .foregroundStyle(Color.accentColor)
                        .background(Color.accentColor.opacity(0.15), in: Capsule())
                }
            }
            if let time = release.publishedTime {
                Text(time, format: .dateTime.year().month().day())
                    .foregroundStyle(.secondary)
            }
        }
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(.isHeader)
    }
}
