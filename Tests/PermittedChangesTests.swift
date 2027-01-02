import PDFKit
import XCTest
@testable import KaruwazaPDF

/// What may be done to a document as it is opened, and what the file's permissions take away
/// (PermittedChanges.swift).
@MainActor
final class PermittedChangesTests: XCTestCase {
    private func addSquare(_ model: ViewerModel, on page: PDFPage) -> Bool {
        let square = PDFAnnotation(bounds: CGRect(x: 40, y: 40, width: 60, height: 40), forType: .square, withProperties: nil)
        return model.apply(.add([PlacedAnnotation(annotation: square, page: page)]), actionName: "Add")
    }

    private func textFieldValue(_ document: PDFDocument) -> String? {
        document.page(at: 0)?.annotations.first { $0.widgetFieldType == .text }?.widgetStringValue
    }

    /// Filling in, annotating and changing pages and the document follow each other with nothing to switch.
    func testEverythingCanBeDoneInADocumentJustOpened() throws {
        let document = Fixtures.formDocument(text: "Hanako", isChecked: true)
        let (model, undoManager) = Fixtures.model(for: document)
        let page = try XCTUnwrap(document.page(at: 0))
        XCTAssertTrue(model.canFillForms && model.canAnnotate && model.canEditDocument)
        XCTAssertEqual(model.fillInPlacement, .annotation)

        Fixtures.asOneStep(undoManager) { model.clearForm() }
        XCTAssertEqual(textFieldValue(document), "")
        Fixtures.asOneStep(undoManager) { XCTAssertTrue(self.addSquare(model, on: page)) }
        Fixtures.asOneStep(undoManager) { model.rotateRight(pagesAt: [0]) }
        XCTAssertEqual(page.rotation, 90)
        var info = model.documentInfo
        info.title = "Changed"
        Fixtures.asOneStep(undoManager) { model.setDocumentInfo(info) }
        XCTAssertEqual(model.documentInfo.title, "Changed")
        Fixtures.asOneStep(undoManager) { model.toggleBookmark(forPageAt: 0) }
        XCTAssertTrue(model.isBookmarked(pageAt: 0))

        for _ in 0..<5 { undoManager.undo() }
        XCTAssertFalse(undoManager.canUndo)
        XCTAssertEqual(textFieldValue(document), "Hanako")
        XCTAssertEqual(page.rotation, 0)
        XCTAssertFalse(page.annotations.contains { $0.type == "Square" })
    }

    /// A new document has nothing to annotate yet, but pages can be put in.
    func testADocumentWithoutPagesTakesPages() {
        let (model, undoManager) = Fixtures.model(for: PDFDocument())
        XCTAssertTrue(model.canEditDocument)
        XCTAssertFalse(model.canAnnotate)
        XCTAssertNil(model.fillInPlacement)
        Fixtures.asOneStep(undoManager) { model.insertBlankPage() }
        XCTAssertEqual(model.pageCount, 1)
        XCTAssertTrue(model.canAnnotate)
    }

