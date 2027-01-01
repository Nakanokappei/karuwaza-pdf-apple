import PDFKit
import XCTest
@testable import KaruwazaPDF

/// Marks in Viewing, and how the document's permissions decide the way they and the signature are
/// put on the page (FillIn.swift, FillMark.swift).
@MainActor
final class FillInTests: XCTestCase {
    private let area = CGRect(x: 100, y: 60, width: 60, height: 40)

    // MARK: - Helpers

    /// Makes a mark by a drag from one corner of the area to the opposite one.
    private func mark(_ mark: FillMark, in area: CGRect, on page: PDFPage, _ model: ViewerModel, _ undoManager: UndoManager) {
        model.annotationTool = AnnotationTool(rawValue: mark.rawValue)!
        Fixtures.asOneStep(undoManager) {
            model.fillIn(on: page, from: CGPoint(x: area.minX, y: area.minY), to: CGPoint(x: area.maxX, y: area.maxY))
        }
    }

    private func isInk(_ page: PDFPage, _ x: CGFloat, _ y: CGFloat) throws -> Bool {
        let color = try Fixtures.color(of: page, at: CGPoint(x: x, y: y))
        return color.alphaComponent > 0.5 && color.redComponent < 0.5
    }

    private func reread(_ data: Data?) throws -> PDFDocument {
        try XCTUnwrap(data.flatMap(PDFDocument.init(data:)))
    }

