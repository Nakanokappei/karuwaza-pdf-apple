import CoreText
import PDFKit
import XCTest
@testable import KaruwazaPDF

/// Insert Text, Replace Text and Delete Text: marks on the text, which itself stays as it is
/// (Proofreading.swift).
@MainActor
final class ProofreadingTests: XCTestCase {
    private typealias Window = (model: ViewerModel, undoManager: UndoManager, page: PDFPage, view: PDFView, pdf: PDFDocument)

    // MARK: - Helpers

    /// Lines of text 40 points apart from the top, upright on a page turned by `rotation`; vertical
    /// text runs down from the first line's start instead.
    private func data(_ lines: [String], pages: Int = 1, rotation: Int = 0, isVertical: Bool = false) throws -> Data {
        let box = CGRect(x: 0, y: 0, width: 400, height: 400)
        let document = Fixtures.document(pages: (0..<pages).map { _ in { context in
            context.concatenate(PageRedraw.shownSpace(of: box, turnedBy: rotation))
            for (index, line) in lines.enumerated() {
                var attributes: [NSAttributedString.Key: Any] = [
                    .init(kCTFontAttributeName as String): CTFontCreateWithName("HiraginoSans-W3" as CFString, 20, nil)]
                if isVertical { attributes[.init(kCTVerticalFormsAttributeName as String)] = true }
                context.saveGState()
                context.translateBy(x: 60, y: 320 - CGFloat(index) * 40)
                if isVertical { context.rotate(by: -.pi / 2) }
                context.textPosition = .zero
                CTLineDraw(CTLineCreateWithAttributedString(NSAttributedString(string: line, attributes: attributes)), context)
                context.restoreGState()
            }
        } }, mediaBox: box)
        for index in 0..<pages { document.page(at: index)?.rotation = rotation }
        return try XCTUnwrap(document.dataRepresentation())
    }

    private func open(_ data: Data, mode: DocumentMode = .editing) throws -> Window {
        let (model, undoManager, file) = try Fixtures.open(data)
        model.documentMode = mode
        let view = PDFView(frame: CGRect(x: 0, y: 0, width: 500, height: 500))
        view.document = file.pdf
        view.layoutDocumentView()
        model.attach(view)
        return (model, undoManager, try XCTUnwrap(file.pdf.page(at: 0)), view, file.pdf)
    }

    private func saved(_ document: PDFDocument) throws -> Data { try XCTUnwrap(document.dataRepresentation()) }

    /// The place of a word of the page (page space).
    private func place(of word: String, on page: PDFPage) throws -> CGRect {
        let range = (try XCTUnwrap(page.string) as NSString).range(of: word)
        XCTAssertNotEqual(range.location, NSNotFound, word)
        return try XCTUnwrap(page.selection(for: range)).bounds(for: page)
    }

    private func viewPoint(_ point: CGPoint, on page: PDFPage, _ model: ViewerModel) throws -> CGPoint {
        try XCTUnwrap(model.viewRect(of: CGRect(origin: point, size: .zero), on: page)).origin
    }

    /// Presses the page with Insert Text and types the text.
    private func insert(_ text: String, at point: CGPoint, _ window: Window, line: UInt = #line) throws {
        window.model.annotationTool = .insertText
        window.model.addDrawing(from: [try viewPoint(point, on: window.page, window.model)])
        XCTAssertNotNil(window.model.proofreadingEntry, line: line)
        Fixtures.asOneStep(window.undoManager) { window.model.finishProofreading(text) }
    }

    private func select(_ text: String, _ window: Window) throws {
        let range = (try XCTUnwrap(window.page.string) as NSString).range(of: text)
        window.view.setCurrentSelection(try XCTUnwrap(window.page.selection(for: range)), animate: false)
    }

    private func replace(_ old: String, with new: String, _ window: Window) throws {
        try select(old, window)
        window.model.markUpSelection(.replaceText)
        XCTAssertNotNil(window.model.proofreadingEntry)
        Fixtures.asOneStep(window.undoManager) { window.model.finishProofreading(new) }
    }

    private func types(on page: PDFPage) -> [String] { page.annotations.compactMap(\.type) }

    private func mark(on page: PDFPage) throws -> PDFAnnotation {
        try XCTUnwrap(page.annotations.first { InsertionMark(of: $0) != nil })
    }

    /// Bounds on a page as it is shown.
    private func shown(_ rect: CGRect, on page: PDFPage) -> CGRect { rect.applying(PageRedraw.shownSpace(of: page).inverted()) }

