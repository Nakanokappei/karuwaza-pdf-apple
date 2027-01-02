import SwiftUI
import UniformTypeIdentifiers

// What Organize & Combine Pages, OCR and Compress PDF have in common around their contents: the one window on the
// Mac, the sheet on iOS, and the panel to choose files in. The list of files is `FileListPane`.

extension View {
    /// The panel to choose PDFs and images in.
    func choosesFiles(isPresented: Binding<Bool>, add: @escaping ([AddedFile]) -> Void) -> some View {
        background {
            Color.clear.fileImporter(isPresented: isPresented, allowedContentTypes: [.pdf, .image],
                                     allowsMultipleSelection: true) { result in
                if case let .success(urls) = result { add(urls.map(AddedFile.init(at:))) }
            }
        }
    }
}

/// The buttons below the contents, at the right. On an iPhone they do not fit beside one another in every language,
/// and then stand one below the other.
struct FilesDialogFooter<Buttons: View>: View {
    @ViewBuilder let buttons: Buttons

    var body: some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 12) {
                Spacer(minLength: 0)
                buttons
            }
            VStack(spacing: 10) { buttons }
        }
        .padding(12)
    }
}

extension URL {
    /// Writes a PDF made in one of these windows to a file, new or there already.
    func writePDF(_ data: Data) async throws {
        #if os(macOS)
        try await TabbedDocument.write(data, over: self)
        #else
        // A window that shows the file reads it again by itself.
        try await writeCoordinated(data)
        #endif
    }
}

#if os(macOS)
/// The window of Organize & Combine Pages, OCR or Compress PDF. There is one in the whole app, and it is modal: until it
/// is closed, no other window can be used, so what it was given cannot change behind it.
@MainActor
final class FilesDialogWindow: NSObject, NSWindowDelegate {
    /// The one on screen.
    private(set) static var shown: FilesDialogWindow?

    let window: NSWindow
    /// Edit › Undo and Redo act on it.
    private let undoManager: UndoManager?
    /// Asks the person before the window closes, if anything would be lost. False when they are asked.
    private let mayClose: (NSWindow) -> Bool

    /// Shows a window with this content, or the one there is already.
    /// - Parameter content: Is given what closes the window.
    static func show<Content: View>(_ title: String, undoManager: UndoManager? = nil,
                                    mayClose: @escaping (NSWindow) -> Bool = { _ in true },
                                    @ViewBuilder content: (@escaping () -> Void) -> Content) {
        if let shown { return shown.window.makeKeyAndOrderFront(nil) }
        let dialog = FilesDialogWindow(title, undoManager: undoManager, mayClose: mayClose)
        let window = dialog.window
        window.contentViewController = NSHostingController(rootView: content { window.close() })
        window.setContentSize(CGSize(width: 1240, height: 720))
        window.center()
        shown = dialog
        window.makeKeyAndOrderFront(nil)
        // From the run loop itself: started within a block of the main queue, the modal loop would
        // keep every other block of that queue waiting, and with them all that is done in the window.
        RunLoop.main.perform(inModes: [.common]) {
            MainActor.assumeIsolated {
                // It may be closed again already.
                if shown === dialog { NSApp.runModal(for: window) }
            }
        }
    }

    /// Asks where to save a file made in the window. AppKit's panel rather than `fileExporter`, which writes
    /// the file itself: a window that has the file open has to know before it is written.
    static func placeToSave(_ file: ExportedFile) async -> URL? {
        guard let window = shown?.window else { return nil }
        let panel = NSSavePanel()
        panel.allowedContentTypes = [file.contentType]
        panel.nameFieldStringValue = file.name
        return await withCheckedContinuation { continuation in
            panel.beginSheetModal(for: window) { continuation.resume(returning: $0 == .OK ? panel.url : nil) }
        }
    }

    /// Opens a file made in the window. A window that has it open already goes on showing what it showed.
    static func openSavedFile(at url: URL) {
        if NSDocumentController.shared.document(for: url) == nil { MacAppDelegate.openDocument(at: url) }
    }

    private init(_ title: String, undoManager: UndoManager?, mayClose: @escaping (NSWindow) -> Bool) {
        // Not to be put into the Dock, from where the app would seem not to answer.
        window = NSWindow(contentRect: .zero, styleMask: [.titled, .closable, .resizable], backing: .buffered, defer: true)
        (self.undoManager, self.mayClose) = (undoManager, mayClose)
        super.init()
        window.title = title
        window.isReleasedWhenClosed = false
        // It has nothing to come back to after the app was quit.
        window.isRestorable = false
        window.delegate = self
    }

    func windowWillReturnUndoManager(_ window: NSWindow) -> UndoManager? { undoManager }

    /// The menus would otherwise act on the document of the window behind this one.
    func windowDidBecomeMain(_ notification: Notification) {
        KeyDocumentWindow.shared.model = nil
        KeyDocumentWindow.shared.loungeSearch = nil
    }

    func windowShouldClose(_ sender: NSWindow) -> Bool { mayClose(sender) }

    /// Gives the other windows back, and lets go of the files.
    func windowWillClose(_ notification: Notification) {
        Self.shown = nil
        if NSApp.modalWindow === window {
            NSApp.stopModal()
            // The modal loop looks whether to stop only after an event, and saving may close the window without one.
            if let event = NSEvent.otherEvent(with: .applicationDefined, location: .zero, modifierFlags: [], timestamp: 0,
                                              windowNumber: 0, context: nil, subtype: 0, data1: 0, data2: 0) {
                NSApp.postEvent(event, atStart: false)
            }
        }
        // Not while the window is still closing.
        DispatchQueue.main.async { [window] in window.contentViewController = nil }
    }
}
#else
extension View {
    /// The sheet, as large as an iPad's screen allows, with Close at its top.
    /// - Parameter width: Is told how wide it is: it counts as compact on an iPad however wide it is.
    func filesDialogSheet(_ title: LocalizedStringKey, width: Binding<CGFloat>, close: @escaping () -> Void) -> some View {
        NavigationStack {
            navigationTitle(title)
                .navigationBarTitleDisplayMode(.inline)
                // The document window's back button leaks into the sheet and does nothing there.
                .navigationBarBackButtonHidden()
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) {
                        Button("Close", systemImage: "xmark", action: close)
                            .labelStyle(SheetButtonLabelStyle())
                    }
                }
        }
        .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { width.wrappedValue = $0 }
        .loungeSheetSize()
        // A drag that moves a page or marks an area must not pull the sheet down.
        .interactiveDismissDisabled()
    }
}
#endif
