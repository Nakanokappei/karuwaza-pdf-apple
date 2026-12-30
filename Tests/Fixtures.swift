import CoreText
import PDFKit
import XCTest
@testable import KaruwazaPDF

/// Small PDFs built in memory, so the tests need no files from outside the repository.
enum Fixtures {
    static let pageBox = CGRect(x: 0, y: 0, width: 300, height: 200)

    /// A PDF made by drawing into a Core Graphics PDF context, one call per page.
    static func document(pages: [(CGContext) -> Void], mediaBox: CGRect = pageBox) -> PDFDocument {
        let data = NSMutableData()
        var box = mediaBox
        let context = CGContext(consumer: CGDataConsumer(data: data as CFMutableData)!, mediaBox: &box, nil)!
        for drawPage in pages {
            context.beginPDFPage(nil)
            drawPage(context)
            context.endPDFPage()
        }
        context.closePDF()
        return PDFDocument(data: data as Data)!
    }

    /// Draws a line of real text, as a page made by a word processor has.
    static func drawText(_ text: String, in context: CGContext) {
        let font = CTFontCreateWithName("Helvetica" as CFString, 24, nil)
        let line = CTLineCreateWithAttributedString(
            NSAttributedString(string: text, attributes: [.init(kCTFontAttributeName as String): font]))
        context.textPosition = CGPoint(x: 20, y: 100)
        CTLineDraw(line, context)
    }

