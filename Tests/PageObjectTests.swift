import PDFKit
import XCTest
@testable import KaruwazaPDF

/// The shapes and texts of the vertical toolbar: drawn, changed, and part of the page in the saved file.
@MainActor
final class PageObjectTests: XCTestCase {
    private let red = PageObjectColor(red: 1, green: 0, blue: 0)
    private let blue = PageObjectColor(red: 0, green: 0, blue: 1)

    private func saved(_ file: PDFFileDocument) throws -> Data { try file.savedData(keepingFile: false) }

    private func plainFile(pages: Int = 1) throws -> Data {
        try XCTUnwrap(Fixtures.document(pages: Array(repeating: { Fixtures.drawText("Page text", in: $0) }, count: pages)).dataRepresentation())
    }

    /// Draws a filled shape as a drag does and puts it on the page as one undo step.
    @discardableResult
    private func draw(_ tool: PageObjectTool, from start: CGPoint, to end: CGPoint, on page: PDFPage, _ model: ViewerModel,
                      _ undoManager: UndoManager) throws -> PDFAnnotation {
        model.pick(tool)
        let (object, bounds) = try XCTUnwrap(model.drawnObject(on: page, from: start, to: end))
        let (annotation, holder) = try XCTUnwrap(object.stamp(bounds: bounds, color: .black))
        model.document.keepAlive(holder)
        Fixtures.asOneStep(undoManager) { model.apply(.add([PlacedAnnotation(annotation: annotation, page: page)]), actionName: "Add") }
        return try XCTUnwrap(page.annotations.last)
    }

    private func isRed(_ page: PDFPage, at point: CGPoint) throws -> Bool {
        let color = try XCTUnwrap(try Fixtures.color(of: page, at: point).usingColorSpace(.sRGB))
        return color.redComponent > 0.8 && color.greenComponent < 0.3 && color.blueComponent < 0.3
    }

    func testObjectIsPageContentInTheFileAndComesBack() throws {
        let contents = try plainFile()
        let (model, undoManager, file) = try Fixtures.open(contents)
        model.documentMode = .editing
        model.pageObjectStyle.fill = red
        let page = try XCTUnwrap(file.pdf.page(at: 0))
        let drawn = try draw(.rectangle, from: CGPoint(x: 200, y: 20), to: CGPoint(x: 260, y: 60), on: page, model, undoManager)
        XCTAssertTrue(model.comments.isEmpty)
        let data = try saved(file)
        XCTAssertTrue(data.starts(with: contents))

        // For any other app it is part of the page, and no annotation.
        let other = try XCTUnwrap(PDFDocument(data: data)), otherPage = try XCTUnwrap(other.page(at: 0))
        XCTAssertTrue(otherPage.annotations.isEmpty)
        XCTAssertTrue(try isRed(otherPage, at: CGPoint(x: 230, y: 40)))
        XCTAssertTrue(try XCTUnwrap(otherPage.string).contains("Page text"))

        // Here it is an object again, and is not drawn twice.
        let (again, undoAgain, reopened) = try Fixtures.open(data)
        again.documentMode = .editing
        let samePage = try XCTUnwrap(reopened.pdf.page(at: 0))
        let object = try XCTUnwrap(samePage.annotations.first)
        XCTAssertEqual(samePage.annotations.count, 1)
        XCTAssertEqual(PageObject(of: object), PageObject(of: drawn))
        XCTAssertEqual(object.bounds.midX, drawn.bounds.midX, accuracy: 0.1)
        XCTAssertEqual(try saved(reopened), data, "unchanged, the file stays as it is")

        Fixtures.asOneStep(undoAgain) { again.setBounds(object.bounds.offsetBy(dx: -150, dy: 0), of: object) }
        let moved = try XCTUnwrap(PDFDocument(data: try saved(reopened))?.page(at: 0))
        XCTAssertTrue(try isRed(moved, at: CGPoint(x: 80, y: 40)))
        XCTAssertFalse(try isRed(moved, at: CGPoint(x: 230, y: 40)))

        undoAgain.undo()
        Fixtures.asOneStep(undoAgain) { again.deleteComment(object) }
        let without = try XCTUnwrap(PDFDocument(data: try saved(reopened))?.page(at: 0))
        XCTAssertTrue(without.annotations.isEmpty)
        XCTAssertFalse(try isRed(without, at: CGPoint(x: 230, y: 40)))
        XCTAssertTrue(try XCTUnwrap(without.string).contains("Page text"))
    }

