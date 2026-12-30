import SwiftUI
import UniformTypeIdentifiers

// Handing files of the Lounge to other apps: with the system's share menu, and by dragging.

#if os(iOS)
/// Files on their way to another app.
struct SharedFiles: Identifiable {
    let id = UUID()
    let urls: [URL]
}

/// The system's share sheet. `ShareLink` is not used, as it knows nothing of the access that a file
/// outside the app's own folder needs while it is read.
struct ShareSheet: UIViewControllerRepresentable {
    let files: SharedFiles
    let dismiss: () -> Void

    func makeCoordinator() -> Coordinator {
        Coordinator(accessedURLs: files.urls.filter { $0.startAccessingSecurityScopedResource() })
    }

    func makeUIViewController(context: Context) -> UIActivityViewController {
        let sheet = UIActivityViewController(activityItems: files.urls, applicationActivities: nil)
        sheet.completionWithItemsHandler = { _, _, _, _ in dismiss() }
        return sheet
    }

    func updateUIViewController(_ sheet: UIActivityViewController, context: Context) {}

    static func dismantleUIViewController(_ sheet: UIActivityViewController, coordinator: Coordinator) {
        coordinator.accessedURLs.forEach { $0.stopAccessingSecurityScopedResource() }
    }

    final class Coordinator {
        let accessedURLs: [URL]
        init(accessedURLs: [URL]) { self.accessedURLs = accessedURLs }
    }
}

private extension NSItemProvider {
    /// Offers data that is made only when it is asked for. An error is handed on to whoever asked.
    func registerData(for type: UTType, visibility: NSItemProviderRepresentationVisibility = .all,
                      _ data: @escaping @Sendable () throws -> Data) {
        registerDataRepresentation(for: type, visibility: visibility) { completion in
            switch Result(catching: data) {
            case .success(let data): completion(data, nil)
            case .failure(let error): completion(nil, error)
            }
            return nil
        }
    }
}

extension OpenHistory {
    /// A copy of a file for the app it is dragged to. It is read only when it is dropped. For a folder of the
    /// Lounge, which moves the file and needs no copy, it is the file as the Lounge knows it; no other app sees that.
    static func dragProvider(for file: OpenedFile) -> NSItemProvider {
        let provider = NSItemProvider()
        provider.suggestedName = file.name
        provider.registerData(for: .pdf) {
            guard let url = location(of: file) else { throw CocoaError(.fileNoSuchFile) }
            return try url.withSecurityScopedAccess { try Data(contentsOf: url) }
        }
        provider.registerData(for: .loungeFile, visibility: .ownProcess) { try JSONEncoder().encode(file) }
        return provider
    }
}

/// Carries files of the Lounge out of the row or the picture that is touched and held.
class LoungeDragDelegate: NSObject, UIDragInteractionDelegate {
    /// The files a drag from here carries, asked for only when one begins.
    var files: () -> [OpenedFile]

    init(files: @escaping () -> [OpenedFile]) { self.files = files }

    func dragInteraction(_ interaction: UIDragInteraction, itemsForBeginning session: any UIDragSession) -> [UIDragItem] {
        files().map { UIDragItem(itemProvider: OpenHistory.dragProvider(for: $0)) }
    }
}

/// Lets a row be dragged while files are being chosen, with all the chosen ones when it is among them. It
/// lies over the row, and the list still sees a tap on it, which chooses the row.
///
/// It is UIKit's because SwiftUI's `onDrag` carries a single file.
struct LoungeRowDrag: UIViewRepresentable {
    let files: () -> [OpenedFile]

    func makeCoordinator() -> RowDelegate { RowDelegate(files: files) }

    func makeUIView(context: Context) -> UIView {
        let view = UIView()
        let drag = UIDragInteraction(delegate: context.coordinator)
        // Off on an iPhone unless asked for.
        drag.isEnabled = true
        view.addInteraction(drag)
        return view
    }

    func updateUIView(_ view: UIView, context: Context) { context.coordinator.files = files }