    /// Draws a picture of text, as a scanned page has: pixels only, no text.
    static func drawPicture(in context: CGContext) {
        let width = 300, height = 200
        let bitmap = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                               space: CGColorSpace(name: CGColorSpace.sRGB)!,
                               bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)!
        bitmap.setFillColor(CGColor(gray: 1, alpha: 1))
        bitmap.fill(CGRect(x: 0, y: 0, width: width, height: height))
        drawText("Scanned", in: bitmap)
        context.draw(bitmap.makeImage()!, in: pageBox)
    }

    /// The names of the fonts the page's own text is written in, as stored in the file (such as
    /// "ABCDEF+HiraginoSans-W4"); fonts used only inside a form XObject are left out.
    static func fontNames(of page: PDFPage) -> [String] {
        var resources: CGPDFDictionaryRef?, fonts: CGPDFDictionaryRef?
        guard let dictionary = page.pageRef?.dictionary,
              CGPDFDictionaryGetDictionary(dictionary, "Resources", &resources), let resources,
              CGPDFDictionaryGetDictionary(resources, "Font", &fonts), let fonts else { return [] }
        var names: [String] = []
        CGPDFDictionaryApplyBlock(fonts, { _, object, _ in
            var font: CGPDFDictionaryRef?
            var name: UnsafePointer<CChar>?
            if CGPDFObjectGetValue(object, .dictionary, &font), let font,
               CGPDFDictionaryGetName(font, "BaseFont", &name), let name { names.append(String(cString: name)) }
            return true
        }, nil)
        return names
    }

    /// A page whose text sits inside a form XObject: drawing a PDF page into another PDF
    /// context stores it that way.
    static func drawTextInsideForm(in context: CGContext) {
        let source = document(pages: [{ drawText("Inside a form", in: $0) }])
        context.drawPDFPage(source.page(at: 0)!.pageRef!)
    }

    /// A one-page form with a text field and a checkbox, saved and read back as a file would be.
    static func formDocument(text: String, isChecked: Bool) -> PDFDocument {
        let document = document(pages: [{ _ in }])
        let page = document.page(at: 0)!
        let textField = PDFAnnotation(bounds: CGRect(x: 20, y: 120, width: 200, height: 24),
                                      forType: .widget, withProperties: nil)
        textField.widgetFieldType = .text
        textField.fieldName = "name"
        textField.widgetStringValue = text
        page.addAnnotation(textField)
        let checkbox = PDFAnnotation(bounds: CGRect(x: 20, y: 60, width: 20, height: 20),
                                     forType: .widget, withProperties: nil)
        checkbox.widgetFieldType = .button
        checkbox.widgetControlType = .checkBoxControl
        checkbox.fieldName = "agree"
        checkbox.buttonWidgetState = isChecked ? .onState : .offState
        page.addAnnotation(checkbox)
        return PDFDocument(data: document.dataRepresentation()!)!
    }

    /// The document saved with an owner password and read back with the permissions of
    /// nta_fuyou_2024.pdf: printing and form entry allowed, page assembly and comments not,
    /// while PDFKit still reports document changes as allowed. Quartz encrypts it, as it does
    /// the files of other apps.
    static func restrictedLikeTheTaxForm(_ document: PDFDocument) -> PDFDocument {
        let printingAndForms = PDFAccessPermissions.allowsLowQualityPrinting.rawValue
            | PDFAccessPermissions.allowsFormFieldEntry.rawValue
        let data = document.dataRepresentation(options: [
            PDFDocumentWriteOption.ownerPasswordOption: "owner-\(UUID().uuidString)",
            PDFDocumentWriteOption.accessPermissionsOption: printingAndForms,
        ])!
        return PDFDocument(data: data)!
    }

    /// A PDF written byte by byte, for what Quartz never writes itself (an AES-256 handler, a
    /// Launch action, a signature). Object n is `objects[n - 1]`; the catalog is object 1, and
    /// `trailer` adds entries to the trailer after /Size and /Root.
    static func handWrittenPDF(objects: [String], trailer: String = "") -> Data {
        // Header, objects, then the cross-reference table of their offsets, as in emptyPDFData.
        var file = Data("%PDF-1.7\n".utf8)
        var offsets: [Int] = []
        for (index, object) in objects.enumerated() {
            offsets.append(file.count)
            file += Data("\(index + 1) 0 obj\n\(object)\nendobj\n".utf8)
        }
        let crossReferenceStart = file.count
        var tail = "xref\n0 \(objects.count + 1)\n0000000000 65535 f \n"
        for offset in offsets {
            let digits = String(offset)
            tail += String(repeating: "0", count: 10 - digits.count) + digits + " 00000 n \n"
        }
        tail += "trailer\n<< /Size \(objects.count + 1) /Root 1 0 R \(trailer) >>\n"
            + "startxref\n\(crossReferenceStart)\n%%EOF\n"
        return file + Data(tail.utf8)
    }

    /// A model with an undo manager that records each change as its own step, as a window's does.
    /// It is in Editing, where annotations and the document may be changed, unless another mode is
    /// asked for: forms and signatures are Viewing's, and inserting, moving, rotating and deleting
    /// pages Organizing's (DocumentMode.swift). The mode is set
    /// as it is, whatever the permissions, so that tests of a restricted file still reach the
    /// permission's own refusal.
    @MainActor
    static func model(for document: PDFDocument, mode: DocumentMode = .editing) -> (ViewerModel, UndoManager) {
        let model = ViewerModel(document: document)
        model.documentMode = mode
        let undoManager = UndoManager()
        undoManager.groupsByEvent = false
        model.undoManager = undoManager
        return (model, undoManager)
    }

    /// A window's model in Viewing on a file's bytes, read as the app reads a file.
    @MainActor
    static func open(_ contents: Data) throws -> (ViewerModel, UndoManager, PDFFileDocument) {
        let file = try PDFFileDocument(contents: contents, filename: nil)
        let model = ViewerModel(document: file.pdf, passwordProtection: file.passwordProtection)
        let undoManager = UndoManager()
        undoManager.groupsByEvent = false
        model.undoManager = undoManager
        return (model, undoManager, file)
    }

    /// Drags over an area (page space) with the current tool and waits until the printed lines were
    /// looked for, after which a text tool's sheet is open: however long that takes on a busy Mac,
    /// unless the sheet is to open sooner.
    @MainActor
    static func drag(over area: CGRect, on page: PDFPage, _ model: ViewerModel, waitingAtMost limit: Duration = .seconds(120)) {
        model.longestPrintedLinesSearch = limit
        model.fillIn(on: page, from: CGPoint(x: area.minX, y: area.minY), to: CGPoint(x: area.maxX, y: area.maxY))
        if let search = model.printedLinesSearch { wait(for: search) }
    }

    /// Waits for a task on the main actor in a test that is not `async`.
    @MainActor
    static func wait(for task: Task<Void, Never>) {
        let isDone = XCTestExpectation(description: "the task is done")
        Task {
            await task.value
            isDone.fulfill()
        }
        XCTAssertEqual(XCTWaiter.wait(for: [isDone], timeout: 120), .completed)
    }

    /// Runs a change as one undo step.
    @MainActor
    static func asOneStep(_ undoManager: UndoManager, _ change: () -> Void) {
        undoManager.beginUndoGrouping()
        change()
        undoManager.endUndoGrouping()
    }

    /// The color of one point of the page as it is drawn, page space (bottom-left origin).
    static func color(of page: PDFPage, at point: CGPoint) throws -> NSColor {
        let box = page.bounds(for: .mediaBox)
        let bitmap = try XCTUnwrap(NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: Int(box.width),
                                                    pixelsHigh: Int(box.height), bitsPerSample: 8, samplesPerPixel: 4,
                                                    hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB,
                                                    bytesPerRow: 0, bitsPerPixel: 0))
        let context = try XCTUnwrap(NSGraphicsContext(bitmapImageRep: bitmap))
        page.draw(with: .mediaBox, to: context.cgContext)
        context.flushGraphics()
        return try XCTUnwrap(bitmap.colorAt(x: Int(point.x), y: Int(box.height - point.y)))
    }

    /// Runs a change that takes its time (such as Page Numbers & Watermark) as one undo step.
    @MainActor
    static func asOneStep(_ undoManager: UndoManager, _ change: () async -> Void) async {
        undoManager.beginUndoGrouping()
        await change()
        undoManager.endUndoGrouping()
    }
}

extension XCTestCase {
    /// Copies a file from ../Karuwaza-assets, a folder of test PDFs that is not published (a path inside it, such as "fixtures/x.pdf") into a
    /// temporary folder, so its bytes are never touched. The repository may be a worktree
    /// further down, so each parent is tried; the test is skipped where the assets cannot be reached.
    func copyOfAssetsFile(_ path: String) throws -> URL {
        var folder = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
        // Walk up until a folder beside the repository holds the assets, or the root is reached.
        while folder.pathComponents.count > 1 {
            let candidate = folder.appendingPathComponent("Karuwaza-assets/\(path)")
            if FileManager.default.isReadableFile(atPath: candidate.path) {
                let copy = FileManager.default.temporaryDirectory
                    .appendingPathComponent(UUID().uuidString).appendingPathExtension("pdf")
                try FileManager.default.copyItem(at: candidate, to: copy)
                addTeardownBlock { try? FileManager.default.removeItem(at: copy) }
                return copy
            }
            folder.deleteLastPathComponent()
        }
        throw XCTSkip("Karuwaza-assets/\(path) cannot be reached from here")
    }
}