    /// Every kind, on a turned page whose corner is not at zero: the file shows what the open document shows.
    func testEveryKindLooksTheSameInTheFile() throws {
        for rotation in [0, 90, 180, 270] {
            let contents = Fixtures.handWrittenPDF(objects: [
                "<< /Type /Catalog /Pages 2 0 R >>", "<< /Type /Pages /Kids [3 0 R] /Count 1 >>",
                "<< /Type /Page /Parent 2 0 R /MediaBox [100 200 400 500] /Rotate \(rotation) >>",
            ])
            let (model, undoManager, file) = try Fixtures.open(contents)
            model.documentMode = .editing
            model.pageObjectStyle.fill = red
            model.pageObjectStyle.stroke = blue
            model.pageObjectStyle.strokeWidth = 3
            let page = try XCTUnwrap(file.pdf.page(at: 0))
            let tools: [PageObjectTool] = [.rectangle, .roundedRectangle, .star, .line, .ellipse, .polygon]
            for (index, tool) in tools.enumerated() {
                let corner = CGPoint(x: 115 + CGFloat(index % 3) * 90, y: 220 + CGFloat(index / 3) * 90)
                try draw(tool, from: corner, to: CGPoint(x: corner.x + 70, y: corner.y + 60), on: page, model, undoManager)
            }
            for (index, vertical) in [false, true].enumerated() {
                var text = PageObject(kind: .areaText)
                (text.text, text.isVertical, text.rotation, text.fontSize) = ("縦書きと横書き", vertical, rotation, 18)
                let (annotation, holder) = try XCTUnwrap(text.stamp(bounds: CGRect(x: 110 + CGFloat(index) * 140, y: 400, width: 130, height: 90), color: .black))
                model.document.keepAlive(holder)
                Fixtures.asOneStep(undoManager) { model.apply(.add([PlacedAnnotation(annotation: annotation, page: page)]), actionName: "Add") }
            }
            let inFile = try XCTUnwrap(PDFDocument(data: try saved(file)))
            let filePage = try XCTUnwrap(inFile.page(at: 0))
            XCTAssertTrue(filePage.annotations.isEmpty, "\(rotation)")
            let (open, written) = (try pixels(of: page), try pixels(of: filePage))
            let different = zip(open, written).count { abs(Int($0) - Int($1)) > 40 }
            XCTAssertLessThan(different, open.count / 500, "\(rotation)")
            XCTAssertGreaterThan(open.count { $0 < 100 }, 1000, "\(rotation): nothing is drawn")
        }
    }

    private func pixels(of page: PDFPage) throws -> [UInt8] {
        var pixels = [UInt8](repeating: 255, count: 600 * 600 * 4)
        try pixels.withUnsafeMutableBytes { buffer in
            let context = try XCTUnwrap(CGContext(data: buffer.baseAddress, width: 600, height: 600, bitsPerComponent: 8, bytesPerRow: 2400,
                                                  space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue))
            context.scaleBy(x: 2, y: 2)
            page.draw(with: .mediaBox, to: context)
        }
        return pixels
    }

    /// In a protected file the object is encrypted like the rest, and drawn once it is open.
    func testProtectedFiles() throws {
        for fixture in EncryptedFixture.files {
            let (model, undoManager, file) = try Fixtures.open(fixture.contents)
            if model.isLocked { XCTAssertTrue(model.unlock(password: fixture.openPassword), fixture.kind) }
            model.documentMode = .editing
            model.pageObjectStyle.fill = red
            let page = try XCTUnwrap(file.pdf.page(at: 0)), box = page.shownArea
            let start = CGPoint(x: box.midX - 20, y: box.midY - 20)
            try draw(.rectangle, from: start, to: CGPoint(x: start.x + 40, y: start.y + 40), on: page, model, undoManager)
            let data = try saved(file)
            let other = try XCTUnwrap(PDFDocument(data: data))
            XCTAssertTrue(other.isEncrypted, fixture.kind)
            if other.isLocked { XCTAssertTrue(other.unlock(withPassword: fixture.openPassword), fixture.kind) }
            let otherPage = try XCTUnwrap(other.page(at: 0))
            XCTAssertFalse(otherPage.annotations.contains(where: \.isPageObject), fixture.kind)
            XCTAssertTrue(try isRed(otherPage, at: CGPoint(x: box.midX, y: box.midY)), fixture.kind)
        }
    }

