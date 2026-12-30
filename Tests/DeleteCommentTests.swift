import PDFKit
import XCTest
@testable import KaruwazaPDF

/// Delete Comment takes the comment's pop-up along: the pop-up holds a copy of the text, and one
/// left behind hands the deleted text to whoever gets the file.
@MainActor
final class DeleteCommentTests: XCTestCase {
    /// A note as the Note tool makes it.
    private func note(_ text: String, at origin: CGPoint = CGPoint(x: 40, y: 40)) -> PDFAnnotation {
        let note = PDFAnnotation(bounds: CGRect(origin: origin, size: CGSize(width: 20, height: 20)),
                                 forType: .text, withProperties: nil)
        note.contents = text
        return note
    }

    /// A one-page document with the annotations, saved and opened again `times` times, as by a
    /// person who closes the document and comes back to it.
    private func reopened(_ annotations: [PDFAnnotation], times: Int = 1) throws -> PDFDocument {
        let document = Fixtures.document(pages: [{ _ in }])
        let page = try XCTUnwrap(document.page(at: 0))
        annotations.forEach(page.addAnnotation)
        return try (0..<times).reduce(document) { document, _ in try self.reopened(document) }
    }

    private func reopened(_ document: PDFDocument) throws -> PDFDocument {
        try XCTUnwrap(PDFDocument(data: XCTUnwrap(document.dataRepresentation())))
    }

    /// Whether the saved file holds the text anywhere, on a page or not. PDFKit writes
    /// annotations as plain objects, so an ASCII text is readable in the bytes; the tests check
    /// that it is found there before the comment is deleted.
    private func savedFile(of document: PDFDocument, contains text: String) throws -> Bool {
        try XCTUnwrap(document.dataRepresentation()).range(of: Data(text.utf8)) != nil
    }

    /// The annotations of the first page as "kind: text", in page order.
    private func listing(_ document: PDFDocument) throws -> [String] {
        try XCTUnwrap(document.page(at: 0)).annotations.map { "\($0.type ?? ""): \($0.contents ?? "")" }
    }

    private func annotation(_ text: String, in document: PDFDocument) throws -> PDFAnnotation {
        try XCTUnwrap(document.page(at: 0)?.annotations.first { $0.type != "Popup" && $0.contents == text })
    }

    /// Save, open, delete, save, open: neither the pop-up nor the text is left, however often the
    /// file was saved before.
    func testDeletedNoteLeavesNothingInTheFile() throws {
        for times in 1...3 {
            let document = try reopened([note("secret")], times: times)
            XCTAssertEqual(try listing(document), ["Text: secret", "Popup: secret"])
            XCTAssertTrue(try savedFile(of: document, contains: "secret"))
            let (model, undoManager) = Fixtures.model(for: document)
            let secret = try annotation("secret", in: document)

            Fixtures.asOneStep(undoManager) { model.deleteComment(secret) }
            XCTAssertEqual(try listing(reopened(document)), [], "saved \(times) times before")
            XCTAssertFalse(try savedFile(of: document, contains: "secret"), "saved \(times) times before")
        }
    }

    /// One Undo brings back the note and its pop-up, without a second pop-up made by PDFKit; Redo
    /// and deleting again after Undo take both away.
    func testUndoBringsBackTheNoteAndItsPopup() throws {
        let document = try reopened([note("secret")])
        let (model, undoManager) = Fixtures.model(for: document)
        let before = try XCTUnwrap(document.page(at: 0)).annotations
        Fixtures.asOneStep(undoManager) { model.deleteComment(before[0]) }

        undoManager.undo()
        let after = try XCTUnwrap(document.page(at: 0)).annotations
        XCTAssertEqual(after.count, 2)
        XCTAssertTrue(zip(before, after).allSatisfy { $0 === $1 }, "the same note and pop-up")
        XCTAssertFalse(undoManager.canUndo, "it was one step")
        XCTAssertEqual(try listing(reopened(document)), ["Text: secret", "Popup: secret"])

        undoManager.redo()
        XCTAssertFalse(try savedFile(of: document, contains: "secret"), "redone")
        undoManager.undo()
        Fixtures.asOneStep(undoManager) { model.deleteComment(before[0]) }
        XCTAssertFalse(try savedFile(of: document, contains: "secret"), "deleted again after Undo")
    }

    /// A note placed and deleted without closing the document, and the Undo of that.
    func testNoteDeletedInTheSameSession() throws {
        let document = Fixtures.document(pages: [{ _ in }])
        let page = try XCTUnwrap(document.page(at: 0))
        let (model, undoManager) = Fixtures.model(for: document)
        let added = note("")
        Fixtures.asOneStep(undoManager) {
            model.apply(.add([PlacedAnnotation(annotation: added, page: page)]), actionName: "Note")
        }
        Fixtures.asOneStep(undoManager) { model.setContents("secret", of: added) }
        // An autosave in between must not matter.
        XCTAssertTrue(try savedFile(of: document, contains: "secret"))

        Fixtures.asOneStep(undoManager) { model.deleteComment(added) }
        XCTAssertEqual(page.annotations.count, 0)
        XCTAssertFalse(try savedFile(of: document, contains: "secret"))
        undoManager.undo()
        XCTAssertEqual(page.annotations.map(\.type), ["Text", "Popup"])
        XCTAssertEqual(try listing(reopened(document)), ["Text: secret", "Popup: secret"])
    }

