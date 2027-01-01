import SwiftUI

// The list of the Lounge while it shows pictures.

extension LoungeView {
    /// Whether the list shows pictures now. What a search found stays in rows, which say where it was
    /// found.
    var showsPictures: Bool { listLook == .pictures && !isSearching }

    /// The place the pictures are in, which is that of the rows they stand for.
    var picturesPlace: String {
        if let folder = currentFolder, !isNarrowedDown, !isSearching { folder.path } else { Self.listPlace }
    }

    /// All lines of pictures, as `rows` and `folders` make them.
    var pictureLines: [PictureLine] {
        guard showsPictures else { return [] }
        let groups = if picturesPlace != Self.listPlace {
            [listedFiles.filter { $0.folder.path == picturesPlace }, shownOtherPDFs]
        } else if listOrder == .lastOpened && listedDay == nil {
            OpenHistory.periods(of: filesBelowShelves(now: .now), now: .now, calendar: weekStart.calendar).map(\.files)
        } else {
            [filesBelowShelves(now: .now)]
        }
        return groups.flatMap { PictureLine.lines(of: $0, columnCount: pictureColumnCount) }
    }

    /// Files as pictures. Each line is a row of the list, so that only those in sight are made.
    func pictures(of files: [OpenedFile], namingFolders: Set<OpenedFile.ID>) -> some View {
        ForEach(PictureLine.lines(of: files, columnCount: pictureColumnCount)) { line in
            HStack(alignment: .top, spacing: 0) {
                ForEach(line.files) { file in
                    picture(of: file, namesFolder: namingFolders.contains(file.id))
                        .frame(maxWidth: .infinity)
                }
                // The pictures of a shorter line stay below those above them.
                ForEach(line.files.count..<max(pictureColumnCount, line.files.count), id: \.self) { _ in
                    Color.clear.frame(maxWidth: .infinity, maxHeight: 1)
                }
            }
            .listRowSeparator(.hidden)
            #if os(iOS)
            .listRowInsets(EdgeInsets(top: 6, leading: 8, bottom: 6, trailing: 8))
            #endif
        }
    }

    func picture(of file: OpenedFile, namesFolder: Bool) -> some View {
        let row = file[rowIn: picturesPlace]
        let isMissing = history.missingFiles.contains(file.id)
        #if os(macOS)
        return LoungeFilePicture(file: file, isMissing: isMissing, namesFolder: namesFolder, size: pictureSize, widthPt: pictureWidthPt,
                                 isSelected: selectedRows.contains(row), open: { open(file) },
                                 files: { selectedRows.contains(row) ? selectedFiles : [file] }, commands: commands,
                                 select: { selectPicture(file, $0) })
        #else
        let isChosen = chosenFileIDs.contains(file.id)
        return LoungeFilePicture(file: file, isMissing: isMissing, namesFolder: namesFolder, size: pictureSize, widthPt: pictureWidthPt,
                                 isSelected: isChosen || pictureSelection.files.contains(file.id), open: {
            if !isSelecting {
                open(file)
            } else if isChosen {
                chosenFileIDs.remove(file.id)
            } else {
                chosenFileIDs.insert(file.id)
            }
        }, files: { isChosen ? selectedFiles : [file] }, commands: commands, isSelecting: isSelecting)
        #endif
    }
}

/// A document shown by its picture, several of them to a row of the list. It has the clicks, the menu and the
/// drag of a file's row.
///
/// A list takes a context menu found anywhere in a row for the whole row, and only the first one: the
/// menu of every document in the row would act on the first document. So each has a menu that the list
/// does not see.
///
/// The picture is given ready made: on macOS nothing of the environment around it reaches it.
struct LoungePictureButton<Picture: View>: View {
    let file: OpenedFile
    let open: () -> Void
    /// The files that the menu and the drag are for.
    let files: () -> [OpenedFile]
    let commands: LoungeFileCommands
    #if os(macOS)
    /// Whether the document is selected, and what a click does to select it.
    let isSelected: Bool
    let select: (LoungeClick) -> Void
    #endif
    @ViewBuilder let picture: Picture

