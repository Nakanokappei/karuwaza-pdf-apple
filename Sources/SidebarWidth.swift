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

    #if os(iOS)
    /// The widest the sidebar may be in a window this wide.
    static func maximum(inWindowWidth windowWidth: CGFloat) -> CGFloat {
        max(minimum, min(maximum, windowWidth - minimumPagesWidth))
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
/// The handle on the edge of a column of panels that is toward the pages. Beside the thumbnails, not over
/// them: a scroll bar may be there.
struct SidebarHandle: View {
    let side: SidebarSide
    /// How wide the column is now.
    let width: CGFloat
    let panels: SidebarPanels
    @State private var isHovering = false
    /// The width when the drag began.
    @State private var widthAtStart: CGFloat = 0

    var body: some View {
        SidebarGrip(isActive: isHovering)
            .frame(width: 10)
            .frame(maxHeight: .infinity)
            .overlay {
                DividerDragArea(isVertical: true) {
                    widthAtStart = width
                } moved: { distance in
                    panels.setWidth(widthAtStart + (side == .left ? distance : -distance), of: side)
                }
            }
            .onHover { isHovering = $0 }
            .help(Text("Drag to change the width of the sidebar"))
            .accessibilityElement()
            .accessibilityLabel(Text("Sidebar Width"))
            .accessibilityValue(Text(verbatim: "\(Int(width))"))
            .accessibilityAdjustableAction { direction in
                switch direction {
                case .increment: panels.setWidth(width + 40, of: side)
                case .decrement: panels.setWidth(width - 40, of: side)
                @unknown default: break
                }
            }
    }
}

/// Takes the drags that move a line between two things. An AppKit view, for the cursor before macOS 15.
struct DividerDragArea: NSViewRepresentable {
    /// Whether the line stands upright and goes left and right.
    let isVertical: Bool
    let began: () -> Void
    /// Told how far right or down the pointer has come since the drag began.
    let moved: (CGFloat) -> Void

    func makeNSView(context: Context) -> DragView { DragView() }

    func updateNSView(_ view: DragView, context: Context) {
        view.isVertical = isVertical
        view.began = began
        view.moved = moved
    }

    final class DragView: NSView {
        var isVertical = true
        var began: () -> Void = {}
        var moved: (CGFloat) -> Void = { _ in }
        private var start = CGPoint.zero

        override var mouseDownCanMoveWindow: Bool { false }
        override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
        override func resetCursorRects() { addCursorRect(bounds, cursor: isVertical ? .resizeLeftRight : .resizeUpDown) }

        override func mouseDown(with event: NSEvent) {
            start = event.locationInWindow
            began()
        }

        override func mouseDragged(with event: NSEvent) {
            let now = event.locationInWindow
            moved(isVertical ? now.x - start.x : start.y - now.y)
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
