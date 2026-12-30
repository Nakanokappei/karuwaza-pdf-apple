import SwiftUI

// The keys that go through the Lounge: on macOS the list goes from row to row itself, and the pictures and the
// folders (`LoungeFolderKeys`) are done here. On an iPad with a keyboard all of it is, as the list there has no
// selection but while files are being chosen.

extension LoungeView {
    /// Goes from picture to picture with the arrow keys, which the list knows only from row to row.
    func goToPicture(_ key: KeyEquivalent, _ modifiers: EventModifiers, _ scroll: ScrollViewProxy) -> KeyPress.Result {
        // The rows of a chosen day and of the folders are above the pictures, and those of more folders can be
        // below them. They are gone through as in the list of rows; from the nearest the way goes on to the pictures.
        let folders = folderRows
        let rowAbove = folders.above.last?.id ?? shownRows.last { $0.id.place == Self.activityHistoryPlace }?.id
        let rowBelow = folders.below.first?.id
        if modifiers.isDisjoint(with: [.shift, .command, .option]), let row = keyRows.first, keyRows.count == 1,
           let line = key == .downArrow && row == rowAbove ? pictureLines.first
               : key == .upArrow && row == rowBelow ? pictureLines.last : nil {
            clearKeys()
            pictureSelection = PictureSelection(line.id)
            scroll.scrollTo(line.id)
            return .handled
        }
        guard keyRows.isEmpty,
              !pictureSelection.files.isEmpty || !showsActivityHistory || chosenDay == nil else { return .ignored }
        let step: PictureSelection.Step = switch key {
        case .leftArrow: .left
        case .rightArrow: .right
        case .upArrow: .up
        default: .down
        }
        let lines = pictureLines
        if let file = pictureSelection.move(step, extending: modifiers.contains(.shift), in: lines),
           let line = lines.first(where: { $0.files.contains { $0.id == file } }) {
            scroll.scrollTo(line.id)
        } else if !modifiers.contains(.shift), let row = step == .up ? rowAbove : step == .down ? rowBelow : nil {
            // Up from the first line of pictures, or down from the last.
            pictureSelection = PictureSelection()
            keyRows = [row]
            show(row, scroll)
        }
        return .handled
    }

    #if os(macOS)
    private func clearKeys() { clearSelection() }

    private func show(_ row: LoungeRowID, _ scroll: ScrollViewProxy) { scroll.scrollTo(row) }
    #else
    func clearKeys() { (keyRows, pictureSelection) = ([], PictureSelection()) }

    /// Scrolls to a row. The list knows a folder's by its path.
    private func show(_ row: LoungeRowID, _ scroll: ScrollViewProxy) {
        let folders = folderRows
        if let folder = (folders.above + folders.below).first(where: { $0.id == row }) {
            scroll.scrollTo(folder.folder.path)
        } else {
            scroll.scrollTo(row)
        }
    }

    /// From the search field down to the first file listed under it, as on macOS. The field has let go of the keys.
    func goToList(_ scroll: ScrollViewProxy) {
        guard let first = firstListedRow else { return }
        clearKeys()
        if showsPictures {
            pictureSelection = PictureSelection(first.file)
            if let line = pictureLines.first { scroll.scrollTo(line.id) }
        } else {
            keyRows = [first]
            show(first, scroll)
        }
    }

    /// The keys do what they do on macOS.
    func keyPressed(_ key: KeyEquivalent, _ scroll: ScrollViewProxy) {
        switch key {
        case .return:
            if let file = fileAtKeys { open(file) } else { _ = openSelectedFolder() }
        case .space:
            if let file = fileAtKeys { preview([file]) }
        default:
            if goThroughFolders(key, []) == .handled { return }
            if showsPictures, goToPicture(key, [], scroll) == .handled { return }
            if key == .upArrow || key == .downArrow { goToRow(down: key == .downArrow, scroll) }
        }
    }

    private var fileAtKeys: OpenedFile? {
        let rows = keyRows.union(pictureSelection.files.map { LoungeRowID(place: picturesPlace, file: $0) })
        return shownRows.first { rows.contains($0.id) }?.file
    }

