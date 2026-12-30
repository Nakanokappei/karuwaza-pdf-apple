import CoreText
import PDFKit
import XCTest
@testable import KaruwazaPDF

/// Black Out turns a page into a picture with the marked areas painted black, as one undo step,
/// so the saved file no longer holds the page's text or annotations.
@MainActor
final class BlackOutTests: XCTestCase {
    /// The area over "Secret" on a page that also says "Public" lower down.
    private let secretArea = CGRect(x: 10, y: 140, width: 200, height: 40)

    /// A page with "Secret" near the top and "Public" near the bottom, as real text.
    private func drawSecretAndPublic(in context: CGContext) {
        let font = CTFontCreateWithName("Helvetica" as CFString, 24, nil)
        for (text, y) in [("Secret", 150.0), ("Public", 30.0)] {
            let line = CTLineCreateWithAttributedString(
                NSAttributedString(string: text, attributes: [.init(kCTFontAttributeName as String): font]))
            context.textPosition = CGPoint(x: 20, y: y)
            CTLineDraw(line, context)
        }
    }

    /// Marks the areas on the model and blacks them out as one undo step.
    private func blackOut(_ areas: [(PDFPage, CGRect)], with model: ViewerModel, _ undoManager: UndoManager) {
        model.startBlackOut()
        model.blackOutAreas = areas.map { BlackOutArea(page: $0.0, rect: $0.1) }
        Fixtures.asOneStep(undoManager) { model.blackOut() }
    }

    /// Annotations other than the popups PDFKit adds to notes by itself.
    private func notes(on page: PDFPage) -> Int {
        page.annotations.filter { $0.type != "Popup" }.count
    }

    /// The gray level (0 black, 1 white) of the saved page's drawing at a point of its own space.
    private func gray(of page: CGPDFPage, at point: CGPoint) -> CGFloat {
        var pixel: [UInt8] = [0]
        let context = CGContext(data: &pixel, width: 1, height: 1, bitsPerComponent: 8, bytesPerRow: 1,
                                space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.none.rawValue)!
        context.setFillColor(gray: 1, alpha: 1)
        context.fill(CGRect(x: 0, y: 0, width: 1, height: 1))
        // The page draws in its own space, unturned; move the point onto the one pixel.
        context.translateBy(x: -point.x, y: -point.y)
        context.drawPDFPage(page)
        return CGFloat(pixel[0]) / 255
    }

    /// The file's resources of a page: fonts and drawn objects (images, forms) by kind.
    private func resources(of page: CGPDFPage) -> (fonts: Int, images: Int, forms: Int) {
        guard let dictionary = page.dictionary else { return (0, 0, 0) }
        var resources: CGPDFDictionaryRef?
        guard CGPDFDictionaryGetDictionary(dictionary, "Resources", &resources), let resources else { return (0, 0, 0) }
        var fonts: CGPDFDictionaryRef?, objects: CGPDFDictionaryRef?
        let fontCount = CGPDFDictionaryGetDictionary(resources, "Font", &fonts) ? CGPDFDictionaryGetCount(fonts!) : 0
        var counts = (images: 0, forms: 0)
        if CGPDFDictionaryGetDictionary(resources, "XObject", &objects), let objects {
            CGPDFDictionaryApplyBlock(objects, { _, value, _ in
                var stream: CGPDFStreamRef?
                guard CGPDFObjectGetValue(value, .stream, &stream), let stream,
                      let streamDictionary = CGPDFStreamGetDictionary(stream) else { return true }
                var subtype: UnsafePointer<CChar>?
                if CGPDFDictionaryGetName(streamDictionary, "Subtype", &subtype), let subtype {
                    switch String(cString: subtype) {
                    case "Image": counts.images += 1
                    case "Form": counts.forms += 1
                    default: break
                    }
                }
                return true
            }, nil)
        }
        return (fontCount, counts.images, counts.forms)
    }