    var body: some View {
        #if os(macOS)
        SeparateFromList {
            picture
                .modifier(LoungeFileMouse(open: open, files: files, isSelected: isSelected, select: select))
                .help(file.path)
                .contextMenu { LoungeFileMenu(files: files, commands: commands) }
                .accessibilityAddTraits(isSelected ? .isSelected : [])
        }
        #else
        HeldForMenuOrDrag(menu: { LoungeFileActions(files: files(), commands: commands).menu },
                          dragged: files) {
            Button(action: open) { picture }
                .buttonStyle(.plain)
                // VoiceOver does not find the menu around it.
                .accessibilityActions { LoungeFileMenu(files: files, commands: commands, isFlat: true) }
        }
        #endif
    }
}

/// One document of the list while it shows pictures: its first page, larger than in a row, with its
/// name and when it was last opened below, or how large it is while the list goes by that.
struct LoungeFilePicture: View {
    let file: OpenedFile
    let isMissing: Bool
    /// Whether another file of the same name makes the folder needed.
    let namesFolder: Bool
    let size: PictureSize
    let widthPt: CGFloat
    let isSelected: Bool
    let open: () -> Void
    let files: () -> [OpenedFile]
    let commands: LoungeFileCommands
    #if os(macOS)
    let select: (LoungeClick) -> Void
    #else
    /// While files are being chosen, a tap chooses the file and does not open it.
    let isSelecting: Bool
    #endif
    @Environment(\.folderPlaces) private var folderPlaces
    @Environment(\.loungeNow) private var now
    @Environment(\.openPaths) private var openPaths
    @Environment(\.shownFileSizes) private var shownFileSizes

    /// How many are side by side in a Lounge of this width.
    nonisolated static func columnCount(fitting width: CGFloat, pictureWidthPt: CGFloat) -> Int {
        #if os(macOS)
        // What the list keeps free on both sides of a row, with its scroll bar always shown.
        let marginsPt: CGFloat = 48
        #else
        let marginsPt: CGFloat = 56
        #endif
        return max(1, Int((width - marginsPt) / (pictureWidthPt + 4)))
    }

    var body: some View {
        #if os(macOS)
        LoungePictureButton(file: file, open: open, files: files, commands: commands, isSelected: isSelected, select: select) { picture }
        #else
        LoungePictureButton(file: file, open: open, files: files, commands: commands) {
            picture.accessibilityAddTraits(isSelected ? .isSelected : [])
        }
        #endif
    }

    private var picture: some View {
        VStack(spacing: 4) {
            FirstPagePicture(file: file, isMissing: isMissing, size: size.page, isOpen: openPaths.contains(file.path), showsMarks: true)
                #if os(iOS)
                .overlay(alignment: .bottomTrailing) {
                    if isSelecting {
                        Image(systemName: isSelected ? "checkmark.circle.fill" : "circle")
                            .font(.title2)
                            .foregroundStyle(isSelected ? AnyShapeStyle(.white) : AnyShapeStyle(.secondary),
                                             isSelected ? AnyShapeStyle(Color.accentColor) : AnyShapeStyle(.secondary))
                            .background(.background, in: Circle())
                            .accessibilityHidden(true)
                    }
                }
                #endif
            // Its place is kept, or the names side by side would not be level.
            ReadingProgress(fraction: file.readFraction ?? 0, widthPt: size.page.width, spokenPage: file.spokenPage)
                .opacity(file.readFraction == nil ? 0 : 1)
            Text(verbatim: file.name)
                // Read out before the marks on the picture above it.
                .accessibilitySortPriority(1)
                .font(.caption)
                .lineLimit(2)
                .truncationMode(.middle)
                .multilineTextAlignment(.center)
            if !file.memo.isEmpty {
                LoungeMemo(memo: file.memo)
                    .font(.caption2)
                    .lineLimit(2)
            }
            Group {
                if namesFolder {
                    Text(verbatim: folderWords(file.folder.name, place: folderPlaces[file.folder.path]))
                        .truncationMode(.middle)
                        .lineLimit(1)
                }
                Group {
                    if isMissing {
                        Text("Not Found")
                    } else if let size = shownFileSizes[file.id] {
                        Text(size, format: .byteCount(style: .file))
                    } else if file.isInHistory {
                        openedTimeWords(file.lastOpened, now: now).monospacedDigit()
                    }
                }
                // Below a small picture an English time has no room on one line.
                .lineLimit(size == .small ? 2 : 1)
                .multilineTextAlignment(.center)
            }
            .font(.caption2)
            .foregroundStyle(.secondary)
            .minimumScaleFactor(0.8)
        }
        .opacity(isMissing ? 0.5 : 1)
        .padding(.vertical, 5)
        .frame(width: widthPt)
        .background(PictureSelectionMark(isShown: isSelected))
        .contentShape(Rectangle())
    }
}

