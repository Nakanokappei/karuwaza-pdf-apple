import QuickLookThumbnailing
import SwiftUI

/// One document in the Lounge: its first page, its name, when it was last opened, and whether it is
/// starred or pinned. Anywhere but on its star and pin, a tap opens it, and on macOS a double click.
struct LoungeRow: View {
    private let history = OpenHistory.shared
    let file: OpenedFile
    let isMissing: Bool
    /// Whether the row names the folder the file is in. Right below that folder it need not.
    var showsFolder = true
    /// The opening shown: the last one, or while the list has the files of one day, the last one on it.
    var shownTime: Date? = nil
    /// Where the text searched for is in the document, when that is why the row is there.
    var textMatch: SearchableText.Match? = nil
    let searchedWords: SearchedWords
    #if os(iOS)
    /// While files are being chosen, a tap on the row chooses it and does not open it.
    let isSelecting: Bool
    /// Whether the keys of a keyboard are at the row.
    let isAtKeys: Bool
    #endif
    let open: () -> Void
    /// The files that the menu is for: this one, or all that are selected when it is among them.
    let files: () -> [OpenedFile]
    let commands: LoungeFileCommands
    #if os(macOS)
    @State private var isPointedAt = false
    #endif
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @Environment(\.folderPlaces) private var folderPlaces
    @Environment(\.loungeNow) private var now
    @Environment(\.openPaths) private var openPaths
    @Environment(\.shownFileSizes) private var shownFileSizes

    private var isOpen: Bool { openPaths.contains(file.path) }

    var body: some View {
        #if os(macOS)
        HStack(spacing: 10) {
            document
                .modifier(LoungeFileMouse(open: open, files: files))
                // The row names only the folder the file is in; this is the whole way to it.
                .help(file.path)
            // Both are kept in the history.
            if file.isInHistory {
                mark(file.isStarred ? "Remove Star" : "Add Star", "star", isSet: file.isStarred, color: .yellow) {
                    history.toggleStar(file)
                }
                mark(file.isPinned ? "Unpin" : "Pin", "pin", isSet: file.isPinned, color: .accentColor) {
                    history.togglePin(file)
                }
            }
        }
        .contentShape(Rectangle())
        .onHover { isPointedAt = $0 }
        // Everything the row can do, also without a pointer to bring up the star and the pin.
        .contextMenu { LoungeFileMenu(files: files, commands: commands) }
        #else
        Group {
            if isSelecting {
                documentAndMarks
                    .accessibilityElement(children: .combine)
                    .overlay { LoungeRowDrag(files: files).accessibilityHidden(true) }
            } else {
                Button(action: open) { documentAndMarks }
                    .buttonStyle(.plain)
                    .contextMenu { LoungeFileMenu(files: files, commands: commands) }
                    // Around the menu: inside it, the drag would keep the menu from opening.
                    .onDrag { OpenHistory.dragProvider(for: file) }
            }
        }
        // Removing is left to a deliberate tap, as a full slide would remove the row by accident.
        .swipeActions(edge: .trailing, allowsFullSwipe: false) {
            if file.isInHistory {
                actions.remove
                actions.pin.tint(.accentColor)
                actions.star.tint(.yellow)
            }
        }
        .modifier(KeysMark(isAtKeys: isAtKeys))
        // Read out with the row, as the picture shows them.
        .accessibilityValue(Text(markWords))
        #endif
    }

    #if os(iOS)
    /// What sliding the row does, to this file alone.
    private var actions: LoungeFileActions { LoungeFileActions(files: [file], commands: commands) }

    /// With no pointer to bring up the marks, the row shows the ones that are set, and they are set
    /// by sliding the row to the left or by touching and holding it.
    private var documentAndMarks: some View {
        parts {
            document
            if file.isStarred || file.isPinned {
                HStack(spacing: 10) {
                    if file.isStarred { setMark("star.fill", color: .yellow) }
                    if file.isPinned { setMark("pin.fill", color: .accentColor) }
                }
            }
        }
    }

    /// A star or a pin that is set, shown and not pressed.
    private func setMark(_ symbol: String, color: Color) -> some View {
        Image(systemName: symbol)
            .foregroundStyle(color)
            .accessibilityHidden(true)
    }

