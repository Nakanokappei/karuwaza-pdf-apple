#if os(macOS)
import AppKit

// What the toolbars (ToolbarDocking.swift), the annotation panels (FloatingAnnotationPanels.swift) and the
// sidebar's panels (SidebarPanels.swift) share: they float over the document in front, and are dragged
// from one window into another.

/// Follows the pointer through one drag, until the button goes up or Escape is pressed. A monitor and not
/// the dragged view, as that view goes when what is dragged leaves its window.
@MainActor
final class PanelDragMonitor {
    private var monitor: Any?

    /// `moved` is told of the pointer on the screen, as the window may move under it.
    func start(moved: @escaping (CGPoint) -> Void, ended: @escaping () -> Void, cancelled: @escaping () -> Void) {
        stop()
        monitor = NSEvent.addLocalMonitorForEvents(matching: [.leftMouseDragged, .leftMouseUp, .keyDown]) { event in
            switch event.type {
            case .leftMouseDragged: moved(NSEvent.mouseLocation)
            case .leftMouseUp: ended()
            default:
                let escape: UInt16 = 53
                guard event.keyCode == escape else { return event }
                cancelled()
                return nil
            }
            return event
        }
    }

    func stop() {
        if let monitor { NSEvent.removeMonitor(monitor) }
        monitor = nil
    }
}

/// Runs `update` now, and again whenever something it read has changed, a sheet came or went on a window,
/// or a display did. So floating windows are kept up with the document in front.
@MainActor
final class FloatingWindowUpdates {
    private let update: () -> Void
    private var observers: [NSObjectProtocol] = []

    init(_ update: @escaping () -> Void) {
        self.update = update
        // A sheet dims the panels, and a display taken away brings those on it onto another.
        for name in [NSWindow.willBeginSheetNotification, NSWindow.didEndSheetNotification,
                     NSApplication.didChangeScreenParametersNotification] {
            observers.append(NotificationCenter.default.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                // On the next turn, when the window has or has lost its sheet.
                DispatchQueue.main.async { self?.update() }
            })
        }
        follow()
    }

    private func follow() {
        withObservationTracking {
            update()
        } onChange: { [weak self] in
            // On the next turn: when another window comes to the front there is no document for a
            // moment, and the panels must not blink. It also lets go of a closed document's model.
            DispatchQueue.main.async { self?.follow() }
        }
    }
}

extension NSWindow {
    /// The frontmost window under a place on the screen, leaving out the floating panels.
    static func documentWindow(at pointer: CGPoint) -> NSWindow? {
        NSApp.orderedWindows.first { !($0 is NSPanel) && $0.isVisible && $0.isOnActiveSpace && $0.frame.contains(pointer) }
    }
}

extension NSView {
    var frameOnScreen: CGRect? { window?.convertToScreen(convert(bounds, to: nil)) }
}
#endif