    /// The box around what is red in a part of the page as shown.
    private func redBox(in part: CGRect, on page: PDFPage) throws -> CGRect {
        let picture = try Picture(of: page)
        var box = CGRect.null
        for y in 0..<picture.height {
            for x in 0..<picture.width {
                let start = (y * picture.width + x) * 4
                guard picture.pixels[start] > 180, picture.pixels[start + 1] < 120, picture.pixels[start + 2] < 120 else { continue }
                let pixel = CGRect(x: CGFloat(x) / Picture.scale, y: CGFloat(picture.height - 1 - y) / Picture.scale,
                                   width: 1 / Picture.scale, height: 1 / Picture.scale)
                if part.contains(pixel) { box = box.union(pixel) }
            }
        }
        return box
    }

    // MARK: - Insert

    /// A press near the place between two characters puts the mark right under it, upright, whichever
    /// way the page is turned, and it is drawn there after two saves.
    func testInsertionPointsBetweenTheCharacters() throws {
        for rotation in [0, 90, 180, 270] {
            let window = try open(try data(["文字を直す行です", "つぎの行"], rotation: rotation))
            let before = try place(of: "字", on: window.page), after = try place(of: "を", on: window.page)
            // A little into the next character, still nearer to its start than to its end.
            let press = CGPoint(x: after.midX * 0.7 + before.midX * 0.3, y: after.midY * 0.7 + before.midY * 0.3)
            try insert("追加", at: press, window)
            XCTAssertNil(window.model.editFailure)
            let gap = shown(before, on: window.page).maxX, line = shown(before, on: window.page)
            let again = try XCTUnwrap(PDFDocument(data: try saved(window.pdf)))
            let twice = try XCTUnwrap(PDFDocument(data: try saved(again)))
            for (state, document) in [("placed", window.pdf), ("saved twice", twice)] {
                let message = "\(state), turned \(rotation)", page = try XCTUnwrap(document.page(at: 0))
                XCTAssertEqual(types(on: page), ["Caret"], message)
                let annotation = try mark(on: page)
                XCTAssertEqual(InsertionMark(of: annotation), InsertionMark(text: "追加", turn: rotation), message)
                let bounds = shown(annotation.bounds, on: page)
                XCTAssertEqual(bounds.midX, gap, accuracy: 0.6, message)
                XCTAssertEqual(bounds.maxY, line.minY + line.height / 4, accuracy: 0.6, message)
                let red = try redBox(in: bounds.insetBy(dx: -4, dy: -4), on: page)
                XCTAssertEqual(red.midX, gap, accuracy: 1, message)
                XCTAssertEqual(red.width, bounds.width, accuracy: 2, message)
                // The point is up: the top of the mark is narrow and its bottom wide.
                let top = try redBox(in: CGRect(x: bounds.minX, y: bounds.maxY - 3, width: bounds.width, height: 3), on: page)
                XCTAssertLessThan(top.width, bounds.width * 0.7, message)
            }
        }
    }

    /// Before the first character, after the last, and in vertical text, where the mark is at the side.
    func testInsertionAtTheEndsAndInVerticalText() throws {
        let window = try open(try data(["文字を直す"]))
        let line = try place(of: "文字を直す", on: window.page)
        for (x, expected) in [(line.minX - 3, line.minX), (line.maxX + 3, line.maxX)] {
            try insert("あ", at: CGPoint(x: x, y: line.midY), window)
            XCTAssertEqual(try mark(on: window.page).bounds.midX, expected, accuracy: 0.6)
            window.undoManager.undo()
        }
        let vertical = try open(try data(["縦書きの文"], isVertical: true))
        let before = try place(of: "書", on: vertical.page), after = try place(of: "き", on: vertical.page)
        try insert("あ", at: CGPoint(x: after.midX, y: after.midY + 6), vertical)
        let annotation = try mark(on: vertical.page)
        XCTAssertEqual(InsertionMark(of: annotation)?.turn, 270)
        XCTAssertEqual(annotation.bounds.midY, (before.midY + after.midY) / 2, accuracy: 1)
        XCTAssertLessThan(annotation.bounds.midX, after.midX)
    }

    /// Where there is no text, as on a scan, the mark points at the place pressed, and it always
    /// stays inside the crop box, also of a turned page.
    func testInsertionAwayFromTextStaysOnThePage() throws {
        let crop = CGRect(x: 40, y: 50, width: 300, height: 320)
        for rotation in [0, 90, 180, 270] {
            let window = try open(try data(["文字"], rotation: rotation))
            window.page.setBounds(crop, for: .cropBox)
            window.view.layoutDocumentView()
            let middle = CGPoint(x: 200, y: 200)
            let (_, free) = window.model.newInsertion(on: window.page, at: middle, places: SelectionPlaces())
            let point = middle.applying(PageRedraw.shownSpace(of: window.page).inverted())
            XCTAssertEqual(shown(free, on: window.page).midX, point.x, accuracy: 0.1)
            XCTAssertEqual(shown(free, on: window.page).maxY, point.y, accuracy: 0.1)
            for corner in [CGPoint(x: 0, y: 0), CGPoint(x: 400, y: 0), CGPoint(x: 0, y: 400), CGPoint(x: 400, y: 400)] {
                let (_, bounds) = window.model.newInsertion(on: window.page, at: corner, places: SelectionPlaces())
                XCTAssertTrue(crop.insetBy(dx: -0.01, dy: -0.01).contains(bounds), "\(corner) \(rotation) \(bounds)")
            }
        }
    }