    final class RowDelegate: LoungeDragDelegate {
        /// The row itself is lifted: the view the drag begins in shows nothing.
        func dragInteraction(_ interaction: UIDragInteraction, previewForLifting item: UIDragItem, session: any UIDragSession) -> UITargetedDragPreview? {
            var view = interaction.view
            while let above = view, !(above is UICollectionViewCell) { view = above.superview }
            return view.map { UITargetedDragPreview(view: $0) }
        }
    }
}

extension UTType {
    /// A file dragged from the Lounge to one of its folders (declared in project.yml).
    static let loungeFile = UTType(exportedAs: "com.nakanokappei.KaruwazaPDF.lounge-file")
}

/// Has a folder of the Lounge take files dragged from the Lounge, to move them there. What is no folder only
/// hears of files held over it.
///
/// It is UIKit's because SwiftUI's `onDrop` on a row of a list is told nothing of a row dragged from the same
/// list (seen on iOS 26.2).
struct LoungeFolderDrop<Content: View>: UIViewControllerRepresentable {
    /// Told when files are held over the folder, and when not any more.
    let setTarget: (Bool) -> Void
    /// Nil for what takes no files.
    var move: (([OpenedFile]) -> Void)?
    @ViewBuilder let content: Content

    func makeCoordinator() -> LoungeFolderDropDelegate { LoungeFolderDropDelegate(setTarget: setTarget, move: move) }

    func makeUIViewController(context: Context) -> UIHostingController<AnyView> {
        let controller = UIHostingController(rootView: root(context))
        controller.view.backgroundColor = .clear
        // The list keeps its rows clear of the bars already.
        controller.safeAreaRegions = []
        controller.view.addInteraction(UIDropInteraction(delegate: context.coordinator))
        return controller
    }

    func updateUIViewController(_ controller: UIHostingController<AnyView>, context: Context) {
        controller.rootView = root(context)
        (context.coordinator.setTarget, context.coordinator.move) = (setTarget, move)
    }

    /// With what the Lounge tells its rows, which would not get past UIKit.
    private func root(_ context: Context) -> AnyView { AnyView(content.environment(\.self, context.environment)) }

    func sizeThatFits(_ proposal: ProposedViewSize, uiViewController controller: UIHostingController<AnyView>, context: Context) -> CGSize? {
        controller.sizeThatFits(in: CGSize(width: proposal.width ?? .greatestFiniteMagnitude, height: .greatestFiniteMagnitude))
    }
}

final class LoungeFolderDropDelegate: NSObject, UIDropInteractionDelegate {
    var setTarget: (Bool) -> Void
    var move: (([OpenedFile]) -> Void)?

    init(setTarget: @escaping (Bool) -> Void, move: (([OpenedFile]) -> Void)?) {
        (self.setTarget, self.move) = (setTarget, move)
    }

    func dropInteraction(_ interaction: UIDropInteraction, canHandle session: any UIDropSession) -> Bool {
        session.hasItemsConforming(toTypeIdentifiers: [UTType.loungeFile.identifier])
    }

    func dropInteraction(_ interaction: UIDropInteraction, sessionDidEnter session: any UIDropSession) { setTarget(true) }
    func dropInteraction(_ interaction: UIDropInteraction, sessionDidExit session: any UIDropSession) { setTarget(false) }
    func dropInteraction(_ interaction: UIDropInteraction, sessionDidEnd session: any UIDropSession) { setTarget(false) }

    func dropInteraction(_ interaction: UIDropInteraction, sessionDidUpdate session: any UIDropSession) -> UIDropProposal {
        UIDropProposal(operation: move == nil ? .cancel : .move)
    }

