import CoreText
import PDFKit
import SwiftUI

/// Draws pages again into a new PDF, so what is added becomes part of the page itself rather
/// than an annotation: other apps show and print it, and it cannot be moved or deleted as a
/// comment. Recognize Text adds its invisible text this way, and Page Numbers & Watermark its
/// text. The copies keep the page's boxes, rotation and annotations; swap them in with
/// ViewerModel.replacePages(_:actionName:), which also carries bookmarks and links over.
///
/// The drawing callback is handed the page as written in the file and decides what to draw, so
/// a caller can also draw something in place of the original content (a picture of the page,
/// as Black Out does; see BlackOut.swift).
enum PageRedraw {
    /// One page to draw again, with its drawing as written in the file.
    struct Source {
        let page: PDFPage
        /// The page as written in the file; see fileDrawings(of:).
        let drawing: CGPDFPage
        /// How far the drawing has to be moved to lie where the page has it. PDFKit puts the corner
        /// of the media box at (0, 0) when it writes a page, and moves the content along.
        let offset: CGVector

        /// A page with its drawing in the bytes PDFKit wrote. Turning and cropping do not matter:
        /// both are left to the page, and its drawing is the whole of it, unturned.
        init(page: PDFPage, drawing: CGPDFPage) {
            self.page = page
            self.drawing = drawing
            let corner = page.bounds(for: .mediaBox).origin, writtenCorner = drawing.getBoxRect(.mediaBox).origin
            offset = CGVector(dx: corner.x - writtenCorner.x, dy: corner.y - writtenCorner.y)
        }

        /// A page drawn from PDFKit's own reading of it, for when the written bytes cannot be read.
        /// Nothing was written, so nothing was moved, whatever box the page has been given since.
        init?(asReadByPDFKit page: PDFPage) {
            guard let drawing = page.pageRef else { return nil }
            self.page = page
            self.drawing = drawing
            offset = .zero
        }

        /// Draws the page's content where it is in the page's own space. Draw it with this, never
        /// with drawPDFPage(drawing): on a page whose media box does not start at (0, 0) the content
        /// would be shifted against everything added to it, and Black Out would miss what it hides.
        func draw(in context: CGContext) {
            context.saveGState()
            context.translateBy(x: offset.dx, y: offset.dy)
            context.drawPDFPage(drawing)
            context.restoreGState()
        }
    }

    /// The pages swapped in by a redraw, with the document they come from.
    struct Result {
        let pages: [PDFPage]
        /// Must be kept as long as the pages may be shown or undone: a page whose document is
        /// gone crashes PDFKit's accessibility (VoiceOver) on its second read, and a copy comes out empty.
        let holder: PDFDocument
    }

    /// The document's pages as written in its bytes, read apart from PDFKit. iOS adds its own
    /// reading of scanned pages to PDFPage.pageRef, and redrawing that would write the text twice.
    /// Nil when the bytes cannot be opened without a password; pageRef is used then.
    @MainActor
    static func fileDrawings(of document: PDFDocument) -> CGPDFDocument? {
        fileDrawings(from: document.dataRepresentation())
    }

    /// The drawings in the document's bytes, unlocked when only an owner password guards them.
    private static func fileDrawings(from data: Data?) -> CGPDFDocument? {
        guard let data, let provider = CGDataProvider(data: data as CFData),
              let drawings = CGPDFDocument(provider) else { return nil }
        // An owner password alone does not keep the pages from being read.
        if drawings.isEncrypted && !drawings.isUnlocked { _ = drawings.unlockWithPassword("") }
        return drawings.isUnlocked ? drawings : nil
    }

    /// The pages of the document paired with their drawings as written in the file, in the order
    /// given. A page no longer in the document is left out.
    @MainActor
    static func sources(for pages: [PDFPage], in document: PDFDocument) -> [Source] {
        pair(pages, in: document, with: fileDrawings(of: document))
    }

    /// The same as sources(for:in:), with the document's bytes written apart from the main
    /// thread: for a large document that takes as long as drawing every page (11 s of 20 for 288
    /// pages on a Mac), and the window would stop answering meanwhile. Empty when the task is
    /// cancelled while the bytes are written.
    @MainActor
    static func sources(for pages: [PDFPage], in document: PDFDocument) async -> [Source] {
        let data = await bytes(of: document)
        guard !Task.isCancelled else { return [] }
        return pair(pages, in: document, with: fileDrawings(from: data))
    }

