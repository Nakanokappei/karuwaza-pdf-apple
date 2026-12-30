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
/// Opening it is what reads them from GitHub.
struct ReleaseNotesSheet: View {
    var list = GitHubList.releaseNotes
    /// Whether the list has been looked for since the sheet opened.
    @State private var isLoaded = false
    @Environment(\.dismiss) private var dismiss

    private static let webURL = GitHubRepository.webURL.appending(path: "releases")

    var body: some View {
        SheetFrame("Release Notes", confirm: "Done", minimumSize: CGSize(width: 480, height: 480), hasCancel: false) {
            dismiss()
        } content: {
            if let releases = list.releases, !releases.isEmpty {
                notes(of: releases)
            } else if let failure = list.failure, isLoaded {
                unavailable("Release Notes Not Available", reason: Text(verbatim: failure.reason))
            } else if isLoaded {
                unavailable("No Release Notes", reason: Text("No version has been published on GitHub yet."))
            } else {
                ProgressView()
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .task {
            await list.load()
            isLoaded = true
        }
    }

    private func notes(of releases: [Release]) -> some View {
        Form {
            // Above the versions: they may be older than what is published by now.
            if let failure = list.failure, isLoaded {
                Section {
                    Label {
                        VStack(alignment: .leading, spacing: 4) {
                            Text(verbatim: failure.reason)
                            if let time = list.readTime {
                                Text("These release notes were read on \(time.formatted(date: .abbreviated, time: .shortened)).")
                                    .foregroundStyle(.secondary)
                            }
                        }
                    } icon: {
                        Image(systemName: "exclamationmark.triangle")
                    }
                    .accessibilityElement(children: .combine)
                }
            }
            ForEach(releases) { release in
                Section {
                    VStack(alignment: .leading, spacing: 12) {
                        heading(of: release)
                        MarkdownText(release.notes ?? "")
                    }
                    .padding(.vertical, 4)
                }
            }
            Section { linkToGitHub }
        }
        .formStyle(.grouped)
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

    private func unavailable(_ title: LocalizedStringKey, reason: Text) -> some View {
        ContentUnavailableView {
            Label(title, systemImage: "newspaper")
        } description: {
            reason
        } actions: {
            linkToGitHub
        }
        // Or the Mac's sheet, taller than this, would have its title in the middle.
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private var linkToGitHub: some View {
        Link("Open on GitHub", destination: Self.webURL)
    }
}
