#if os(macOS)
import PDFKit

// What a page's own content is made of, for Page Content in the Layers panel. PDFKit does not tell of it, so the
// operators that draw the page are gone through with Core Graphics. It is only looked at here: nothing is changed.
//
// The content is a list of operators, not a tree. What nests in it are the marks around a part of it (containers),
// which the app that made the PDF puts there as it likes, and the drawings it reuses.

/// A part of a page's content, with what is in it.
struct PageContentPart: Identifiable, Sendable {
    enum Kind: Equatable, Sendable {
        /// Marked content: what is between two marks in the content, with the tag it is marked with, such as P or Artifact.
        case container(tag: String)
        /// Marked content that belongs to a layer of the PDF itself.
        case pdfLayer(name: String)
        /// A drawing within the drawing (form XObject). Not called a form, which is what one fills in.
        case drawing
        /// Text, however many operators show it one after the other: each may be a word or a single letter.
        case text
        /// A picture, with its size in pixels.
        case image(width: Int, height: Int)
        /// Lines and areas drawn one after the other.
        case paths(count: Int)
        /// A gradient that fills an area by itself, and not as the color of a path.
        case gradient
    }

    /// Counted in the order in which the page is drawn.
    let id: Int
    fileprivate(set) var kind: Kind
    /// The topmost first, as in the rest of the panel: what is drawn last.
    fileprivate(set) var parts: [PageContentPart] = []
}

struct PageContentTree: Sendable {
    /// The topmost first.
    let parts: [PageContentPart]
    /// False when the page has more than is listed. What is missing lies over the rest.
    let isComplete: Bool

    /// Goes through a page's content away from the main thread, as a plan or a map can have millions of operators.
    @MainActor static func read(_ page: PDFPage) async -> PageContentTree {
        guard let drawing = page.pageRef.map(UncheckedDrawing.init) else { return .init(parts: [], isComplete: true) }
        let reading = Task.detached(priority: .userInitiated) { PageContentTree(of: drawing.page) }
        return await withTaskCancellationHandler { await reading.value } onCancel: { reading.cancel() }
    }

    init(of page: CGPDFPage, mostParts: Int = 5_000, mostOperators: Int = 5_000_000) {
        let reader = PageContentReader(mostParts: mostParts, mostOperators: mostOperators)
        parts = reader.parts(of: CGPDFContentStreamCreateWithPage(page))
        isComplete = !reader.isStopped
    }

    private init(parts: [PageContentPart], isComplete: Bool) { (self.parts, self.isComplete) = (parts, isComplete) }

    /// A page's drawing handed to another thread: it never changes, but is not marked Sendable.
    private struct UncheckedDrawing: @unchecked Sendable { let page: CGPDFPage }
}

/// Collects the parts while Core Graphics goes through the operators.
private final class PageContentReader {
    private let mostParts: Int, mostOperators: Int
    private var partCount = 0, operatorCount = 0
    /// True once a limit was reached: a crafted file could draw drawings within drawings without end.
    private(set) var isStopped = false
    /// The parts that are still open, the innermost last, each with what was found in it so far. The first of a stream
    /// stands for the stream itself.
    private var open: [PageContentPart] = []
    /// Where in `open` the stream begins that is gone through now: marks do not reach out of a drawing.
    private var streamStart = 0
    /// The drawings that are gone through now, so that one that draws itself does not go on for ever.
    private var openDrawings: [CGPDFStreamRef] = []
    private static let mostDrawingsWithin = 20
    /// The content streams that are gone through now, the innermost last.
    private var streams: [CGPDFContentStreamRef] = []

    init(mostParts: Int, mostOperators: Int) { (self.mostParts, self.mostOperators) = (mostParts, mostOperators) }

    /// The parts of a content stream, which is released.
    func parts(of stream: CGPDFContentStreamRef) -> [PageContentPart] {
        let outerStart = streamStart
        streamStart = open.count
        open.append(PageContentPart(id: -1, kind: .drawing))
        streams.append(stream)
        let scanner = CGPDFScannerCreate(stream, Self.operators, Unmanaged.passUnretained(self).toOpaque())
        CGPDFScannerScan(scanner)
        CGPDFScannerRelease(scanner)
        streams.removeLast()
        CGPDFContentStreamRelease(stream)
        // What is not closed ends with the stream.
        while open.count > streamStart + 1 { closeContainer() }
        streamStart = outerStart
        return open.removeLast().parts.reversed()
    }

    // MARK: The operators

    /// Never released, as it is the same for all pages, and never changed.
    nonisolated(unsafe) private static let operators: CGPDFOperatorTableRef = {
        let table = CGPDFOperatorTableCreate()!
        func on(_ operators: [String], _ callback: @escaping CGPDFOperatorCallback) {
            for name in operators { CGPDFOperatorTableSetCallback(table, name, callback) }
        }
        on(["BMC", "BDC"]) { scanner, info in
            guard let reader = PageContentReader.reading(scanner, info) else { return }
            reader.openContainer(scanner)
        }
        on(["EMC"]) { scanner, info in PageContentReader.reading(scanner, info)?.closeContainer() }
        on(["Tj", "TJ", "'", "\""]) { scanner, info in PageContentReader.reading(scanner, info)?.add(.text) }
        on(["f", "F", "f*", "B", "B*", "b", "b*", "S", "s"]) { scanner, info in
            PageContentReader.reading(scanner, info)?.add(.paths(count: 1))
        }
        on(["sh"]) { scanner, info in PageContentReader.reading(scanner, info)?.add(.gradient) }
        on(["Do"]) { scanner, info in PageContentReader.reading(scanner, info)?.addDrawing(scanner) }
        // A picture written into the content itself.
        on(["EI"]) { scanner, info in
            guard let reader = PageContentReader.reading(scanner, info) else { return }
            var stream: CGPDFStreamRef?
            guard CGPDFScannerPopStream(scanner, &stream), let stream, let entries = CGPDFStreamGetDictionary(stream) else { return }
            reader.addImage(entries)
        }
        return table
    }()

