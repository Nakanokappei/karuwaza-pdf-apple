import SwiftUI

extension Bundle {
    /// The app's version as people see it, such as "0.5.0", without the build number.
    var appVersion: String? { infoDictionary?["CFBundleShortVersionString"] as? String }
}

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
    func isInUse(appVersion: String? = Bundle.main.appVersion) -> Bool {
        version == appVersion
    }
}

extension GitHubList where Item == Release {
    /// The list the app uses.
    static let releaseNotes = GitHubList("releases")

    /// The published versions, as GitHub orders them: newest first.
    var releases: [Release]? { items?.filter { !$0.isDraft } }
}

/// Release Notes in the Lounge: the versions of the app with their dates, and a mark on the one in use.
/// Choosing a version shows what changed in it below it, and choosing it again puts that away.
struct ReleaseNotesSection: View {
    var list = GitHubList.releaseNotes
    /// The versions whose changes are shown.
    @State private var openReleases: Set<Release.ID> = []

    private static let words = GitHubListWords(
        title: "Release Notes", none: "No version has been published on GitHub yet.",
        readTime: { "These release notes were read on \($0.formatted(date: .abbreviated, time: .shortened))." },
        showAll: { "Show All \($0) Versions" }, showFewer: "Show Fewer Versions")

    var body: some View {
        GitHubListSection(words: Self.words, list: list, entries: list.releases, fewCount: 3,
                          webURL: GitHubRepository.webURL.appending(path: "releases")) {} row: { release in
            let isOpen = openReleases.contains(release.id)
            Button { openReleases.formSymmetricDifference([release.id]) } label: { heading(of: release, isOpen: isOpen) }
                .buttonStyle(.plain)
                .accessibilityElement(children: .combine)
                .accessibilityValue(isOpen ? Text("Expanded") : Text("Collapsed"))
            if isOpen { MarkdownText(release.notes ?? "").padding(.vertical, 4) }
        }
    }

    private func heading(of release: Release, isOpen: Bool) -> some View {
        HStack(spacing: 8) {
            // Side by side where they fit, and one below the other with larger text.
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 8) { nameAndDate(of: release) }
                VStack(alignment: .leading, spacing: 4) { nameAndDate(of: release) }
            }
            Spacer(minLength: 0)
            Image(systemName: isOpen ? "chevron.down" : "chevron.forward")
                .font(.footnote)
                .foregroundStyle(.secondary)
                .frame(minWidth: 14)
                .accessibilityHidden(true)
        }
        .padding(.vertical, 4)
        // The empty space belongs to the button as well.
        .contentShape(Rectangle())
    }

    @ViewBuilder
    private func nameAndDate(of release: Release) -> some View {
        Text(verbatim: release.version)
            .font(.headline)
        if release.isInUse() {
            Text("In Use")
                .font(.caption.bold())
                .padding(.horizontal, 8)
                .padding(.vertical, 3)
                .foregroundStyle(Color.accentColor)
                .background(Color.accentColor.opacity(0.15), in: Capsule())
        }
        if let time = release.publishedTime {
            Text(time, format: .dateTime.year().month().day())
                .foregroundStyle(.secondary)
        }
    }
}