    /// The document's bytes, written apart from the main thread. Nil when the task is cancelled meanwhile.
    @MainActor
    static func bytes(of document: PDFDocument) async -> Data? {
        // PDFDocument is not Sendable. Writing its bytes only reads it, as PDFView's own drawing
        // threads do, and the caller keeps the document from being changed meanwhile (the
        // progress covers the pages), so it is handed over unchecked.
        let unchecked = UncheckedDocument(document: document)
        let waiting = BytesWait()
        let writing = Task.detached(priority: .userInitiated) { unchecked.document.dataRepresentation() }
        // Writing cannot be stopped part way, so a cancel stops the wait instead: the window
        // gets its sheet back at once and the bytes, when done, are dropped.
        return await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                waiting.start(continuation)
                Task { waiting.finish(with: await writing.value) }
            }
        } onCancel: {
            waiting.finish(with: nil)
        }
    }

    /// Hands the written bytes, or nothing on a cancel, to the wait in bytes(of:),
    /// whichever comes first; the other is ignored.
    private final class BytesWait: @unchecked Sendable {
        private let lock = NSLock()
        private var continuation: CheckedContinuation<Data?, Never>?
        /// The outcome that came before the wait began, as a cancel may.
        private var early: Data??

        func start(_ continuation: CheckedContinuation<Data?, Never>) {
            lock.lock()
            // An outcome that is already in resumes the wait at once.
            if let early {
                lock.unlock()
                continuation.resume(returning: early)
                return
            }
            self.continuation = continuation
            lock.unlock()
        }

        func finish(with data: Data?) {
            lock.lock()
            // Only the first outcome counts; the wait is resumed exactly once.
            guard early == nil else { lock.unlock(); return }
            early = .some(data)
            let waiting = continuation
            continuation = nil
            lock.unlock()
            waiting?.resume(returning: data)
        }
    }

    /// A document handed to another thread to have its bytes written; see bytes(of:).
    private struct UncheckedDocument: @unchecked Sendable {
        let document: PDFDocument
    }

    /// Each page with its drawing in the file's drawings, or PDFKit's own when those cannot be read.
    @MainActor
    private static func pair(_ pages: [PDFPage], in document: PDFDocument, with fileDrawings: CGPDFDocument?) -> [Source] {
        pages.compactMap { page in
            // The page as written in the file (pages there count from 1), or PDFKit's if that cannot be read.
            let index = document.index(for: page)
            guard index != NSNotFound else { return nil }
            guard let drawing = fileDrawings?.page(at: index + 1) else { return Source(asReadByPDFKit: page) }
            return Source(page: page, drawing: drawing)
        }
    }

    /// One page with its drawing as written in the file. Only that page is written out, through a
    /// document of its own, so that a mark on a page of a long document does not wait for the
    /// bytes of all the others.
    @MainActor
    static func source(of page: PDFPage) -> Source? {
        // A copy, because a page belongs to one document at a time.
        let alone = PDFDocument()
        if let copy = page.copy() as? PDFPage { alone.insert(copy, at: 0) }
        guard let drawing = fileDrawings(of: alone)?.page(at: 1) else { return Source(asReadByPDFKit: page) }
        return Source(page: page, drawing: drawing)
    }

    /// Copies of the pages, each drawn by `draw` onto a page of the same media box. All pages go
    /// into one PDF, so a font they share is stored once, not once per page. The page space is
    /// the page's own, unturned; see shownSpace(of:) to draw as the page is shown.
    /// `keepingAnnotations` false leaves the page's annotations behind, as Black Out needs:
    /// a note or link over a painted area would keep what was there. Those in `leavingOut` are left
    /// behind alone, as they are drawn into the page.
    @MainActor
    static func redraw(_ sources: [Source], keepingAnnotations: Bool = true, leavingOut: Set<ObjectIdentifier> = [],
                       drawing draw: (Source, CGContext) -> Void) -> Result? {
        guard !sources.isEmpty, let copy = NewPDF() else { return nil }
        for source in sources { add(source, to: copy, drawing: draw) }
        return finish(copy, copying: sources, keepingAnnotations: keepingAnnotations, leavingOut: leavingOut)
    }

    /// The same as redraw(_:keepingAnnotations:drawing:), a page at a time with the main thread
    /// let go between pages, so the window keeps answering and can show `onPageDrawn` counting
    /// them. Nil, with nothing changed, when the task is cancelled before the last page is done.
    @MainActor
    static func redraw(_ sources: [Source], keepingAnnotations: Bool = true, onPageDrawn: () -> Void,
                       drawing draw: (Source, CGContext) -> Void) async -> Result? {
        guard !sources.isEmpty, let copy = NewPDF() else { return nil }
        for source in sources {
            guard !Task.isCancelled else { return nil }
            add(source, to: copy, drawing: draw)
            onPageDrawn()
            // A short sleep rather than Task.yield(): the run loop must turn for the progress to be
            // drawn and a click on Cancel to arrive, and a yield on the main actor may not let it.
            try? await Task.sleep(for: .milliseconds(1))
        }
        guard !Task.isCancelled else { return nil }
        return finish(copy, copying: sources, keepingAnnotations: keepingAnnotations)
    }

    /// Draws one page of the copy, on a page of the original's media box. Shared by both ways
    /// of redrawing.
    @MainActor
    private static func add(_ source: Source, to copy: NewPDF, drawing draw: (Source, CGContext) -> Void) {
        copy.addPage(mediaBox: source.page.bounds(for: .mediaBox)) { draw(source, $0) }
    }

    /// Ends the copy and gives each page its original's crop box, rotation and annotations.
    @MainActor
    private static func finish(_ copy: NewPDF, copying sources: [Source], keepingAnnotations: Bool,
                               leavingOut: Set<ObjectIdentifier> = []) -> Result? {
        // Annotations drawn into a page are often see-through.
        guard let made = copy.finish(blendingInRGB: !leavingOut.isEmpty) else { return nil }
        for (redrawn, source) in zip(made.pages, sources) {
            redrawn.setBounds(source.page.bounds(for: .cropBox), for: .cropBox)
            redrawn.rotation = source.page.rotation
            // Notes, highlights, links and form fields carry over; popups are recreated by PDFKit as needed.
            for annotation in source.page.annotations where keepingAnnotations && annotation.type != "Popup" {
                guard !leavingOut.contains(ObjectIdentifier(annotation)) else { continue }
                guard let copy = annotation.copy() as? PDFAnnotation else { continue }
                copy.takeStateHere(from: annotation)
                copy.quartzLook = annotation.quartzLook
                redrawn.addAnnotation(copy)
            }
        }
        return Result(pages: made.pages, holder: made.holder)
    }

    /// The page's size as shown: its crop box, turned a quarter when the page is. Not tied to the
    /// main actor, as Export Page as Image draws its pictures while the save panel writes them.
    static func shownSize(of page: PDFPage) -> CGSize {
        shownSize(of: page.bounds(for: .cropBox).size, turnedBy: page.rotation)
    }

    /// The size of an area of a page as shown, which a quarter turn of the page turns with it.
    static func shownSize(of size: CGSize, turnedBy rotation: Int) -> CGSize {
        rotation % 180 == 0 ? size : CGSize(width: size.height, height: size.width)
    }

    /// An area of a page as shown, measured from its own bottom left: the space `shownSpace` maps from.
    static func shownBox(of area: CGRect, turnedBy rotation: Int) -> CGRect {
        CGRect(origin: .zero, size: shownSize(of: area.size, turnedBy: rotation))
    }

    /// Maps the page as shown (points, origin at the bottom left of the shown crop box) to the
    /// page's own space. A page with /Rotate 90 is shown turned a quarter clockwise, so its shown
    /// space is the page's turned a quarter counterclockwise, and so on.
    @MainActor
    static func shownSpace(of page: PDFPage) -> CGAffineTransform {
        shownSpace(of: page.bounds(for: .cropBox), turnedBy: page.rotation)
    }

    /// The same for one area of a page with that rotation: maps the area as shown, its origin at
    /// its own bottom left, to where it is in the page's own space.
    static func shownSpace(of area: CGRect, turnedBy rotation: Int) -> CGAffineTransform {
        switch rotation.withinFullTurn {
        case 90: CGAffineTransform(a: 0, b: 1, c: -1, d: 0, tx: area.maxX, ty: area.minY)
        case 180: CGAffineTransform(a: -1, b: 0, c: 0, d: -1, tx: area.maxX, ty: area.maxY)
        case 270: CGAffineTransform(a: 0, b: -1, c: 1, d: 0, tx: area.minX, ty: area.maxY)
        default: CGAffineTransform(translationX: area.minX, y: area.minY)
        }
    }
}

