import CoreText
import PDFKit
import XCTest
@testable import KaruwazaPDF

/// Regression tests for what a hostile or a protected PDF must not get past: links that leave the
/// document, digital signatures, encryption, and what Black Out leaves behind. The PDFs are made
/// here, some by hand, so that what an attacker would write (a Launch action, a signature, text
/// hidden under a blacked-out area) is in the file for real.
@MainActor
final class SecurityTests: XCTestCase {

    // MARK: Actions that leave the document

    /// A one-page PDF with one link per action, bottom to top, as PDFKit reads it from a file.
    /// The file is written in a folder with the files that Launch and GoToR name, as an
    /// attacker's file would be beside a downloaded PDF. Outside the sandbox PDFKit then gives
    /// both a file URL; in this sandboxed app it gives none (their `url` is nil, which Swift
    /// traps on for GoToR, so it is never read).
    private func linkDocument(_ actions: [String]) throws -> PDFDocument {
        let links = actions.enumerated().map { index, action in
            "<< /Type /Annot /Subtype /Link /Rect [10 \(10 + index * 25) 200 \(30 + index * 25)] /A \(action) >>"
        }
        let annotationReferences = links.indices.map { "\($0 + 4) 0 R" }.joined(separator: " ")
        let height = 20 + actions.count * 25
        let data = Fixtures.handWrittenPDF(objects: [
            "<< /Type /Catalog /Pages 2 0 R >>",
            "<< /Type /Pages /Kids [3 0 R] /Count 1 >>",
            "<< /Type /Page /Parent 2 0 R /MediaBox [0 0 300 \(height)] /Annots [\(annotationReferences)] >>",
        ] + links)
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: folder) }
        try Data("probe".utf8).write(to: folder.appendingPathComponent("probe.txt"))
        try PDFFileDocument.emptyPDFData.write(to: folder.appendingPathComponent("other.pdf"))
        let file = folder.appendingPathComponent("links.pdf")
        try data.write(to: file)
        return try XCTUnwrap(PDFDocument(url: file))
    }

    /// Each action as PDFKit reads it from `linkDocument`, bottom to top.
    private func actionsAsRead(_ actions: [String]) throws -> [PDFAction?] {
        let page = try XCTUnwrap(linkDocument(actions).page(at: 0))
        let read = page.annotations.sorted { $0.bounds.minY < $1.bounds.minY }.map(\.action)
        XCTAssertEqual(read.count, actions.count)
        return read
    }

    /// The actions that can reach outside the document, in the order `actionsAsRead` gives them.
    private let actionsLeavingTheDocument = [
        "<< /S /URI /URI (smb://127.0.0.1/share) >>",
        "<< /S /Launch /F (probe.txt) >>",
        "<< /S /GoToR /F (other.pdf) /D [0 /Fit] >>",
        "<< /S /GoToE /F (other.pdf) /D [0 /Fit] >>",
        "<< /S /JavaScript /JS (app.alert\\(1\\)) >>",
        "<< /S /ResetForm >>",
        "<< /S /URI /URI (file:///System/Applications/Calculator.app) >>",
        "<< /S /URI /URI (javascript:alert\\(1\\)) >>",
        "<< /S /URI /URI (x-apple.systempreferences:) >>",
    ]

    /// What PDFKit makes of the actions that can reach outside the document, read from a file.
    /// `LinkPolicy` has to catch each of these by the class PDFKit gives it, not by the action's
    /// name in the file: a Launch action arrives as a web-address action, and GoToE and
    /// JavaScript as bare PDFActions.
    func testActionsThatLeaveTheDocumentAsPDFKitReadsThem() throws {
        let read = try actionsAsRead(actionsLeavingTheDocument)
        let smb = try XCTUnwrap(read[0] as? PDFActionURL)
        XCTAssertEqual(smb.url?.scheme, "smb")
        let launch = try XCTUnwrap(read[1] as? PDFActionURL, "Launch comes in as a URL action")
        XCTAssertEqual(launch.type, "Launch")
        XCTAssertTrue(read[2] is PDFActionRemoteGoTo)
        XCTAssertEqual(read[3]?.type, "GoToE")
        XCTAssertEqual(read[4]?.type, "JavaScript")
        XCTAssertTrue(read[5] is PDFActionResetForm)
    }

    /// Of the links that leave the document only web pages and email addresses are opened;
    /// links inside the document and Reset Form go on as before.
    func testLinkPolicyOpensOnlyWebAndEmailAddresses() throws {
        let read = try actionsAsRead(actionsLeavingTheDocument + [
            "<< /S /URI /URI (https://example.com/) >>",
            "<< /S /URI /URI (HTTP://example.com/) >>",
            "<< /S /URI /URI (mailto:someone@example.com) >>",
            "<< /S /GoTo /D [3 0 R /Fit] >>",
            "<< /S /Named /N /NextPage >>",
        ])
        let decisions = read.map { $0.map(LinkPolicy.decision(for:)) }
        // Everything that leaves the document but Reset Form is refused, with a reason.
        for index in [0, 1, 2, 3, 4, 6, 7, 8] {
            guard case .refuse(let reason)? = decisions[index] else {
                return XCTFail("link \(index) (\(actionsLeavingTheDocument[index])) is refused")
            }
            XCTAssertFalse(reason.isEmpty)
        }
        for index in [5, 9, 10, 11, 12, 13] {
            XCTAssertEqual(decisions[index], .follow, "link \(index) is followed")
        }
    }

    /// The page view refuses such a link itself, and the window tells why. Only refused
    /// links are performed here: a followed web address would open the browser.
    func testPageViewRefusesALinkAndTellsWhy() throws {
        let read = try actionsAsRead(actionsLeavingTheDocument)
        let (model, _) = Fixtures.model(for: PDFDocument())
        let view = LinkCheckingPDFView()
        view.model = model
        for index in [0, 1, 2, 3, 4, 6, 7, 8] {
            model.linkNotice = nil
            view.perform(try XCTUnwrap(read[index]))
            XCTAssertNotNil(model.linkNotice, "link \(index) is refused with a notice")
        }
        XCTAssertTrue(model.linkNotice?.contains("x-apple.systempreferences:") == true,
                      "the notice names the address")
    }

    // MARK: Digital signatures

    /// A one-page PDF with a signature field whose signature covers the whole file but its own
    /// /Contents, as a signing app writes it. The signature bytes are zeros: nothing here
    /// checks them, only where they are.
    static func signedPDF() -> Data {
        // The ByteRange is written with fixed-width numbers so that patching it keeps every offset.
        let placeholderRange = "/ByteRange [0000000000 0000000000 0000000000 0000000000]"
        let contents = String(repeating: "0", count: 512)
        var file = Fixtures.handWrittenPDF(objects: [
            "<< /Type /Catalog /Pages 2 0 R /AcroForm << /Fields [4 0 R] /SigFlags 3 >> >>",
            "<< /Type /Pages /Kids [3 0 R] /Count 1 >>",
            "<< /Type /Page /Parent 2 0 R /MediaBox [0 0 300 200] /Annots [4 0 R] >>",
            "<< /Type /Annot /Subtype /Widget /FT /Sig /T (Signature1) /Rect [20 20 180 60] /P 3 0 R /F 132 /V 5 0 R >>",
            "<< /Type /Sig /Filter /Adobe.PPKLite /SubFilter /adbe.pkcs7.detached /Name (Test Signer) "
                + "\(placeholderRange) /Contents <\(contents)> >>",
        ])
        // The signed ranges: everything before the < of /Contents and after its >.
        let text = String(decoding: file, as: UTF8.self)
        let hexStart = text.utf8.distance(from: text.startIndex, to: text.range(of: "/Contents <")!.upperBound) - 1
        let hexEnd = hexStart + contents.count + 2
        func padded(_ number: Int) -> String {
            String(repeating: "0", count: 10 - String(number).count) + String(number)
        }
        let range = "/ByteRange [\(padded(0)) \(padded(hexStart)) \(padded(hexEnd)) \(padded(file.count - hexEnd))]"
        let at = text.utf8.distance(from: text.startIndex, to: text.range(of: placeholderRange)!.lowerBound)
        file.replaceSubrange(at..<(at + range.utf8.count), with: Data(range.utf8))
        return file
    }

    /// The four numbers of the first /ByteRange in a file, or nil when there is none.
    private func byteRange(in data: Data) -> [Int]? {
        let text = String(decoding: data, as: UTF8.self)
        guard let start = text.range(of: "/ByteRange")?.upperBound,
              let open = text[start...].firstIndex(of: "["),
              let close = text[open...].firstIndex(of: "]") else { return nil }
        return text[text.index(after: open)..<close].split(separator: " ").compactMap { Int($0) }
    }

    /// The app does not check signatures, so it must not present one as signed or valid.
    /// The signature field is a form field, not a comment, and no window text says "signed".
    func testSignatureFieldIsNotPresentedAsASignature() throws {
        let data = Self.signedPDF()
        XCTAssertEqual(byteRange(in: data)?.last.map { byteRange(in: data)![2] + $0 }, data.count,
                       "the fixture's signature covers the file to its end")
        let document = try XCTUnwrap(PDFDocument(data: data))
        let (model, _) = Fixtures.model(for: document)
        XCTAssertTrue(model.comments.isEmpty, "the signature field is not listed as a comment or a Signature")
        let widget = try XCTUnwrap(document.page(at: 0)?.annotations.first)
        XCTAssertNil(FillInPicture.Kind(of: widget), "the app's own drawn signature is not this")
    }

    /// PDFKit writes the whole file again on Save, so a signed file comes out with its
    /// signed bytes moved: the old /ByteRange (if kept) no longer ends at the end of the file.
    /// This is why saving a signed PDF breaks its signature; if PDFKit ever learns incremental
    /// saving, this test fails and the notice can be looked at again.
    func testSavingRewritesTheBytesASignatureCovers() throws {
        let data = Self.signedPDF()
        let document = try XCTUnwrap(PDFDocument(data: data))
        let saved = try XCTUnwrap(document.dataRepresentation())
        XCTAssertFalse(saved.starts(with: data), "the original bytes are not kept as a prefix")
        if let range = byteRange(in: saved), range.count == 4 {
            XCTAssertNotEqual(range[2] + range[3], saved.count, "the kept ByteRange no longer covers the file")
        }
    }

    /// Black Out says beforehand that the original keeps what was under the areas.
    /// Once the file is one written here, the version before is what keeps it.
    func testBlackOutSaysWhereTheOriginalStays() throws {
        let file = try PDFFileDocument(contents: InformationFixture.withTable, filename: nil)
        let (model, undoManager) = Fixtures.model(for: file.pdf)
        let original = String(localized: "The document can then only be saved under another name. The original file stays as it is, with what was under the areas.")
        XCTAssertFalse(model.blackOutConsequences.contains(original), "there is no file yet")
        model.fileURL = URL(fileURLWithPath: "/tmp/a.pdf")
        XCTAssertTrue(model.blackOutConsequences.contains(original))
        model.startBlackOut()
        model.blackOutAreas = [BlackOutArea(page: try XCTUnwrap(file.pdf.page(at: 0)), rect: CGRect(x: 10, y: 10, width: 50, height: 50))]
        Fixtures.asOneStep(undoManager) { model.blackOut() }
        XCTAssertTrue(file.isOnlyWrittenAnew)
        file.pdf.fileAsRead?.mayBeWrittenAnew = true
        XCTAssertFalse(model.blackOutConsequences.contains(original))
    }

    /// A signed PDF tells the person, as the window opens, that editing or saving it
    /// here makes the signature invalid.
    func testSignedPDFShowsTheDigitalSignatureNotice() throws {
        let (model, _) = Fixtures.model(for: try XCTUnwrap(PDFDocument(data: Self.signedPDF())))
        model.showDigitalSignatureNoticeIfNeeded()
        XCTAssertNotNil(model.digitalSignatureNotice)
    }

    /// A signature field nobody has signed yet, a form without signatures, and a plain page say
    /// nothing; a signature found through a parent field (/FT on the parent, the value on it,
    /// widgets as kids) is found, and a field list that points back at itself does not loop.
    func testOnlySignedSignatureFieldsCount() throws {
        func document(_ objects: [String]) throws -> PDFDocument {
            try XCTUnwrap(PDFDocument(data: Fixtures.handWrittenPDF(objects: objects)))
        }
        let pages = ["<< /Type /Pages /Kids [3 0 R] /Count 1 >>",
                     "<< /Type /Page /Parent 2 0 R /MediaBox [0 0 300 200] /Annots [4 0 R] >>"]
        let signatureValue = "<< /Type /Sig /Filter /Adobe.PPKLite /ByteRange [0 0 0 0] /Contents <00> >>"
        let catalog = "<< /Type /Catalog /Pages 2 0 R /AcroForm << /Fields [4 0 R] /SigFlags 3 >> >>"
        let emptySignatureField = try document([catalog] + pages + [
            "<< /Type /Annot /Subtype /Widget /FT /Sig /T (Signature1) /Rect [20 20 180 60] /P 3 0 R >>"])
        let textField = try document([catalog] + pages + [
            "<< /Type /Annot /Subtype /Widget /FT /Tx /T (Name) /Rect [20 20 180 60] /P 3 0 R /V (x) >>"])
        let signedParent = try document([
            "<< /Type /Catalog /Pages 2 0 R /AcroForm << /Fields [5 0 R] /SigFlags 3 >> >>"] + pages + [
            "<< /Type /Annot /Subtype /Widget /Parent 5 0 R /Rect [20 20 180 60] /P 3 0 R >>",
            "<< /FT /Sig /T (Signature1) /Kids [4 0 R] /V 6 0 R >>", signatureValue])
        let loopingFields = try document([
            "<< /Type /Catalog /Pages 2 0 R /AcroForm << /Fields [5 0 R] >> >>"] + pages + [
            "<< /Type /Annot /Subtype /Widget /Parent 5 0 R /Rect [20 20 180 60] /P 3 0 R >>",
            "<< /T (Group) /Kids [5 0 R 5 0 R 4 0 R] >>"])
        XCTAssertFalse(DigitalSignature.isSigned(emptySignatureField), "an empty signature field")
        XCTAssertFalse(DigitalSignature.isSigned(textField), "a filled-in text field")
        XCTAssertFalse(DigitalSignature.isSigned(Fixtures.document(pages: [{ _ in }])), "a page with no form")
        XCTAssertTrue(DigitalSignature.isSigned(signedParent), "a signature written on the parent field")
        XCTAssertFalse(DigitalSignature.isSigned(loopingFields), "a field that lists itself as its kids")
        let (model, _) = Fixtures.model(for: emptySignatureField)
        model.showDigitalSignatureNoticeIfNeeded()
        XCTAssertNil(model.digitalSignatureNotice)
    }

    // MARK: Encryption and passwords

    /// The /CFM entries of a saved file's encryption dictionary (AESV2 is AES-128, AESV3 AES-256).
    private func cipherNames(in data: Data) -> [String] {
        let text = String(decoding: data, as: UTF8.self)
        return text.components(separatedBy: "/CFM /").dropFirst().map { String($0.prefix { $0.isLetter || $0.isNumber }) }
    }

    /// Password Protection writes AES (never RC4), and neither password is in the
    /// file as text.
    func testSavedProtectionIsAESAndHoldsNoPassword() throws {
        let openPassword = "open-\(UUID().uuidString)", permissionsPassword = "perm-\(UUID().uuidString)"
        let document = Fixtures.document(pages: [{ Fixtures.drawText("Protected", in: $0) }])
        for settings in [PasswordSettings(openPassword: openPassword),
                         PasswordSettings(openPassword: openPassword, permissionsPassword: permissionsPassword,
                                          allowsCopying: false)] {
            let data = try XCTUnwrap(PasswordProtection.protected(settings).savedData(of: document))
            let ciphers = cipherNames(in: data)
            XCTAssertFalse(ciphers.isEmpty, "the file says how it is encrypted")
            XCTAssertTrue(ciphers.allSatisfy { $0 == "AESV2" || $0 == "AESV3" }, "AES only, found \(ciphers)")
            XCTAssertNil(data.range(of: Data(openPassword.utf8)))
            XCTAssertNil(data.range(of: Data(permissionsPassword.utf8)))
        }
    }

    /// An AES-256 file saved as it was opened stays AES-encrypted. Quartz writes AES-128
    /// (AESV2), not AES-256, so the cipher gets weaker but is not dropped.
    func testAES256FileIsSavedWithAES() throws {
        let openPassword = UUID().uuidString
        let data = AES256Fixture.data(openPassword: openPassword, permissionsPassword: UUID().uuidString,
                                      permissions: 1 << 2 | 1 << 4)
        let document = try XCTUnwrap(PDFDocument(data: data))
        let setting = PasswordProtectionSetting()
        setting.isAES256 = PDFDocument.usesAES256(data)
        let model = ViewerModel(document: document, passwordProtection: setting)
        XCTAssertTrue(model.unlock(password: openPassword))
        let saved = try XCTUnwrap(setting.savedData(of: document))
        XCTAssertEqual(Set(cipherNames(in: saved)), ["AESV2"])
        XCTAssertNil(saved.range(of: Data(openPassword.utf8)))
    }

    // MARK: Black Out

    /// Every stream of a PDF, inflated where it is Flate-compressed, joined with the raw bytes:
    /// what `strings` would find after decompressing the file.
    private func everythingReadable(in data: Data) -> Data {
        var readable = data
        var searchFrom = data.startIndex
        // Each "stream" keyword starts compressed bytes that run to "endstream".
        while let start = data.range(of: Data("stream".utf8), in: searchFrom..<data.endIndex),
              let end = data.range(of: Data("endstream".utf8), in: start.upperBound..<data.endIndex) {
            searchFrom = end.upperBound
            // "endstream" also contains "stream"; skip that one.
            guard start.lowerBound == data.startIndex || data[start.lowerBound - 1] != UInt8(ascii: "d") else { continue }
            var body = data[start.upperBound..<end.lowerBound]
            while let first = body.first, first == 0x0D || first == 0x0A { body = body.dropFirst() }
            // zlib framing: two header bytes before the raw deflate data that Foundation inflates.
            if body.count > 2, let inflated = try? (Data(body.dropFirst(2)) as NSData).decompressed(using: .zlib) {
                readable += inflated as Data
            }
        }
        return readable
    }

    /// After Black Out and Save, nothing of what was on the page is left: its text
    /// and the invisible text Recognize Text writes cannot be found by reading the file (page
    /// text is stored as glyph numbers, so it is checked by reading, not in the bytes), and a
    /// note's words or a link's address on that page are not in the bytes, compressed or not.
    func testNothingOfTheBlackedOutPageIsLeftInTheSavedBytes() throws {
        let font = CTFontCreateWithName("Helvetica" as CFString, 24, nil)
        func draw(_ text: String, at point: CGPoint, invisible: Bool, in context: CGContext) {
            context.setTextDrawingMode(invisible ? .invisible : .fill)
            context.textPosition = point
            CTLineDraw(CTLineCreateWithAttributedString(
                NSAttributedString(string: text, attributes: [.init(kCTFontAttributeName as String): font])), context)
        }
        let document = Fixtures.document(pages: [{ context in
            draw("Secretword", at: CGPoint(x: 20, y: 150), invisible: false, in: context)
            // As Recognize Text leaves a scanned page: text drawn invisibly over the picture.
            draw("Hiddenword", at: CGPoint(x: 20, y: 90), invisible: true, in: context)
        }])
        let page = try XCTUnwrap(document.page(at: 0))
        // Make sure the words are really in the file before the black-out, or the test proves nothing.
        XCTAssertTrue(page.string?.contains("Secretword") ?? false)
        XCTAssertTrue(page.string?.contains("Hiddenword") ?? false)
        let note = PDFAnnotation(bounds: CGRect(x: 20, y: 150, width: 20, height: 20), forType: .text, withProperties: nil)
        note.contents = "Notewords"
        page.addAnnotation(note)
        let link = PDFAnnotation(bounds: CGRect(x: 20, y: 140, width: 150, height: 30), forType: .link, withProperties: nil)
        link.url = URL(string: "https://linkword.example/")
        page.addAnnotation(link)
        let before = everythingReadable(in: try XCTUnwrap(document.dataRepresentation()))
        XCTAssertNotNil(before.range(of: Data("Notewords".utf8)), "the search sees what is in the file")

        let (model, undoManager) = Fixtures.model(for: document)
        model.startBlackOut()
        model.blackOutAreas = [BlackOutArea(page: page, rect: CGRect(x: 10, y: 80, width: 250, height: 100))]
        Fixtures.asOneStep(undoManager) { model.blackOut() }

        let saved = try XCTUnwrap(document.dataRepresentation())
        let readable = everythingReadable(in: saved)
        for word in ["Secretword", "Hiddenword", "Notewords", "linkword"] {
            XCTAssertNil(readable.range(of: Data(word.utf8)), "\(word) is left in the saved file")
        }
        let reread = try XCTUnwrap(PDFDocument(data: saved))
        XCTAssertTrue(reread.findString("Secretword", withOptions: []).isEmpty)
        XCTAssertTrue(reread.findString("Hiddenword", withOptions: []).isEmpty)
    }

    /// Black Out redraws only the marked pages. The bookmark names and Document Info are
    /// saved as they were, which is why its alert tells the person to change them too.
    func testBlackOutLeavesBookmarkNamesAndDocumentInfo() throws {
        let document = Fixtures.document(pages: [{ _ in }])
        let page = try XCTUnwrap(document.page(at: 0))
        let outline = PDFOutline()
        let bookmark = PDFOutline()
        bookmark.label = "Bookmarkword"
        bookmark.destination = PDFDestination(page: page, at: .zero)
        outline.insertChild(bookmark, at: 0)
        document.outlineRoot = outline
        document.documentAttributes = [PDFDocumentAttribute.subjectAttribute: "Subjectword"]

        let (model, undoManager) = Fixtures.model(for: document)
        model.startBlackOut()
        model.blackOutAreas = [BlackOutArea(page: page, rect: CGRect(x: 10, y: 10, width: 100, height: 100))]
        Fixtures.asOneStep(undoManager) { model.blackOut() }

        let readable = everythingReadable(in: try XCTUnwrap(document.dataRepresentation()))
        for word in ["Bookmarkword", "Subjectword"] {
            XCTAssertNotNil(readable.range(of: Data(word.utf8)), "\(word) is kept, as the alert says")
        }
    }

    /// A form field on the blacked-out page goes with its widget, value and all, although
    /// the document's form (AcroForm) itself is still written.
    func testFormFieldValueOnTheBlackedOutPageIsNotSaved() throws {
        let document = Fixtures.formDocument(text: "Fieldsecret", isChecked: true)
        let page = try XCTUnwrap(document.page(at: 0))
        XCTAssertNotNil(try XCTUnwrap(document.dataRepresentation()).range(of: Data("Fieldsecret".utf8)))
        let (model, undoManager) = Fixtures.model(for: document)
        model.startBlackOut()
        model.blackOutAreas = [BlackOutArea(page: page, rect: CGRect(x: 10, y: 110, width: 220, height: 40))]
        Fixtures.asOneStep(undoManager) { model.blackOut() }

        let saved = everythingReadable(in: try XCTUnwrap(document.dataRepresentation()))
        XCTAssertNil(saved.range(of: Data("Fieldsecret".utf8)))
    }
}