    /// The mark is placed with its text, so one Undo takes back both; closing the sheet or an empty
    /// text places nothing. The tool stays for the next mistake, and the mark is selected.
    func testInsertionIsOneUndoStep() throws {
        let window = try open(try data(["文字を直す"])), model = window.model
        let point = try place(of: "字", on: window.page)
        model.annotationTool = .insertText
        model.addDrawing(from: [try viewPoint(CGPoint(x: point.midX, y: point.midY), on: window.page, model)])
        XCTAssertTrue(window.page.annotations.isEmpty)
        model.finishProofreading("")
        XCTAssertNotNil(model.proofreadingEntry, "the sheet stays open")
        model.proofreadingEntry = nil
        model.finishProofreading("遅い")
        XCTAssertTrue(window.page.annotations.isEmpty)
        XCTAssertFalse(window.undoManager.canUndo)

        try insert("追加", at: CGPoint(x: point.midX, y: point.midY), window)
        XCTAssertEqual(model.annotationTool, .insertText)
        let placed = try mark(on: window.page)
        XCTAssertTrue(model.selectedAnnotation?.annotation === placed, "the Delete key removes what was just placed")
        XCTAssertEqual(window.undoManager.undoActionName, String(localized: "Insert Text"))
        window.undoManager.undo()
        XCTAssertTrue(window.page.annotations.isEmpty)
        XCTAssertFalse(window.undoManager.canUndo)
        window.undoManager.redo()
        XCTAssertEqual(try mark(on: window.page).contents, "追加")
    }

    // MARK: - Replace and delete

    /// The words are struck out and the mark is at their end, on turned pages as well.
    func testReplacementStrikesOutAndMarksTheEnd() throws {
        for rotation in [0, 90, 180, 270] {
            let window = try open(try data(["文字を直す行です"], rotation: rotation))
            let old = shown(try place(of: "直す", on: window.page), on: window.page)
            try replace("直す", with: "改める", window)
            let page = try XCTUnwrap(PDFDocument(data: try saved(window.pdf))?.page(at: 0))
            XCTAssertEqual(types(on: page), ["StrikeOut", "Caret"], "\(rotation)")
            XCTAssertEqual(shown(try mark(on: page).bounds, on: page).midX, old.maxX, accuracy: 0.6, "\(rotation)")
            XCTAssertEqual(try mark(on: page).contents, "改める")
            let struck = shown(page.annotations[0].bounds, on: page)
            XCTAssertEqual(struck.minX, old.minX, accuracy: 0.1)
            XCTAssertEqual(struck.maxX, old.maxX, accuracy: 0.1)
            XCTAssertEqual(page.string, window.page.string, "the text itself stays")
        }
    }

    /// The line through the words runs along them, whichever way the text runs, also in another color
    /// and after a save; an underline is below them.
    func testLinesRunAlongTheWords() throws {
        for rotation in [0, 90, 180, 270] {
            let window = try open(try data(["文字を直す行です"], rotation: rotation))
            let words = shown(try place(of: "直す行", on: window.page), on: window.page)
            let around = words.insetBy(dx: -20, dy: -10)
            func check(_ page: PDFPage, y: ClosedRange<CGFloat>, _ what: String) throws {
                let line = try redBox(in: around, on: page), message = "\(what), turned \(rotation): \(line) for \(words)"
                XCTAssertLessThan(line.height, 4, message)
                XCTAssertEqual(line.minX, words.minX, accuracy: 3, message)
                XCTAssertEqual(line.maxX, words.maxX, accuracy: 3, message)
                XCTAssertTrue(y.contains((line.midY - words.minY) / words.height), message)
            }
            try select("直す行", window)
            Fixtures.asOneStep(window.undoManager) { window.model.markUpSelection(.deleteText) }
            try check(window.page, y: 0.25...0.75, "deleted")
            let reopened = try XCTUnwrap(PDFDocument(data: try saved(window.pdf)))
            try check(try XCTUnwrap(reopened.page(at: 0)), y: 0.25...0.75, "saved")
            window.undoManager.undo()

            window.model.annotationColor = .standard
            try select("直す行", window)
            Fixtures.asOneStep(window.undoManager) { window.model.markUpSelection(.underline) }
            let underline = try XCTUnwrap(window.page.annotations.first)
            underline.color = .red
            try check(window.page, y: -0.2...0.25, "underlined")
            window.undoManager.undo()

            try replace("直す行", with: "新しい行", window)
            let mark = try mark(on: window.page)
            let insertion = try XCTUnwrap(InsertionMark(of: mark)), red = NSColor(srgbRed: 1, green: 0, blue: 0, alpha: 1)
            Fixtures.asOneStep(window.undoManager) { window.model.setColor(red, of: insertion, mark) }
            let struck = try XCTUnwrap(window.page.annotations.first { $0.type == "StrikeOut" })
            window.page.annotations.filter { $0 !== struck }.forEach(window.page.removeAnnotation)
            try check(window.page, y: 0.25...0.75, "recolored")
        }
    }