extension PDFDocument {
    nonisolated(unsafe) private static var holdersKey: UInt8 = 0

    /// Keeps a PDF that new pages or a signature come from (a `holder`) for as long as this
    /// document, which they are put in, also while Undo has them out of it. It is the document that
    /// keeps it, not the window's model: Keep My Changes shows the same document in a new model,
    /// and a save can come after the model is gone. PDFDocument has no place of its own for this.
    /// A copy of a page put in another document is not covered: like Extract Page and the removal of
    /// a password, write that document while this one is still there.
    func keepAlive(_ holder: PDFDocument) {
        let holders = objc_getAssociatedObject(self, &Self.holdersKey) as? [PDFDocument] ?? []
        objc_setAssociatedObject(self, &Self.holdersKey, holders + [holder], .OBJC_ASSOCIATION_RETAIN_NONATOMIC)
    }
}

extension ViewerModel {
    /// Swaps redrawn pages in where their originals are, as one undo step. Bookmarks and links
    /// that led to an original lead to its copy. `removesContent` says that something of the originals
    /// must be gone from the saved file, as Black Out needs. The person has to be told of it before: see
    /// `blackOutConsequences`.
    func replacePages(_ redrawn: PageRedraw.Result, for originals: [PDFPage], removesContent: Bool = false, actionName: String) {
        if removesContent, permitsChangingPages() { document.fileAsRead?.otherChangeWasMade() }
        document.keepAlive(redrawn.holder)
        apply(.replace(zip(originals, redrawn.pages).map { PageReplacement(old: $0, new: $1) }), actionName: actionName)
    }
}

