import PDFKit
import XCTest
@testable import KaruwazaPDF

/// What each mode (Viewing, Reviewing, Editing) lets be done, and what the file's permissions let
/// be chosen (DocumentMode.swift).
@MainActor
final class DocumentModeTests: XCTestCase {
    private let square = CGRect(x: 40, y: 40, width: 60, height: 40)

    /// A model in a mode, on a page with a form, for trying every kind of change.
    private func model(in mode: DocumentMode) -> (ViewerModel, UndoManager, PDFDocument) {
        let document = Fixtures.formDocument(text: "Hanako", isChecked: true)
        let (model, undoManager) = Fixtures.model(for: document, mode: mode)
        return (model, undoManager, document)
    }

    private func addSquare(_ model: ViewerModel, on page: PDFPage) -> Bool {
        let square = PDFAnnotation(bounds: square, forType: .square, withProperties: nil)
        return model.apply(.add([PlacedAnnotation(annotation: square, page: page)]), actionName: "Add")
    }

    private func textFieldValue(_ document: PDFDocument) -> String? {
        document.page(at: 0)?.annotations.first { $0.widgetFieldType == .text }?.widgetStringValue
    }

    // MARK: - Opening

    func testAPDFOpensInViewingAndANewDocumentInEditing() {
        let pdf = ViewerModel(document: Fixtures.document(pages: [{ _ in }]))
        XCTAssertEqual(pdf.documentMode, .viewing)
        let new = ViewerModel(document: PDFDocument())
        XCTAssertEqual(new.documentMode, .editing, "a document with no pages starts where pages can be put in")
    }

    // MARK: - Each mode

    func testViewingFillsInTheFormAndSignsButChangesNothingElse() throws {
        let (model, undoManager, document) = model(in: .viewing)
        let page = try XCTUnwrap(document.page(at: 0))
        XCTAssertTrue(model.canFillForms)
        XCTAssertNotNil(model.fillInPlacement)
        XCTAssertFalse(model.canAnnotate)
        XCTAssertFalse(model.canEditDocument)

        Fixtures.asOneStep(undoManager) { model.rotateRight(pagesAt: [0]) }
        XCTAssertEqual(page.rotation, 0, "no page change")
        XCTAssertNil(model.editFailure, "refused without a word: the menus are off")
        var added = true
        Fixtures.asOneStep(undoManager) { added = self.addSquare(model, on: page) }
        XCTAssertFalse(added, "no annotation")
        var info = model.documentInfo
        info.title = "Changed"
        Fixtures.asOneStep(undoManager) { model.setDocumentInfo(info) }
        XCTAssertNotEqual(model.documentInfo.title, "Changed", "no Document Info")
        XCTAssertEqual(model.revision, 0, "nothing was changed")
        Fixtures.asOneStep(undoManager) { model.toggleBookmark(forPageAt: 0) }
        XCTAssertTrue(model.isBookmarked(pageAt: 0), "a page's bookmark is the reader's")

        Fixtures.asOneStep(undoManager) { model.clearForm() }
        XCTAssertEqual(textFieldValue(document), "", "Clear Form works")
        let picture = FillInPicture.signature(try blackImage())
        var signature: PDFAnnotation?
        Fixtures.asOneStep(undoManager) { signature = model.placePicture(picture, on: page, centeredAt: CGPoint(x: 100, y: 100)) }
        XCTAssertTrue(model.canChange(try XCTUnwrap(signature)), "a signature can be moved and resized")
        XCTAssertFalse(model.canChange(PDFAnnotation(bounds: square, forType: .square, withProperties: nil)))
    }

    func testReviewingChangesAnnotationsOnly() throws {
        let (model, undoManager, document) = model(in: .reviewing)
        let page = try XCTUnwrap(document.page(at: 0))
        XCTAssertFalse(model.canFillForms)
        XCTAssertNil(model.fillInPlacement)
        XCTAssertTrue(model.canAnnotate)
        XCTAssertFalse(model.canEditDocument)

        var added = false
        Fixtures.asOneStep(undoManager) { added = self.addSquare(model, on: page) }
        XCTAssertTrue(added, "annotations are added")
        Fixtures.asOneStep(undoManager) { model.rotateRight(pagesAt: [0]) }
        XCTAssertEqual(page.rotation, 0, "no page change")
        Fixtures.asOneStep(undoManager) { model.toggleBookmark(forPageAt: 0) }
        XCTAssertTrue(model.isBookmarked(pageAt: 0), "a page's bookmark is the reader's")
        Fixtures.asOneStep(undoManager) { model.clearForm() }
        XCTAssertEqual(textFieldValue(document), "Hanako", "the form is not cleared")
    }