    func testExtractedPageHasTheObjectInItsContent() throws {
        let (model, undoManager, file) = try Fixtures.open(try plainFile(pages: 2))
        model.documentMode = .editing
        model.pageObjectStyle.fill = red
        let page = try XCTUnwrap(file.pdf.page(at: 1))
        try draw(.ellipse, from: CGPoint(x: 200, y: 20), to: CGPoint(x: 260, y: 60), on: page, model, undoManager)
        let extracted = try XCTUnwrap(PDFDocument(data: try XCTUnwrap(model.pdfData(ofPagesAt: [1])))?.page(at: 0))
        XCTAssertTrue(extracted.annotations.isEmpty)
        XCTAssertTrue(try isRed(extracted, at: CGPoint(x: 230, y: 40)))
    }

    /// Black Out hides an object like the rest of the page: nothing of it is left in the file, not even its
    /// description, and one outside of the areas goes on being seen.
    func testBlackOutTakesObjectsAway() throws {
        let (first, firstUndo, drawn) = try Fixtures.open(try plainFile())
        first.documentMode = .editing
        first.pageObjectStyle.fill = red
        let firstPage = try XCTUnwrap(drawn.pdf.page(at: 0))
        try draw(.rectangle, from: CGPoint(x: 200, y: 20), to: CGPoint(x: 260, y: 60), on: firstPage, first, firstUndo)
        var secret = PageObject(kind: .areaText)
        (secret.text, secret.fill) = ("SecretWords", red)
        let (annotation, holder) = try XCTUnwrap(secret.stamp(bounds: CGRect(x: 20, y: 20, width: 100, height: 30), color: .black))
        first.document.keepAlive(holder)
        Fixtures.asOneStep(firstUndo) { first.apply(.add([PlacedAnnotation(annotation: annotation, page: firstPage)]), actionName: "Add") }
        let before = try saved(drawn)
        XCTAssertNotNil(before.range(of: Data("SecretWords".utf8)))

        let (model, undoManager, file) = try Fixtures.open(before)
        model.documentMode = .editing
        model.startBlackOut()
        model.blackOutAreas = [BlackOutArea(page: try XCTUnwrap(file.pdf.page(at: 0)), rect: CGRect(x: 10, y: 10, width: 120, height: 50))]
        Fixtures.asOneStep(undoManager) { model.blackOut() }
        let after = try saved(file)
        for left in ["SecretWords", "KaruwazaObject"] { XCTAssertNil(after.range(of: Data(left.utf8)), left) }
        let page = try XCTUnwrap(PDFDocument(data: after)?.page(at: 0))
        XCTAssertFalse((page.string ?? "").contains("Secret"))
        XCTAssertTrue(page.annotations.isEmpty)
        XCTAssertTrue(try isRed(page, at: CGPoint(x: 230, y: 40)))
        XCTAssertLessThan(try Fixtures.color(of: page, at: CGPoint(x: 60, y: 30)).brightnessComponent, 0.1)
    }

