import PDFKit
import UniformTypeIdentifiers
import XCTest
@testable import KaruwazaPDF

/// What happens to a window's document when its file was changed elsewhere.
@MainActor
final class DocumentReloadingTests: XCTestCase {
    private let time = Date(timeIntervalSinceReferenceDate: 0)

    func testDocumentWithoutChangesLosesNothing() {
        var changes = UnsavedChanges()
        XCTAssertFalse(changes.wouldBeLost(at: time))
        // A save without changes of the person's own is nothing to lose either.
        changes.wereSaved(at: time)
        XCTAssertFalse(changes.wouldBeLost(at: time))
    }

    func testUnsavedChangesWouldBeLost() {
        var changes = UnsavedChanges()
        changes.wereMade()
        XCTAssertTrue(changes.wouldBeLost(at: time))
        // Changed again after a save that is long past.
        changes.wereSaved(at: time)
        changes.wereMade()
        XCTAssertTrue(changes.wouldBeLost(at: time + 60))
    }

    /// The other app makes this one save just before it writes over the file, without seeing the save.
    func testChangesSavedAMomentAgoWouldBeLost() {
        var changes = UnsavedChanges()
        changes.wereMade()
        changes.wereSaved(at: time)
        XCTAssertTrue(changes.wouldBeLost(at: time + 0.5))
        XCTAssertFalse(changes.wouldBeLost(at: time + 60))
    }