    /// Of two notes with the same text in the same place, only the deleted one's pop-up goes.
    func testPopupsOfOtherCommentsStay() throws {
        for deleted in [0, 2] {
            let document = try reopened([note("same"), note("same"), note("other", at: CGPoint(x: 120, y: 90))])
            let page = try XCTUnwrap(document.page(at: 0))
            let before = page.annotations
            let (model, undoManager) = Fixtures.model(for: document)

            Fixtures.asOneStep(undoManager) { model.deleteComment(before[deleted]) }
            let expected = before.enumerated().filter { $0.offset != deleted && $0.offset != deleted + 1 }.map(\.element)
            XCTAssertEqual(page.annotations.count, 4)
            XCTAssertTrue(zip(page.annotations, expected).allSatisfy { $0 === $1 }, "only note \(deleted) and its pop-up go")
            XCTAssertEqual(try listing(reopened(document)), ["Text: same", "Popup: same", "Text: other", "Popup: other"])
        }
    }

    /// Edit Comment changes the pop-up's copy of the text too, so the old text leaves the file;
    /// one Undo brings both back. The pop-up of the other note, with the same text, stays as it is.
    func testEditedNoteLeavesNoOldTextInTheFile() throws {
        for times in 1...3 {
            let document = try reopened([note("secret"), note("other"), note("other")], times: times)
            let (model, undoManager) = Fixtures.model(for: document)
            let secret = try annotation("secret", in: document)
            Fixtures.asOneStep(undoManager) { model.setContents("other", of: secret) }
            XCTAssertFalse(try savedFile(of: document, contains: "secret"), "saved \(times) times before")
            Fixtures.asOneStep(undoManager) { model.setContents("public", of: secret) }
            let expected = ["Text: public", "Popup: public", "Text: other", "Popup: other", "Text: other", "Popup: other"]
            XCTAssertEqual(try listing(reopened(document)), expected)

            undoManager.undo()
            undoManager.undo()
            XCTAssertFalse(undoManager.canUndo, "each edit was one step")
            XCTAssertEqual(try listing(document).prefix(2), ["Text: secret", "Popup: secret"])
        }
    }

    /// Saving between opening and editing (an autosave, too) makes PDFKit keep a copy of the
    /// pop-up off the page. The text from before each edit, and before Undo, is not left there.
    func testEditAfterSavingLeavesNoOldTextInTheFile() throws {
        // A note with text, one that was saved empty, and one whose file has no pop-up for it.
        for (start, hasPopup) in [("first", true), ("", true), ("first", false)] {
            let document = try reopened([note(start)], times: 2)
            let page = try XCTUnwrap(document.page(at: 0))
            let edited = try XCTUnwrap(page.annotations.first)
            if !hasPopup { page.removeAnnotation(page.annotations[1]) }
            let (model, undoManager) = Fixtures.model(for: document)
            XCTAssertNotNil(document.dataRepresentation(), "saved before the edit")
            var old = start
            for text in ["second", "third"] {
                Fixtures.asOneStep(undoManager) { model.setContents(text, of: edited) }
                if !old.isEmpty { XCTAssertFalse(try savedFile(of: document, contains: old), "\(old) after \(text)") }
                XCTAssertTrue(try savedFile(of: document, contains: text))
                old = text
            }
            undoManager.undo()
            XCTAssertFalse(try savedFile(of: document, contains: "third"), "undone")
            XCTAssertEqual(page.annotations.count, hasPopup ? 2 : 1, "no pop-up comes or goes")

            Fixtures.asOneStep(undoManager) { model.deleteComment(edited) }
            XCTAssertEqual(page.annotations.count, 0)
            XCTAssertFalse(try savedFile(of: document, contains: "second"), "deleted after the edits")
            undoManager.undo()
            XCTAssertEqual(page.annotations.first?.contents, "second")
        }
    }

    /// A note edited in the session that placed it: its pop-up has no text of its own and needs none.
    func testNoteEditedInTheSameSession() throws {
        let document = Fixtures.document(pages: [{ _ in }])
        let added = note("secret")
        try XCTUnwrap(document.page(at: 0)).addAnnotation(added)
        let (model, undoManager) = Fixtures.model(for: document)
        XCTAssertTrue(try savedFile(of: document, contains: "secret"))
        Fixtures.asOneStep(undoManager) { model.setContents("public", of: added) }
        XCTAssertFalse(try savedFile(of: document, contains: "secret"))
        XCTAssertEqual(try listing(reopened(document)), ["Text: public", "Popup: public"])
    }

