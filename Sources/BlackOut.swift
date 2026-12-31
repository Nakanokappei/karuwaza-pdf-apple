import ImageIO
import PDFKit
import SwiftUI
import UniformTypeIdentifiers

/// One area marked to be blacked out, in the page's own space (as annotation bounds are).
struct BlackOutArea: Identifiable {
    let id = UUID()
    let page: PDFPage
    let rect: CGRect
}

/// Black Out turns each page with marked areas into a picture of itself, paints the areas black
/// in that picture, and swaps the picture in for the page. No text layer is added, so what was
/// under the areas (and the rest of the page's text) is gone from the file, not just covered.
/// The page is redrawn with PageRedraw, as Page Numbers & Watermark does, but with the picture
/// drawn in place of the original content and without the page's annotations: a note or link
/// over a painted area would otherwise keep what was there.
enum BlackOut {
    /// Pixels per inch of the picture a page becomes: enough to print text sharply, while an A4
    /// page stays around a megabyte as JPEG.
    static let resolution: CGFloat = 300
    /// The longest side of a picture, in pixels, so a poster-sized page does not ask for gigabytes.
    static let maximumPixels: CGFloat = 10_000
    /// JPEG quality of the picture: text stays clean and the file stays small.
    static let jpegQuality: CGFloat = 0.85

    /// A picture of the shown part (crop box) of the page as written in the file, with the
    /// areas (page space) painted black into its pixels, encoded as JPEG so the PDF stores it
    /// compressed. Annotations are not part of the file's page drawing, so none are in it, but for the
    /// `objects` drawn on the page (PageObject.swift), which belong to it.
    static func picture(of source: PageRedraw.Source, crop: CGRect, with objects: [(PageObject, CGRect)] = [], blackingOut areas: [CGRect]) -> CGImage? {
        let scale = min(resolution / 72, maximumPixels / max(crop.width, crop.height, 1))
        let width = Int((crop.width * scale).rounded(.up)), height = Int((crop.height * scale).rounded(.up))
        // Paper is white where the page draws nothing.
        guard let bitmap = CGContext.paper(width: width, height: height) else { return nil }
        // From here on, the bitmap is measured in the page's own space, crop box at its corner.
        bitmap.scaleBy(x: scale, y: scale)
        bitmap.translateBy(x: -crop.minX, y: -crop.minY)
        source.draw(in: bitmap)
        for (object, bounds) in objects { object.draw(in: bounds, color: .init(gray: 0, alpha: 1), context: bitmap) }
        // The black goes into the pixels themselves; nothing of what was under it is kept.
        bitmap.setFillColor(CGColor(gray: 0, alpha: 1))
        for area in areas { bitmap.fill(area) }
        guard let image = bitmap.makeImage() else { return nil }
        // JPEG-backed, so the PDF stores the picture as JPEG rather than as raw pixels.
        return image.encoded(as: .jpeg, quality: jpegQuality).flatMap(CGImage.jpegBacked) ?? image
    }
}

extension ViewerModel {
    /// True when Black Out can be started: in Editing, with pages.
    var canBlackOut: Bool {
        canEditDocument && pageCount > 0
    }

    /// True while areas are being marked; the page view then takes drags as new areas.
    var isMarkingBlackOut: Bool { blackOutAreas != nil }

    /// Starts marking areas to black out. A document whose permissions forbid changing its pages
    /// is refused now, with the reason, rather than after the areas have been marked.
    func startBlackOut() {
        guard canBlackOut else { return }
        guard permitsChangingPages() else { return }
        // The drawing tools would take the same drags.
        annotationTool = .selectText
        blackOutAreas = []
    }

    /// Ends marking without changing the document.
    func cancelBlackOut() {
        blackOutAreas = nil
        isConfirmingBlackOut = false
    }