    func dropInteraction(_ interaction: UIDropInteraction, performDrop session: any UIDropSession) {
        guard let move else { return }
        // Asked for right here: once this returns, nothing of the drag can be read any more.
        let entries = session.items.map { item in
            let (stream, continuation) = AsyncStream.makeStream(of: Data.self)
            _ = item.itemProvider.loadDataRepresentation(for: .loungeFile) { data, _ in
                if let data { continuation.yield(data) }
                continuation.finish()
            }
            return stream
        }
        Task {
            var files: [OpenedFile] = []
            for entry in entries {
                for await data in entry { if let file = try? JSONDecoder().decode(OpenedFile.self, from: data) { files.append(file) } }
            }
            if !files.isEmpty { move(files) }
        }
    }
}
#else
/// Shows the system's menu of where files can be shared to, and keeps the access to them until they
/// are handed over. `ShareLink` is not used, as it knows nothing of that access.
@MainActor
final class LoungeSharing: NSObject, @preconcurrency NSSharingServicePickerDelegate, NSSharingServiceDelegate {
    static let shared = LoungeSharing()
    private var accessedURLs: [URL] = []
    /// AppKit does not keep the picker alive.
    private var picker: NSSharingServicePicker?

    /// The menu comes up at the pointer, where the file's own menu was.
    func share(_ urls: [URL]) {
        endAccess()
        guard let window = NSApp.keyWindow, let view = window.contentView else { return }
        accessedURLs = urls.filter { $0.startAccessingSecurityScopedResource() }
        let picker = NSSharingServicePicker(items: urls)
        picker.delegate = self
        self.picker = picker
        // With the keyboard or VoiceOver, the pointer can be anywhere.
        let pointer = view.convert(window.mouseLocationOutsideOfEventStream, from: nil)
        let place = CGPoint(x: min(max(pointer.x, view.bounds.minX), view.bounds.maxX - 1),
                            y: min(max(pointer.y, view.bounds.minY), view.bounds.maxY - 1))
        picker.show(relativeTo: NSRect(origin: place, size: NSSize(width: 1, height: 1)), of: view, preferredEdge: .minY)
    }

    private func endAccess() {
        accessedURLs.forEach { $0.stopAccessingSecurityScopedResource() }
        accessedURLs = []
    }

    func sharingServicePicker(_ picker: NSSharingServicePicker, didChoose service: NSSharingService?) {
        if service == nil { endAccess() }
    }

    func sharingServicePicker(_ picker: NSSharingServicePicker, delegateFor service: NSSharingService) -> (any NSSharingServiceDelegate)? { self }

    func sharingService(_ service: NSSharingService, didShareItems items: [Any]) { endAccess() }

    func sharingService(_ service: NSSharingService, didFailToShareItems items: [Any], error: any Error) { endAccess() }
}

/// What a click does to the files selected in the Lounge: a plain one selects the file alone, one with ⌘ held
/// takes it in or out, and one with ⇧ goes on from where the selection began.
enum LoungeClick { case alone, toggling, extending }

/// Takes the click and the drag on a file's row or its picture. As in the Finder, a click selects the file and a
/// double click opens it; a drag carries it, or all that are selected, to the Finder, a mail or another app.
///
/// It is AppKit's because SwiftUI's own drag does not let the app say that the files are only to be
/// copied: dropped in a folder of the same disk, the Finder would move them away. Only the folders of the
/// Lounge itself move them (`LoungeFolderDrop`). A click with ⌘ or
/// ⇧ held goes through to the list, which selects rows with it, and so does a right click.
struct LoungeRowMouse: NSViewRepresentable {
    let open: () -> Void
    /// The files a drag from this row carries.
    let files: () -> [OpenedFile]
    /// Whether the file is selected, and what selects it, for what is not a row of the list. A row is
    /// selected in the list's own table.
    let isSelected: Bool
    let select: ((LoungeClick) -> Void)?

    func makeNSView(context: Context) -> MouseView { MouseView() }

    func updateNSView(_ view: MouseView, context: Context) {
        view.open = open
        view.files = files
        view.isSelected = isSelected
        view.select = select
    }

