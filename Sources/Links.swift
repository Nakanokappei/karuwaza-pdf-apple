import PDFKit

/// Which links in a PDF the app follows: those inside the document, and those to a web page or
/// an email address. Anything else a link can ask for (opening a file or an app, connecting to
/// a file server, another PDF, a script) is refused, because a PDF comes from anybody and such a
/// link reaches outside the app on one click. Links in text from GitHub (MarkdownText.swift) keep
/// to the same kinds of address.
///
/// PDFKit reads a link's action into a class, and that class decides here, not the action's name
/// in the file: a Launch action arrives as a web-address action whose `type` is "Launch", and
/// GoToE and JavaScript as bare `PDFAction`s.
enum LinkPolicy {
    /// What to do with a link that was clicked or tapped.
    enum Decision: Equatable {
        /// PDFKit carries the action out as usual.
        case follow
        /// Nothing happens but a notice that tells why.
        case refuse(reason: String)
    }

    /// The kinds of address a link may open outside the app: web pages and email.
    static let openedSchemes: Set<String> = ["http", "https", "mailto"]

    /// Whether an address is of a kind that may be opened outside the app.
    static func opens(_ url: URL) -> Bool {
        url.scheme.map { openedSchemes.contains($0.lowercased()) } ?? false
    }

    /// Decides whether a link's action may be carried out.
    static func decision(for action: PDFAction) -> Decision {
        switch action {
        // Going to a place in the document, turning pages and clearing the form stay inside it.
        case is PDFActionGoTo, is PDFActionNamed, is PDFActionResetForm:
            return .follow
        // A Launch action opens a file or an app next to the PDF, whatever its address says.
        case let link as PDFActionURL where link.type == "Launch":
            return .refuse(reason: String(localized: "This link was not opened: it would open a file or an app on this device. Karuwaza PDF opens only web pages and email addresses from a PDF."))
        case let link as PDFActionURL:
            // Only a web or email address is opened; file:, smb:, javascript: and the schemes
            // other apps register are not.
            guard let url = link.url, opens(url) else {
                let address = link.url?.absoluteString ?? ""
                return .refuse(reason: String(localized: "This link was not opened: it leads to “\(address)”. Karuwaza PDF opens only web pages and email addresses from a PDF."))
            }
            return .follow
        // GoToR's address is not read: PDFKit leaves it nil in the sandbox, which Swift traps on.
        case is PDFActionRemoteGoTo:
            return .refuse(reason: String(localized: "This link was not opened: it leads to another PDF file. Karuwaza PDF opens only web pages and email addresses from a PDF."))
        // Scripts, embedded files and any action PDFKit has no class for.
        default:
            return .refuse(reason: String(localized: "This link was not opened: it asks for something Karuwaza PDF does not do, such as running a script. Karuwaza PDF opens only web pages and email addresses from a PDF."))
        }
    }
}

/// The page view of a window on macOS and iOS: a PDFView whose links go through `LinkPolicy`.
///
/// PDFKit sends every clicked or tapped link through `perform(_:)`, so this is the one place
/// links are checked. Left alone, PDFKit on macOS opened `file:` and `smb:` links and other apps'
/// addresses straight away (seen on macOS 26).
class LinkCheckingPDFView: PDFView {
    /// The window's model, which shows the notice for a refused link.
    weak var model: ViewerModel?
    /// The zoom that fits the width the pages share, while the app fits it (see `fitToWidth`).
    var commonWidthZoom: CGFloat?

    /// Carries out a link's action if `LinkPolicy` allows it, or tells why not.
    override func perform(_ action: PDFAction) {
        switch LinkPolicy.decision(for: action) {
        case .follow: super.perform(action)
        case .refuse(let reason): model?.linkNotice = reason
        }
    }

    #if os(macOS)
    /// A click on a form field outside Viewing does nothing: the form is filled in Viewing only
    /// (DocumentMode.swift), and PDFKit has no switch to stop it, so the click never reaches it.
    /// A click on the tab of an arrow sticky note goes to its arrow, and one on an annotation that
    /// can be changed selects it. With the Hand Tool a press moves the pages instead (HandTool.swift).
    override func mouseDown(with event: NSEvent) {
        if let model, let tab = model.pressableTab(at: convert(event.locationInWindow, from: nil), in: self) {
            window?.makeFirstResponder(self)
            model.goToArrow(ofTab: tab)
            return
        }
        if let model, model.annotationTool == .hand, useHand(for: event) { return }
        if let model, !model.canFillForms, isFormField(at: convert(event.locationInWindow, from: nil)) {
            window?.makeFirstResponder(self)
            return
        }
        let point = convert(event.locationInWindow, from: nil)
        if let model, let placed = model.annotationToSelectWithClick(
            atView: CGPoint(x: point.x, y: isFlipped ? point.y : bounds.height - point.y)), isClick(event) {
            clearSelection()
            window?.makeFirstResponder(self)
            model.selectWithClick(placed)
            return
        }
        super.mouseDown(with: event)
    }

    override func setCursorFor(_ area: PDFAreaOfInterest) {
        if !setHandCursor(for: area) { super.setCursorFor(area) }
    }

    /// Whether the button pressed goes up again on the spot. Otherwise the drag is given back to
    /// AppKit: text inside a shape or under a mark is selected by dragging over it, as elsewhere.
    private func isClick(_ press: NSEvent) -> Bool {
        while let next = window?.nextEvent(matching: [.leftMouseUp, .leftMouseDragged]) {
            if next.type == .leftMouseUp { return true }
            let start = press.locationInWindow, now = next.locationInWindow
            if hypot(now.x - start.x, now.y - start.y) > 3 {
                NSApp.postEvent(next, atStart: true)
                return false
            }
        }
        return false
    }
    #endif

    /// Whether a point of this view lies on a form field (a widget) of a page.
    func isFormField(at point: CGPoint) -> Bool {
        guard let page = page(for: point, nearest: false) else { return false }
        return page.annotation(at: convert(point, to: page))?.type == "Widget"
    }
}