    /// Files edited by an earlier version keep the text from before the edit in the pop-up. It goes
    /// with its own note even when another note now has that text.
    func testEditedNoteTakesItsOldTextAlong() throws {
        let document = try reopened([note("secret"), note("second")])
        let first = try annotation("secret", in: document), second = try annotation("second", in: document)
        // Only the notes change, as Edit Comment did before it knew about the pop-ups.
        first.contents = "second"
        second.contents = "third"
        let saved = try reopened(document)
        let (savedModel, savedUndoManager) = Fixtures.model(for: saved)

        let edited = try annotation("second", in: saved)
        Fixtures.asOneStep(savedUndoManager) { savedModel.deleteComment(edited) }
        XCTAssertFalse(try savedFile(of: saved, contains: "secret"))
        XCTAssertEqual(try listing(saved), ["Text: third", "Popup: second"], "the other note keeps its pop-up")
    }

    /// A highlight the app made has no pop-up; deleting it leaves the pop-up of the note after it.
    func testDeletingAHighlightLeavesTheNextNotesPopup() throws {
        let highlight = PDFAnnotation(bounds: CGRect(x: 20, y: 100, width: 60, height: 20), forType: .highlight, withProperties: nil)
        highlight.contents = "same"
        let document = try reopened([highlight, note("same")])
        let (model, undoManager) = Fixtures.model(for: document)
        let first = try XCTUnwrap(document.page(at: 0)?.annotations.first { $0.type == "Highlight" })
        Fixtures.asOneStep(undoManager) { model.deleteComment(first) }
        XCTAssertEqual(try listing(document), ["Text: same", "Popup: same"])
    }

    /// Another app's highlight with a pop-up, saved by PDFKit: opened again, the highlight no
    /// longer knows its pop-up (`popup` is nil), which still must go with it. pdf.js's
    /// annotation-highlight.pdf takes this form once saved; here PDFKit builds it.
    func testAnotherAppsHighlightLosesItsPopupToo() throws {
        let highlight = PDFAnnotation(bounds: CGRect(x: 20, y: 100, width: 60, height: 20), forType: .highlight, withProperties: nil)
        highlight.contents = "secret"
        let popup = PDFAnnotation(bounds: CGRect(x: 100, y: 100, width: 80, height: 40), forType: .popup, withProperties: nil)
        popup.contents = "secret"
        highlight.popup = popup
        for times in 1...2 {
            let document = try reopened([highlight, popup], times: times)
            XCTAssertEqual(try listing(document), ["Highlight: secret", "Popup: secret"])
            let (model, undoManager) = Fixtures.model(for: document)
            let secret = try annotation("secret", in: document)
            XCTAssertNil(secret.popup, "the link is lost in the saved file")
            Fixtures.asOneStep(undoManager) { model.deleteComment(secret) }
            XCTAssertEqual(try listing(reopened(document)), [])
            XCTAssertFalse(try savedFile(of: document, contains: "secret"))
            undoManager.undo()
            XCTAssertEqual(try listing(document), ["Highlight: secret", "Popup: secret"])
        }
    }

    /// Files that keep all comments first and then their pop-ups, in the same order.
    func testPopupsGatheredAfterTheComments() throws {
        // Build the order by moving the pop-ups to the end, as an app that writes them last does.
        let document = try reopened([note("same"), note("same"), note("other", at: CGPoint(x: 120, y: 90))])
        let page = try XCTUnwrap(document.page(at: 0))
        let notes = page.annotations.filter { $0.type == "Text" }, popups = page.annotations.filter { $0.type == "Popup" }
        popups.forEach(page.removeAnnotation)
        popups.forEach(page.addAnnotation)
        XCTAssertEqual(page.annotations.map(\.type), ["Text", "Text", "Text", "Popup", "Popup", "Popup"])
        for (note, popup) in zip(notes, popups) {
            XCTAssertTrue(ViewerModel.popup(of: note, on: page) === popup)
        }
    }

    /// A file may keep a pop-up before its note; then the text tells whose it is.
    func testPopupKeptBeforeItsNote() throws {
        let document = try reopened([note("first"), note("second")])
        let page = try XCTUnwrap(document.page(at: 0))
        let all = page.annotations
        all.forEach(page.removeAnnotation)
        [all[1], all[3]].forEach(page.addAnnotation)
        XCTAssertEqual(page.annotations.map(\.type), ["Popup", "Popup"])
        // Leave out the pop-up PDFKit makes as each note is added.
        for note in [all[2], all[0]] {
            page.addAnnotation(note)
            if let made = note.popup { page.removeAnnotation(made) }
        }
        XCTAssertEqual(page.annotations.map(\.type), ["Popup", "Popup", "Text", "Text"])
        XCTAssertTrue(ViewerModel.popup(of: all[0], on: page) === all[1])
        XCTAssertTrue(ViewerModel.popup(of: all[2], on: page) === all[3])
    }
}