    final class MouseView: NSView, NSDraggingSource {
        var open: () -> Void = {}
        var files: () -> [OpenedFile] = { [] }
        var isSelected = false
        var select: ((LoungeClick) -> Void)?
        private var isDragging = false
        /// Whether the file was selected before the button went down on it.
        private var wasSelected = false
        /// The files of a drag from any Lounge that is under way. Only a folder in a Lounge takes them: they
        /// are in the Lounge already.
        private(set) static var filesDraggedFromLounge: [OpenedFile] = []
        /// What a folder of the Lounge does with the files dropped on it. It waits for the drag to end: before, the
        /// system refuses the panel in which the person gives access to the folder (seen on macOS 26.6).
        static var afterDrag: (@MainActor () -> Void)?
        /// The files being dragged, whose access lasts until they are dropped.
        private var accessedURLs: [URL] = []
        private var dragScroll: LoungeDragScroll?

        override func hitTest(_ point: NSPoint) -> NSView? {
            guard let event = NSApp.currentEvent, event.type == .leftMouseDown,
                  event.modifierFlags.isDisjoint(with: select == nil ? [.command, .shift, .control] : .control) else { return nil }
            return super.hitTest(point)
        }

        /// Selects a file at once, so that a drag shows what it carries. One that is selected already may be
        /// dragged with the others, so these stay until the button is let go.
        override func mouseDown(with event: NSEvent) {
            isDragging = false
            guard event.modifierFlags.isDisjoint(with: [.command, .shift]) else { return }
            wasSelected = row.map { $0.table.isRowSelected($0.index) } ?? isSelected
            if !wasSelected { selectAlone() }
        }

        override func mouseDragged(with event: NSEvent) {
            guard !isDragging else { return }
            isDragging = true
            beginDragging(with: event)
        }

        override func mouseUp(with event: NSEvent) {
            // Let go elsewhere, the click is taken back, as on a button.
            guard !isDragging, bounds.contains(convert(event.locationInWindow, from: nil)) else { return }
            if let select, !event.modifierFlags.isDisjoint(with: [.command, .shift]) {
                select(event.modifierFlags.contains(.shift) ? .extending : .toggling)
            } else if event.clickCount == 2 {
                open()
            } else if event.clickCount == 1, wasSelected {
                selectAlone()
            }
        }

        /// The row of the list's table that the view is in, unless it is one of several in a row.
        private var row: (table: NSTableView, index: Int)? {
            guard select == nil,
                  let table = sequence(first: self as NSView, next: \.superview).lazy.compactMap({ $0 as? NSTableView }).first else { return nil }
            let index = table.row(for: self)
            return index < 0 ? nil : (table, index)
        }

        /// Selects the file and no other. A row is selected in the table itself, as by a click that the table
        /// gets: then ⇧ and the arrow keys go on from it.
        private func selectAlone() {
            if let select { return select(.alone) }
            guard let row else { return }
            row.table.window?.makeFirstResponder(row.table)
            row.table.selectRowIndexes([row.index], byExtendingSelection: false)
        }

        private func beginDragging(with event: NSEvent) {
            let files = files(), urls = files.compactMap(OpenHistory.location)
            guard !urls.isEmpty else {
                // Gone since the rows were last looked at: the row now says so.
                Task { await OpenHistory.shared.followMovedFiles() }
                return
            }
            accessedURLs = urls.filter { $0.startAccessingSecurityScopedResource() }
            let place = convert(event.locationInWindow, from: nil)
            let items = urls.map { url in
                let item = NSDraggingItem(pasteboardWriter: url as NSURL)
                item.setDraggingFrame(NSRect(x: place.x - 16, y: place.y - 16, width: 32, height: 32),
                                      contents: NSWorkspace.shared.icon(forFile: url.path))
                return item
            }
            Self.filesDraggedFromLounge = files
            beginDraggingSession(with: items, event: event, source: self)
            dragScroll = LoungeDragScroll(from: self)
        }

        func draggingSession(_ session: NSDraggingSession, sourceOperationMaskFor context: NSDraggingContext) -> NSDragOperation {
            context == .withinApplication ? [.copy, .move] : .copy
        }

        func draggingSession(_ session: NSDraggingSession, endedAt screenPoint: NSPoint, operation: NSDragOperation) {
            dragScroll?.stop()
            dragScroll = nil
            accessedURLs.forEach { $0.stopAccessingSecurityScopedResource() }
            accessedURLs = []
            Self.filesDraggedFromLounge = []
            // This is still called from inside the drag.
            if let afterDrag = Self.afterDrag { DispatchQueue.main.async(execute: afterDrag) }
            Self.afterDrag = nil
        }
    }
}