    /// The smallest slice: one area on one page, saved and read back. The page's text is gone
    /// from PDFKit's reading and from the file itself (no fonts, only a picture), the area is
    /// black in the saved drawing and the rest of the page is still there.
    func testBlackedOutPageIsAPictureWithoutTextAfterSaving() throws {
        let document = Fixtures.document(pages: [{ self.drawSecretAndPublic(in: $0) }])
        let (model, undoManager) = Fixtures.model(for: document)
        blackOut([(try XCTUnwrap(document.page(at: 0)), secretArea)], with: model, undoManager)

        let data = try XCTUnwrap(document.dataRepresentation())
        let saved = try XCTUnwrap(PDFDocument(data: data))
        XCTAssertEqual(saved.page(at: 0)?.string?.trimmingCharacters(in: .whitespacesAndNewlines) ?? "", "",
                       "no text is left to find, select or copy")
        XCTAssertTrue(saved.findString("Secret", withOptions: []).isEmpty)
        let file = try XCTUnwrap(CGPDFDocument(CGDataProvider(data: data as CFData)!)?.page(at: 1))
        let found = resources(of: file)
        XCTAssertEqual(found.fonts, 0, "no font, so no text, is written for the page")
        XCTAssertEqual(found.images, 1, "the page is one picture")
        XCTAssertEqual(found.forms, 0, "the original drawing is not kept inside a form")
        XCTAssertLessThan(gray(of: file, at: CGPoint(x: secretArea.midX, y: secretArea.midY)), 0.1, "the area is black")
        XCTAssertGreaterThan(gray(of: file, at: CGPoint(x: 280, y: 100)), 0.9, "paper elsewhere stays white")
        // "Public" is still visible as pixels: somewhere along its line is dark.
        let publicLine = stride(from: 20.0, to: 100, by: 1).map { gray(of: file, at: CGPoint(x: $0, y: 38)) }
        XCTAssertLessThan(publicLine.min() ?? 1, 0.5, "the rest of the page is still drawn")
        XCTAssertEqual(undoManager.undoActionName, String(localized: "Black Out"))
        XCTAssertFalse(model.isMarkingBlackOut, "marking ends with the black-out")
    }

    /// Annotations on a blacked-out page are dropped; another page keeps its own page object,
    /// text and note; a bookmark to the blacked-out page leads to its picture, and one Undo
    /// puts the original page back with its note.
    func testOnlyMarkedPagesChangeAndUndoPutsThemBack() throws {
        let document = Fixtures.document(pages: [{ self.drawSecretAndPublic(in: $0) }, { Fixtures.drawText("Other", in: $0) }])
        let first = try XCTUnwrap(document.page(at: 0)), second = try XCTUnwrap(document.page(at: 1))
        for page in [first, second] {
            page.addAnnotation(PDFAnnotation(bounds: CGRect(x: 20, y: 150, width: 20, height: 20), forType: .text, withProperties: nil))
        }
        let root = PDFOutline(), bookmark = PDFOutline()
        bookmark.destination = PDFDestination(page: first, at: CGPoint(x: 0, y: 200))
        root.insertChild(bookmark, at: 0)
        document.outlineRoot = root
        let (model, undoManager) = Fixtures.model(for: document)

        blackOut([(first, secretArea), (first, CGRect(x: 250, y: 10, width: 30, height: 30))], with: model, undoManager)

        let blackedOut = try XCTUnwrap(document.page(at: 0))
        XCTAssertFalse(blackedOut === first)
        XCTAssertTrue(blackedOut.annotations.isEmpty, "the note over the area is not carried over")
        XCTAssertTrue(document.page(at: 1) === second, "a page without areas is left as it is")
        XCTAssertEqual(notes(on: second), 1)
        XCTAssertTrue(second.string?.contains("Other") ?? false)
        XCTAssertTrue(document.outlineRoot?.child(at: 0)?.destination?.page === blackedOut, "the bookmark follows")

        undoManager.undo()
        XCTAssertTrue(document.page(at: 0) === first, "one Undo puts the page back")
        XCTAssertEqual(notes(on: first), 1)
        XCTAssertTrue(first.string?.contains("Secret") ?? false)
        XCTAssertTrue(document.outlineRoot?.child(at: 0)?.destination?.page === first)
    }

    /// The area is painted where it was marked in the page's own space, also on a page shown
    /// turned a quarter, which stays turned.
    func testAreaLandsWhereMarkedOnATurnedPage() throws {
        let document = Fixtures.document(pages: [{ self.drawSecretAndPublic(in: $0) }])
        let page = try XCTUnwrap(document.page(at: 0))
        page.rotation = 90
        let (model, undoManager) = Fixtures.model(for: document)
        let corner = CGRect(x: 240, y: 10, width: 40, height: 40)
        blackOut([(page, corner)], with: model, undoManager)

        let data = try XCTUnwrap(document.dataRepresentation())
        let saved = try XCTUnwrap(CGPDFDocument(CGDataProvider(data: data as CFData)!)?.page(at: 1))
        XCTAssertEqual(saved.rotationAngle, 90, "the page stays turned")
        XCTAssertLessThan(gray(of: saved, at: CGPoint(x: corner.midX, y: corner.midY)), 0.1)
        XCTAssertGreaterThan(gray(of: saved, at: CGPoint(x: 20, y: corner.midY)), 0.9, "the opposite corner is not painted")
    }

