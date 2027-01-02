import PDFKit
import XCTest
@testable import KaruwazaPDF

/// Hiding and locking on this screen only, unlocking what the file locks, and naming.
@MainActor
final class LayersOnThisScreenTests: XCTestCase {
    /// A red square, a locked blue one, a note with its pop-up, and a text field.
    private static let data = Fixtures.handWrittenPDF(objects: [
        "<< /Type /Catalog /Pages 2 0 R /AcroForm << /Fields [8 0 R] >> >>", "<< /Type /Pages /Kids [3 0 R] /Count 1 >>",
        "<< /Type /Page /Parent 2 0 R /MediaBox [0 0 300 300] /Annots [4 0 R 5 0 R 6 0 R 7 0 R 8 0 R] >>",
        "<< /Type /Annot /Subtype /Square /Rect [20 20 120 120] /F 4 /C [1 0 0] /IC [1 0 0] /Contents (Red) /NM (one) /KZ (kept) >>",
        "<< /Type /Annot /Subtype /Square /Rect [150 20 250 120] /F 708 /C [0 0 1] /IC [0 0 1] /Contents (Blue) >>",
        "<< /Type /Annot /Subtype /Text /Rect [20 200 40 220] /F 4 /Contents (Note) /Popup 7 0 R >>",
        "<< /Type /Annot /Subtype /Popup /Rect [50 150 140 190] /Parent 6 0 R /F 4 /Contents (Note) >>",
        "<< /Type /Annot /Subtype /Widget /FT /Tx /T (Name) /V (Hanako) /Rect [150 200 250 220] /F 4 /DA (/Helv 12 Tf 0 g) >>",
    ])

    private func open(_ data: Data = data) throws -> (ViewerModel, UndoManager, PDFFileDocument, PDFPage) {
        let (model, undoManager, file) = try Fixtures.open(data)
        model.documentMode = .editing
        return (model, undoManager, file, try XCTUnwrap(file.pdf.page(at: 0)))
    }

    private func layer(_ contents: String, _ model: ViewerModel) throws -> Layer {
        try XCTUnwrap(model.layers(onPage: 0).first { $0.annotation.contents == contents })
    }

    private func object(_ model: ViewerModel) throws -> Layer {
        try XCTUnwrap(model.layers(onPage: 0).first { $0.isObject })
    }

    /// Draws a green rectangle with the vertical toolbar's look at the top right.
    private func draw(_ model: ViewerModel, _ undoManager: UndoManager, on page: PDFPage) throws {
        var object = PageObject(kind: .rectangle)
        object.fill = PageObjectColor(red: 0, green: 1, blue: 0)
        let stamp = try XCTUnwrap(object.stamp(bounds: CGRect(x: 100, y: 230, width: 60, height: 60), color: .black))
        model.document.keepAlive(stamp.holder)
        Fixtures.asOneStep(undoManager) { model.apply(.add([PlacedAnnotation(annotation: stamp.annotation, page: page)]), actionName: "Add") }
    }

    /// Which of the red square, the blue one and the green object a picture of the page shows.
    private func seen(_ picture: CGImage?) throws -> [Bool] {
        let bitmap = NSBitmapImageRep(cgImage: try XCTUnwrap(picture)), scale = CGFloat(bitmap.pixelsWide) / 300
        return try [CGPoint(x: 70, y: 70), CGPoint(x: 200, y: 70), CGPoint(x: 130, y: 260)].map { point in
            let color = try XCTUnwrap(bitmap.colorAt(x: Int(point.x * scale), y: Int((300 - point.y) * scale))?.usingColorSpace(.sRGB))
            return min(color.redComponent, color.greenComponent, color.blueComponent) < 0.5
        }
    }

    private func seen(inFile data: Data) throws -> [Bool] {
        try seen(XCTUnwrap(PDFDocument(data: data)?.page(at: 0)).picture(resolution: 72, showingAnnotations: true))
    }

    /// What is drawn as the page view draws it.
    private func seenOnScreen(_ page: PDFPage) throws -> [Bool] {
        let context = try XCTUnwrap(CGContext.paper(width: 300, height: 300))
        page.draw(with: .cropBox, to: context)
        return try seen(context.makeImage())
    }

