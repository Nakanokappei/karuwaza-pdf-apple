import SwiftUI

/// App entry point. On iOS a document browser with one document screen per PDF; on macOS windows
/// of tabs, each holding several PDFs and a Lounge (TabbedWindow.swift), whose documents AppKit
/// opens and saves. The menus are SwiftUI's on both.
@main
struct KaruwazaPDFApp: App {
    #if os(macOS)
    // Opens a window with the Lounge at launch and from the Dock.
    @NSApplicationDelegateAdaptor private var appDelegate: MacAppDelegate
    #elseif os(iOS)
    // Opens what another app sends with Open With while this one is running.
    @UIApplicationDelegateAdaptor private var openWith: OpenWithAppDelegate
    #endif

    var body: some Scene {
        #if os(macOS)
        // The windows are AppKit's, which SwiftUI has no scene for; the menus hang on the one scene
        // there is, the Settings window, which opens only from the app menu.
        Settings { SettingsView() }
            .commands {
                TabbedWindowCommands()
                documentCommands
            }
        #else
        // A document that is edited can only be declared together with how a new one is made; nothing
        // on iOS offers to make one (StartScreen.swift).
        DocumentGroup(newDocument: { PDFFileDocument() }) { file in
            DocumentView(file: file.document, fileURL: file.fileURL)
        }
        .commands { documentCommands }
        #endif
    }

    /// The menus that act on the document shown.
    @CommandsBuilder
    private var documentCommands: some Commands {
        #if os(iOS)
        SidebarCommands()
        #endif
        ViewerCommands()
        PageCommands()
        ToolCommands()
        FormCommands()
        DocumentInfoCommands()
        ExportCommands()
        PageNumbersAndWatermarkCommands()
        BlackOutCommands()
    }
}
