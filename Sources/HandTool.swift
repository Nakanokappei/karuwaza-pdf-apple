#if os(macOS)
import AppKit
import PDFKit

// The Hand Tool on the Mac: a drag takes hold of the page and moves it, and a click selects neither text
// nor an annotation, so that looking through a document changes nothing. Links are still followed,
// forms filled in and the tabs of arrow sticky notes pressed.
//
// On iOS a finger moves the pages anyway. There the tool only keeps a tap from selecting an annotation
// (`annotationToSelectWithClick`), and text is still selected by a long press.

extension LinkCheckingPDFView {
    /// Takes a press of the mouse with the Hand Tool. False for one on a form field that can be filled in,
    /// or a click on a link, which are PDFKit's.
    func useHand(for press: NSEvent) -> Bool {
        let point = convert(press.locationInWindow, from: nil)
        if model?.canFillForms == true, typeOfAnnotation(at: point) == "Widget" { return false }
        window?.makeFirstResponder(self)
        guard let release = movePages(from: press) else { return true }
        guard typeOfAnnotation(at: point) == "Link" else {
            clearSelection()
            return true
        }
        // PDFKit follows the link when the button goes up, so it gets that event back.
        NSApp.postEvent(release, atStart: true)
        return false
    }

    /// Moves the pages with the pointer until the button goes up. Gives back that event if the pointer had
    /// stayed on the spot, which is a click, and nil after a drag.
    private func movePages(from press: NSEvent) -> NSEvent? {
        guard let window, let scrollView = documentView?.enclosingScrollView else { return nil }
        let pages = scrollView.contentView
        // The place of the document that is held stays under the pointer.
        let held = pages.convert(press.locationInWindow, from: nil)
        var isDragging = false
        defer { if isDragging { NSCursor.openHand.set() } }
        while let event = window.nextEvent(matching: [.leftMouseUp, .leftMouseDragged]) {
            if event.type == .leftMouseUp { return isDragging ? nil : event }
            let start = press.locationInWindow, now = event.locationInWindow
            // A hand is never quite still while it clicks.
            guard isDragging || hypot(now.x - start.x, now.y - start.y) > 3 else { continue }
            isDragging = true
            NSCursor.closedHand.set()
            let under = pages.convert(now, from: nil)
            let moved = CGRect(x: pages.bounds.minX + held.x - under.x, y: pages.bounds.minY + held.y - under.y,
                               width: pages.bounds.width, height: pages.bounds.height)
            pages.scroll(to: pages.constrainBoundsRect(moved).origin)
            scrollView.reflectScrolledClipView(pages)
        }
        return nil
    }

    /// What kind of annotation lies at a point of this view, if any.
    private func typeOfAnnotation(at point: CGPoint) -> String? {
        guard let page = page(for: point, nearest: false) else { return nil }
        return page.annotation(at: convert(point, to: page))?.type
    }

    /// Shows the open hand over the pages while the Hand Tool is in use. False where PDFKit's own pointer
    /// says more: over links and form fields.
    func setHandCursor(for area: PDFAreaOfInterest) -> Bool {
        guard let model, model.annotationTool == .hand, model.pageObjectTool == nil, !model.isMarkingBlackOut,
              area.isDisjoint(with: [.linkArea, .controlArea, .textFieldArea]) else { return false }
        NSCursor.openHand.set()
        return true
    }
}
#endif