    func testEditingChangesPagesAnnotationsAndTheDocumentButNotTheForm() throws {
        let (model, undoManager, document) = model(in: .editing)
        let page = try XCTUnwrap(document.page(at: 0))
        XCTAssertFalse(model.canFillForms)
        XCTAssertNil(model.fillInPlacement)
        XCTAssertTrue(model.canAnnotate)
        XCTAssertTrue(model.canEditDocument)

        Fixtures.asOneStep(undoManager) { model.rotateRight(pagesAt: [0]) }
        XCTAssertEqual(page.rotation, 90)
        var added = false
        Fixtures.asOneStep(undoManager) { added = self.addSquare(model, on: page) }
        XCTAssertTrue(added)
        Fixtures.asOneStep(undoManager) { model.toggleBookmark(forPageAt: 0) }
        XCTAssertTrue(model.isBookmarked(pageAt: 0))
        Fixtures.asOneStep(undoManager) { model.clearForm() }
        XCTAssertEqual(textFieldValue(document), "Hanako", "the form is filled in Viewing only")
    }

    /// The tools on the thumbnails that change pages do nothing outside Editing.
    func testThumbnailToolsAreRefusedOutsideEditing() {
        let document = Fixtures.document(pages: [{ _ in }, { _ in }, { _ in }])
        let (model, undoManager) = Fixtures.model(for: document)
        let pages = (0..<3).map { document.page(at: $0) }
        for mode in [DocumentMode.viewing, .reviewing] {
            model.choose(mode)
            Fixtures.asOneStep(undoManager) {
                model.movePages(at: [0, 1], toGap: 3)
                model.insertBlankPage(inGap: 1)
                model.deletePages(at: [0])
            }
            XCTAssertEqual((0..<document.pageCount).map { document.page(at: $0) }, pages, mode.rawValue)
        }
    }

    /// The pages' own bookmarks are added, renamed and deleted in every mode, the last one with
    /// its heading, and each can be undone. The table of contents changes in Editing only.
    func testPageBookmarksChangeInEveryModeButTheTableOfContentsOnlyInEditing() {
        for mode in DocumentMode.allCases {
            let document = Fixtures.document(pages: [{ _ in }, { _ in }, { _ in }])
            let (model, undoManager) = Fixtures.model(for: document)
            let chapter = PDFOutline()
            chapter.label = "Chapter"
            let root = PDFOutline()
            root.insertChild(chapter, at: 0)
            document.outlineRoot = root
            model.loadBookmarks()
            model.choose(mode)

            Fixtures.asOneStep(undoManager) { model.addBookmarks(forPagesAt: [0, 1, 2]) }
            XCTAssertEqual(model.bookmarksHeadingPath, [1], mode.rawValue)
            Fixtures.asOneStep(undoManager) { model.renameBookmark(at: [1, 2], to: "Mine") }
            XCTAssertEqual(model.outline(at: [1, 2])?.label, "Mine", mode.rawValue)
            // One nested in the bookmark deleted moves out first.
            Fixtures.asOneStep(undoManager) { model.indentBookmark(at: [1, 1]) }
            Fixtures.asOneStep(undoManager) { model.toggleBookmark(forPageAt: 0) }
            XCTAssertEqual((0..<3).map { model.isBookmarked(pageAt: $0) }, [false, true, true], mode.rawValue)
            Fixtures.asOneStep(undoManager) { model.deleteBookmarks(forPagesAt: [1, 2]) }
            XCTAssertNil(model.bookmarksHeadingPath, mode.rawValue)
            undoManager.undo()
            XCTAssertTrue(model.isBookmarked(pageAt: 1), mode.rawValue)

            Fixtures.asOneStep(undoManager) { model.outdentBookmark(at: [1, 0]) }
            XCTAssertEqual(model.outline(at: [])?.numberOfChildren, mode == .editing ? 3 : 2, mode.rawValue)
            Fixtures.asOneStep(undoManager) { model.deleteBookmark(at: [0]) }
            XCTAssertEqual(model.outline(at: [0])?.label == "Chapter", mode != .editing, mode.rawValue)
        }
    }

    /// A file that forbids changes keeps its bookmarks as they are.
    func testPageBookmarksAreRefusedByThePermissions() {
        let model = ViewerModel(document: Fixtures.restrictedLikeTheTaxForm(Fixtures.document(pages: [{ _ in }])))
        XCTAssertFalse(model.canChangePageBookmarks)
        model.toggleBookmark(forPageAt: 0)
        XCTAssertFalse(model.isBookmarked(pageAt: 0))
    }