    /// Typing counts only in a field on the pages, not in Find or the page number beside them.
    func testTypingIsNoticedOnlyOnThePages() async {
        let (model, _) = Fixtures.model(for: Fixtures.formDocument(text: "Karuwaza", isChecked: false))
        let content = NSView(frame: CGRect(x: 0, y: 0, width: 400, height: 500))
        let pages = PDFView(frame: content.bounds)
        pages.document = model.document
        model.attach(pages)
        let fieldOnPage = NSTextField(frame: CGRect(x: 10, y: 10, width: 100, height: 20))
        let fieldBesidePages = NSTextField(frame: CGRect(x: 10, y: 40, width: 100, height: 20))
        pages.addSubview(fieldOnPage)
        content.addSubview(pages)
        content.addSubview(fieldBesidePages)
        let window = NSWindow(contentRect: content.frame, styleMask: .titled, backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = content

        XCTAssertFalse(model.isTypingInFormField)
        window.makeFirstResponder(fieldBesidePages)
        XCTAssertFalse(model.isTypingInFormField)
        window.makeFirstResponder(fieldOnPage)
        XCTAssertTrue(model.isTypingInFormField)

        // Leaving a field in which nothing changed is no change to the document.
        let hasTyped = await model.finishTypingInFormField()
        XCTAssertFalse(hasTyped)
        XCTAssertFalse(model.isTypingInFormField)
    }

    /// What finishing the typing compares: the text the form on the pages holds.
    func testFormFieldTextsFollowTheForm() throws {
        let document = Fixtures.formDocument(text: "Karuwaza", isChecked: false)
        let page = try XCTUnwrap(document.page(at: 0))
        let before = ViewerModel.formFieldTexts(on: [page])
        XCTAssertTrue(before.contains("Karuwaza"))
        page.annotations.first { $0.widgetStringValue == "Karuwaza" }?.widgetStringValue = "Typed"
        XCTAssertNotEqual(ViewerModel.formFieldTexts(on: [page]), before)
    }

    /// Text in the middle of a Japanese conversion stays when the field is left, and the field
    /// hears of it, which is when PDFKit takes it into the document.
    func testTextBeingConvertedIsAccepted() {
        let typing = NSTextView(frame: CGRect(x: 0, y: 0, width: 200, height: 40))
        typing.string = "rs"
        typing.setMarkedText("あいう", selectedRange: NSRange(location: 3, length: 0),
                             replacementRange: NSRange(location: 2, length: 0))
        XCTAssertTrue(typing.hasMarkedText())

        let heard = expectation(forNotification: NSText.didChangeNotification, object: typing)
        typing.acceptTextBeingConverted()
        wait(for: [heard], timeout: 1)
        XCTAssertFalse(typing.hasMarkedText())
        XCTAssertEqual(typing.string, "rsあいう")
    }

    /// Keep My Changes: the file read again is saved with the person's own pages and protection.
    func testKeptVersionIsSaved() throws {
        let mine = Fixtures.document(pages: [{ Fixtures.drawText("Mine", in: $0) }])
        let protection = PasswordProtectionSetting()
        let file = PDFFileDocument()
        file.takeContents(mine, passwordProtection: protection)
        XCTAssertTrue(file.passwordProtection === protection)

        file.unsavedChanges.wereMade()
        let saved = try XCTUnwrap(PDFDocument(data: try file.savedData(keepingFile: false)))
        XCTAssertEqual(saved.page(at: 0)?.string?.trimmingCharacters(in: .whitespacesAndNewlines), "Mine")
    }

    /// The file read again opens at the page and in the layout the person was reading in.
    func testReadingPlaceIsKept() {
        let place = ReadingPlace(pageIndex: 3, pageLayout: .twoPages, isContinuousScrolling: true,
                                 showsCoverPageAlone: false, hidesMargins: false, annotationTool: .selectText, annotationColor: .yellow,
                                 paperStickyNoteSize: .mm38x51, stickyNoteColor: .pink,
                                 arrowStickyNotePattern: .dots,
                                 zoom: nil, top: nil,
                                 find: .init(text: "", isFieldOpen: false, searchedText: nil, matchIndex: nil))
        let (new, _) = Fixtures.model(for: blankDocument(pageCount: 5))
        let view = PDFView(frame: CGRect(x: 0, y: 0, width: 400, height: 500))
        view.document = new.document
        new.attach(view)
        new.go(to: place)
        XCTAssertEqual(new.currentPageIndex, 3)
        XCTAssertEqual(new.pageLayout, .twoPages)
        XCTAssertEqual(new.paperStickyNoteSize, .mm38x51)
        XCTAssertEqual(new.stickyNoteColor, .pink)
        XCTAssertEqual(new.arrowStickyNotePattern, .dots)

        // The file lost pages elsewhere: its last page is the nearest one left.
        let (shorter, _) = Fixtures.model(for: blankDocument(pageCount: 2))
        let shorterView = PDFView(frame: view.frame)
        shorterView.document = shorter.document
        shorter.attach(shorterView)
        shorter.go(to: place)
        XCTAssertEqual(shorter.currentPageIndex, 1)
    }

    /// Zoomed in on the middle of a page, the same part of it is shown in the file read again.
    func testZoomAndPartOfPageAreKept() throws {
        let (old, oldView) = shown(blankDocument(pageCount: 6))
        old.goToPage(index: 3)
        oldView.scaleFactor = oldView.scaleFactor * 2
        scroll(oldView, by: CGPoint(x: 60, y: 150))
        let before = old.readingPlace

        let (new, newView) = shown(blankDocument(pageCount: 6))
        new.go(to: before)
        letLayoutFinish()
        XCTAssertFalse(newView.autoScales)
        XCTAssertEqual(newView.scaleFactor, oldView.scaleFactor, accuracy: 0.001)
        try assertSamePlace(new.readingPlace, before)
    }

    /// At the end of the document in Two Pages the last spread stays where it was, and level.
    func testEndOfTwoPagesIsKept() throws {
        let (old, oldView) = shown(blankDocument(pageCount: 6))
        old.pageLayout = .twoPages
        letLayoutFinish()
        old.goToLastPage()
        scroll(oldView, by: CGPoint(x: 0, y: 10_000))
        let before = old.readingPlace

        let (new, newView) = shown(blankDocument(pageCount: 6))
        new.go(to: before)
        letLayoutFinish()
        try assertSamePlace(new.readingPlace, before)
        // Both pages of the last spread are as high up as each other, and as before.
        let frames = [4, 5].map { frame(ofPageAt: $0, in: newView) }
        XCTAssertEqual(frames[0].minY, frames[1].minY, accuracy: 0.5)
        XCTAssertEqual(frames[1].minY, frame(ofPageAt: 5, in: oldView).minY, accuracy: 1)
    }

    /// The Find field, its results and the current match come along, without going to the match.
    func testSearchIsKept() {
        func document() -> PDFDocument {
            Fixtures.document(pages: (1...6).map { number in { Fixtures.drawText("mango \(number)", in: $0) } })
        }
        let (old, _) = shown(document())
        old.isFindFieldOpen = true
        old.findText = "mango"
        old.find()
        old.findNext()
        old.goToPage(index: 4)
        let before = old.readingPlace

        let (new, _) = shown(document())
        new.openFindField(as: before.find)
        new.go(to: before)
        letLayoutFinish()
        XCTAssertTrue(new.isFindFieldOpen)
        XCTAssertEqual(new.findText, "mango")
        XCTAssertEqual(new.findMatches.count, 6)
        XCTAssertEqual(new.currentMatchIndex, 1)
        XCTAssertEqual(new.currentPageIndex, 4)

        // The other version may hold none of it any more.
        let (without, _) = shown(blankDocument(pageCount: 6))
        without.go(to: before)
        XCTAssertNil(without.currentMatchIndex)
        XCTAssertEqual(without.searchedText, "mango")
    }

    /// Keep This Version: the unreadable file is saved with the pages the window still shows.
    func testVersionKeptOverUnreadableFileIsSaved() throws {
        let previous = PDFFileDocument()
        previous.takeContents(Fixtures.document(pages: [{ Fixtures.drawText("Mine", in: $0) }]),
                              passwordProtection: PasswordProtectionSetting())
        let unreadable = PDFFileDocument(unreadableContents: Data("not a pdf".utf8))
        XCTAssertTrue(unreadable.isUnreadable)
        // Until the person has chosen, nothing is written over what another app may have saved.
        XCTAssertThrowsError(try unreadable.snapshot(contentType: .pdf))

        unreadable.takeContents(from: previous)
        XCTAssertFalse(unreadable.isUnreadable)
        let data = try unreadable.snapshot(contentType: .pdf)
        let saved = try XCTUnwrap(PDFDocument(data: data))
        XCTAssertEqual(saved.page(at: 0)?.string?.trimmingCharacters(in: .whitespacesAndNewlines), "Mine")
    }

    // MARK: - Helpers

    private var windows: [NSWindow] = []

    /// A document in a page view as the window has it, in a window that is never on screen.
    private func shown(_ document: PDFDocument) -> (ViewerModel, PDFView) {
        let (model, _) = Fixtures.model(for: document)
        let view = PDFView(frame: CGRect(x: 0, y: 0, width: 400, height: 300))
        view.displayMode = .singlePageContinuous
        view.displaysPageBreaks = true
        view.autoScales = true
        view.document = model.document
        let window = NSWindow(contentRect: view.frame, styleMask: .titled, backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = view
        windows.append(window)
        model.attach(view)
        letLayoutFinish()
        return (model, view)
    }

    private func letLayoutFinish() { RunLoop.main.run(until: .now + 0.2) }

    private func scroll(_ view: PDFView, by distance: CGPoint) {
        guard let pages = view.documentView, let clipView = pages.enclosingScrollView?.contentView else {
            return XCTFail("no scroll view")
        }
        let down = pages.isFlipped ? distance.y : -distance.y
        let moved = clipView.bounds.offsetBy(dx: distance.x, dy: down)
        clipView.scroll(to: clipView.constrainBoundsRect(moved).origin)
        clipView.enclosingScrollView?.reflectScrolledClipView(clipView)
    }

    private func frame(ofPageAt index: Int, in view: PDFView) -> CGRect {
        guard let page = view.document?.page(at: index) else { return .null }
        return view.convert(page.bounds(for: view.displayBox), from: page)
    }

    private func assertSamePlace(_ place: ReadingPlace, _ expected: ReadingPlace, line: UInt = #line) throws {
        XCTAssertEqual(place.pageIndex, expected.pageIndex, line: line)
        let top = try XCTUnwrap(place.top)
        let expectedTop = try XCTUnwrap(expected.top)
        XCTAssertEqual(top.pageIndex, expectedTop.pageIndex, line: line)
        XCTAssertEqual(top.point.x, expectedTop.point.x, accuracy: 1, line: line)
        XCTAssertEqual(top.point.y, expectedTop.point.y, accuracy: 1, line: line)
    }

    private func blankDocument(pageCount: Int) -> PDFDocument {
        Fixtures.document(pages: Array(repeating: { _ in }, count: pageCount))
    }
}