/// The font of the text Karuwaza PDF writes into pages: Hiragino Sans, in a weight iOS puts in the
/// file as only the characters used.
///
/// On iOS (seen on 17.5 and 26.2), text in W3 or W6 adds 400 to 500 KB of font to the file as soon as
/// it holds a Japanese character, and some 40 KB when it does not; W4, W5, W7 and W8 add under
/// 10 KB. macOS adds little in any weight. The same weights are used on both, so a page looks the
/// same wherever it was made.
enum PageFont {
    /// The regular weight, W4. iOS 17 has no W4, so W5 stands in for it.
    static func regular(size: CGFloat) -> CTFont {
        let names = ["HiraginoSans-W4", "HiraginoSans-W5"]
        let fonts = names.map { CTFontCreateWithName($0 as CFString, size, nil) }
        // For a name it does not have, Core Text gives another font instead of none.
        return zip(names, fonts).first { $0 == CTFontCopyPostScriptName($1) as String }?.1 ?? fonts[0]
    }

    /// The heavy weight, W7, for a watermark: large, faint text has to stay easy to see.
    static func heavy(size: CGFloat) -> CTFont {
        CTFontCreateWithName("HiraginoSans-W7" as CFString, size, nil)
    }
}

/// How many of the pages a long task set out to go through are done: Recognize Text reading
/// them, Page Numbers & Watermark drawing them.
struct PageProgress {
    var finishedPages: Int
    let totalPages: Int
}

/// Covers what is behind it while a task goes through pages, with its progress and a Cancel
/// button. Recognize Text puts it over the pages, Page Numbers & Watermark over its sheet.
struct PageProgressView: View {
    let title: LocalizedStringKey
    let progress: PageProgress
    /// What is worked on, for work that does not go page by page.
    var detail: String?
    let cancel: () -> Void

    var body: some View {
        ZStack {
            // Holds back clicks and taps on what is underneath until the task is done.
            Rectangle().fill(.black.opacity(0.15)).ignoresSafeArea()
            VStack(spacing: 12) {
                ProgressView(value: Double(progress.finishedPages), total: Double(progress.totalPages)) {
                    Text(title)
                } currentValueLabel: {
                    // The page being worked on, counted from 1.
                    if let detail {
                        Text(verbatim: detail).lineLimit(1).truncationMode(.middle)
                    } else {
                        Text("Page \(min(progress.finishedPages + 1, progress.totalPages)) of \(progress.totalPages)")
                    }
                }
                Button("Cancel", role: .cancel, action: cancel)
            }
            .padding(20)
            .frame(maxWidth: 320)
            .background(.regularMaterial, in: .rect(cornerRadius: 12))
        }
        .accessibilityElement(children: .contain)
        // What is underneath cannot be used meanwhile, so VoiceOver stays here.
        .accessibilityAddTraits(.isModal)
    }
}
