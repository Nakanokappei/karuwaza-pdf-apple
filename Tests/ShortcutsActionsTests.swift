import AppIntents
import PDFKit
import XCTest
@testable import KaruwazaPDF

/// The Shortcuts actions take a file's bytes and return the result's bytes; each result is
/// read back here as another app would read the file.
@MainActor
final class ShortcutsActionsTests: XCTestCase {
    /// Three pages, each with its number as real text, as bytes of a file.
    private func threePagesData() throws -> Data {
        let document = Fixtures.document(pages: (1...3).map { number in { Fixtures.drawText("Page \(number)", in: $0) } })
        return try XCTUnwrap(document.dataRepresentation())
    }

    /// The text of each page of a file, to tell pages apart after they were moved around.
    private func pageTexts(_ data: Data) throws -> [String] {
        let document = try XCTUnwrap(PDFDocument(data: data))
        return (0..<document.pageCount).map { document.page(at: $0)?.string ?? "" }
    }

    /// The same bytes protected as Password Protection would save them.
    private func protectedData(_ data: Data, with settings: PasswordSettings) throws -> Data {
        let document = try XCTUnwrap(PDFDocument(data: data))
        return try XCTUnwrap(PasswordProtection.protected(settings).savedData(of: document))
    }

    /// Rotate Pages turns every page a quarter turn, the way the menu command of the same name does.
    func testRotatePagesTurnsEveryPage() throws {
        let right = try XCTUnwrap(PDFDocument(data: ShortcutsActions.rotate(threePagesData(), fileName: "a.pdf", direction: .right)))
        XCTAssertEqual((0..<right.pageCount).map { right.page(at: $0)!.rotation }, [90, 90, 90])
        let left = try XCTUnwrap(PDFDocument(data: ShortcutsActions.rotate(threePagesData(), fileName: "a.pdf", direction: .left)))
        XCTAssertEqual((0..<left.pageCount).map { left.page(at: $0)!.rotation }, [270, 270, 270])
    }

    /// Insert Pages puts the pages of the other PDFs after the last page, in the order given.
    func testInsertPagesCombinesThePDFsInOrder() throws {
        let second = try XCTUnwrap(Fixtures.document(pages: [{ Fixtures.drawText("Second", in: $0) }]).dataRepresentation())
        let third = try XCTUnwrap(Fixtures.document(pages: [{ Fixtures.drawText("Third A", in: $0) },
                                                           { Fixtures.drawText("Third B", in: $0) }]).dataRepresentation())
        let combined = try ShortcutsActions.insertPages(from: [(second, "second.pdf"), (third, "third.pdf")],
                                                        into: threePagesData(), fileName: "first.pdf")
        XCTAssertEqual(try pageTexts(combined), ["Page 1", "Page 2", "Page 3", "Second", "Third A", "Third B"])
    }

    /// A file that is not a PDF, or that needs its password, stops Insert Pages and is named,
    /// instead of its pages going missing without the shortcut noticing.
    func testInsertPagesRefusesFilesItCannotRead() throws {
        let locked = try protectedData(threePagesData(), with: PasswordSettings(openPassword: "open"))
        XCTAssertThrowsError(try ShortcutsActions.insertPages(from: [(Data("text".utf8), "notes.txt"), (locked, "locked.pdf")],
                                                              into: threePagesData(), fileName: "first.pdf")) { error in
            XCTAssertEqual((error as? UnreadablePDFsError)?.fileNames, ["notes.txt", "locked.pdf"])
        }
    }

    /// A PDF locked with an open password, or not a PDF at all, is refused with its name.
    func testActionsRefuseALockedPDF() throws {
        let locked = try protectedData(threePagesData(), with: PasswordSettings(openPassword: "open"))
        XCTAssertThrowsError(try ShortcutsActions.rotate(locked, fileName: "locked.pdf", direction: .right)) { error in
            XCTAssertTrue(error.localizedDescription.contains("locked.pdf"), error.localizedDescription)
            guard case .locked? = error as? ShortcutsActions.Failure else { return XCTFail("\(error)") }
        }
        XCTAssertThrowsError(try ShortcutsActions.exportText(Data("text".utf8), fileName: "notes.txt")) { error in
            guard case .notAPDF? = error as? ShortcutsActions.Failure else { return XCTFail("\(error)") }
        }
    }

