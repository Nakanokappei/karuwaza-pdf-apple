import SwiftUI

// The folders of the Lounge with the keys alone: ↑ and ↓ stop at them as at the files, → opens one or goes into
// it, ← goes back out, and Return does what a click does.

/// The row of a folder in the Lounge.
struct LoungeFolderRow: Equatable {
    let folder: OpenedFolder
    /// The folder that it is shown inside of; nil for one of the folders of the files opened.
    var inside: OpenedFolder?

    var id: LoungeRowID { folder[rowInside: inside] }
}

extension OpenedFolder {
    /// Names the folder's row for the keys, and on macOS for the list, which lets only rows named this way be
    /// selected. A folder can be among those of the files opened and inside the one shown at once.
    subscript(rowInside outer: OpenedFolder?) -> LoungeRowID {
        LoungeRowID(place: "Folders in \(outer?.path ?? "")", file: OpenedFile.ID(ofPlace: path))
    }
}

extension LoungeView {
    /// The folders above the files of the one shown, from top to bottom, and those below them. All are above
    /// the files while none is open.
    var folderRows: (above: [LoungeFolderRow], below: [LoungeFolderRow]) {
        guard showsFolders else { return ([], []) }
        let listed = listedFolders.map { LoungeFolderRow(folder: $0) }
        guard let current = currentFolder, let open = listedFolders.firstIndex(where: { $0 == shownFolder }) else { return (listed, []) }
        let inside = shownFoldersInside.map { LoungeFolderRow(folder: $0, inside: current) }
        return (listed[...open] + inside, Array(listed[(open + 1)...]))
    }

    /// The folder selected, when it is nothing else.
    var selectedFolderRow: LoungeFolderRow? {
        guard keyRows.count == 1, let row = keyRows.first else { return nil }
        let rows = folderRows
        return (rows.above + rows.below).first { $0.id == row }
    }

    /// Return on a folder: what a click on it does. False when no folder is selected.
    func openSelectedFolder() -> Bool {
        guard let row = selectedFolderRow else { return false }
        if row.inside == nil { choose(row.folder) } else { goTo(row.folder, thenSelecting: { firstRowInFolder }) }
        return true
    }

    /// → opens the folder selected. ← goes back out of the folder shown, one at a time, from anything in it,
    /// and puts the outermost away; the folder that was left is then the one selected.
    func goThroughFolders(_ key: KeyEquivalent, _ modifiers: EventModifiers) -> KeyPress.Result {
        guard modifiers.isDisjoint(with: [.shift, .command, .option, .control]) else { return .ignored }
        if key == .rightArrow {
            guard let row = selectedFolderRow, row.inside != nil || row.folder != shownFolder else { return .ignored }
            return openSelectedFolder() ? .handled : .ignored
        }
        // Among the pictures it goes to the one before.
        guard key == .leftArrow, let current = currentFolder, let outermost = shownFolder, pictureSelection.files.isEmpty,
              let selected = keyRows.first, keyRows.count == 1,
              selected.place == current.path || selectedFolderRow.map({ $0.inside != nil || $0.folder == outermost }) == true else { return .ignored }
        if current == outermost {
            choose(outermost)
            keyRows = [outermost[rowInside: nil]]
        } else {
            let outer = way(from: outermost, to: current).dropLast().last ?? outermost
            goTo(outer, thenSelecting: { current[rowInside: outer] })
        }
        return .handled
    }

    /// Where the keys go on in a folder just gone into: its first folder or file, or while it has none, the
    /// folder that it is inside of.
    private var firstRowInFolder: LoungeRowID? {
        guard let current = currentFolder else { return nil }
        if let first = shownFoldersInside.first { return first[rowInside: current] }
        // The pictures are no rows. ↓ goes on to them.
        return (showsPictures ? nil : firstListedRow) ?? shownFolder?[rowInside: nil]
    }
}