    /// "Starred, Pinned", or what of it is set.
    private var markWords: String {
        [file.isStarred ? String(localized: "Starred") : nil, file.isPinned ? String(localized: "Pinned") : nil]
            .compactMap { $0 }.joined(separator: ", ")
    }
    #endif

    /// How the parts of the row are placed: side by side, but one above the other at the largest
    /// text sizes, where the picture and the marks would leave the words a few letters a line.
    private var parts: AnyLayout {
        dynamicTypeSize.isAccessibilitySize ? AnyLayout(VStackLayout(alignment: .leading, spacing: 10))
                                            : AnyLayout(HStackLayout(spacing: 10))
    }

    private var document: some View {
        parts {
            FirstPagePicture(file: file, isMissing: isMissing)
                .overlay(alignment: .bottom) {
                    // In the space between the rows, which keep their height.
                    if let fraction = file.readFraction { ReadingProgress(fraction: fraction).offset(y: 5) }
                }
            VStack(alignment: .leading, spacing: 2) {
                Text(verbatim: file.name)
                    // One line of the largest text holds only a few letters.
                    .lineLimit(dynamicTypeSize.isAccessibilitySize ? 3 : 1)
                    .truncationMode(.middle)
                if !file.memo.isEmpty {
                    LoungeMemo(memo: file.memo)
                        .font(.callout)
                        .lineLimit(dynamicTypeSize.isAccessibilitySize ? 5 : 2)
                }
                if isMissing {
                    Text("Not Found")
                        .font(.caption)
                }
                // The page is said only where it is not the first, at which every document starts.
                if showsFolder || lastPageNumber != nil || isOpen || shownFileSizes[file.id] != nil {
                    HStack(spacing: 8) {
                        if isOpen {
                            HStack(spacing: 4) {
                                OpenMark(sidePt: 7)
                                Text("Open Now")
                            }
                            .fixedSize()
                        }
                        if showsFolder { folderName }
                        // With a place found, that page is told instead.
                        if let lastPageNumber, textMatch == nil {
                            // A history from before the number of pages was kept has only the page.
                            Group {
                                if let pageCount = file.pageCount {
                                    Text("Page \(lastPageNumber) of \(pageCount)")
                                } else {
                                    Text("Page \(lastPageNumber)")
                                }
                            }
                            .fixedSize()
                        }
                        if let size = shownFileSizes[file.id] { Text(size, format: .byteCount(style: .file)).fixedSize() }
                    }
                    .font(.caption)
                    .foregroundStyle(.secondary)
                }
                if let textMatch { LoungePlaceFound(match: textMatch, words: searchedWords) }
                #if os(iOS)
                // A phone is too narrow for the name and the date side by side: the date would
                // leave the name a few letters, so it goes under the name.
                if file.isInHistory { openedTime.font(.subheadline) }
                #endif
            }
            if !dynamicTypeSize.isAccessibilitySize { Spacer() }
            #if os(macOS)
            // In a narrow window the name gives way, not the date.
            if file.isInHistory { openedTime.fixedSize() }
            #endif
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .opacity(isMissing ? 0.5 : 1)
        .padding(.vertical, 4)
        // The empty space between the two belongs to the button as well.
        .contentShape(Rectangle())
    }

    /// The folder the file is in: it tells files of the same name apart, and shows why a search for
    /// a folder's name found the file.
    private var folderName: some View {
        HStack(spacing: 4) {
            Image(systemName: "folder")
                .accessibilityHidden(true)
            Text(verbatim: folderWords(file.folder.name, place: folderPlaces[file.folder.path]))
                .lineLimit(dynamicTypeSize.isAccessibilitySize ? 3 : 1)
                .truncationMode(.middle)
        }
    }

    /// The number of the page last read, which opening the file goes on from.
    private var lastPageNumber: Int? {
        file.lastPageIndex.flatMap { $0 > 0 ? $0 + 1 : nil }
    }

    /// When the file was opened, the last time or on the day the list is narrowed down to.
    private var openedTime: some View {
        openedTimeWords(shownTime ?? file.lastOpened, now: now)
            .foregroundStyle(.secondary)
            .monospacedDigit()
    }

    #if os(macOS)
    /// The star or the pin. One that is not set shows only while the row is pointed at, so that the
    /// set ones stand out; its place is kept, so that nothing moves.
    private func mark(_ title: LocalizedStringKey, _ symbol: String, isSet: Bool, color: Color,
                      toggle: @escaping () -> Void) -> some View {
        Button(title, systemImage: isSet ? "\(symbol).fill" : symbol, action: toggle)
            .labelStyle(.iconOnly)
            .buttonStyle(.borderless)
            .foregroundStyle(isSet ? AnyShapeStyle(color) : AnyShapeStyle(.secondary))
            .help(title)
            .opacity(isSet || isPointedAt ? 1 : 0)
    }
    #endif
}

/// "Today at 0:47", "Dec 24 at 1:02", or with the year when that is not this one.
@MainActor
func openedTimeWords(_ time: Date, now: Date) -> Text {
    let hourAndMinute = Date.FormatStyle.dateTime.hour().minute()
    let monthAndDay = hourAndMinute.month().day()
    return switch OpenHistory.daySaid(of: time, now: now, calendar: .current) {
    case .today: Text("Today at \(time, format: hourAndMinute)")
    case .yesterday: Text("Yesterday at \(time, format: hourAndMinute)")
    case .inThisYear: Text(time, format: monthAndDay)
    case .inAnotherYear: Text(time, format: monthAndDay.year())
    }
}

/// The dot of a document that is open now. A row says so in words beside it, which tells what it means
/// where there is only the dot.
private struct OpenMark: View {
    let sidePt: CGFloat