    private func image() throws -> CGImage {
        let context = try XCTUnwrap(CGContext(data: nil, width: 300, height: 100, bitsPerComponent: 8, bytesPerRow: 0,
                                              space: CGColorSpaceCreateDeviceRGB(),
                                              bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        context.fill(CGRect(x: 0, y: 0, width: 300, height: 100))
        return try XCTUnwrap(context.makeImage())
    }

    /// Whether the page shows this mark over `area`: ink where the mark has some and none where not.
    private func assertShows(_ mark: FillMark, on page: PDFPage, _ message: String) throws {
        // Fractions of the area, from its lower left, with whether ink is there.
        let points: [(CGFloat, CGFloat, Bool)] = switch mark {
        case .check: [(0.36, 0.1, true), (0.95, 0.88, true), (0.1, 0.9, false), (0.9, 0.1, false)]
        case .fillSquare: [(0.5, 0.5, true), (0.05, 0.95, true), (0.95, 0.05, true)]
        case .fillCircle: [(0.5, 0.5, true), (0.05, 0.95, false), (0.5, 0.96, true)]
        case .circleAround: [(0.5, 0.5, false), (0.05, 0.95, false), (0.5, 0.985, true), (0.99, 0.5, true)]
        case .roundedBoxAround: [(0.5, 0.5, false), (0.3, 0.985, true), (0.99, 0.5, true), (0.005, 0.985, false)]
        case .strikeLine: [(0.5, 0.5, true), (0.2, 0.2, true), (0.2, 0.8, false)]
        }
        for (x, y, expected) in points {
            XCTAssertEqual(try isInk(page, area.minX + area.width * x, area.minY + area.height * y), expected,
                           "\(message): \(mark) at \(x), \(y)")
        }
    }

    // MARK: - As annotations

    /// Every mark: placed, saved, undone and redone; moved, resized, recolored and deleted, also
    /// after the file was read again.
    func testEveryMarkIsAnAnnotationThatCanBeChangedWhereAnnotationsAreAllowed() throws {
        for kind in FillMark.allCases {
            let data = try XCTUnwrap(Fixtures.document(pages: [{ _ in }]).dataRepresentation())
            let (model, undoManager, file) = try Fixtures.open(data)
            XCTAssertEqual(model.fillInPlacement, .annotation)
            let page = try XCTUnwrap(file.pdf.page(at: 0))
            mark(kind, in: area, on: page, model, undoManager)
            XCTAssertEqual(page.annotations.count, 1)
            try assertShows(kind, on: page, "placed")
            XCTAssertEqual(undoManager.undoActionName, String(localized: String.LocalizationValue(kind.rawValue)))
            undoManager.undo()
            XCTAssertTrue(page.annotations.isEmpty)
            undoManager.redo()
            try assertShows(kind, on: page, "redone")

            // Read again, it is still this mark and can be changed in Viewing.
            let saved = try XCTUnwrap(file.passwordProtection.savedData(of: file.pdf))
            let (again, undoAgain, reopened) = try Fixtures.open(saved)
            let savedPage = try XCTUnwrap(reopened.pdf.page(at: 0))
            try assertShows(kind, on: savedPage, "saved")
            let placed = try XCTUnwrap(savedPage.annotations.first)
            XCTAssertEqual(CommentItem(annotation: placed, pageIndex: 0).kindName,
                           String(localized: String.LocalizationValue(kind.rawValue)))
            XCTAssertTrue(again.canChange(placed))
            again.annotationTool = .selectAnnotation
            again.selectedAnnotation = PlacedAnnotation(annotation: placed, page: savedPage)

            Fixtures.asOneStep(undoAgain) { again.setBounds(placed.bounds.offsetBy(dx: 20, dy: 10), of: placed) }
            XCTAssertTrue(savedPage.annotations.first === placed, "a move keeps the annotation")
            // Resized, the lines keep their thickness: drawn anew, and still selected.
            let wide = CGRect(x: 20, y: 20, width: 240, height: 40)
            Fixtures.asOneStep(undoAgain) { again.setBounds(wide, of: placed) }
            let resized = try XCTUnwrap(savedPage.annotations.first)
            XCTAssertEqual(savedPage.annotations.count, 1)
            XCTAssertEqual(resized.bounds, wide)
            XCTAssertTrue(again.selectedAnnotation?.annotation === resized)
            if kind == .circleAround || kind == .roundedBoxAround {
                XCTAssertTrue(try isInk(savedPage, 20.7, 40), "the line at the left edge")
                XCTAssertFalse(try isInk(savedPage, 24, 40), "stretched, it would be four times as thick")
            }
            Fixtures.asOneStep(undoAgain) { again.setColor(.red, of: resized) }
            let red = try XCTUnwrap(savedPage.annotations.first)
            let recolored = try reread(reopened.pdf.dataRepresentation())
            let recoloredPage = try XCTUnwrap(recolored.page(at: 0))
            // The middle of the check mark's rising stroke, and of the strike line.
            let inkAt: CGPoint = switch kind {
            case .check: CGPoint(x: 20 + 240 * 0.68, y: 40)
            case .circleAround, .roundedBoxAround: CGPoint(x: 20.7, y: 40)
            default: CGPoint(x: 140, y: 40)
            }
            XCTAssertGreaterThan(try Fixtures.color(of: recoloredPage, at: inkAt).redComponent, 0.7, "\(kind)")
            Fixtures.asOneStep(undoAgain) { again.deleteComment(red) }
            XCTAssertTrue(savedPage.annotations.isEmpty)
            // All of it can be taken back, one step at a time.
            for _ in 0..<4 { undoAgain.undo() }
            XCTAssertFalse(undoAgain.canUndo)
            XCTAssertTrue(savedPage.annotations.first === placed)
            try assertShows(kind, on: savedPage, "all undone")
        }
    }

    /// The check mark is upright as the page is shown, however the page is turned and whichever
    /// way it is put on the page.
    func testCheckIsUprightOnATurnedPage() throws {
        let plain = try XCTUnwrap(Fixtures.document(pages: [{ _ in }]).dataRepresentation())
        for (name, data) in [("annotation", plain), ("page", RestrictedFixture.allowingContentChanges)] {
            for rotation in [0, 90, 180, 270] {
                let (model, undoManager, file) = try Fixtures.open(data)
                try XCTUnwrap(file.pdf.page(at: 0)).rotation = rotation
                mark(.check, in: area, on: try XCTUnwrap(file.pdf.page(at: 0)), model, undoManager)
                for (state, document) in [("placed", file.pdf), ("saved", try reread(file.pdf.dataRepresentation()))] {
                    let page = try XCTUnwrap(document.page(at: 0))
                    XCTAssertEqual(page.rotation, rotation)
                    let size = PageRedraw.shownSize(of: page)
                    let picture = page.thumbnail(of: size, for: .cropBox)
                    let bitmap = try XCTUnwrap(picture.tiffRepresentation.flatMap(NSBitmapImageRep.init(data:)))
                    let scale = CGFloat(bitmap.pixelsWide) / size.width
                    let shown = area.applying(PageRedraw.shownSpace(of: page).inverted())
                    // The stroke ends at the upper right; the upper left and lower right are empty.
                    for (x, y, expected) in [(0.95, 0.88, true), (0.36, 0.1, true), (0.1, 0.9, false), (0.9, 0.1, false)] {
                        let point = CGPoint(x: shown.minX + shown.width * x, y: size.height - shown.minY - shown.height * y)
                        let color = try XCTUnwrap(bitmap.colorAt(x: Int(point.x * scale), y: Int(point.y * scale)))
                        XCTAssertEqual(color.alphaComponent > 0.5 && color.redComponent < 0.6, expected,
                                       "\(name) \(state) turned \(rotation) at \(x), \(y)")
                    }
                }
            }
        }
    }

    /// Other people's annotations cannot be changed in Viewing, a mark can, and a mark cannot be
    /// made outside Viewing.
    func testViewingChangesMarksButNoOtherAnnotation() throws {
        let document = Fixtures.document(pages: [{ _ in }])
        let page = try XCTUnwrap(document.page(at: 0))
        let theirs = [PDFAnnotationSubtype.square, .stamp].map {
            PDFAnnotation(bounds: CGRect(x: 10, y: 10, width: 50, height: 30), forType: $0, withProperties: nil)
        }
        theirs.forEach(page.addAnnotation)
        let (model, undoManager) = Fixtures.model(for: document, mode: .viewing)
        for annotation in theirs {
            let bounds = annotation.bounds
            Fixtures.asOneStep(undoManager) {
                model.setBounds(bounds.offsetBy(dx: 30, dy: 0), of: annotation)
                model.setBounds(CGRect(x: 0, y: 0, width: 90, height: 90), of: annotation)
                model.setColor(.green, of: annotation)
                model.deleteComment(annotation)
            }
            XCTAssertEqual(annotation.bounds, bounds)
            XCTAssertTrue(page.annotations.contains { $0 === annotation })
        }
        XCTAssertEqual(model.revision, 0)

        for mode in [DocumentMode.reviewing, .editing] {
            model.choose(.viewing)
            model.annotationTool = .check
            model.choose(mode)
            XCTAssertEqual(model.annotationTool, .selectText, "the mark's tool is put away")
            mark(.check, in: area, on: page, model, undoManager)
            XCTAssertEqual(page.annotations.count, 2, mode.rawValue)
        }
    }

    /// A tap makes a mark of its usual size, and nothing leaves the page.
    func testTapsAndDragsStayOnThePage() throws {
        let document = Fixtures.document(pages: [{ _ in }])
        let page = try XCTUnwrap(document.page(at: 0))
        let (model, _) = Fixtures.model(for: document, mode: .viewing)
        model.annotationTool = .check
        XCTAssertEqual(model.fillInArea(on: page, from: CGPoint(x: 100, y: 100), to: CGPoint(x: 101, y: 100)),
                       CGRect(x: 92, y: 92, width: 16, height: 16))
        XCTAssertEqual(model.fillInArea(on: page, from: CGPoint(x: 1, y: 1), to: CGPoint(x: 1, y: 1))?.origin, .zero)
        XCTAssertNil(model.fillInArea(on: page, from: CGPoint(x: -9, y: 1), to: CGPoint(x: -9, y: 1)))
        XCTAssertEqual(model.fillInArea(on: page, from: CGPoint(x: 280, y: 180), to: CGPoint(x: 400, y: 400)),
                       CGRect(x: 280, y: 180, width: 20, height: 20))
        model.annotationTool = .strikeLine
        XCTAssertNil(model.fillInArea(on: page, from: CGPoint(x: 50, y: 50), to: CGPoint(x: 50, y: 50)))
    }

    /// After a drag, taps with ■ and ● go on with its size: each with its own, as the page is shown,
    /// and in this document only. The other marks keep their usual size.
    func testTapsGoOnWithTheSizeDraggedInTheDocument() throws {
        func tapped(_ tool: AnnotationTool, _ page: PDFPage, _ model: ViewerModel) -> CGRect? {
            model.annotationTool = tool
            return model.fillInArea(on: page, from: CGPoint(x: 100, y: 100), to: CGPoint(x: 101, y: 100))
        }
        let usual = CGRect(x: 94, y: 94, width: 12, height: 12)
        for data in [try XCTUnwrap(Fixtures.document(pages: [{ _ in }]).dataRepresentation()),
                     RestrictedFixture.allowingContentChanges] {
            let (model, undoManager, file) = try Fixtures.open(data)
            let (other, _, otherFile) = try Fixtures.open(data)
            func page() throws -> PDFPage { try XCTUnwrap(file.pdf.page(at: 0)) }

            mark(.fillCircle, in: CGRect(x: 20, y: 20, width: 20, height: 10), on: try page(), model, undoManager)
            let asDragged = CGRect(x: 90, y: 95, width: 20, height: 10)
            XCTAssertEqual(tapped(.fillCircle, try page(), model), asDragged)
            XCTAssertEqual(tapped(.fillSquare, try page(), model), usual)
            XCTAssertEqual(tapped(.fillCircle, try XCTUnwrap(otherFile.pdf.page(at: 0)), other), usual)

            // A tap places that size and does not change it.
            model.annotationTool = .fillCircle
            let target = try page()
            Fixtures.asOneStep(undoManager) {
                model.fillIn(on: target, from: CGPoint(x: 100, y: 100), to: CGPoint(x: 101, y: 100))
            }
            XCTAssertTrue(try isInk(try page(), 93, 100))
            XCTAssertEqual(tapped(.fillCircle, try page(), model), asDragged)

            mark(.check, in: area, on: try page(), model, undoManager)
            XCTAssertEqual(tapped(.check, try page(), model), CGRect(x: 92, y: 92, width: 16, height: 16))

            // On a page turned a quarter it looks the same, so its sides are swapped in the page's space.
            try page().rotation = 90
            XCTAssertEqual(tapped(.fillCircle, try page(), model), CGRect(x: 95, y: 90, width: 10, height: 20))
        }
    }

    // MARK: - Into the page

    /// Where only the contents may be changed, marks and the signature become part of the page:
    /// undone and redone one at a time, saved with the file's protection, and no annotation.
    func testMarksAndSignatureAreDrawnIntoThePageWhereOnlyContentsMayBeChanged() throws {
        for kind in FillMark.allCases {
            let (model, undoManager, file) = try Fixtures.open(RestrictedFixture.allowingContentChanges)
            XCTAssertEqual(model.fillInPlacement, .page)
            XCTAssertNotNil(model.fillInPlacement)
            let permissions = file.pdf.accessPermissions
            let original = try XCTUnwrap(file.pdf.page(at: 0))
            mark(kind, in: area, on: original, model, undoManager)
            XCTAssertNil(model.editFailure)
            try assertShows(kind, on: try XCTUnwrap(file.pdf.page(at: 0)), "placed")

            // The signature on the same page, over the area dragged, in proportion.
            let picture = try image()
            model.placePictureOnCurrentPage(.signature(picture))
            XCTAssertEqual(model.annotationTool, .signature, "it waits for its place")
            Fixtures.asOneStep(undoManager) {
                model.fillIn(on: file.pdf.page(at: 0)!, from: CGPoint(x: 200, y: 100), to: CGPoint(x: 290, y: 190))
            }
            XCTAssertEqual(model.annotationTool, .selectText)
            XCTAssertNil(model.pictureToPlace)
            let signed = try XCTUnwrap(file.pdf.page(at: 0))
            try assertShows(kind, on: signed, "with a signature")
            XCTAssertTrue(try isInk(signed, 245, 145))
            XCTAssertFalse(try isInk(signed, 245, 170), "90 wide is 30 high")
            XCTAssertTrue(signed.annotations.isEmpty)

            let saved = try reread(file.passwordProtection.savedData(of: file.pdf))
            XCTAssertTrue(saved.isEncrypted)
            XCTAssertEqual(saved.accessPermissions, permissions)
            XCTAssertFalse(saved.allowsCommenting)
            let savedPage = try XCTUnwrap(saved.page(at: 0))
            try assertShows(kind, on: savedPage, "saved")
            XCTAssertTrue(try isInk(savedPage, 245, 145))

            undoManager.undo()
            XCTAssertFalse(try isInk(try XCTUnwrap(file.pdf.page(at: 0)), 245, 145))
            try assertShows(kind, on: try XCTUnwrap(file.pdf.page(at: 0)), "signature undone")
            undoManager.undo()
            XCTAssertTrue(file.pdf.page(at: 0) === original)
            undoManager.redo()
            try assertShows(kind, on: try XCTUnwrap(file.pdf.page(at: 0)), "redone")
        }
    }

    /// Saved by the app, a file whose contents may be changed can be marked again once reopened.
    func testAFileMarkedAndSavedCanBeMarkedAgain() throws {
        let (model, undoManager, file) = try Fixtures.open(RestrictedFixture.allowingContentChanges)
        mark(.check, in: area, on: try XCTUnwrap(file.pdf.page(at: 0)), model, undoManager)
        let saved = try XCTUnwrap(file.passwordProtection.savedData(of: file.pdf))
        XCTAssertEqual(try Fixtures.open(saved).0.fillInPlacement, .page)
    }

    /// The other ways into a page change stay closed in Viewing.
    func testDrawingIntoThePageOpensNoOtherPageChange() throws {
        let (model, undoManager, file) = try Fixtures.open(RestrictedFixture.allowingContentChanges)
        let page = try XCTUnwrap(file.pdf.page(at: 0))
        Fixtures.asOneStep(undoManager) {
            model.rotateRight(pagesAt: [0])
            model.insertBlankPage(inGap: 1)
            model.deletePages(at: [0])
            model.apply(.replace([PageReplacement(old: page, new: PDFPage())]), actionName: "Replace")
        }
        XCTAssertEqual(page.rotation, 0)
        XCTAssertEqual(file.pdf.pageCount, 1)
        XCTAssertTrue(file.pdf.page(at: 0) === page)
        XCTAssertEqual(model.revision, 0)
    }

    /// Many marks on one page all stay, and do not put the page inside itself once for each.
    func testMarksOnOnePageAreNotNested() throws {
        let (model, undoManager, file) = try Fixtures.open(RestrictedFixture.allowingContentChanges)
        for index in 0..<12 {
            mark(.fillSquare, in: CGRect(x: 10 + index * 20, y: 20, width: 10, height: 10),
                 on: try XCTUnwrap(file.pdf.page(at: 0)), model, undoManager)
        }
        let page = try XCTUnwrap(file.pdf.page(at: 0))
        for index in 0..<12 { XCTAssertTrue(try isInk(page, CGFloat(15 + index * 20), 25)) }
        let drawing = try XCTUnwrap(page.pageRef?.dictionary)
        var resources: CGPDFDictionaryRef?, drawingsInside: CGPDFDictionaryRef?
        XCTAssertTrue(CGPDFDictionaryGetDictionary(drawing, "Resources", &resources))
        XCTAssertFalse(CGPDFDictionaryGetDictionary(try XCTUnwrap(resources), "XObject", &drawingsInside),
                       "Quartz now keeps each page inside the next: draw all marks on the original instead")
    }

    /// What was typed into a form after a mark was drawn into its page is still there when the
    /// mark is undone and redone, though each puts another page in place.
    func testUndoingAMarkKeepsWhatWasTypedSince() throws {
        let document = Fixtures.formDocument(text: "Hanako", isChecked: false)
        func field(_ type: PDFAnnotationWidgetSubtype) -> PDFAnnotation? {
            document.page(at: 0)?.annotations.first { $0.widgetFieldType == type }
        }
        let (model, undoManager) = Fixtures.model(for: document, mode: .viewing)
        let page = try XCTUnwrap(document.page(at: 0))
        let filledIn = try XCTUnwrap(PageRedraw.redraw([try XCTUnwrap(PageRedraw.source(of: page))]) { source, context in
            context.drawPDFPage(source.drawing)
        })
        document.keepAlive(filledIn.holder)
        model.documentMode = .editing
        Fixtures.asOneStep(undoManager) { model.replacePages(filledIn, for: [page], actionName: "Mark") }
        XCTAssertEqual(field(.text)?.widgetStringValue, "Hanako")
        field(.text)?.widgetStringValue = "Taro"
        field(.button)?.buttonWidgetState = .onState
        undoManager.undo()
        XCTAssertTrue(document.page(at: 0) === page)
        XCTAssertEqual(field(.text)?.widgetStringValue, "Taro")
        XCTAssertEqual(field(.button)?.buttonWidgetState, .onState)
        field(.text)?.widgetStringValue = "Jiro"
        undoManager.redo()
        XCTAssertEqual(field(.text)?.widgetStringValue, "Jiro")
        XCTAssertEqual(field(.button)?.buttonWidgetState, .onState)

        // Whoever gets the saved form finds the fields under their names.
        let saved = try XCTUnwrap(try reread(document.dataRepresentation()).page(at: 0))
        XCTAssertEqual(saved.annotations.first { $0.widgetFieldType == .text }?.widgetStringValue, "Jiro")
        XCTAssertEqual(Set(saved.annotations.compactMap(\.fieldName)), ["name", "agree"])
    }

    // MARK: - Not at all

    /// Where neither is allowed nothing can be filled in, as in the forms of the National Tax
    /// Agency, and as in a file that only lets pages be moved, which PDFKit does not tell from one
    /// that may be changed. The permissions password lifts it.
    func testNothingCanBeFilledInWhereBothAreForbidden() throws {
        let form = Fixtures.restrictedLikeTheTaxForm(Fixtures.document(pages: [{ _ in }]))
        let formData = try XCTUnwrap(form.dataRepresentation())
        for data in [formData, RestrictedFixture.allowingAssembly] {
            let (model, undoManager, file) = try Fixtures.open(data)
            let page = try XCTUnwrap(file.pdf.page(at: 0))
            XCTAssertNil(model.fillInPlacement)
            XCTAssertTrue(model.isFillingInForbidden)
            XCTAssertNil(model.fillInPlacement)
            for kind in FillMark.allCases { mark(kind, in: area, on: page, model, undoManager) }
            Fixtures.asOneStep(undoManager) { model.drawIntoPage(page, actionName: "Mark") { _ in } }
            XCTAssertTrue(file.pdf.page(at: 0) === page)
            XCTAssertTrue(page.annotations.isEmpty)
            XCTAssertEqual(model.revision, 0)
            model.explainForbiddenFillingIn()
            XCTAssertNotNil(model.editFailure)
        }
        let same = try XCTUnwrap(PDFDocument(data: RestrictedFixture.allowingAssembly)).accessPermissions
        XCTAssertEqual(same, try XCTUnwrap(PDFDocument(data: RestrictedFixture.allowingContentChanges)).accessPermissions,
                       "PDFKit now tells the two apart: the file's bytes need not be read any more")

        let (model, _, _) = try Fixtures.open(RestrictedFixture.allowingAssembly)
        XCTAssertTrue(model.unlockPermissions(password: RestrictedFixture.permissionsPassword))
        XCTAssertEqual(model.fillInPlacement, .annotation)
    }

    func testContentPermissionIsReadFromTheFile() {
        func data(_ permissions: UInt32) -> Data {
            AES256Fixture.data(openPassword: "", permissionsPassword: "owner", permissions: permissions)
        }
        XCTAssertTrue(PDFDocument.allowsContentChanges(data(1 << 3)))
        XCTAssertFalse(PDFDocument.allowsContentChanges(data(1 << 2 | 1 << 8 | 1 << 10)))
        XCTAssertTrue(PDFDocument.allowsContentChanges(Data("9 0 obj <</Filter /Standard/P 4294966220>>".utf8)))
        XCTAssertFalse(PDFDocument.allowsContentChanges(Data("9 0 obj <</Filter /Standard>> endobj 10 0 obj <</P -4>>".utf8)))
    }
}