    func testStyleOfAnObjectIsOneUndoStep() throws {
        let (model, undoManager, file) = try Fixtures.open(try plainFile())
        model.documentMode = .editing
        let page = try XCTUnwrap(file.pdf.page(at: 0))
        let drawn = try draw(.rectangle, from: CGPoint(x: 200, y: 20), to: CGPoint(x: 260, y: 60), on: page, model, undoManager)
        var style = model.pageObjectStyle
        style.fill = red
        style.strokeWidth = 10
        Fixtures.asOneStep(undoManager) { model.give(style, to: drawn) }
        let changed = try XCTUnwrap(page.annotations.first)
        XCTAssertEqual(PageObject(of: changed)?.fill, red)
        // The outline stays, and the bounds have room for the wider stroke.
        XCTAssertEqual(changed.bounds.width, 70, accuracy: 0.1)
        undoManager.undo()
        XCTAssertNil(PageObject(of: try XCTUnwrap(page.annotations.first))?.fill)
        XCTAssertEqual(page.annotations.first?.bounds.width ?? 0, 61, accuracy: 0.1)
    }

    /// An object changed, or deleted and brought back, stays under those drawn after it, in the file as well.
    func testOrderOfObjectsStays() throws {
        let (model, undoManager, file) = try Fixtures.open(try plainFile())
        model.documentMode = .editing
        let page = try XCTUnwrap(file.pdf.page(at: 0))
        for (tool, color) in [(PageObjectTool.rectangle, blue), (.ellipse, PageObjectColor.black), (.roundedRectangle, red)] {
            model.pageObjectStyle.fill = color
            try draw(tool, from: CGPoint(x: 200, y: 20), to: CGPoint(x: 260, y: 60), on: page, model, undoManager)
        }
        let order: [PageObject.Kind] = [.rectangle, .ellipse, .roundedRectangle]
        func kinds(_ page: PDFPage) -> [PageObject.Kind] { page.annotations.compactMap { PageObject(of: $0)?.kind } }

        for data in [nil, try saved(file)] {
            let (model, undoManager, file) = try data.map(Fixtures.open) ?? (model, undoManager, file)
            model.documentMode = .editing
            let page = try XCTUnwrap(file.pdf.page(at: 0))
            XCTAssertEqual(kinds(page), order)
            var style = PageObjectStyle()
            style.fill = PageObjectColor(red: 0, green: 1, blue: 0)
            Fixtures.asOneStep(undoManager) { model.give(style, to: page.annotations[0]) }
            XCTAssertEqual(PageObject(of: page.annotations[0])?.fill, style.fill)
            XCTAssertEqual(kinds(page), order)
            Fixtures.asOneStep(undoManager) { model.deleteComment(page.annotations[1]) }
            XCTAssertEqual(kinds(page), [.rectangle, .roundedRectangle])
            undoManager.undo()
            XCTAssertEqual(kinds(page), order)
            let written = try saved(file)
            let inFile = try XCTUnwrap(PDFDocument(data: written)?.page(at: 0))
            XCTAssertTrue(try isRed(inFile, at: CGPoint(x: 230, y: 40)), "the last one drawn covers the others")
            let (_, _, again) = try Fixtures.open(written)
            XCTAssertEqual(kinds(try XCTUnwrap(again.pdf.page(at: 0))), order)
        }
    }

    /// The tools that change the page are for Editing; Measure changes nothing.
    func testModes() throws {
        let (model, _, _) = try Fixtures.open(try plainFile())
        for mode in [DocumentMode.viewing, .reviewing] {
            model.documentMode = mode
            model.annotationTool = .selectText
            model.pick(.rectangle)
            XCTAssertNil(model.pageObjectTool)
            model.pick(.measure)
            XCTAssertEqual(model.pageObjectTool, .measure)
        }
        model.documentMode = .editing
        model.pick(.star)
        XCTAssertEqual(model.pageObjectTool, .star)
        model.annotationTool = .rectangle
        XCTAssertNil(model.pageObjectTool, "one tool at a time")
        model.pick(.star)
        XCTAssertEqual(model.annotationTool, .selectText)
        model.documentMode = .viewing
        XCTAssertNil(model.pageObjectTool)
    }