    /// What is being typed into a form field is in the document before its page is turned or drawn again.
    func testTypingEndsBeforePagesChange() throws {
        for redraws in [false, true] {
            let (model, undoManager, file) = try Fixtures.open(try XCTUnwrap(
                Fixtures.formDocument(text: "Hanako", isChecked: false).dataRepresentation()))
            let page = try XCTUnwrap(file.pdf.page(at: 0))
            let view = PDFView(frame: CGRect(x: 0, y: 0, width: 500, height: 500))
            view.document = file.pdf
            let window = NSWindow(contentRect: view.frame, styleMask: .titled, backing: .buffered, defer: false)
            window.isReleasedWhenClosed = false
            window.contentView = view
            window.orderFront(nil)
            defer { window.close() }
            view.layoutDocumentView()
            model.attach(view)
            let field = try XCTUnwrap(page.annotations.first { $0.widgetFieldType == .text })
            let middle = view.convert(CGPoint(x: field.bounds.midX, y: field.bounds.midY), from: page)
            func event(_ type: NSEvent.EventType) throws -> NSEvent {
                try XCTUnwrap(NSEvent.mouseEvent(with: type, location: view.convert(middle, to: nil), modifierFlags: [],
                                                 timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
                                                 context: nil, eventNumber: 1, clickCount: 1, pressure: 1))
            }
            NSApp.postEvent(try event(.leftMouseUp), atStart: false)
            // To the view itself, as the window of a test need not be the key one.
            try XCTUnwrap(view.hitTest(middle)).mouseDown(with: try event(.leftMouseDown))
            let typing = try XCTUnwrap(window.firstResponder as? NSTextView, "the field is typed into")
            XCTAssertTrue(model.isTypingInFormField)
            typing.selectAll(nil)
            // Left open, as in the middle of a Japanese conversion.
            typing.setMarkedText("Taro", selectedRange: NSRange(location: 4, length: 0), replacementRange: typing.selectedRange())

            undoManager.beginUndoGrouping()
            if redraws {
                model.requestPageNumbersAndWatermark()
                let source = try XCTUnwrap(PageRedraw.source(of: page))
                let redrawn = try XCTUnwrap(PageRedraw.redraw([source]) { $0.draw(in: $1) })
                model.replacePages(redrawn, for: [page], actionName: "Redraw")
            } else {
                model.rotateRight(pagesAt: [0])
            }
            undoManager.endUndoGrouping()
            XCTAssertEqual(textFieldValue(file.pdf), "Taro", redraws ? "drawn again" : "turned")
        }
    }

    // MARK: - Permissions

    /// A file that forbids comments and page changes (like nta_fuyou_2024.pdf) is only filled in.
    func testPermissionsForbidChanges() throws {
        let restricted = Fixtures.restrictedLikeTheTaxForm(Fixtures.document(pages: [{ _ in }, { _ in }]))
        let (model, undoManager) = Fixtures.model(for: restricted)
        let page = try XCTUnwrap(restricted.page(at: 0))
        XCTAssertTrue(model.canFillForms)
        XCTAssertFalse(model.canAnnotate || model.canEditDocument)
        XCTAssertTrue(model.isEditingForbidden)
        var info = model.documentInfo
        info.title = "Changed"
        Fixtures.asOneStep(undoManager) {
            XCTAssertFalse(self.addSquare(model, on: page))
            model.rotateRight(pagesAt: [0])
            model.movePages(at: [0], toGap: 2)
            model.deletePages(at: [0])
            model.setDocumentInfo(info)
        }
        XCTAssertEqual(page.rotation, 0)
        XCTAssertEqual(restricted.pageCount, 2)
        XCTAssertTrue(restricted.page(at: 0) === page)
        XCTAssertEqual(model.revision, 0, "nothing was changed")
        XCTAssertNotNil(model.editFailure)
    }

    /// Comments allowed but not page changes: annotations only. The permissions password lifts the rest.
    func testCommentsOnlyAndThePermissionsPassword() throws {
        let commentsOnly = PDFAccessPermissions.allowsCommenting.rawValue
            | PDFAccessPermissions.allowsContentAccessibility.rawValue
        let data = try XCTUnwrap(Fixtures.document(pages: [{ _ in }]).dataRepresentation(options: [
            PDFDocumentWriteOption.ownerPasswordOption: "owner",
            PDFDocumentWriteOption.accessPermissionsOption: commentsOnly,
        ]))
        let (model, _) = Fixtures.model(for: try XCTUnwrap(PDFDocument(data: data)))
        XCTAssertTrue(model.canAnnotate)
        XCTAssertFalse(model.canEditDocument)
        XCTAssertTrue(model.unlockPermissions(password: "owner"))
        XCTAssertTrue(model.canEditDocument)
        XCTAssertFalse(model.isEditingForbidden)
    }

    /// A file that forbids changes keeps its bookmarks as they are.
    func testPageBookmarksAreRefusedByThePermissions() {
        let model = ViewerModel(document: Fixtures.restrictedLikeTheTaxForm(Fixtures.document(pages: [{ _ in }])))
        XCTAssertFalse(model.canChangePageBookmarks)
        model.toggleBookmark(forPageAt: 0)
        XCTAssertFalse(model.isBookmarked(pageAt: 0))
    }
}
