import CoreText
import PDFKit
import SwiftUI
import Vision

/// One line of text Vision read on a page, placed in the page as it is shown.
struct RecognizedLine: Sendable {
    let text: String
    /// The line's corners in the shown page, 0...1 on each axis with the origin at the bottom left.
    /// A line that slopes, or runs down the page, has corners that are no upright box.
    let corners: Corners
    /// The places the line's lower edge runs through, evenly from its start to its end and measured
    /// as the corners are. A straight line has its two ends only, a line on a bent page more.
    let lowerEdge: [CGPoint]

    init(text: String, corners: Corners, lowerEdge: [CGPoint]? = nil) {
        self.text = text
        self.corners = corners
        self.lowerEdge = lowerEdge ?? [corners.bottomLeft, corners.bottomRight]
    }

    /// The line as Vision reads it best. Nil where that is nothing but blanks.
    init?(bestCandidate text: String?, corners: Corners) {
        guard let text, !text.trimmingCharacters(in: .whitespaces).isEmpty else { return nil }
        self.init(text: text, corners: corners)
    }

    init(text: String, normalizedBox: CGRect) {
        self.init(text: text, corners: Corners(normalizedBox))
    }

    /// The upright box around the line, measured as its corners are.
    var normalizedBox: CGRect { corners.boundingBox }
}

/// Reads scanned pages with Vision and rebuilds them with an invisible text layer, so their
/// text can be found, selected and copied while the page looks exactly as before.
enum TextRecognition {
    /// Pixels per inch of the picture Vision reads.
    static let resolution: CGFloat = 200
    /// Languages tried, in order of preference.
    static let languages = ["ja-JP", "en-US"]

    /// True when the page has no text of its own, as with a scan or a photo. The page's drawing
    /// is read for text operators: PDFPage.string will not do, as iOS fills it in for scanned
    /// pages with its own reading, which is not saved in the file. Like `picture`, not tied to the main
    /// actor: the Lounge's search reads documents of its own away from it.
    static func needsRecognition(_ page: PDFPage) -> Bool {
        guard let pageRef = page.pageRef, let pageDictionary = pageRef.dictionary else { return false }
        var resources: CGPDFDictionaryRef?
        CGPDFDictionaryGetDictionary(pageDictionary, "Resources", &resources)
        // The page's own content streams, as written in the file: one stream or an array of them.
        var contents: [CGPDFStreamRef] = []
        var single: CGPDFStreamRef?
        var array: CGPDFArrayRef?
        if CGPDFDictionaryGetStream(pageDictionary, "Contents", &single), let single {
            contents = [single]
        } else if CGPDFDictionaryGetArray(pageDictionary, "Contents", &array), let array {
            for index in 0..<CGPDFArrayGetCount(array) {
                var stream: CGPDFStreamRef?
                if CGPDFArrayGetStream(array, index, &stream), let stream { contents.append(stream) }
            }
        }
        // The page's stream is only the parent, for resources the content streams do not name.
        let pageStream = CGPDFContentStreamCreateWithPage(pageRef)
        let search = TextOperatorSearch()
        let found = contents.contains { stream in
            guard let streamResources = resources ?? CGPDFStreamGetDictionary(stream) else { return false }
            return search.finds(in: CGPDFContentStreamCreateWithStream(stream, streamResources, pageStream))
        }
        return !found
    }

    /// Draws the page as it is shown (turned, cropped), without its annotations, for Vision to read.
    /// With a limit for its longer side, a very large page is drawn more coarsely.
    static func picture(of page: PDFPage, resolution: CGFloat = resolution, longestSidePx: CGFloat = .infinity) -> CGImage? {
        let shown = PageRedraw.shownSize(of: page)
        let limit = longestSidePx * 72 / max(shown.width, shown.height, 1)
        // Comments drawn over a scan are not part of its text.
        return page.picture(resolution: min(resolution, limit), showingAnnotations: false)
    }

    /// Reads the lines of text in a picture, in languages given with the main one first. Runs off
    /// the main thread.
    nonisolated static func recognizeLines(in picture: CGImage, languages: [String] = languages) throws -> [RecognizedLine] {
        let request = VNRecognizeTextRequest()
        request.recognitionLevel = .accurate
        request.recognitionLanguages = languages
        request.usesLanguageCorrection = true
        try VNImageRequestHandler(cgImage: picture).perform([request])
        // Each observation is a line; its best candidate is the text we keep.
        return (request.results ?? []).compactMap { observation in
            RecognizedLine(bestCandidate: observation.topCandidates(1).first?.string,
                           corners: Corners(topLeft: observation.topLeft, topRight: observation.topRight,
                                            bottomLeft: observation.bottomLeft, bottomRight: observation.bottomRight))
        }
    }