    /// A PDF whose permissions forbid changing pages is refused with the window's reason, by
    /// every action that changes pages; Recognize Text refuses before it starts reading.
    func testPageChangesAreRefusedWhenThePermissionsForbidThem() async throws {
        let restricted = try protectedData(threePagesData(), with: PasswordSettings(permissionsPassword: "owner", allowsEditing: false))
        let reason = PageEditError.pagesCannotBeChanged.localizedDescription
        XCTAssertThrowsError(try ShortcutsActions.rotate(restricted, fileName: "a.pdf", direction: .right)) {
            XCTAssertEqual($0.localizedDescription, reason)
        }
        XCTAssertThrowsError(try ShortcutsActions.insertPages(from: [(try threePagesData(), "b.pdf")],
                                                              into: restricted, fileName: "a.pdf")) {
            XCTAssertEqual($0.localizedDescription, reason)
        }
        // The pages have text, so nothing would be read: the refusal comes from the check alone.
        var recognizeError: Error?
        do { _ = try await ShortcutsActions.recognizeText(in: restricted, fileName: "a.pdf") } catch { recognizeError = error }
        XCTAssertEqual(recognizeError?.localizedDescription, reason)
        // Export Text changes nothing, so it works within the permissions.
        let text = try ShortcutsActions.exportText(restricted, fileName: "a.pdf")
        XCTAssertTrue(String(decoding: text, as: UTF8.self).contains("Page 2"))
    }

    /// A PDF with a permissions password that allows changing pages comes back changed, still
    /// encrypted and with the same restriction (here, no printing), as Save leaves it.
    func testAnEncryptedPDFKeepsItsProtection() throws {
        let protected = try protectedData(threePagesData(), with: PasswordSettings(permissionsPassword: "owner", allowsPrinting: false))
        let rotated = try XCTUnwrap(PDFDocument(data: ShortcutsActions.rotate(protected, fileName: "a.pdf", direction: .right)))
        XCTAssertEqual(rotated.page(at: 0)?.rotation, 90, "the change is in the file")
        XCTAssertTrue(rotated.isEncrypted, "still encrypted")
        XCTAssertFalse(rotated.allowsPrinting, "the restriction stays")
        XCTAssertTrue(rotated.unlock(withPassword: "owner"), "the same permissions password")
    }

    /// A copy of tebiki_001.pdf (AES-256, a permissions password) loses its encryption when
    /// PDFKit writes it, so the actions refuse to hand on an unprotected copy. Its permissions
    /// forbid changing pages, so the write is called directly; the bytes in the assets stay as they are.
    func testAnEncryptedPDFWhoseProtectionPDFKitDropsIsRefused() throws {
        let copy = try copyOfAssetsFile("bench/tebiki_001.pdf")
        let document = try XCTUnwrap(PDFDocument(url: copy))
        XCTAssertTrue(document.isEncrypted)
        XCTAssertFalse(document.isLocked, "only a permissions password")
        XCTAssertThrowsError(try ShortcutsActions.savedData(of: document)) { error in
            guard case .protectionNotKept? = error as? ShortcutsActions.Failure else { return XCTFail("\(error)") }
        }
    }

    /// Recognize Text gives the scanned pages a text layer that Export Text then finds; a page
    /// with text of its own is left alone. Vision is stood in for by a made-up line.
    func testRecognizedTextIsWrittenIntoTheFile() throws {
        let document = Fixtures.document(pages: [{ Fixtures.drawText("Typed", in: $0) }, { Fixtures.drawPicture(in: $0) }])
        let scan = try XCTUnwrap(document.page(at: 1))
        let line = RecognizedLine(text: "KARUWAZA", normalizedBox: CGRect(x: 0.1, y: 0.4, width: 0.8, height: 0.1))
        let data = try ShortcutsActions.addRecognizedText([(scan, [line])], to: document)

        let text = String(decoding: try ShortcutsActions.exportText(data, fileName: "scan.pdf"), as: UTF8.self)
        XCTAssertEqual(text.components(separatedBy: DocumentText.pageSeparator), ["Typed", "KARUWAZA"])
    }