    func testEyedropperAndMeasure() throws {
        let document = Fixtures.document(pages: [{ context in
            context.setFillColor(CGColor(srgbRed: 1, green: 0, blue: 0, alpha: 1))
            context.fill(CGRect(x: 100, y: 100, width: 50, height: 50))
        }])
        let page = try XCTUnwrap(document.page(at: 0))
        for rotation in [0, 90, 180, 270] {
            page.rotation = rotation
            let color = try XCTUnwrap(page.shownColor(at: CGPoint(x: 125, y: 125)))
            XCTAssertGreaterThan(color.red, 0.9)
            XCTAssertLessThan(color.green, 0.2)
            XCTAssertEqual(page.shownColor(at: CGPoint(x: 20, y: 20)), PageObjectColor(red: 1, green: 1, blue: 1))
        }
        page.rotation = 0
        let measured = PageMeasurement(page: page, start: CGPoint(x: 10, y: 10), end: CGPoint(x: 40, y: 50))
        XCTAssertEqual(measured.distance, 50, accuracy: 0.001)
        XCTAssertEqual(measured.degrees, 53.13, accuracy: 0.01)
    }

    func testToolbarsDockAtTheirOwnEdges() throws {
        let frame = CGRect(x: 100, y: 100, width: 800, height: 600)
        XCTAssertEqual(Toolbars.edge(of: .vertical, near: CGPoint(x: 120, y: 400), in: frame), .left)
        XCTAssertEqual(Toolbars.edge(of: .vertical, near: CGPoint(x: 890, y: 400), in: frame), .right)
        XCTAssertNil(Toolbars.edge(of: .vertical, near: CGPoint(x: 500, y: 690), in: frame))
        XCTAssertEqual(Toolbars.edge(of: .horizontal, near: CGPoint(x: 500, y: 690), in: frame), .top)
        XCTAssertEqual(Toolbars.edge(of: .horizontal, near: CGPoint(x: 500, y: 110), in: frame), .bottom)
        for place in [ToolbarPlace.docked(.right), .floating(CGPoint(x: -12.5, y: 800))] {
            XCTAssertEqual(ToolbarPlace(rawValue: place.rawValue), place)
        }
        XCTAssertNil(ToolbarPlace(rawValue: "nan 3"))
    }

    /// Escape during a drag brings the toolbar back; let go, it stays, and is there again at the next start.
    func testDraggingAToolbar() throws {
        let name = "PageObjectTests-\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: name))
        addTeardownBlock { UserDefaults().removePersistentDomain(forName: name) }
        // Without a document there is nothing to dock at, and a drag ends at once.
        let keyDocument = KeyDocumentWindow()
        keyDocument.model = try Fixtures.open(try plainFile()).0
        let toolbars = Toolbars(defaults: defaults, keyDocument: keyDocument)
        addTeardownBlock { @MainActor in
            keyDocument.model = nil
            toolbars.updateWindows()
        }
        XCTAssertEqual(toolbars.edge(of: .vertical), .left)
        toolbars.beginDragging(.vertical, at: CGPoint(x: 10, y: 500), toolbarTopLeft: CGPoint(x: 0, y: 505))
        toolbars.dragMoved(to: CGPoint(x: 300, y: 400))
        XCTAssertNil(toolbars.edge(of: .vertical))
        toolbars.cancelDragging()
        XCTAssertEqual(toolbars.edge(of: .vertical), .left)
        XCTAssertNil(toolbars.dragged)

        toolbars.beginDragging(.vertical, at: CGPoint(x: 10, y: 500), toolbarTopLeft: CGPoint(x: 0, y: 505))
        toolbars.dragMoved(to: CGPoint(x: 300, y: 400))
        toolbars.endDragging()
        XCTAssertEqual(Toolbars(defaults: defaults, keyDocument: KeyDocumentWindow()).places[.vertical], .floating(CGPoint(x: 290, y: 405)))

        // Closed, it keeps its place.
        XCTAssertNotNil(toolbars.windows[.vertical])
        toolbars.setOpen(.vertical, false)
        toolbars.updateWindows()
        XCTAssertNil(toolbars.windows[.vertical])
        let read = Toolbars(defaults: defaults, keyDocument: KeyDocumentWindow())
        XCTAssertFalse(read.isOpen(.vertical))
        XCTAssertTrue(read.isOpen(.horizontal))
        XCTAssertEqual(read.places[.vertical], .floating(CGPoint(x: 290, y: 405)))
    }
}