/// Behind a picture that is selected.
struct PictureSelectionMark: View {
    let isShown: Bool

    var body: some View {
        RoundedRectangle(cornerRadius: 8).fill(isShown ? Color.accentColor.opacity(0.25) : .clear)
    }
}

#if os(macOS)
/// Puts a view in a hosting view of its own, so that a list around it does not take its context menu
/// for the row's.
private struct SeparateFromList<Content: View>: NSViewRepresentable {
    @ViewBuilder let content: Content

    func makeNSView(context: Context) -> NSHostingView<Content> { NSHostingView(rootView: content) }

    func updateNSView(_ view: NSHostingView<Content>, context: Context) { view.rootView = content }
}
#else
/// Gives a part of a list's row a menu that opens when it is touched and held, and lets it be dragged
/// out when the finger then moves on. SwiftUI has no way to both there: its context menu opens only
/// for a whole row, and nothing can be dragged out of its `Menu`.
private struct HeldForMenuOrDrag<Content: View>: UIViewControllerRepresentable {
    /// Both are asked for only when they are needed.
    let menu: () -> UIMenu
    let dragged: () -> [OpenedFile]
    @ViewBuilder let content: Content

    func makeCoordinator() -> HoldingDelegate { HoldingDelegate(menu: menu, dragged: dragged) }

    func makeUIViewController(context: Context) -> UIHostingController<Content> {
        let controller = UIHostingController(rootView: content)
        controller.view.backgroundColor = .clear
        // The list keeps its rows clear of the bars already.
        controller.safeAreaRegions = []
        let drag = UIDragInteraction(delegate: context.coordinator)
        // Off on an iPhone unless asked for.
        drag.isEnabled = true
        controller.view.addInteraction(UIContextMenuInteraction(delegate: context.coordinator))
        controller.view.addInteraction(drag)
        return controller
    }

    func updateUIViewController(_ controller: UIHostingController<Content>, context: Context) {
        controller.rootView = content
        (context.coordinator.menu, context.coordinator.files) = (menu, dragged)
    }

    func sizeThatFits(_ proposal: ProposedViewSize, uiViewController controller: UIHostingController<Content>, context: Context) -> CGSize? {
        controller.sizeThatFits(in: UIView.layoutFittingExpandedSize)
    }
}

private final class HoldingDelegate: LoungeDragDelegate, UIContextMenuInteractionDelegate {
    var menu: () -> UIMenu

    init(menu: @escaping () -> UIMenu, dragged: @escaping () -> [OpenedFile]) {
        self.menu = menu
        super.init(files: dragged)
    }

    func contextMenuInteraction(_ interaction: UIContextMenuInteraction, configurationForMenuAtLocation location: CGPoint) -> UIContextMenuConfiguration? {
        UIContextMenuConfiguration(actionProvider: { [menu] _ in menu() })
    }
}
#endif