    /// Reads the pages one by one, in order, and returns those on which text was found with
    /// their lines. Stops early when the task is cancelled; `onPageRead` is told after each page.
    /// Shared by the window's Recognize Text and the Shortcuts action.
    @MainActor
    static func read(_ pages: [PDFPage], onPageRead: () -> Void = {}) async -> [(page: PDFPage, lines: [RecognizedLine])] {
        var readPages: [(page: PDFPage, lines: [RecognizedLine])] = []
        for page in pages {
            // Drawing the page uses PDFKit, so it stays on the main thread; reading runs apart.
            guard !Task.isCancelled, let picture = picture(of: page) else { break }
            let lines = try? await Task.detached(priority: .userInitiated) {
                try recognizeLines(in: picture)
            }.value
            if Task.isCancelled { break }
            if let lines, !lines.isEmpty { readPages.append((page, lines)) }
            onPageRead()
        }
        return readPages
    }

    /// Why no page could be given its text.
    enum Failure: LocalizedError {
        /// Vision found no line on any of the pages it read.
        case noTextFound
        /// The pages could not be drawn again with their text.
        case pagesNotRebuilt

        var errorDescription: String? {
            switch self {
            case .noTextFound: String(localized: "No text was found on the pages without text.")
            case .pagesNotRebuilt: String(localized: "The recognized text could not be added to the pages.")
            }
        }
    }

    /// Copies of the read pages of the document with their lines as invisible text, paired with
    /// the pages they replace. Shared by the window's Recognize Text and the Shortcuts action;
    /// the caller swaps them in with PageEdit.replace and keeps the result's holder alive.
    @MainActor
    static func pagesWithTextLayer(for readPages: [(page: PDFPage, lines: [RecognizedLine])],
                                   in document: PDFDocument) throws(Failure) -> (originals: [PDFPage], redrawn: PageRedraw.Result) {
        let linesFor = Dictionary(readPages.map { (ObjectIdentifier($0.page), $0.lines) }, uniquingKeysWith: { $1 })
        let toRebuild = PageRedraw.sources(for: readPages.map(\.page), in: document).map { source in
            ReadPage(source: source, lines: linesFor[ObjectIdentifier(source.page)] ?? [])
        }
        // Say which went wrong: nothing to read on the scans, or the pages could not be rebuilt.
        guard let redrawn = pagesWithTextLayer(toRebuild) else {
            throw readPages.isEmpty ? .noTextFound : .pagesNotRebuilt
        }
        return (toRebuild.map(\.page), redrawn)
    }

    /// One page that was read, ready to be rebuilt with its text.
    struct ReadPage {
        let source: PageRedraw.Source
        let lines: [RecognizedLine]
        var page: PDFPage { source.page }
    }

    /// Copies of the pages with their lines written over them in invisible text. The original
    /// content is drawn as it is, unturned, so each copy keeps the same boxes and rotation.
    @MainActor
    static func pagesWithTextLayer(_ readPages: [ReadPage]) -> PageRedraw.Result? {
        let linesFor = Dictionary(readPages.map { (ObjectIdentifier($0.page), $0.lines) }, uniquingKeysWith: { $1 })
        return PageRedraw.redraw(readPages.map(\.source)) { source, context in
            // The original content, untouched; annotations stay annotations and are copied over.
            source.draw(in: context)
            drawInvisibleText(linesFor[ObjectIdentifier(source.page)] ?? [], on: source.page, in: context)
        }
    }