    /// The page view draws the lines along the words too, on turned pages and in vertical text, while
    /// the file and copies keep the points of the words themselves (MarkupLineFix.swift).
    func testPageViewDrawsLinesAlongTheWords() throws {
        MarkupLineFix.install()
        let turned = [0, 90, 180, 270].map { (lines: ["文字を直す行です"], words: "直す行", rotation: $0, isVertical: false) }
        // PDFKit takes each character of vertical text for a line, so one has one annotation.
        for text in turned + [(["縦の文字"], "文", 0, true)] {
            for markup in [TextMarkup.deleteText, .underline] {
                let message = "\(markup) turned \(text.rotation), vertical \(text.isVertical)"
                let window = try open(try data(text.lines, rotation: text.rotation, isVertical: text.isVertical))
                window.model.annotationColor = .standard
                try select(text.words, window)
                Fixtures.asOneStep(window.undoManager) { window.model.markUpSelection(markup) }
                let annotation = try XCTUnwrap(window.page.annotations.first), turn = text.isVertical ? 270 : text.rotation
                XCTAssertEqual(window.page.annotations.count, 1, message)

                // Where upright text would have the line, in the space the words are read in.
                let selected = try XCTUnwrap(window.page.selection(for: (try XCTUnwrap(window.page.string) as NSString).range(of: text.words)))
                let bounds = try XCTUnwrap(SelectionPlaces().linePlaces(of: selected, on: window.page).first)
                let toWords = PageRedraw.shownSpace(of: bounds, turnedBy: turn).inverted()
                let size = PageRedraw.shownSize(of: bounds.size, turnedBy: turn)
                // An underline that is not upright needs room around the words, or its saved look is
                // cut off (`ViewerModel.markup`); everything else is as large as the words.
                let room = markup == .underline && turn != 0 ? size.height * 0.12 : 0
                XCTAssertEqual(annotation.bounds.width, bounds.width + 2 * room, accuracy: 0.01, message)
                XCTAssertEqual(annotation.bounds.height, bounds.height + 2 * room, accuracy: 0.01, message)
                func check(_ page: PDFPage, _ what: String) throws {
                    let bar = try shownBar(on: page).applying(toWords), message = "\(message), \(what): \(bar) in \(size)"
                    XCTAssertEqual(bar.minX, 0, accuracy: 0.1, message)
                    XCTAssertEqual(bar.width, size.width, accuracy: 0.1, message)
                    XCTAssertEqual(bar.height, size.height * 0.08, accuracy: 0.1, message)
                    XCTAssertEqual(markup == .underline ? bar.minY : bar.midY, markup == .underline ? 0 : size.height / 2,
                                   accuracy: 0.1, message)
                }
                try check(window.page, "placed")

                // The four corners as the text is read: top left, top right, bottom left, bottom right.
                let expected = [CGPoint(x: 0, y: size.height), CGPoint(x: size.width, y: size.height), .zero, CGPoint(x: size.width, y: 0)]
                    .map { $0.applying(toWords.inverted()) }
                let reopened = try XCTUnwrap(PDFDocument(data: try saved(window.pdf)))
                let copied = PDFDocument()
                copied.insert(try XCTUnwrap(window.page.copy() as? PDFPage), at: 0)
                // Saved a second time, the points come from an annotation read from a file.
                for (what, data) in [("saved", try saved(window.pdf)), ("saved again", try saved(reopened)), ("copied", try saved(copied))] {
                    let points = try quadPoints(inFile: data)
                    XCTAssertEqual(points.count, 4, "\(message), \(what)")
                    let look = try savedLook(inFile: data).applying(toWords), mark = "\(message), \(what): \(look) in \(size)"
                    XCTAssertEqual(look.minX, 0, accuracy: size.height * 0.1, mark)
                    XCTAssertEqual(look.maxX, size.width, accuracy: size.height * 0.1, mark)
                    XCTAssertEqual(look.height, size.height * 0.08, accuracy: 0.3, mark)
                    XCTAssertEqual(look.midY / size.height, markup == .underline ? 0 : 0.5, accuracy: 0.13, mark)
                    for (point, corner) in zip(points, expected) {
                        XCTAssertEqual(point.x, corner.x, accuracy: 0.01, "\(message), \(what): \(points)")
                        XCTAssertEqual(point.y, corner.y, accuracy: 0.01, "\(message), \(what): \(points)")
                    }
                }
                try check(try XCTUnwrap(reopened.page(at: 0)), "reopened")
            }
        }
    }

