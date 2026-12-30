import SwiftUI

// Focus, as Word's: only the pages. The window goes to full screen (on the Mac; an iPad's window
// is as large as it is) and the tab bar, the toolbar, the sidebar, the status bar and the system's
// bars are hidden. Esc, or Exit Focus at the top edge, brings them back. Started from the status
// bar or View › Focus. On the Mac the window (`TabbedWindowController.setFocus`) does the full
// screen and the tab bar; the document's view hides the rest.

extension ViewerModel {
    /// Shows only the pages.
    func enterFocus() {
        guard !isLocked, pageCount > 0 else { return }
        isInFocus = true
    }

    /// Brings the bars back.
    func exitFocus() {
        isInFocus = false
    }
}

/// The Focus command, shared by the status bar and the View menu.
struct FocusButton: View {
    let model: ViewerModel

    var body: some View {
        Button("Focus", systemImage: "arrow.up.left.and.arrow.down.right") { model.enterFocus() }
            .disabled(model.isLocked || model.pageCount == 0)
            .help(Text("Focus"))
    }
}

/// Exit Focus, at the top edge of the pages while in Focus. On the Mac it shows when the pointer
/// comes near the top edge, as Word's; on an iPad, which has no pointer to come there, it stays.
/// Esc works all the time. The pointer is watched by an AppKit event monitor rather than SwiftUI's
/// hover, which never fires over PDFKit's own view; nothing is laid over the pages, so the top of
/// the pages is clicked as ever.
struct FocusExit: ViewModifier {
    let model: ViewerModel
    @State private var isPointerNearTop = false
    #if os(macOS)
    /// The monitor of pointer moves, there only while in Focus.
    @State private var pointerMonitor: Any?
    #endif

    /// How near the top edge the pointer brings Exit Focus out.
    private static let topEdgeReach: CGFloat = 60

    func body(content: Content) -> some View {
        content
            #if os(macOS)
            .onChange(of: model.isInFocus, initial: true) { _, isInFocus in
                watchesPointer(isInFocus)
            }
            .onDisappear { watchesPointer(false) }
            #endif
            .overlay(alignment: .top) {
                if model.isInFocus {
                    Button("Exit Focus", systemImage: "arrow.down.right.and.arrow.up.left") { model.exitFocus() }
                        .labelStyle(.titleAndIcon)
                        .keyboardShortcut(.cancelAction)
                        .buttonStyle(.bordered)
                        .buttonBorderShape(.capsule)
                        // A bordered button's fill is see-through: in Dark Mode its white title
                        // vanished over a white page. A solid backing keeps it on any page.
                        .background(.regularMaterial, in: Capsule())
                        .shadow(radius: 3)
                        #if os(iOS)
                        .controlSize(.large)
                        #endif
                        .padding(.top, 8)
                        .opacity(isShown ? 1 : 0)
                        // Hidden, it is not to be clicked by chance; Esc still reaches it.
                        .allowsHitTesting(isShown)
                        .animation(.easeInOut(duration: 0.15), value: isPointerNearTop)
                }
            }
    }

    #if os(macOS)
    /// Starts or stops watching how near the window's top edge the pointer is.
    private func watchesPointer(_ isWatching: Bool) {
        if let pointerMonitor { NSEvent.removeMonitor(pointerMonitor) }
        pointerMonitor = nil
        isPointerNearTop = false
        guard isWatching else { return }
        // A window gets pointer moves without a button down only when it asks for them.
        NSApp.keyWindow?.acceptsMouseMovedEvents = true
        pointerMonitor = NSEvent.addLocalMonitorForEvents(matching: [.mouseMoved]) { event in
            if let window = event.window, let height = window.contentView?.bounds.height {
                // Window coordinates count up from the bottom.
                isPointerNearTop = height - event.locationInWindow.y < Self.topEdgeReach
            }
            return event
        }
    }
    #endif

    private var isShown: Bool {
        #if os(macOS)
        isPointerNearTop
        #else
        true
        #endif
    }
}
