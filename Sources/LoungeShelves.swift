import SwiftUI

// The shelves above the list of the Lounge.

/// What each shelf holds.
enum Shelf {
    case continueReading, oftenOpenedAtThisTime, oftenOpenedLately

    var title: LocalizedStringKey {
        switch self {
        case .continueReading: "Continue Reading"
        case .oftenOpenedAtThisTime: "Often Opened at This Time"
        case .oftenOpenedLately: "Often Opened Lately"
        }
    }
}

/// A file selected on a shelf, on macOS.
struct ShelfSelection: Equatable {
    let shelf: Shelf
    let file: OpenedFile.ID
}

extension LoungeView {
    /// The shelves shown, with their files. An empty shelf is not shown, and none is while only some of the
    /// files are listed. A file is only on the first shelf that has it. On iOS there is none while files are being
    /// chosen, which is done in the list: it has all of them then.
    func shelves(now: Date) -> [(shelf: Shelf, files: [OpenedFile])] {
        guard !isSearching, !isNarrowedDown, !listedFiles.isEmpty else { return [] }
        #if os(iOS)
        guard !isSelecting else { return [] }
        #endif
        let toContinue = showsContinueReading ? history.filesToContinueReading() : []
        var shownAbove = Set(toContinue.map(\.id))
        let atThisTime = showsOftenOpenedAtThisTime ? history.oftenOpenedAtThisTime(now: now, shownAbove: shownAbove) : []
        shownAbove.formUnion(atThisTime.map(\.id))
        let lately = showsOftenOpenedLately ? history.oftenOpenedLately(now: now, shownAbove: shownAbove) : []
        let shelves: [(shelf: Shelf, files: [OpenedFile])] = [
            (.continueReading, toContinue), (.oftenOpenedAtThisTime, atThisTime), (.oftenOpenedLately, lately),
        ]
        return shelves.filter { !$0.files.isEmpty }
    }

    /// The files of the list without those on the shelves above it. Not for the files of a chosen folder: whoever
    /// opens a folder looks for everything in it.
    func filesBelowShelves(now: Date) -> [OpenedFile] {
        let onShelves = Set(shelves(now: now).flatMap(\.files).map(\.id))
        return listedFiles.filter { !onShelves.contains($0.id) }
    }

    /// The shelves above the list.
    @ViewBuilder
    func shelfRows(now: Date) -> some View {
        let shelves = shelves(now: now)
        // Over all shelves, as they are looked at together.
        let sharingAName = OpenHistory.filesSharingAName(shelves.flatMap(\.files))
        ForEach(shelves, id: \.shelf) { shelf, files in
            #if os(macOS)
            LoungeShelf(title: shelf.title, files: files, showsPages: shelf == .continueReading, sharingAName: sharingAName,
                        open: { open($0) }, commands: commands,
                        selectedFile: shelfSelection.flatMap { $0.shelf == shelf ? $0.file : nil },
                        select: { selectOnShelf($0, shelf, $1) })
            #else
            LoungeShelf(title: shelf.title, files: files, showsPages: shelf == .continueReading, sharingAName: sharingAName,
                        open: { open($0) }, commands: commands)
            #endif
        }
    }
}

/// A row of documents, side by side as their first pages, each with its name below. A tap opens
/// one, and on macOS a double click. Each has the marks and the menu of the list, where it is not shown again.
private struct LoungeShelf: View {
    let title: LocalizedStringKey
    let files: [OpenedFile]
    /// Whether each shows the page it was read to.
    var showsPages = false
    /// The files that need their folder to be told from another one on the shelves.
    let sharingAName: Set<OpenedFile.ID>
    let open: (OpenedFile) -> Void
    let commands: LoungeFileCommands
    #if os(macOS)
    let selectedFile: OpenedFile.ID?
    let select: (OpenedFile, LoungeClick) -> Void
    #endif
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
                #if os(macOS)
                let isSelected = file.id == selectedFile
                LoungePictureButton(file: file, open: { open(file) }, files: { [file] }, commands: commands,
                                    isSelected: isSelected, select: { select(file, $0) }) {
                    picture(of: file).background(PictureSelectionMark(isShown: isSelected))
                }
                #else
                LoungePictureButton(file: file, open: { open(file) }, files: { [file] }, commands: commands) { picture(of: file) }
                #endif
            }
        }
    }

    private func picture(of file: OpenedFile) -> some View {
        VStack(spacing: 4) {
            FirstPagePicture(file: file, isMissing: false, isOpen: openPaths.contains(file.path), showsMarks: true)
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