    /// Redrawing keeps annotations unless asked not to, as Recognize Text and Page Numbers rely on.
    func testRedrawKeepsAnnotationsByDefault() throws {
        let document = Fixtures.document(pages: [{ _ in }])
        let page = try XCTUnwrap(document.page(at: 0))
        page.addAnnotation(PDFAnnotation(bounds: CGRect(x: 10, y: 10, width: 20, height: 20), forType: .text, withProperties: nil))
        let sources = PageRedraw.sources(for: [page], in: document)
        let kept = try XCTUnwrap(PageRedraw.redraw(sources) { source, context in context.drawPDFPage(source.drawing) })
        XCTAssertEqual(notes(on: try XCTUnwrap(kept.pages.first)), 1)
        let dropped = try XCTUnwrap(PageRedraw.redraw(sources, keepingAnnotations: false) { _, _ in })
        XCTAssertEqual(dropped.pages.first?.annotations.count, 0)
    }

    /// A document whose permissions forbid changing pages is refused when marking would start,
    /// with the reason, and nothing changes.
    func testPermissionsThatForbidPageChangesAreRefusedUpFront() throws {
        let plain = Fixtures.document(pages: [{ self.drawSecretAndPublic(in: $0) }])
        let options: [PDFDocumentWriteOption: Any] = [
            .ownerPasswordOption: UUID().uuidString,
            .accessPermissionsOption: PDFAccessPermissions.allowsHighQualityPrinting.rawValue,
        ]
        let restricted = try XCTUnwrap(plain.dataRepresentation(options: options))
        let document = try XCTUnwrap(PDFDocument(data: restricted))
        XCTAssertFalse(document.allowsDocumentAssembly)
        let (model, _) = Fixtures.model(for: document)
        model.startBlackOut()
        XCTAssertFalse(model.isMarkingBlackOut)
        XCTAssertEqual(model.editFailure, String(localized: "This document's permissions do not allow its pages to be changed. To change them, enter the permissions password in Password Protection."))
    }

    /// A document opened with its open password is saved still encrypted, with the page
    /// blacked out in the saved file.
    func testOpenPasswordStaysAndTheBlackOutIsSaved() throws {
        let plain = Fixtures.document(pages: [{ self.drawSecretAndPublic(in: $0) }])
        let openPassword = UUID().uuidString
        let options: [PDFDocumentWriteOption: Any] = [
            .userPasswordOption: openPassword, .ownerPasswordOption: UUID().uuidString,
        ]
        let encrypted = try XCTUnwrap(plain.dataRepresentation(options: options))
        let document = try XCTUnwrap(PDFDocument(data: encrypted))
        XCTAssertTrue(document.unlock(withPassword: openPassword))
        let (model, undoManager) = Fixtures.model(for: document)
        blackOut([(try XCTUnwrap(document.page(at: 0)), secretArea)], with: model, undoManager)

        let saved = try XCTUnwrap(PasswordProtection.unchanged.savedData(of: document))
        let reopened = try XCTUnwrap(PDFDocument(data: saved))
        XCTAssertTrue(reopened.isLocked, "the open password is still needed")
        XCTAssertTrue(reopened.unlock(withPassword: openPassword))
        XCTAssertTrue(reopened.findString("Secret", withOptions: []).isEmpty, "the black-out is in the saved file")
    }

    /// A file with a permissions password that allows changing pages but not copying is saved
    /// with its encryption and restriction, and with the page blacked out.
    func testPermissionsPasswordStaysAndTheBlackOutIsSaved() throws {
        let plain = Fixtures.document(pages: [{ self.drawSecretAndPublic(in: $0) }])
        // Made as Password Protection makes it: editing allowed, copying not.
        let settings = PasswordSettings(permissionsPassword: UUID().uuidString,
                                        allowsPrinting: true, allowsCopying: false, allowsEditing: true)
        let document = try XCTUnwrap(PDFDocument(data: try XCTUnwrap(plain.dataRepresentation(options: settings.writeOptions))))
        XCTAssertTrue(document.allowsDocumentAssembly)
        XCTAssertFalse(document.allowsCopying)
        let (model, undoManager) = Fixtures.model(for: document)
        blackOut([(try XCTUnwrap(document.page(at: 0)), secretArea)], with: model, undoManager)

        let saved = try XCTUnwrap(PasswordProtection.unchanged.savedData(of: document))
        let reopened = try XCTUnwrap(PDFDocument(data: saved))
        XCTAssertTrue(reopened.isEncrypted, "the encryption stays")
        XCTAssertFalse(reopened.allowsCopying, "the restriction stays")
        XCTAssertEqual(reopened.page(at: 0)?.string?.trimmingCharacters(in: .whitespacesAndNewlines) ?? "", "",
                       "the black-out is in the saved file")
    }
}