    // MARK: Hiding

    /// Hidden on the screen, everything is in whatever leaves the window.
    func testWhatIsHiddenHereIsInEveryOutput() throws {
        let (model, undoManager, file, page) = try open()
        try draw(model, undoManager, on: page)
        let flags = page.annotations.map(\.flagsInFile), all = [true, true, true], shownBytes = page.annotations.count
        XCTAssertEqual(try seenOnScreen(page), all)
        model.setHidden(true, model.layers(onPage: 0))
        XCTAssertEqual(try seenOnScreen(page), [false, false, false])
        XCTAssertTrue(page.annotations.allSatisfy { !$0.shouldDisplay }, "fields and the pop-up of a note too")
        XCTAssertEqual(page.annotations.map(\.flagsInFile), flags)

        // Saved, written anew by PDFKit, taken out, as a picture, as a thumbnail, compressed and drawn again.
        let saved = try file.savedData(keepingFile: true), written = try XCTUnwrap(file.pdf.dataRepresentation())
        XCTAssertEqual(try seen(inFile: saved), all)
        XCTAssertEqual(try seen(inFile: written), all)
        XCTAssertEqual(try seen(inFile: XCTUnwrap(model.pdfData(ofPagesAt: [0]))), all)
        XCTAssertEqual(try seen(inFile: PDFCompression.compress(written, .init()) { _ in }), all)
        XCTAssertEqual(try seen(page.picture(resolution: 72, showingAnnotations: true)), all)
        let image = PageImageFile(page: page, format: .png, resolution: 72, name: "Page")
        XCTAssertEqual(try seen(NSBitmapImageRep(data: image.encodedData())?.cgImage), all)
        let thumbnail = page.thumbnail(of: CGSize(width: 300, height: 300), for: .cropBox)
        XCTAssertEqual(try seen(thumbnail.cgImage(forProposedRect: nil, context: nil, hints: nil)), all)
        // A copy put into another document is shown there.
        let other = PDFDocument()
        other.insert(try XCTUnwrap(page.copy() as? PDFPage), at: 0)
        XCTAssertTrue(try XCTUnwrap(other.page(at: 0)).annotations.allSatisfy { !$0.isHiddenHere && $0.shouldDisplay })
        XCTAssertEqual(try seen(inFile: XCTUnwrap(other.dataRepresentation())), all)
        for data in [saved, written] {
            XCTAssertEqual(try XCTUnwrap(PDFDocument(data: data)?.page(at: 0)).annotations.count, data == saved ? shownBytes - 1 : shownBytes)
        }

        // Printed, as the print panel has it printed.
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".pdf")
        defer { try? FileManager.default.removeItem(at: url) }
        let info = NSPrintInfo(dictionary: [.jobDisposition: NSPrintInfo.JobDisposition.save, .jobSavingURL: url])
        info.paperSize = CGSize(width: 300, height: 300)
        (info.leftMargin, info.rightMargin, info.topMargin, info.bottomMargin) = (0, 0, 0, 0)
        let printing = try XCTUnwrap(file.pdf.printOperation(for: info, scalingMode: .pageScaleNone, autoRotate: false))
        printing.showsPrintPanel = false
        printing.showsProgressPanel = false
        XCTAssertTrue(printing.run())
        XCTAssertEqual(try seen(inFile: Data(contentsOf: url)), all)
        // A page view draws its pages itself to print them, and for the preview in the print panel.
        NSPrintOperation.current = printing
        let printed = try seenOnScreen(page)
        NSPrintOperation.current = nil
        XCTAssertEqual(printed, all)
        XCTAssertEqual(try seenOnScreen(page), [false, false, false])
    }

    /// Hiding and showing is no edit: nothing to save, and nothing to undo.
    func testHidingIsNoEdit() throws {
        let (model, undoManager, file, page) = try open()
        model.selectedAnnotation = PlacedAnnotation(annotation: page.annotations[0], page: page)
        model.setHidden(true, [try layer("Red", model)])
        XCTAssertNil(model.selectedAnnotation)
        XCTAssertFalse(undoManager.canUndo)
        XCTAssertEqual(model.revision, 0)
        XCTAssertFalse(model.canChooseLayer(try layer("Red", model)))
        XCTAssertEqual(try file.savedData(keepingFile: true), Self.data)
        model.setHidden(false, model.layers(onPage: 0))
        XCTAssertEqual(try seenOnScreen(page), [true, true, false])
        XCTAssertEqual(try file.savedData(keepingFile: true), Self.data)
    }

    /// An annotation drawn anew, deleted and brought back, or on a page drawn again stays hidden and locked.
    func testTheStateFollowsTheLayer() throws {
        let (model, undoManager, _, page) = try open()
        try draw(model, undoManager, on: page)
        let hidden = try object(model)
        model.setHidden(true, [hidden])
        let bounds = hidden.annotation.bounds.insetBy(dx: 5, dy: 5)
        Fixtures.asOneStep(undoManager) { model.setBounds(bounds, of: hidden.annotation) }
        XCTAssertFalse(try object(model).annotation === hidden.annotation)
        XCTAssertTrue(try object(model).annotation.isHiddenHere)
        model.setHidden(false, [try object(model)])
        undoManager.undo()
        XCTAssertFalse(try object(model).annotation.isHiddenHere, "as it is now, not as it was")

        let red = try layer("Red", model)
        model.setHidden(true, [red])
        Fixtures.asOneStep(undoManager) { model.deleteComment(red.annotation) }
        undoManager.undo()
        XCTAssertTrue(try layer("Red", model).annotation.isHiddenHere)
        XCTAssertEqual(try seenOnScreen(page), [false, true, true])
    }

    // MARK: Locking

    func testALockHereIsNotSaved() throws {
        let (model, undoManager, file, page) = try open()
        let red = try layer("Red", model), bounds = red.annotation.bounds
        model.setLockedHere(true, red)
        XCTAssertFalse(model.canChange(red.annotation))
        XCTAssertNil(model.placesForLayer(red))
        Fixtures.asOneStep(undoManager) {
            model.setBounds(bounds.offsetBy(dx: 9, dy: 9), of: red.annotation)
            model.rename(red, to: "No")
            model.deleteComment(red.annotation)
        }
        XCTAssertEqual(red.annotation.bounds, bounds)
        XCTAssertTrue(red.annotation.page === page)
        XCTAssertEqual(try file.savedData(keepingFile: true), Self.data)
        model.setLockedHere(false, red)
        XCTAssertTrue(model.canChange(red.annotation))
    }

    /// Only the lock goes from the flags, the other flags and entries stay, and Undo leaves the file as it was.
    func testTheLockInTheFileIsTakenOff() throws {
        let (model, undoManager, file, _) = try open()
        let blue = try layer("Blue", model)
        XCTAssertEqual(blue.annotation.flagsInFile.rawValue, 708)
        for mode in [DocumentMode.viewing] {
            model.documentMode = mode
            model.unlockInFile(blue)
            XCTAssertTrue(blue.annotation.isLockedInFile, "filling in does not unlock")
        }
        model.documentMode = .reviewing
        Fixtures.asOneStep(undoManager) { model.unlockInFile(blue) }
        XCTAssertEqual(blue.annotation.flagsInFile.rawValue, 4)
        XCTAssertTrue(model.canChange(blue.annotation))
        let saved = try file.savedData(keepingFile: true)
        XCTAssertTrue(saved.starts(with: Self.data))
        let (again, _, _, _) = try open(saved)
        XCTAssertEqual(try layer("Blue", again).annotation.flagsInFile.rawValue, 4)
        undoManager.undo()
        XCTAssertTrue(blue.annotation.isLockedInFile)
        XCTAssertEqual(try file.savedData(keepingFile: true), Self.data)
        undoManager.redo()
        XCTAssertFalse(blue.annotation.isLockedInFile)
    }

    // MARK: Names

    /// A name is added to the annotation in the file, where everything else stays as it was.
    func testNamesAreSaved() throws {
        let (model, undoManager, file, _) = try open()
        let red = try layer("Red", model), date = red.annotation.modificationDate
        Fixtures.asOneStep(undoManager) { model.rename(red, to: "  赤い四角 (1)\n") }
        XCTAssertEqual(try layer("Red", model).title, "赤い四角 (1)")
        XCTAssertEqual(red.annotation.modificationDate, date)
        let saved = try file.savedData(keepingFile: true)
        XCTAssertTrue(saved.starts(with: Self.data))
        let added = String(decoding: saved.dropFirst(Self.data.count), as: UTF8.self)
        XCTAssertTrue(added.contains("/KaruwazaName") && added.contains("/KZ") && added.contains("/NM"), added)
        let (again, againUndo, againFile, _) = try open(saved)
        let readAgain = try layer("Red", again)
        XCTAssertEqual(readAgain.annotation.layerName, "赤い四角 (1)")

        // Taken away again, and taken back.
        Fixtures.asOneStep(againUndo) { again.rename(readAgain, to: " ") }
        XCTAssertNil(readAgain.annotation.layerName)
        let (third, _, _, _) = try open(try againFile.savedData(keepingFile: true))
        XCTAssertNil(try layer("Red", third).annotation.layerName)
        againUndo.undo()
        XCTAssertEqual(try againFile.savedData(keepingFile: true), saved)
        undoManager.undo()
        XCTAssertEqual(try file.savedData(keepingFile: true), Self.data)
    }

    /// An object keeps its name and its look in the file, and when it is drawn anew.
    func testObjectsKeepTheirNames() throws {
        let (model, undoManager, file, page) = try open()
        try draw(model, undoManager, on: page)
        Fixtures.asOneStep(undoManager) { model.rename(try! self.object(model), to: "Frame") }
        XCTAssertEqual(try seenOnScreen(page), [true, true, true])
        let drawn = try object(model).annotation
        Fixtures.asOneStep(undoManager) { model.setBounds(drawn.bounds.insetBy(dx: 5, dy: 5), of: drawn) }
        XCTAssertEqual(try object(model).title, "Frame")
        let saved = try file.savedData(keepingFile: true)
        XCTAssertEqual(try seen(inFile: saved), [true, true, true])

        let (again, againUndo, againFile, _) = try open(saved)
        XCTAssertEqual(try object(again).title, "Frame")
        Fixtures.asOneStep(againUndo) { again.rename(try! self.object(again), to: "Edge") }
        let renamed = try againFile.savedData(keepingFile: true)
        XCTAssertEqual(try seen(inFile: renamed), [true, true, true])
        let (third, _, _, _) = try open(renamed)
        XCTAssertEqual(try object(third).title, "Edge")
    }

    /// A mark drawn anew in another color keeps its name; a field and a link have none.
    func testNamesFollowWhatIsDrawnAnew() throws {
        let (model, undoManager, _, page) = try open()
        let area = CGRect(x: 100, y: 130, width: 30, height: 30)
        let mark = try XCTUnwrap(FillMark.Drawing(mark: .check, on: page, from: area.origin, to: CGPoint(x: area.maxX, y: area.maxY))
            .stamp(bounds: area, color: .black))
        model.document.keepAlive(mark.holder)
        Fixtures.asOneStep(undoManager) { model.apply(.add([PlacedAnnotation(annotation: mark.annotation, page: page)]), actionName: "Add") }
        func placed() throws -> Layer { try XCTUnwrap(model.layers(onPage: 0).first { FillInStamp.drawing(of: $0.annotation) != nil && !$0.isObject }) }
        Fixtures.asOneStep(undoManager) { model.rename(try! placed(), to: "Agreed") }
        Fixtures.asOneStep(undoManager) { model.setColor(.blue, of: try! placed().annotation) }
        XCTAssertFalse(try placed().annotation === mark.annotation)
        XCTAssertEqual(try placed().title, "Agreed")
        let field = try XCTUnwrap(model.layers(onPage: 0).first { $0.annotation.type == "Widget" })
        XCTAssertFalse(model.canRename(field) || field.canBeLockedHere)
    }
}