    /// A change made in Editing can still be undone and redone after going back to Viewing.
    func testUndoAndRedoWorkInEveryMode() throws {
        let (model, undoManager, document) = model(in: .editing)
        let page = try XCTUnwrap(document.page(at: 0))
        Fixtures.asOneStep(undoManager) { model.rotateRight(pagesAt: [0]) }
        Fixtures.asOneStep(undoManager) { _ = self.addSquare(model, on: page) }
        model.choose(.viewing)

        undoManager.undo()
        XCTAssertFalse(page.annotations.contains { $0.type == "Square" })
        undoManager.undo()
        XCTAssertEqual(page.rotation, 0)
        undoManager.redo()
        XCTAssertEqual(page.rotation, 90)
    }

    /// Leaving the modes that annotate puts the drawing tool away.
    func testViewingPutsTheDrawingToolAway() {
        let (model, _, _) = model(in: .reviewing)
        model.annotationTool = .rectangle
        model.choose(.viewing)
        XCTAssertEqual(model.annotationTool, .selectText)
    }

    // MARK: - Permissions

    /// A file that forbids comments and page changes (like nta_fuyou_2024.pdf) can only be viewed.
    func testPermissionsDecideWhichModesCanBeChosen() {
        let restricted = Fixtures.restrictedLikeTheTaxForm(Fixtures.document(pages: [{ _ in }]))
        let model = ViewerModel(document: restricted)
        XCTAssertTrue(model.permits(.viewing))
        XCTAssertFalse(model.permits(.reviewing))
        XCTAssertFalse(model.permits(.editing))
        model.choose(.editing)
        XCTAssertEqual(model.documentMode, .viewing, "a forbidden mode is not chosen")

        // Comments allowed but not page changes: Reviewing, but not Editing.
        let commentsOnly = PDFAccessPermissions.allowsCommenting.rawValue
            | PDFAccessPermissions.allowsContentAccessibility.rawValue
        let data = Fixtures.document(pages: [{ _ in }]).dataRepresentation(options: [
            PDFDocumentWriteOption.ownerPasswordOption: "owner",
            PDFDocumentWriteOption.accessPermissionsOption: commentsOnly,
        ])!
        let commentable = ViewerModel(document: PDFDocument(data: data)!)
        XCTAssertTrue(commentable.permits(.reviewing))
        XCTAssertFalse(commentable.permits(.editing))
        commentable.choose(.reviewing)
        XCTAssertEqual(commentable.documentMode, .reviewing)

        // The permissions password lifts the restriction.
        XCTAssertTrue(commentable.unlockPermissions(password: "owner"))
        XCTAssertTrue(commentable.permits(.editing))
    }

    // MARK: - Status bar

    func testZoomSliderHasTheActualSizeInTheMiddle() {
        XCTAssertEqual(ZoomSliderScale.position(of: 100), 0.5)
        XCTAssertEqual(ZoomSliderScale.percent(at: 0), 10)
        XCTAssertEqual(ZoomSliderScale.percent(at: 1), 500)
        for percent in [10.0, 55, 100, 260, 500] {
            XCTAssertEqual(ZoomSliderScale.percent(at: ZoomSliderScale.position(of: percent)), percent, accuracy: 0.001)
        }
        XCTAssertEqual(ZoomSliderScale.position(of: 900), 1, "past the end sits at the end")
    }

    func testPageSizeIsNamedOrMeasured() {
        let japan = Locale(identifier: "ja_JP")
        let us = Locale(identifier: "en_US")
        XCTAssertEqual(PageSize.matching(CGSize(width: 595.28, height: 841.89)), .a4)
        XCTAssertEqual(PageSize.matching(CGSize(width: 842, height: 595)), .a4, "on its side too")
        XCTAssertEqual(PageSize.matching(CGSize(width: 612, height: 792)), .letter)
        XCTAssertEqual(PageSize.description(ofSize: CGSize(width: 300, height: 200), in: .usual(in: japan), locale: japan), "106 × 71 mm")
        XCTAssertEqual(PageSize.description(ofSize: CGSize(width: 360, height: 216), in: .usual(in: us), locale: us), "5 × 3 in")
    }

    private func blackImage() throws -> CGImage {
        let context = try XCTUnwrap(CGContext(data: nil, width: 8, height: 4, bitsPerComponent: 8, bytesPerRow: 0,
                                              space: CGColorSpaceCreateDeviceRGB(),
                                              bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        context.fill(CGRect(x: 0, y: 0, width: 8, height: 4))
        return try XCTUnwrap(context.makeImage())
    }
}