    var body: some View {
        Circle()
            .fill(Color.accentColor)
            .frame(width: sidePt, height: sidePt)
            .accessibilityHidden(true)
    }
}

/// How far a document was read, as a bar under its picture. Read out only where no words beside it
/// say the page.
struct ReadingProgress: View {
    let fraction: Double
    var widthPt = FirstPagePicture.rowSize.width
    var spokenPage: Text?
    private static let heightPt: CGFloat = 3

    var body: some View {
        Capsule()
            .fill(Color.secondary.opacity(0.25))
            .overlay(alignment: .leading) {
                Capsule()
                    .fill(Color.accentColor)
                    // Never less than a dot.
                    .frame(width: max(Self.heightPt, widthPt * fraction))
            }
            .frame(width: widthPt, height: Self.heightPt)
            .accessibilityElement()
            .accessibilityLabel(spokenPage ?? Text(verbatim: ""))
            .accessibilityHidden(spokenPage == nil)
    }
}

extension OpenedFile {
    /// The page a document was left at, as it is read out in place of the bar. Nothing for a document
    /// that has no bar.
    var spokenPage: Text? {
        guard readFraction != nil, let lastPageIndex, let pageCount else { return nil }
        return Text("Page \(lastPageIndex + 1) of \(pageCount)")
    }
}

/// The page with the text searched for, and the words around it.
struct LoungePlaceFound: View {
    let match: SearchableText.Match
    let words: SearchedWords
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Text("Page \(match.pageIndex + 1)")
                .fixedSize()
            Text(wordsAround)
                .lineLimit(dynamicTypeSize.isAccessibilitySize ? 4 : 2)
        }
        .font(.caption)
        .foregroundStyle(.secondary)
        .frame(maxWidth: .infinity, alignment: .leading)
        .contentShape(Rectangle())
    }

    /// The words searched for stand out, also those beside the one the place is about.
    private var wordsAround: AttributedString {
        var text = AttributedString(match.before + match.found + match.after)
        for word in [match.word] + words.toPlace {
            var start = text.startIndex
            while let range = text[start...].range(of: word, options: FindableText.comparing), !range.isEmpty {
                text[range].inlinePresentationIntent = .stronglyEmphasized
                text[range].foregroundColor = .primary
                start = range.upperBound
            }
        }
        return text
    }
}

/// Puts what belongs to a file under its name rather than under its picture. At the largest text sizes
/// the name is under the picture itself.
struct UnderFileName: ViewModifier {
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    func body(content: Content) -> some View {
        content
            .padding(.leading, dynamicTypeSize.isAccessibilitySize ? 0 : 44)
            .contentShape(Rectangle())
    }
}