    /// Marks the rectangle between two points of the page view (top-left origin) on the page
    /// under the first, kept within the page's shown part. A drag too small to see adds nothing.
    func markBlackOutArea(from start: CGPoint, to end: CGPoint) {
        guard isMarkingBlackOut, let (page, _) = pagePoint(fromView: start),
              let rect = pageRect(fromView: CGRect(from: start, to: end), on: page)?
                .intersection(page.bounds(for: .cropBox)),
              rect.width > 2, rect.height > 2 else { return }
        blackOutAreas?.append(BlackOutArea(page: page, rect: rect))
    }

    /// Removes the marked area under a point of the page view, the last marked first.
    func removeBlackOutArea(atView point: CGPoint) {
        guard let index = blackOutAreas?.lastIndex(where: { viewRect(of: $0.rect, on: $0.page)?.contains(point) ?? false })
        else { return }
        blackOutAreas?.remove(at: index)
    }

    /// What the person is told before anything is blacked out. Black Out redraws only the marked pages, so
    /// it names what is left as it was: bookmark names, Document Info and other pages' comments, and on
    /// the Mac the version from before, which Save keeps outside the file (`TabbedDocument.keepVersion`). It also
    /// says what is lost from the file, as saving then writes all of it anew. That is said here, as a notice
    /// of its own would come up while this one is still closing, and be gone before it can be read.
    var blackOutConsequences: String {
        var consequences = String(localized: "Each page with a marked area becomes a picture. Its text can no longer be found, selected or copied, and its annotations and links are removed. Once the document is saved, what was under the areas cannot be recovered from the file. Bookmark names, Document Info and comments on other pages are not changed: if they hold something to hide, change them too.")
        #if os(macOS)
        consequences += "\n\n" + String(localized: "macOS keeps the document as it was before each save on the same disk, for Browse All Versions, with what was under the areas. That is not in the file itself.")
        #endif
        // An earlier change led to that already, and it was said then.
        guard let file = document.fileAsRead, !file.hasOtherChanges else { return consequences }
        return [consequences, String(localized: "Saving this change writes the whole file anew."), lossesOfWritingAnew,
                String(localized: "To keep the original, save under another name.")].joined(separator: "\n\n")
    }

    /// Blacks out the marked areas, as one undo step, and ends marking. Each page with an area
    /// becomes a picture of itself with the areas painted black, without text or annotations.
    func blackOut() {
        isConfirmingBlackOut = false
        guard let areas = blackOutAreas, !areas.isEmpty else { return }
        blackOutAreas = nil
        guard permitsChangingPages() else { return }
        // Pages in document order, each with all of its areas.
        let pages = areas.map(\.page).reduce(into: [PDFPage]()) { pages, page in
            if !pages.contains(where: { $0 === page }) { pages.append(page) }
        }.sorted { document.index(for: $0) < document.index(for: $1) }
        let sources = PageRedraw.sources(for: pages, in: document)
        var isPainted = true
        let redrawn = PageRedraw.redraw(sources, keepingAnnotations: false) { source, context in
            let crop = source.page.bounds(for: .cropBox)
            let rects = areas.filter { $0.page === source.page }.map(\.rect)
            let objects = source.page.annotations.compactMap { annotation in PageObject(of: annotation).map { ($0, annotation.bounds) } }
            // Without the picture the page would come out blank, and the person would believe it blacked out.
            guard let picture = BlackOut.picture(of: source, crop: crop, with: objects, blackingOut: rects) else {
                isPainted = false
                return
            }
            context.draw(picture, in: crop)
        }
        guard isPainted, !sources.isEmpty, let redrawn else {
            editFailure = String(localized: "The areas could not be blacked out.")
            return
        }
        replacePages(redrawn, for: sources.map(\.page), removesContent: true, actionName: String(localized: "Black Out"))
    }
}

