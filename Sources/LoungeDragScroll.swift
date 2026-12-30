#if os(macOS)
import AppKit

// Scrolls the Lounge's list while files dragged from it are held near its top or its bottom, so that a folder out of
// sight can be reached with them. iOS does so by itself; on macOS a list scrolls only for what it takes itself, and
// here the rows of the folders take the files (seen on macOS 26.6).

/// How fast a list scrolls under what is held near one of its ends.
enum EdgeScroll {
    /// How far into the list the edge reaches: less than a file's row.
    static let edgePt: CGFloat = 44
    static let fastestPtPerSecond: CGFloat = 900

    /// Slow where the edge begins, so that a folder there can still be aimed at, and fastest at the very end of
    /// the list and beyond it. Negative toward the top, and zero away from both ends.
    static func speedPtPerSecond(at y: CGFloat, from top: CGFloat, to bottom: CGFloat) -> CGFloat {
        // In a very low list the two edges must leave a place between them where nothing moves.
        let edge = min(edgePt, (bottom - top) / 4)
        guard edge > 0 else { return 0 }
        let intoTop = min(1, max(0, (top + edge - y) / edge)), intoBottom = min(1, max(0, (y - (bottom - edge)) / edge))
        return (intoBottom * intoBottom - intoTop * intoTop) * fastestPtPerSecond
    }
}

/// Follows one drag, from when it begins until it is told to stop.
@MainActor
final class LoungeDragScroll: NSObject {
    private weak var list: NSScrollView?
    private var link: CADisplayLink?
    /// Since when the files are held near an end. The list picks up speed from there, so that it does not
    /// run off at once with a file taken up near its end.
    private var heldSince: CFTimeInterval?
    private var lastStep: CFTimeInterval?

    /// How long until the list goes at its full speed.
    private static let speedUpSeconds = 0.6
    /// The longest that one step makes up for, on a computer too busy to show each one: no leaps.
    private static let longestStepSeconds = 0.1

    /// Starts with the list that a row or a picture is in. The shelves in it scroll sideways and are not meant.
    init?(from row: NSView) {
        guard let list = sequence(first: row, next: \.superview).compactMap({ $0 as? NSTableView }).first?.enclosingScrollView
        else { return nil }
        self.list = list
        super.init()
        // The list's own, because the row may leave it while it scrolls.
        let link = list.displayLink(target: self, selector: #selector(step))
        link.add(to: .main, forMode: .common)
        self.link = link
    }

    func stop() {
        link?.invalidate()
        link = nil
    }

    @objc private func step(_ link: CADisplayLink) {
        guard let list, let window = list.window else { return stop() }
        let passed = min(link.timestamp - (lastStep ?? link.timestamp), Self.longestStepSeconds)
        lastStep = link.timestamp
        let inWindow = window.convertPoint(fromScreen: NSEvent.mouseLocation), clip = list.contentView
        let place = clip.convert(inWindow, from: nil), shown = clip.bounds
        // Above and below the list the window still counts, but not beside it or outside the window.
        let isOver = shown.minX...shown.maxX ~= place.x && window.contentView?.frame.contains(inWindow) == true
        let speed = isOver ? EdgeScroll.speedPtPerSecond(at: place.y, from: shown.minY, to: shown.maxY) : 0
        guard speed != 0 else { return heldSince = nil }
        let since = heldSince ?? link.timestamp
        heldSince = since
        let gain = min(1, (link.timestamp - since) / Self.speedUpSeconds)
        list.scrollDown(by: speed * gain * passed)
    }
}

extension NSScrollView {
    /// Scrolls by a distance, a negative one up, and stops at the ends.
    func scrollDown(by distancePt: CGFloat) {
        var place = contentView.bounds
        place.origin.y += distancePt
        contentView.scroll(to: contentView.constrainBoundsRect(place).origin)
        reflectScrolledClipView(contentView)
    }
}
#endif