/// A small picture of a document's first page, made by Quick Look as in the Finder.
///
/// It is made from the file when the row comes on screen, and the app does not keep it. Quick Look draws
/// a padlock for a file that needs a password. A missing file has a plain symbol instead, and so may one
/// that is not downloaded, which is not done for the picture; a cloud says that opening it takes a while.
struct FirstPagePicture: View {
    static let rowSize = CGSize(width: 34, height: 44)

    let file: OpenedFile
    let isMissing: Bool
    var size = Self.rowSize
    /// Whether the picture has the dot of a document that is open now.
    var isOpen = false
    /// Whether it has the star and the pin of the file, which a row shows beside it.
    var showsMarks = false
    @State private var picture: CGImage?
    @State private var isOnlyInCloud = false
    @Environment(\.displayScale) private var displayScale

    var body: some View {
        Group {
            if let picture, !isMissing {
                Image(decorative: picture, scale: displayScale)
                    .resizable()
                    .scaledToFit()
                    .border(.separator)
            } else {
                Image(systemName: "doc")
                    .font(size == Self.rowSize ? .title : .largeTitle)
                    // In the picture's place, which does not grow with the text.
                    .dynamicTypeSize(...DynamicTypeSize.large)
                    .foregroundStyle(.secondary)
                    .accessibilityHidden(true)
            }
        }
        .overlay(alignment: .topTrailing) {
            if isOpen {
                OpenMark(sidePt: 9)
                    .padding(1.5)
                    .background(.white, in: Circle())
                    .offset(x: 4, y: -4)
                    .accessibilityElement()
                    .accessibilityLabel(Text("Open Now"))
            }
        }
        .overlay(alignment: .topLeading) {
            if isOnlyInCloud, !isMissing {
                mark("icloud.and.arrow.down", "Not Downloaded", color: .secondary)
                    .font(.caption2)
                    .padding(2)
                    .background(.regularMaterial, in: Capsule())
                    .offset(x: -4, y: -4)
            }
        }
        .overlay(alignment: .bottomLeading) {
            if showsMarks, file.isStarred || file.isPinned {
                HStack(spacing: 3) {
                    if file.isStarred { mark("star.fill", "Starred", color: .yellow) }
                    if file.isPinned { mark("pin.fill", "Pinned", color: .accentColor) }
                }
                .font(.caption2)
                .padding(3)
                .background(.regularMaterial, in: Capsule())
                .padding(2)
            }
        }
        // A page lower than the frame stands on the same line as those beside it.
        .frame(width: size.width, height: size.height, alignment: size == Self.rowSize ? .center : .bottom)
        // The bookmark is made anew when the document closes, and then the page may look different.
        // A larger picture needs more of it.
        .task(id: [file.bookmark, Data("\(isMissing) \(size.width)".utf8)]) {
            guard !isMissing else { return }
            let file = file
            // Not on the main thread, as the file can be on a server.
            let found = await Task.detached {
                OpenHistory.location(of: file).map { url in (url: url, isOnlyInCloud: url.withSecurityScopedAccess { url.isOnlyInCloud }) }
            }.value
            guard let found else { return }
            isOnlyInCloud = found.isOnlyInCloud
            picture = await firstPage(of: found.url)
        }
    }

    private func mark(_ symbol: String, _ words: LocalizedStringKey, color: Color) -> some View {
        Image(systemName: symbol)
            .foregroundStyle(color)
            .accessibilityLabel(Text(words))
    }

    private func firstPage(of url: URL) async -> CGImage? {
        // Only a real picture of the page; the file's icon would say nothing.
        let request = QLThumbnailGenerator.Request(fileAt: url, size: size, scale: displayScale, representationTypes: .thumbnail)
        return await url.withSecurityScopedAccess {
            try? await QLThumbnailGenerator.shared.generateBestRepresentation(for: request).cgImage
        }
    }
}

/// A file's memo, below its name.
struct LoungeMemo: View {
    let memo: String

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 4) {
            Image(systemName: "note.text")
                .foregroundStyle(.secondary)
                .accessibilityLabel(Text("Memo"))
            Text(verbatim: memo)
        }
    }
}