    /// With nothing read, Recognize Text returns the file as it was rather than failing, so a
    /// shortcut can run it on any PDF before Export Text.
    func testRecognizeTextWithNothingReadKeepsTheFile() throws {
        let document = Fixtures.document(pages: [{ Fixtures.drawPicture(in: $0) }])
        let data = try ShortcutsActions.addRecognizedText([], to: document)
        let readBack = try XCTUnwrap(PDFDocument(data: data))
        XCTAssertEqual(readBack.pageCount, 1)
        XCTAssertTrue(TextRecognition.needsRecognition(try XCTUnwrap(readBack.page(at: 0))))
    }

    /// Export Text writes every page's text, pages parted as the window parts them; a PDF with
    /// no text at all is refused with the window's notice.
    func testExportTextWritesEveryPage() throws {
        let text = String(decoding: try ShortcutsActions.exportText(threePagesData(), fileName: "a.pdf"), as: UTF8.self)
        XCTAssertEqual(text.components(separatedBy: DocumentText.pageSeparator), ["Page 1", "Page 2", "Page 3"])

        let scan = try XCTUnwrap(Fixtures.document(pages: [{ Fixtures.drawPicture(in: $0) }]).dataRepresentation())
        XCTAssertThrowsError(try ShortcutsActions.exportText(scan, fileName: "scan.pdf")) {
            XCTAssertEqual($0.localizedDescription, DocumentText.noTextMessage)
        }
    }

    /// The reason an action stopped, as the Shortcuts app would read it: the error must be a
    /// ShownError, as a LocalizedError's own text does not reach the Shortcuts app.
    private func shownReason(of perform: () async throws -> Void) async -> String? {
        do {
            try await perform()
            XCTFail("The action did not stop")
            return nil
        } catch let error as ShortcutsActions.ShownError {
            return String(localized: error.localizedStringResource)
        } catch {
            XCTFail("The action stopped with \(error), whose reason the Shortcuts app does not show")
            return nil
        }
    }

    /// Every action, run as the Shortcuts app runs it, stops with its reason in a form the
    /// Shortcuts app shows: the same text the window gives for the same refusal.
    func testEveryActionShowsWhyItStopped() async throws {
        let locked = try protectedData(threePagesData(), with: PasswordSettings(openPassword: "open"))
        let restricted = try protectedData(threePagesData(), with: PasswordSettings(permissionsPassword: "owner", allowsEditing: false))
        let lockedReason = ShortcutsActions.Failure.locked(fileName: "locked.pdf").localizedDescription
        let pagesReason = PageEditError.pagesCannotBeChanged.localizedDescription

        let rotate = RotatePagesIntent()
        rotate.file = IntentFile(data: restricted, filename: "restricted.pdf", type: .pdf)
        rotate.direction = .right
        let rotateReason = await shownReason { _ = try await rotate.perform() }
        XCTAssertEqual(rotateReason, pagesReason)

        let insert = InsertPagesIntent()
        insert.file = IntentFile(data: try threePagesData(), filename: "a.pdf", type: .pdf)
        insert.filesToInsert = [IntentFile(data: locked, filename: "locked.pdf", type: .pdf)]
        let insertReason = await shownReason { _ = try await insert.perform() }
        XCTAssertEqual(insertReason, UnreadablePDFsError(fileNames: ["locked.pdf"]).localizedDescription)

        let recognize = RecognizeTextIntent()
        recognize.file = IntentFile(data: locked, filename: "locked.pdf", type: .pdf)
        let recognizeReason = await shownReason { _ = try await recognize.perform() }
        XCTAssertEqual(recognizeReason, lockedReason)

        let scan = try XCTUnwrap(Fixtures.document(pages: [{ Fixtures.drawPicture(in: $0) }]).dataRepresentation())
        let export = ExportTextIntent()
        export.file = IntentFile(data: scan, filename: "scan.pdf", type: .pdf)
        let exportReason = await shownReason { _ = try await export.perform() }
        XCTAssertEqual(exportReason, DocumentText.noTextMessage)
    }

    /// Files made by the actions are named after the file they came from.
    func testResultFilesAreNamedAfterTheInput() {
        XCTAssertEqual(ShortcutsActions.fileName("Report.pdf", withExtensionOf: .pdf), "Report.pdf")
        XCTAssertEqual(ShortcutsActions.fileName("Report.pdf", withExtensionOf: .plainText), "Report.txt")
    }
}
