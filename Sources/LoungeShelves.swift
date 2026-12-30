import SwiftUI

// The shelves above the list of the Lounge.

extension LoungeView {
    /// The shelves above the list. An empty shelf is not shown.
    @ViewBuilder
    func shelves(now: Date) -> some View {
        let toContinue = showsContinueReading ? history.filesToContinueReading() : []
        let atThisTime = showsOftenOpenedAtThisTime ? history.oftenOpenedAtThisTime(now: now) : []
        let lately = showsOftenOpenedLately ? history.oftenOpenedLately(now: now) : []
        // Over all shelves, as they are looked at together.
        let sharingAName = OpenHistory.filesSharingAName(toContinue + atThisTime + lately)
        if !toContinue.isEmpty {
            LoungeShelf(title: "Continue Reading", files: toContinue, showsPages: true, sharingAName: sharingAName,
                        open: { open($0) }, commands: commands)
        }
        if !atThisTime.isEmpty {
            LoungeShelf(title: "Often Opened at This Time", files: atThisTime, sharingAName: sharingAName, open: { open($0) }, commands: commands)
        }
        if !lately.isEmpty {
            LoungeShelf(title: "Often Opened Lately", files: lately, sharingAName: sharingAName, open: { open($0) }, commands: commands)
        }
    }
}

/// A row of documents, side by side as their first pages, each with its name below. Choosing one
/// opens it. The marks and the menu of the list are not repeated here: the same documents are in
/// the list below.
private struct LoungeShelf: View {
    let title: LocalizedStringKey
    let files: [OpenedFile]
    /// Whether each shows the page it was read to.
    var showsPages = false
    /// The files that need their folder to be told from another one on the shelves.
    let sharingAName: Set<OpenedFile.ID>
    let open: (OpenedFile) -> Void
    let commands: LoungeFileCommands
    /// Wider with larger text, or nothing would be left of the names.
    @ScaledMetric(relativeTo: .caption) private var itemWidthPt: CGFloat = 60
    @Environment(\.folderPlaces) private var folderPlaces
    @Environment(\.openPaths) private var openPaths

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            // Looks like the heading of the list below it, and is read as a heading too.
            Text(title)
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(.secondary)
                .accessibilityAddTraits(.isHeader)
            #if os(iOS)
            // An iPhone, or larger text, may not have room for all of them: they are slid along.
            // The mark of an open document sticks out above its picture, where this would cut it off.
            ScrollView(.horizontal, showsIndicators: false) { shelf.padding(.top, 4) }
                .padding(.top, -4)
            #else
            shelf
            #endif
        }
        .padding(.vertical, 4)
    }

    private var shelf: some View {
        HStack(alignment: .top, spacing: 8) {
            ForEach(files) { file in
                LoungePictureButton(file: file, open: { open(file) }, files: { [file] }, commands: commands) { picture(of: file) }
            }
        }
    }

    private func picture(of file: OpenedFile) -> some View {
        VStack(spacing: 4) {
            FirstPagePicture(file: file, isMissing: false, isOpen: openPaths.contains(file.path))
            if showsPages, let fraction = file.readFraction { ReadingProgress(fraction: fraction) }
            Text(verbatim: file.name)
                // Read out before the mark on the picture above it.
                .accessibilitySortPriority(1)
                .font(.caption)
                .lineLimit(1)
                .truncationMode(.middle)
            if showsPages, let page = file.lastPageIndex, let count = file.pageCount {
                // Without the word of the list's rows, for which there is no room.
                Text(verbatim: "\(page + 1) / \(count)")
                    .font(.caption2)
                    .monospacedDigit()
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .accessibilityLabel(Text("Page \(page + 1) of \(count)"))
            }
            if sharingAName.contains(file.id) {
                // Without the folder symbol of the list's rows, which would leave the name no room. For the
                // same reason where the folder is has a line of its own.
                Group {
                    Text(verbatim: file.folder.name)
                    if let place = folderPlaces[file.folder.path] { Text(verbatim: place) }
                }
                .font(.caption2)
                .foregroundStyle(.secondary)
                .lineLimit(1)
                .truncationMode(.middle)
            }
        }
        .frame(width: itemWidthPt)
        .contentShape(Rectangle())
    }
}