    /// Writes each line in invisible text along its own slope, stretched to fill the corners
    /// Vision found it in. On a bent page the letters are raised or lowered to follow the bend.
    @MainActor
    private static func drawInvisibleText(_ lines: [RecognizedLine], on page: PDFPage, in context: CGContext) {
        let shown = PageRedraw.shownSize(of: page)
        func place(_ point: CGPoint) -> CGPoint { CGPoint(x: point.x * shown.width, y: point.y * shown.height) }
        context.saveGState()
        // Lines are placed as the page is shown, so a turned page gets its text turned with it.
        context.concatenate(PageRedraw.shownSpace(of: page))
        context.setTextDrawingMode(.invisible)
        for line in lines {
            let start = place(line.corners.bottomLeft), end = place(line.corners.bottomRight)
            let top = place(line.corners.topLeft)
            let width = hypot(end.x - start.x, end.y - start.y)
            let height = hypot(top.x - start.x, top.y - start.y)
            guard width > 0, height > 0 else { continue }
            let font = PageFont.regular(size: height * 0.85)
            let attributed = NSAttributedString(string: line.text,
                                                attributes: [.init(kCTFontAttributeName as String): font])
            let typeset = CTLineCreateWithAttributedString(attributed)
            let typesetWidth = CTLineGetTypographicBounds(typeset, nil, nil, nil)
            guard typesetWidth > 0 else { continue }
            // Place the line's start where the box starts, turn it the way the line runs, then
            // stretch it to the line's length.
            let toLine = CGAffineTransform(translationX: start.x, y: start.y)
                .rotated(by: atan2(end.y - start.y, end.x - start.x))
                .scaledBy(x: width / typesetWidth, y: 1)
            context.saveGState()
            context.concatenate(toLine)
            context.textPosition = CGPoint(x: 0, y: height * 0.15)
            if line.lowerEdge.count > 2 {
                let toLetters = toLine.inverted()
                draw(typeset, raisedTo: line.lowerEdge.map { place($0).applying(toLetters) }, width: typesetWidth, in: context)
            } else {
                CTLineDraw(typeset, context)
            }
            context.restoreGState()
        }
        context.restoreGState()
    }

    /// Draws the line from the text position with each letter raised to the lower edge, whose
    /// points stand evenly along the width. The letters are not turned with the edge, nor is the
    /// line cut into pieces that are: PDFKit puts a space or a new line wherever the direction of
    /// text changes, and words would no longer be found.
    private static func draw(_ line: CTLine, raisedTo lowerEdge: [CGPoint], width: CGFloat, in context: CGContext) {
        let baseline = context.textPosition.y
        func rise(at x: CGFloat) -> CGFloat {
            let place = min(max(x / width, 0), 1) * CGFloat(lowerEdge.count - 1)
            let index = min(Int(place), lowerEdge.count - 2)
            return lowerEdge[index].y + (lowerEdge[index + 1].y - lowerEdge[index].y) * (place - CGFloat(index))
        }
        context.textMatrix = .identity
        for run in CTLineGetGlyphRuns(line) as? [CTRun] ?? [] {
            let count = CTRunGetGlyphCount(run)
            var glyphs = [CGGlyph](repeating: 0, count: count)
            var positions = [CGPoint](repeating: .zero, count: count)
            var advances = [CGSize](repeating: .zero, count: count)
            CTRunGetGlyphs(run, CFRange(), &glyphs)
            CTRunGetPositions(run, CFRange(), &positions)
            CTRunGetAdvances(run, CFRange(), &advances)
            for index in positions.indices {
                positions[index].y += baseline + rise(at: positions[index].x + advances[index].width / 2)
            }
            // Core Text gives letters the line's font does not have another one, run by run.
            let attributes = CTRunGetAttributes(run) as NSDictionary
            guard let font = attributes[kCTFontAttributeName] else { continue }
            CTFontDrawGlyphs(font as! CTFont, glyphs, positions, count, context)
        }
    }
}

extension ViewerModel {
    /// True while Recognize Text is running.
    var isRecognizingText: Bool { textRecognitionProgress != nil }

    /// The pages of the range that have no text of their own, in page order. The range is the
    /// current page, the pages picked in the thumbnails (as the page actions see them), or every page.
    func pagesToRecognize(in range: TextRecognitionRange) -> [PDFPage] {
        let indices = switch range {
        case .currentPage: [currentPageIndex]
        case .selectedPages: pageIndicesForActions
        case .allPages: Array(0..<pageCount)
        }
        return indices.compactMap { document.page(at: $0) }.filter(TextRecognition.needsRecognition)
    }

    /// Reads the pages of the range that have no text (scans, photos) and gives each an invisible
    /// text layer, so its text can be found, selected and copied. One undo step takes all pages back.
    func recognizeText(in range: TextRecognitionRange) {
        guard !isLocked, textRecognitionTask == nil else { return }
        // The read pages are swapped in as a page edit, so a document that forbids page changes
        // is turned down before any page is read rather than after all of them.
        guard permitsChangingPages() else { return }
        let pages = pagesToRecognize(in: range)
        // Pages that already have text are not read again, so there may be nothing to do.
        guard !pages.isEmpty else {
            textRecognitionNotice = switch range {
            case .currentPage: String(localized: "This page already has text, so there is nothing to recognize.")
            case .selectedPages: String(localized: "The selected pages already have text, so there is nothing to recognize.")
            case .allPages: String(localized: "Every page already has text, so there is nothing to recognize.")
            }
            return
        }
        textRecognitionProgress = PageProgress(finishedPages: 0, totalPages: pages.count)
        textRecognitionTask = Task { [weak self] in
            let readPages = await TextRecognition.read(pages) {
                self?.textRecognitionProgress?.finishedPages += 1
            }
            self?.finishTextRecognition(with: readPages, wasCancelled: Task.isCancelled)
        }
    }