    /// Goes to the next row of a file or a folder, from none to the first.
    private func goToRow(down: Bool, _ scroll: ScrollViewProxy) {
        let folders = folderRows
        let ofDay = shownRows.map(\.id).filter { $0.place == Self.activityHistoryPlace }
        // The pictures are none, and are gone through on their own.
        let listed = showsPictures ? [] : shownRows.map(\.id).filter { $0.place != Self.activityHistoryPlace }
        // From top to bottom.
        let rows = ofDay + folders.above.map(\.id) + listed + folders.below.map(\.id)
        let index = rows.firstIndex(where: keyRows.contains).map { $0 + (down ? 1 : -1) } ?? 0
        guard rows.indices.contains(index) else { return }
        keyRows = [rows[index]]
        show(rows[index], scroll)
    }
    #endif

    /// Scrolls to a file that was just made, once the list has its row.
    func showFile(_ scroll: ScrollViewProxy) {
        guard let file = fileToShow else { return }
        fileToShow = nil
        DispatchQueue.main.async {
            if showsPictures {
                if let line = pictureLines.first(where: { $0.files.contains(file) }) { scroll.scrollTo(line.id) }
            } else if let row = shownRows.first(where: { $0.file.id == file.id }) {
                scroll.scrollTo(row.id)
            }
        }
    }
}

#if os(iOS)
/// Takes the arrow keys, Return and the space bar of a keyboard for the Lounge.
///
/// A UIKit view, as SwiftUI's `focusable` never got the keys in a sheet (seen on iOS 26.2).
struct LoungeKeyView: UIViewRepresentable {
    /// Whether the keys come here now. While files are being chosen, they are left to the list.
    let takesKeys: Bool
    let pressed: (KeyEquivalent) -> Void

    func makeUIView(context: Context) -> KeyView { KeyView() }

    func updateUIView(_ view: KeyView, context: Context) {
        view.pressed = pressed
        view.takesKeys = takesKeys
    }

    final class KeyView: UIView {
        var pressed: (KeyEquivalent) -> Void = { _ in }
        var takesKeys = false {
            didSet {
                guard takesKeys != oldValue else { return }
                if takesKeys { takeKeys() } else { resignFirstResponder() }
            }
        }

        private static let keys: [(input: String, key: KeyEquivalent)] = [
            (UIKeyCommand.inputUpArrow, .upArrow), (UIKeyCommand.inputDownArrow, .downArrow),
            (UIKeyCommand.inputLeftArrow, .leftArrow), (UIKeyCommand.inputRightArrow, .rightArrow),
            ("\r", .return), (" ", .space),
        ]

        override var canBecomeFirstResponder: Bool { takesKeys }

        /// Nothing in place of the keyboard on the screen, which came up with every menu of the Lounge on an iPad
        /// without another one (seen on iOS 26.2).
        private let noKeyboard = UIView()
        override var inputView: UIView? { noKeyboard }

        override func didMoveToWindow() {
            super.didMoveToWindow()
            if window != nil { takeKeys() }
        }

        /// After whatever had them has let go of them, or the sheet is there.
        private func takeKeys() {
            DispatchQueue.main.async { [weak self] in
                guard let self, self.takesKeys, self.window != nil else { return }
                self.becomeFirstResponder()
            }
        }

        override var keyCommands: [UIKeyCommand]? {
            Self.keys.map { key in
                let command = UIKeyCommand(input: key.input, modifierFlags: [], action: #selector(keyPressed))
                // Or the system scrolls the list with the arrows.
                command.wantsPriorityOverSystemBehavior = true
                return command
            }
        }

        @objc private func keyPressed(_ command: UIKeyCommand) {
            guard let key = Self.keys.first(where: { $0.input == command.input })?.key else { return }
            pressed(key)
        }
    }
}

/// Shows that the keys of a keyboard are at a row.
struct KeysMark: ViewModifier {
    let isAtKeys: Bool

    func body(content: Content) -> some View {
        content
            .listRowBackground(isAtKeys ? Color(uiColor: .secondarySystemGroupedBackground).overlay(Color.accentColor.opacity(0.25)) : nil)
            .accessibilityAddTraits(isAtKeys ? .isSelected : [])
    }
}
#endif