    /// An annotation of another app may cover several lines of text; each keeps its own line, and
    /// upright ones their points.
    func testEachLineOfAnAnnotationIsTurnedByItself() {
        let upright = ViewerModel.quadPoints(of: CGRect(x: 10, y: 20, width: 100, height: 20))
        // Text that runs up the page, 20 wide and 100 long.
        let upward = [CGPoint(x: 200, y: 50), CGPoint(x: 200, y: 150), CGPoint(x: 220, y: 50), CGPoint(x: 220, y: 150)]
        let shown = MarkupLineFix.shownPoints(for: upright + upward + [.zero], isUnderline: false)
        XCTAssertEqual(shown.count, 8)
        XCTAssertEqual(Array(shown.prefix(4)), upright)
        XCTAssertEqual(shown[4].x, 209.2, accuracy: 0.001)
        XCTAssertEqual(shown[5].x, 210.8, accuracy: 0.001)
        XCTAssertEqual(shown[4].y - shown[6].y, 1250, accuracy: 0.001)
        XCTAssertEqual((shown[4].y + shown[6].y) / 2, 100, accuracy: 0.001)
    }

    /// The bar the page view lays over a page for its one markup annotation, in the page's own space.
    /// PDFKit makes it a layer of its own, turned with the page, so its frame tells the place exactly.
    private func shownBar(on page: PDFPage) throws -> CGRect {
        let window = NSWindow(contentRect: CGRect(x: 0, y: 0, width: 500, height: 500), styleMask: .borderless,
                              backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        defer { window.close() }
        let view = PDFView(frame: CGRect(x: 0, y: 0, width: 500, height: 500))
        window.contentView?.addSubview(view)
        view.document = page.document
        view.scaleFactor = 1
        view.layoutDocumentView()
        func bars(_ layer: CALayer) -> [CGRect] {
            let own = String(describing: type(of: layer)).contains("MarkupAnnotationEffect") ? (layer.sublayers ?? []).map(\.frame) : []
            return own + (layer.sublayers ?? []).flatMap(bars)
        }
        // PDFKit reads the annotations of a page on another thread first.
        let end = Date.now.addingTimeInterval(10)
        while Date.now < end {
            RunLoop.main.run(until: .now.addingTimeInterval(0.05))
            if let bar = view.layer.map(bars)?.first(where: { !$0.isEmpty }) { return bar }
        }
        return try XCTUnwrap(nil, "no line on the page")
    }

    /// The only markup annotation in a file, read without PDFKit, and the file that holds it.
    private func markup(inFile data: Data) throws -> (dictionary: CGPDFDictionaryRef, file: CGPDFDocument) {
        let file = try XCTUnwrap(CGDataProvider(data: data as CFData).flatMap(CGPDFDocument.init))
        var list: CGPDFArrayRef?
        XCTAssertTrue(CGPDFDictionaryGetArray(try XCTUnwrap(file.page(at: 1)?.dictionary), "Annots", &list))
        let annotations = try XCTUnwrap(list)
        for index in 0..<CGPDFArrayGetCount(annotations) {
            var annotation: CGPDFDictionaryRef?, points: CGPDFArrayRef?
            if CGPDFArrayGetDictionary(annotations, index, &annotation), let annotation,
               CGPDFDictionaryGetArray(annotation, "QuadPoints", &points) { return (annotation, file) }
        }
        return try XCTUnwrap(nil, "no markup in the file")
    }

    private func numbers(_ key: String, of dictionary: CGPDFDictionaryRef) throws -> [CGFloat] {
        var array: CGPDFArrayRef?
        XCTAssertTrue(CGPDFDictionaryGetArray(dictionary, key, &array), key)
        let found = try XCTUnwrap(array)
        return (0..<CGPDFArrayGetCount(found)).map { index in
            var number: CGPDFReal = 0
            CGPDFArrayGetNumber(found, index, &number)
            return number
        }
    }

    private func quadPoints(inFile data: Data) throws -> [CGPoint] {
        let markup = try self.markup(inFile: data)
        let values = try withExtendedLifetime(markup.file) { try numbers("QuadPoints", of: markup.dictionary) }
        return stride(from: 0, to: values.count - 1, by: 2).map { CGPoint(x: values[$0], y: values[$0 + 1]) }
    }

    /// The line other apps draw for the markup in a file, in the page's own space: that of its saved
    /// look (/AP), as far as the annotation's bounds do not cut it off.
    private func savedLook(inFile data: Data) throws -> CGRect {
        let markup = try self.markup(inFile: data)
        return try withExtendedLifetime(markup.file) {
            var looks: CGPDFDictionaryRef?, stream: CGPDFStreamRef?, format = CGPDFDataFormat.raw
            XCTAssertTrue(CGPDFDictionaryGetDictionary(markup.dictionary, "AP", &looks))
            XCTAssertTrue(CGPDFDictionaryGetStream(try XCTUnwrap(looks), "N", &stream))
            let commands = String(decoding: try XCTUnwrap(CGPDFStreamCopyData(try XCTUnwrap(stream), &format)) as Data, as: UTF8.self)
                .split(whereSeparator: \.isWhitespace).map(String.init)
            // PDFKit writes one line: "thickness w ... 1 0 0 1 x y cm x y m x y l S".
            func values(before command: String, _ count: Int) throws -> [CGFloat] {
                let end = try XCTUnwrap(commands.firstIndex(of: command), command)
                return commands[(end - count)..<end].compactMap(Double.init).map { CGFloat($0) }
            }
            let width = try values(before: "w", 1)[0], move = try values(before: "cm", 2)
            let start = try values(before: "m", 2), end = try values(before: "l", 2)
            let isAlongX = abs(end[0] - start[0]) > abs(end[1] - start[1])
            let line = CGRect(x: min(start[0], end[0]), y: min(start[1], end[1]), width: abs(end[0] - start[0]), height: abs(end[1] - start[1]))
                .insetBy(dx: isAlongX ? 0 : -width / 2, dy: isAlongX ? -width / 2 : 0)
            let rect = try numbers("Rect", of: markup.dictionary)
            let bounds = CGRect(x: rect[0], y: rect[1], width: rect[2] - rect[0], height: rect[3] - rect[1])
            return line.offsetBy(dx: move[0] + rect[0], dy: move[1] + rect[1]).intersection(bounds)
        }
    }

    /// Vertical text is struck out from top to bottom.
    func testDeletionInVerticalText() throws {
        let window = try open(try data(["縦の文字"], isVertical: true))
        try select("の\n文", window)
        Fixtures.asOneStep(window.undoManager) { window.model.markUpSelection(.deleteText) }
        let word = try place(of: "の\n文", on: window.page), line = try redBox(in: word.insetBy(dx: -10, dy: -10), on: window.page)
        XCTAssertLessThan(line.width, 4, "\(line) for \(word)")
        XCTAssertGreaterThan(line.height, word.height * 0.8)
    }

    /// Over two lines it is one comment and one undo step, and it is deleted as one from any part.
    func testReplacementIsOneAnnotation() throws {
        let window = try open(try data(["一行目の文字", "二行目の文字"])), model = window.model
        let string = try XCTUnwrap(window.page.string) as NSString
        let start = string.range(of: "目の文字").location, end = NSMaxRange(string.range(of: "二行目"))
        let text = string.substring(with: NSRange(location: start, length: end - start))
        try replace(text, with: "新しい文", window)
        XCTAssertEqual(types(on: window.page), ["StrikeOut", "StrikeOut", "Caret"])
        XCTAssertEqual(window.undoManager.undoActionName, String(localized: "Replace Text"))
        XCTAssertNil(window.view.currentSelection?.string)
        XCTAssertEqual(model.comments.count, 1)
        XCTAssertEqual(model.comments.first?.contents, "新しい文")
        XCTAssertEqual(model.comments.first?.kindName, String(localized: "Replace Text"))
        for part in window.page.annotations {
            XCTAssertTrue(CommentEditing(annotation: part).annotation === (try mark(on: window.page)))
        }
        Fixtures.asOneStep(window.undoManager) { model.deleteComment(try! mark(on: window.page)) }
        XCTAssertTrue(window.page.annotations.isEmpty)
        window.undoManager.undo()
        XCTAssertEqual(window.page.annotations.count, 3)
        XCTAssertEqual(model.comments.count, 1)
        window.undoManager.undo()
        XCTAssertTrue(window.page.annotations.isEmpty)
        XCTAssertFalse(window.undoManager.canUndo)
        // Closing the sheet leaves the page and the selection as they were.
        try select("二行目", window)
        model.markUpSelection(.replaceText)
        model.proofreadingEntry = nil
        XCTAssertTrue(window.page.annotations.isEmpty)
        XCTAssertEqual(window.view.currentSelection?.string, "二行目")
    }

    /// Two replacements are apart, and one whose other part another app deleted is what is left of it.
    func testReplacementsAreApart() throws {
        let window = try open(try data(["文字を直す", "つぎの行"])), model = window.model
        try replace("直す", with: "改める", window)
        try replace("つぎ", with: "次", window)
        XCTAssertEqual(model.comments.map(\.contents), ["改める", "次"])
        Fixtures.asOneStep(window.undoManager) { model.deleteComment(model.comments[0].annotation) }
        XCTAssertEqual(model.comments.map(\.contents), ["次"])
        XCTAssertEqual(window.page.annotations.count, 2)
        let mark = try mark(on: window.page), struck = try XCTUnwrap(InsertionMark.struckText(of: mark).first)
        window.page.removeAnnotation(struck)
        XCTAssertEqual(model.comments.map(\.kindName), [String(localized: "Insert Text")])
        window.page.addAnnotation(struck)
        window.page.removeAnnotation(mark)
        XCTAssertEqual(model.comments.map(\.kindName), [String(localized: "Delete Text")])
    }

    /// Over a page break the mark is on the last page; the text before the break is a deletion.
    /// Undo takes back both at once.
    func testReplacementOverAPageBreak() throws {
        let window = try open(try data(["文字を直す"], pages: 2)), next = try XCTUnwrap(window.pdf.page(at: 1))
        let end = try place(of: "字", on: next), start = try place(of: "直", on: window.page)
        let selection = try XCTUnwrap(window.pdf.selection(from: window.page, at: CGPoint(x: start.minX + 1, y: start.midY),
                                                           to: next, at: CGPoint(x: end.maxX - 1, y: end.midY)))
        window.view.setCurrentSelection(selection, animate: false)
        window.model.markUpSelection(.replaceText)
        Fixtures.asOneStep(window.undoManager) { window.model.finishProofreading("新") }
        XCTAssertEqual(types(on: window.page), ["StrikeOut"])
        XCTAssertEqual(types(on: next), ["StrikeOut", "Caret"])
        XCTAssertEqual(window.model.comments.map(\.kindName), [String(localized: "Delete Text"), String(localized: "Replace Text")])
        window.undoManager.undo()
        XCTAssertTrue((window.page.annotations + next.annotations).isEmpty)
    }

    /// Delete Text strikes the words out in one undo step and leaves them in the document.
    func testDeletionIsOneUndoStep() throws {
        let window = try open(try data(["文字を直す"]), mode: .reviewing)
        try select("直す", window)
        Fixtures.asOneStep(window.undoManager) { window.model.markUpSelection(.deleteText) }
        XCTAssertEqual(types(on: window.page), ["StrikeOut"])
        XCTAssertEqual(window.model.comments.map(\.kindName), [String(localized: "Delete Text")])
        XCTAssertEqual(window.undoManager.undoActionName, String(localized: "Delete Text"))
        let again = try open(try saved(window.pdf))
        XCTAssertEqual(types(on: again.page), ["StrikeOut"])
        XCTAssertEqual(again.page.string, window.page.string)
        window.undoManager.undo()
        XCTAssertTrue(window.page.annotations.isEmpty)
        XCTAssertFalse(window.undoManager.canUndo)
    }

    // MARK: - After saving

    /// Saved twice and opened again, a replacement is still one: its text is typed again, its color
    /// changed and it is deleted, each in one undo step and with all its parts.
    func testReplacementCanBeChangedAfterSaving() throws {
        let first = try open(try data(["文字を直す行です"]))
        try replace("直す", with: "改める", first)
        let once = try open(try saved(first.pdf)), window = try open(try saved(once.pdf)), model = window.model
        XCTAssertEqual(model.comments.map(\.contents), ["改める"])
        let bounds = try mark(on: window.page).bounds
        Fixtures.asOneStep(window.undoManager) { model.setContents("正す", of: try! mark(on: window.page)) }
        XCTAssertFalse(try redBox(in: bounds, on: window.page).isNull, "another text keeps the look")
        model.selectedAnnotation = PlacedAnnotation(annotation: try mark(on: window.page), page: window.page)
        Fixtures.asOneStep(window.undoManager) { model.setColor(.blue, of: try! mark(on: window.page)) }
        XCTAssertTrue(model.selectedAnnotation?.annotation === (try mark(on: window.page)))

        let page = try open(try saved(window.pdf)).page
        XCTAssertEqual(types(on: page).sorted(), ["Caret", "StrikeOut"])
        XCTAssertEqual(try mark(on: page).contents, "正す")
        XCTAssertEqual(InsertionMark.struckText(of: try mark(on: page)).count, 1)
        XCTAssertTrue(try redBox(in: CGRect(x: 0, y: 0, width: 400, height: 400), on: page).isNull, "both parts are blue")
        XCTAssertFalse(try Picture(of: page).inkBox(in: bounds).isNull)

        window.undoManager.undo()
        XCTAssertFalse(try redBox(in: bounds, on: window.page).isNull)
        window.undoManager.undo()
        XCTAssertEqual(try mark(on: window.page).contents, "改める")
        XCTAssertFalse(window.undoManager.canUndo)
        Fixtures.asOneStep(window.undoManager) { model.deleteComment(try! mark(on: window.page)) }
        XCTAssertTrue(window.page.annotations.isEmpty)
        XCTAssertTrue(try open(try saved(window.pdf)).page.annotations.isEmpty)
        window.undoManager.undo()
        XCTAssertEqual(window.page.annotations.count, 2)
    }

    /// Select Annotation selects a mark, also just beside it, and a replacement from its struck out
    /// text; a drag moves neither. Plain deletions are not selected, as other text markup is not.
    func testMarksAreSelectedButNotMoved() throws {
        let window = try open(try data(["文字を直す行です"])), model = window.model
        try replace("直す", with: "改める", window)
        let mark = try mark(on: window.page), struck = try place(of: "直す", on: window.page)
        model.annotationTool = .selectAnnotation
        for point in [CGPoint(x: mark.bounds.midX, y: mark.bounds.midY), CGPoint(x: mark.bounds.midX, y: mark.bounds.minY - 4),
                      CGPoint(x: struck.minX + 4, y: struck.midY)] {
            model.selectedAnnotation = nil
            XCTAssertNil(model.startAnnotationDrag(at: try viewPoint(point, on: window.page, model)), "nothing to drag")
            XCTAssertTrue(model.selectedAnnotation?.annotation === mark, "\(point)")
            XCTAssertNil(model.startAnnotationDrag(at: try viewPoint(point, on: window.page, model)), "nor once selected")
            XCTAssertTrue(model.selectedAnnotation?.annotation === mark, "\(point)")
        }
        XCTAssertFalse(ViewerModel.canResize(mark))
        XCTAssertTrue(ViewerModel.canRecolor(mark))
        try select("文字", window)
        Fixtures.asOneStep(window.undoManager) { model.markUpSelection(.deleteText) }
        let deleted = try place(of: "文字", on: window.page)
        XCTAssertNil(model.startAnnotationDrag(at: try viewPoint(CGPoint(x: deleted.minX + 4, y: deleted.midY), on: window.page, model)))
        XCTAssertNil(model.selectedAnnotation)
    }

    // MARK: - Modes and other apps

    /// The category lists them in the order inserting, replacing, deleting is said; Viewing uses none.
    func testProofreadingIsForReviewingAndEditing() throws {
        XCTAssertEqual(AnnotationCategory.proofreading.tools, [.insertText])
        XCTAssertEqual(AnnotationCategory.proofreading.markups, [.replaceText, .deleteText])
        for symbol in [AnnotationTool.insertText.systemImage] + AnnotationCategory.proofreading.markups.map(\.systemImage) {
            XCTAssertNotNil(NSImage(systemSymbolName: symbol, accessibilityDescription: nil), symbol)
        }
        let window = try open(try data(["文字を直す"])), model = window.model
        try replace("直す", with: "改める", window)
        try select("文字", window)
        model.markUpSelection(.replaceText)
        model.documentMode = .viewing
        XCTAssertNil(model.proofreadingEntry, "the sheet closes")
        XCTAssertFalse(model.canChange(try mark(on: window.page)))
        model.markUpSelection(.replaceText)
        model.finishProofreading("だめ")
        model.deleteComment(try mark(on: window.page))
        XCTAssertEqual(window.page.annotations.count, 2)
    }

    /// An insertion mark of another app is listed as one, and a key it cannot read is no mark.
    func testMarksOfOtherApps() throws {
        let window = try open(try data(["文字"]))
        let caret = PDFAnnotation(bounds: CGRect(x: 100, y: 100, width: 10, height: 10), forType: InsertionMark.subtype, withProperties: nil)
        caret.contents = "ほか"
        window.page.addAnnotation(caret)
        XCTAssertEqual(window.model.comments.map(\.kindName), [String(localized: "Insert Text")])
        for value in ["", "insertion", "insertion x", "replacement 90", "struck AB", "other 0"] {
            caret.setValue(value, forAnnotationKey: InsertionMark.markerKey)
            XCTAssertNil(InsertionMark(of: caret), value)
        }
    }
}