    /// Stops Recognize Text; nothing it read so far is kept.
    func cancelTextRecognition() {
        textRecognitionTask?.cancel()
    }

    /// Swaps in the pages that now carry text, as one undo step, or says why nothing changed.
    /// The pages are rebuilt only now, so comments added while reading are carried over too.
    /// Internal rather than private so tests can hand it read pages without running Vision.
    func finishTextRecognition(with readPages: [(page: PDFPage, lines: [RecognizedLine])],
                                       wasCancelled: Bool) {
        textRecognitionTask = nil
        textRecognitionProgress = nil
        guard !wasCancelled else { return }
        // Here and not before the reading, during which a field can still be typed into.
        endFormFieldTyping()
        let rebuilt: (originals: [PDFPage], redrawn: PageRedraw.Result)
        do {
            rebuilt = try TextRecognition.pagesWithTextLayer(for: readPages, in: document)
        } catch {
            textRecognitionNotice = error.localizedDescription
            return
        }
        replacePages(rebuilt.redrawn, for: rebuilt.originals, actionName: String(localized: "Recognize Text"))
        // The progress just vanished with no alert, so say that it finished and what changed.
        announce(String(localized: "Recognize Text is done. Pages with new text: \(rebuilt.redrawn.pages.count)"))
    }
}

/// Which pages Recognize Text reads; within them, only pages without text are read.
enum TextRecognitionRange {
    case currentPage
    /// The pages picked in the thumbnails; offered only when there are any.
    case selectedPages
    case allPages
}

/// The Recognize Text command, shared by the Edit menu and the iOS page menu: a submenu that
/// asks which pages to read.
struct RecognizeTextButton: View {
    let model: ViewerModel

    var body: some View {
        Menu("Recognize Text", systemImage: "text.viewfinder") {
            Button("Current Page") { model.recognizeText(in: .currentPage) }
            // Without a picked page the choice would mean the current page, offered above.
            if !model.selectedPageIndices.isEmpty {
                Button("Selected Pages") { model.recognizeText(in: .selectedPages) }
            }
            Button("All Pages") { model.recognizeText(in: .allPages) }
        }
        .disabled(!model.canEditDocument || model.pageCount == 0 || model.isRecognizingText)
    }
}


/// Looks through a page's drawing, and the drawings it reuses (form XObjects), for any text
/// being shown. Used to tell a scan from a page that already has text.
private final class TextOperatorSearch {
    private var hasFoundText = false
    /// Forms already looked through, so a form that uses itself cannot loop.
    private var visitedForms: Set<CGPDFStreamRef> = []

    func finds(in contentStream: CGPDFContentStreamRef) -> Bool {
        let table = CGPDFOperatorTableCreate()!
        // Any of the four text-showing operators is enough.
        for textOperator in ["Tj", "TJ", "'", "\""] {
            CGPDFOperatorTableSetCallback(table, textOperator) { _, info in
                guard let info else { return }
                Unmanaged<TextOperatorSearch>.fromOpaque(info).takeUnretainedValue().hasFoundText = true
            }
        }
        // A form XObject is a drawing of its own, which may hold the text.
        CGPDFOperatorTableSetCallback(table, "Do") { scanner, info in
            guard let info else { return }
            let search = Unmanaged<TextOperatorSearch>.fromOpaque(info).takeUnretainedValue()
            var name: UnsafePointer<CChar>?
            guard !search.hasFoundText, CGPDFScannerPopName(scanner, &name), let name,
                  let object = CGPDFContentStreamGetResource(CGPDFScannerGetContentStream(scanner), "XObject", name)
            else { return }
            var stream: CGPDFStreamRef?
            guard CGPDFObjectGetValue(object, .stream, &stream), let stream,
                  let dictionary = CGPDFStreamGetDictionary(stream) else { return }
            var subtype: UnsafePointer<CChar>?
            guard CGPDFDictionaryGetName(dictionary, "Subtype", &subtype), let subtype,
                  String(cString: subtype) == "Form",
                  search.visitedForms.insert(stream).inserted else { return }
            let formStream = CGPDFContentStreamCreateWithStream(stream, dictionary, CGPDFScannerGetContentStream(scanner))
            _ = search.finds(in: formStream)
        }
        let scanner = CGPDFScannerCreate(contentStream, table, Unmanaged.passUnretained(self).toOpaque())
        CGPDFScannerScan(scanner)
        return hasFoundText
    }
}