/// Lies over the page view while Black Out areas are marked: a drag marks an area on the page
/// under its start, a tap on a marked area removes it, and the bar at the top cancels or goes on
/// to the warning. Nothing in the document changes until the warning is confirmed, so marking
/// is not an undo step.
struct BlackOutCanvas: View {
    @Bindable var model: ViewerModel
    /// The drag in progress, in view coordinates, previewed as the area it would mark.
    @State private var dragged: (start: CGPoint, end: CGPoint)?

    var body: some View {
        // Scrolling, zooming and page edits move the pages under the view; read the areas' places again.
        let _ = model.revision
        let _ = model.scrollPosition
        let marked = (model.blackOutAreas ?? []).compactMap { model.viewRect(of: $0.rect, on: $0.page) }
        ZStack(alignment: .topLeading) {
            Color.clear
            ForEach(Array(marked.enumerated()), id: \.offset) { _, rect in
                Rectangle().path(in: rect).fill(Color.black.opacity(0.6))
                Rectangle().path(in: rect).stroke(Color.red, lineWidth: 1.5)
            }
            if let dragged {
                Rectangle()
                    .path(in: CGRect(from: dragged.start, to: dragged.end))
                    .stroke(Color.red, style: StrokeStyle(lineWidth: 1.5, dash: [5, 3]))
            }
        }
        // Marked areas on pages scrolled out of sight would otherwise show over the bars.
        .clipped()
        .contentShape(Rectangle())
        .pageDrag(model: model) { start, end in
            dragged = (start, end)
        } onEnded: { start, end in
            dragged = nil
            // A tap removes the area under it; a drag marks a new one.
            if hypot(end.x - start.x, end.y - start.y) < 3 {
                model.removeBlackOutArea(atView: start)
            } else {
                model.markBlackOutArea(from: start, to: end)
            }
        } onDiscarded: {
            dragged = nil
        }
        .overlay(alignment: .top) {
            BlackOutBar(model: model).padding(.top, 8)
        }
        .alert("Black Out the Marked Areas?", isPresented: $model.isConfirmingBlackOut) {
            Button("Black Out", role: .destructive) { model.blackOut() }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text(model.blackOutConsequences)
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel(Text("Black Out Area"))
        .accessibilityValue(Text("\(model.blackOutAreas?.count ?? 0) areas marked"))
        .accessibilityHint(Text("Drag over what to black out. Tap a marked area to remove it."))
    }
}

/// What has been marked, with Cancel and Black Out, floating at the top of the page view.
private struct BlackOutBar: View {
    let model: ViewerModel

    var body: some View {
        let count = model.blackOutAreas?.count ?? 0
        HStack(spacing: 16) {
            Button("Cancel", systemImage: "xmark") { model.cancelBlackOut() }
                .labelStyle(.iconOnly)
                // Esc on the Mac and on an iPad's keyboard, without relying on the first responder.
                .keyboardShortcut(.cancelAction)
            Group {
                if count == 0 {
                    Text("Drag over what to black out.")
                } else {
                    Text("\(count) areas marked")
                }
            }
            .font(.callout)
            .lineLimit(1)
            Button("Black Out…") { model.isConfirmingBlackOut = true }
                .bold()
                .disabled(count == 0)
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 8)
        .background(.regularMaterial, in: Capsule())
    }
}

/// The Black Out command, shared by the File menu and the iOS page menu.
struct BlackOutButton: View {
    let model: ViewerModel

    var body: some View {
        Button("Black Out…", systemImage: "text.redaction") { model.startBlackOut() }
            .disabled(!model.canBlackOut || model.isMarkingBlackOut)
    }
}

/// Adds Black Out to the File menu of the focused window, after Page Numbers & Watermark.
struct BlackOutCommands: Commands {
    @MenuViewerModel private var model

    var body: some Commands {
        CommandGroup(after: .importExport) {
            // Without a focused document there is nothing to black out.
            if let model {
                BlackOutButton(model: model)
            } else {
                Button("Black Out…") {}.disabled(true)
            }
        }
    }
}