/// Makes a view select a file with a click, open it with a double click and carry it with a drag, and a button
/// that opens it to VoiceOver.
struct LoungeFileMouse: ViewModifier {
    let open: () -> Void
    let files: () -> [OpenedFile]
    var isSelected = false
    var select: ((LoungeClick) -> Void)?

    func body(content: Content) -> some View {
        content
            .overlay { LoungeRowMouse(open: open, files: files, isSelected: isSelected, select: select).accessibilityHidden(true) }
            .accessibilityElement(children: .combine)
            .accessibilityAddTraits(.isButton)
            .accessibilityAction { open() }
    }
}

/// Takes PDFs dragged from the Finder onto the Lounge.
struct LoungeDrop: DropDelegate {
    @Binding var isTarget: Bool
    let open: ([URL]) -> Void

    /// The PDFs of the drag. From the pasteboard itself, which gives them at once and in their order,
    /// with the access to them that the sandbox needs.
    private var draggedPDFs: [URL] {
        NSPasteboard(name: .drag).readObjects(forClasses: [NSURL.self], options: [
            .urlReadingFileURLsOnly: true,
            .urlReadingContentsConformToTypes: PDFFileDocument.readableContentTypes.map(\.identifier),
        ]) as? [URL] ?? []
    }

    func validateDrop(info: DropInfo) -> Bool {
        LoungeRowMouse.MouseView.filesDraggedFromLounge.isEmpty && !draggedPDFs.isEmpty
    }

    func dropEntered(info: DropInfo) { isTarget = true }
    func dropExited(info: DropInfo) { isTarget = false }
    func dropUpdated(info: DropInfo) -> DropProposal? { DropProposal(operation: .copy) }

    func performDrop(info: DropInfo) -> Bool {
        isTarget = false
        let urls = draggedPDFs
        guard !urls.isEmpty else { return false }
        // The window dropped on comes to the front, where the tabs open: it can be behind others.
        let number = NSWindow.windowNumber(at: NSEvent.mouseLocation, belowWindowWithWindowNumber: 0)
        NSApp.activate()
        NSApp.window(withWindowNumber: number)?.makeKeyAndOrderFront(nil)
        open(urls)
        return true
    }
}

/// Takes files dragged from the Lounge onto one of its folders, to move them there. What comes from the Finder
/// opens here as anywhere else in the Lounge.
struct LoungeFolderDrop: DropDelegate {
    /// Nil for what is no folder and only hears of files held over it.
    let folder: OpenedFolder?
    /// Told when files are held over the folder, and when not any more.
    let setTarget: (Bool) -> Void
    var move: ([OpenedFile], OpenedFolder) -> Void = { _, _ in }
    let elsewhere: LoungeDrop

    /// None when all of them are in the folder already.
    private var dragged: [OpenedFile] {
        let files = LoungeRowMouse.MouseView.filesDraggedFromLounge
        return files.allSatisfy { $0.folder == folder } ? [] : files
    }

    func validateDrop(info: DropInfo) -> Bool { !dragged.isEmpty || elsewhere.validateDrop(info: info) }

    func dropEntered(info: DropInfo) {
        if dragged.isEmpty { elsewhere.dropEntered(info: info) } else { setTarget(true) }
    }

    func dropExited(info: DropInfo) {
        elsewhere.dropExited(info: info)
        setTarget(false)
    }

    func dropUpdated(info: DropInfo) -> DropProposal? {
        dragged.isEmpty ? elsewhere.dropUpdated(info: info) : DropProposal(operation: folder == nil ? .cancel : .move)
    }

    func performDrop(info: DropInfo) -> Bool {
        setTarget(false)
        let files = dragged
        guard !files.isEmpty else { return elsewhere.performDrop(info: info) }
        guard let folder else { return false }
        LoungeRowMouse.MouseView.afterDrag = { move(files, folder) }
        return true
    }
}
#endif
