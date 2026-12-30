import SwiftUI

// The sidebar's width and the handle on its edge that changes it. The width is the same in every
// window and kept for the next time.

/// How wide the sidebar may be, in points, and the width it starts with.
enum SidebarWidth {
    static let key = "sidebarWidth"
    #if os(macOS)
    static let initial = 200.0
    static let minimum = 160.0
    #else
    static let initial = 280.0
    /// The bar of Select needs this much.
    static let minimum = 240.0
    #endif
    static let maximum = 640.0
    /// The width the pages beside it keep in any case.
    static let minimumPagesWidth = 320.0

    /// The widest the sidebar may be in a window this wide.
    static func maximum(inWindowWidth windowWidth: CGFloat) -> CGFloat {
        max(minimum, min(maximum, windowWidth - minimumPagesWidth))
    }

    #if os(macOS)
    /// The width it was last dragged to.
    static var chosen: CGFloat {
        let kept = UserDefaults.standard.double(forKey: key)
        return kept > 0 ? min(max(kept, minimum), maximum) : initial
    }
    #endif
}

/// The bar that shows where to take hold of the sidebar's edge.
private struct SidebarGrip: View {
    let isActive: Bool

    var body: some View {
        Capsule()
            .fill(Color.secondary.opacity(isActive ? 0.95 : 0.7))
            .frame(width: 5, height: 48)
    }
}

#if os(macOS)
/// The handle on the right edge of the sidebar. It moves the divider of the split view the sidebar
/// is in, so the divider itself can still be dragged as well.
struct SidebarHandle: View {
    @State private var isHovering = false

    var body: some View {
        SidebarGrip(isActive: isHovering)
            .frame(width: 10)
            .frame(maxHeight: .infinity)
            .overlay { DividerDragArea() }
            .onHover { isHovering = $0 }
            .help(Text("Drag to change the width of the sidebar"))
            // The split view's own divider is there for VoiceOver.
            .accessibilityHidden(true)
    }
}

/// Takes the drags on the handle. An AppKit view, as SwiftUI cannot set a split view's divider.
private struct DividerDragArea: NSViewRepresentable {
    func makeNSView(context: Context) -> DragView { DragView() }
    func updateNSView(_ view: DragView, context: Context) {}

    final class DragView: NSView {
        /// How far right of the pointer the divider was when the drag began.
        private var dividerOffset: CGFloat = 0

        /// The split view whose first column this view is in.
        private var splitView: NSSplitView? {
            sequence(first: self as NSView, next: \.superview).lazy.compactMap { $0 as? NSSplitView }.first
        }

        /// Keeps the sidebar out of the title bar. AppKit takes the first split view of a window for
        /// one whose sidebar reaches up under the title bar, and kept the top of the sidebar clear
        /// of it; here the tab bar and the toolbar row are above, so that was an empty band.
        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            guard window != nil, let splitView,
                  let sidebar = (splitView.delegate as? NSSplitViewController)?.splitViewItems.first else { return }
            sidebar.allowsFullHeightLayout = false
            splitView.arrangedSubviews.first?.needsUpdateConstraints = true
        }

        override var mouseDownCanMoveWindow: Bool { false }
        override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
        override func resetCursorRects() { addCursorRect(bounds, cursor: .resizeLeftRight) }

        override func mouseDown(with event: NSEvent) {
            guard let splitView, let sidebar = splitView.arrangedSubviews.first else { return }
            dividerOffset = sidebar.frame.maxX - splitView.convert(event.locationInWindow, from: nil).x
        }

        override func mouseDragged(with event: NSEvent) {
            guard let splitView else { return }
            let place = splitView.convert(event.locationInWindow, from: nil).x + dividerOffset
            // Held at the narrowest, where the split view would hide the sidebar instead.
            let widest = SidebarWidth.maximum(inWindowWidth: splitView.bounds.width)
            splitView.setPosition(min(max(place, SidebarWidth.minimum), widest), ofDividerAt: 0)
        }

        override func mouseUp(with event: NSEvent) {
            guard let sidebar = splitView?.arrangedSubviews.first else { return }
            UserDefaults.standard.set(Double(sidebar.frame.width), forKey: SidebarWidth.key)
        }
    }
}
#else
/// The handle between the sidebar and the pages in a wide window (iPad), over the line between them.
struct SidebarHandle: View {
    @Binding var width: Double
    /// The widest the sidebar may be in this window.
    let maximum: CGFloat
    /// The width when the drag began; nil while there is none.
    @State private var widthAtStart: Double?

    var body: some View {
        SidebarGrip(isActive: widthAtStart != nil)
            // Narrower than a finger's 44 points, to leave the pages beside it their taps, but
            // well taller.
            .frame(width: 24, height: 120)
            .contentShape(Rectangle())
            .hoverEffect()
            // In the window's space, as the handle itself moves with the drag.
            .gesture(DragGesture(minimumDistance: 1, coordinateSpace: .global)
                .onChanged { drag in
                    let start = widthAtStart ?? min(width, maximum)
                    widthAtStart = start
                    width = clamped(start + drag.translation.width)
                }
                .onEnded { _ in widthAtStart = nil })
            .accessibilityElement()
            .accessibilityLabel(Text("Sidebar Width"))
            .accessibilityValue(Text(verbatim: "\(Int(min(width, maximum)))"))
            .accessibilityAdjustableAction { direction in
                switch direction {
                case .increment: width = clamped(width + 40)
                case .decrement: width = clamped(width - 40)
                @unknown default: break
                }
            }
    }

    private func clamped(_ width: Double) -> Double { min(max(width, SidebarWidth.minimum), maximum) }
}
#endif