    /// The reader an operator is for. Nil when no more is read, which also ends the scan.
    private static func reading(_ scanner: CGPDFScannerRef, _ info: UnsafeMutableRawPointer?) -> PageContentReader? {
        guard let info else { return nil }
        let reader = Unmanaged<PageContentReader>.fromOpaque(info).takeUnretainedValue()
        reader.operatorCount += 1
        if reader.operatorCount > reader.mostOperators || Task.isCancelled { reader.isStopped = true }
        guard !reader.isStopped else {
            CGPDFScannerStop(scanner)
            return nil
        }
        return reader
    }

    /// What a name in the content stands for. A drawing without resources of its own uses those of the page, which
    /// Core Graphics does not look through for it.
    private func resource(_ category: String, _ name: UnsafePointer<CChar>) -> CGPDFObjectRef? {
        for stream in streams.reversed() {
            if let found = CGPDFContentStreamGetResource(stream, category, name) { return found }
        }
        return nil
    }

    // MARK: Collecting

    private func newPart(_ kind: PageContentPart.Kind) -> PageContentPart? {
        guard partCount < mostParts else {
            isStopped = true
            return nil
        }
        partCount += 1
        return PageContentPart(id: partCount - 1, kind: kind)
    }

    private func add(_ kind: PageContentPart.Kind) {
        // What is the same as the one before goes with it: a page has thousands of lines and words.
        let innermost = open.count - 1
        if let last = open[innermost].parts.last {
            switch (last.kind, kind) {
            case (.text, .text): return
            case let (.paths(before), .paths(more)):
                open[innermost].parts[open[innermost].parts.count - 1].kind = .paths(count: before + more)
                return
            default: break
            }
        }
        if let part = newPart(kind) { open[innermost].parts.append(part) }
    }

    /// BMC has a tag; BDC has a tag and then a dictionary, or the name of one among the resources.
    private func openContainer(_ scanner: CGPDFScannerRef) {
        var operand: CGPDFObjectRef?, tag = "", layer: String?
        while CGPDFScannerPopObject(scanner, &operand), let value = operand {
            var name: UnsafePointer<CChar>?
            guard CGPDFObjectGetValue(value, .name, &name), let name else { continue }
            // The last one taken is the tag. The one before it may name a layer.
            tag = String(cString: name)
            if layer == nil { layer = layerName(name) }
        }
        let kind: PageContentPart.Kind = if tag == "OC", let layer { .pdfLayer(name: layer) } else { .container(tag: tag) }
        // Kept in step with EMC also when it is not listed any more.
        open.append(newPart(kind) ?? PageContentPart(id: -1, kind: kind))
    }

    /// The name of a layer. Nil for what depends on several, which has none.
    private func layerName(_ name: UnsafePointer<CChar>) -> String? {
        var entries: CGPDFDictionaryRef?, title: CGPDFStringRef?
        guard let object = resource("Properties", name),
              CGPDFObjectGetValue(object, .dictionary, &entries), let entries,
              CGPDFDictionaryGetString(entries, "Name", &title), let title else { return nil }
        return CGPDFStringCopyTextString(title) as String?
    }

    private func closeContainer() {
        // A mark that was never opened here is no mark.
        guard open.count > streamStart + 1 else { return }
        var container = open.removeLast()
        guard container.id >= 0 else { return }
        container.parts.reverse()
        open[open.count - 1].parts.append(container)
    }

    /// A picture, or a drawing with parts of its own.
    private func addDrawing(_ scanner: CGPDFScannerRef) {
        var name: UnsafePointer<CChar>?, stream: CGPDFStreamRef?, subtype: UnsafePointer<CChar>?
        guard CGPDFScannerPopName(scanner, &name), let name, let object = resource("XObject", name),
              CGPDFObjectGetValue(object, .stream, &stream), let stream, let entries = CGPDFStreamGetDictionary(stream),
              CGPDFDictionaryGetName(entries, "Subtype", &subtype), let subtype else { return }
        switch String(cString: subtype) {
        case "Image": addImage(entries)
        case "Form":
            guard var drawing = newPart(.drawing) else { return }
            if !openDrawings.contains(stream), openDrawings.count < Self.mostDrawingsWithin {
                openDrawings.append(stream)
                var resources: CGPDFDictionaryRef?
                CGPDFDictionaryGetDictionary(entries, "Resources", &resources)
                drawing.parts = parts(of: CGPDFContentStreamCreateWithStream(stream, resources ?? entries, CGPDFScannerGetContentStream(scanner)))
                openDrawings.removeLast()
            }
            open[open.count - 1].parts.append(drawing)
        default: break
        }
    }

    private func addImage(_ entries: CGPDFDictionaryRef) {
        // A picture in the content itself may have its entries under short names.
        func size(_ keys: String...) -> Int {
            var value: CGPDFInteger = 0
            return keys.contains { CGPDFDictionaryGetInteger(entries, $0, &value) } ? value : 0
        }
        add(.image(width: size("Width", "W"), height: size("Height", "H")))
    }
}
#endif
