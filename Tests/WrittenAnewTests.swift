import PDFKit
import XCTest
@testable import KaruwazaPDF

/// The whole file written anew by this app: nothing of what was removed is left in it, and everything else is.
@MainActor
final class WrittenAnewTests: XCTestCase {
    private typealias Fixture = RemovedContentFixture

    private func saved(_ file: PDFFileDocument, line: UInt = #line) throws -> Data {
        XCTAssertTrue(file.isOnlyWrittenAnew, line: line)
        let data = try file.savedData(keepingFile: false)
        XCTAssertTrue(file.wasWrittenAnew, line: line)
        XCTAssertFalse(file.isWrittenByPDFKit, line: line)
        return data
    }

    /// Keeps a file with the results of the test, to be looked at with other readers.
    private func keep(_ data: Data, _ name: String) {
        let attachment = XCTAttachment(data: data, uniformTypeIdentifier: "com.adobe.pdf")
        attachment.name = name
        attachment.lifetime = .keepAlways
        add(attachment)
    }

    private func catalog(_ data: Data, password: String = "") throws -> (PDFObjects, [String: PDFObject]) {
        let objects = try XCTUnwrap(PDFObjects(XCTUnwrap(PDFStructure(data, password: password))))
        return (objects, try XCTUnwrap(objects.catalog))
    }

    private func blackOut(_ model: ViewerModel, _ undoManager: UndoManager, page: Int) throws {
        let page = try XCTUnwrap(model.document.page(at: page))
        model.startBlackOut()
        model.blackOutAreas?.append(BlackOutArea(page: page, rect: CGRect(x: 0, y: 0, width: 300, height: 200)))
        Fixtures.asOneStep(undoManager) { model.blackOut() }
    }

    func testTheFixtureHasItsMarks() {
        XCTAssertEqual(Fixture.marks(in: Fixture.contents).count, 37)
    }

    // MARK: Deleted pages

    /// Only what no one could tell to belong to the page is left: the name of its bookmark, the layer, and what the
    /// document has as a whole.
    private static let staying: Set<String> = ["KZ-bookmark", "KZ-layername", "KZ-attachname", "KZ-attachment", "KZ-jsname", "KZ-jscode", "KZ-xmptitle",
                                               "KZ-author", "KZ-infocustom", "KZ-catalogunknown", "KZ-pageunknown", "KZ-otherjs", "KZ-trailer"]

    func testADeletedPageIsNowhereInTheFile() throws {
        let (model, undoManager, file) = try Fixtures.open(Fixture.contents)
        model.documentMode = .editing
        Fixtures.asOneStep(undoManager) { model.apply(.remove(pageIndices: [0]), actionName: "Delete") }
        let data = try saved(file)
        keep(data, "Deleted page.pdf")
        XCTAssertEqual(Fixture.marks(in: data).subtracting(Self.staying), [])
        XCTAssertEqual(Self.staying.subtracting(Fixture.marks(in: data)), [])

        // The other page is as it was, with its picture, the Forms it draws and its tags.
        for mark in ["PublicImage", "PublicForm", "PublicNote", "PublicUnknown", "PublicField", "PublicID", "PublicAlt"] {
            XCTAssertFalse(Fixture.marks(in: data, mark).isEmpty, mark)
        }
        let document = try XCTUnwrap(PDFDocument(data: data)), page = try XCTUnwrap(document.page(at: 0))
        XCTAssertEqual(document.pageCount, 1)
        XCTAssertTrue(page.string?.contains("Public") ?? false)
        XCTAssertEqual(page.label, "i")
        XCTAssertEqual(page.annotations.first { $0.type == "Widget" }?.widgetStringValue, "Held")
        XCTAssertEqual(document.outlineRoot?.child(at: 1)?.destination?.page, page)
        XCTAssertNil(document.outlineRoot?.child(at: 0)?.destination?.page)
        let (objects, catalog) = try catalog(data)
        let tags = try XCTUnwrap(objects.resolve(catalog["StructTreeRoot"])?.dictionary)
        XCTAssertEqual(objects.pairs(ofTree: try XCTUnwrap(tags["ParentTree"]), "Nums")?.map(\.key), [.number("1")])
        XCTAssertEqual(objects.pairs(ofTree: try XCTUnwrap(tags["IDTree"]), "Names")?.map(\.key), [.string(Data("(PublicID)".utf8))])
        XCTAssertNotNil(catalog["MarkInfo"])

        // Taken back, the file is the one that was read.
        undoManager.undo()
        XCTAssertFalse(file.isOnlyWrittenAnew)
        let undone = try file.savedData(keepingFile: false)
        XCTAssertEqual(undone, Fixture.contents)
    }

    func testTheOtherPageCanBeDeletedAndOnlyNewPagesLeft() throws {
        let (model, undoManager, file) = try Fixtures.open(Fixture.contents)
        model.documentMode = .editing
        let blank = try XCTUnwrap(PDFDocument(contents: Fixtures.handWrittenPDF(objects: [
            "<< /Type /Catalog /Pages 2 0 R >>", "<< /Type /Pages /Kids [3 0 R] /Count 1 >>", "<< /Type /Page /Parent 2 0 R /MediaBox [0 0 90 80] >>",
        ])))
        Fixtures.asOneStep(undoManager) { model.apply(.insert(pages: blank.pageCopies, at: [1]), actionName: "Insert") }
        Fixtures.asOneStep(undoManager) { model.apply(.remove(pageIndices: [0, 2]), actionName: "Delete") }
        let data = try saved(file)
        XCTAssertEqual(PDFDocument(data: data)?.pageCount, 1)
        XCTAssertEqual(PDFDocument(data: data)?.page(at: 0)?.bounds(for: .mediaBox).width, 90)
        for mark in ["Public", "Held", "KZ-pagetext", "KZ-fieldvalue", "KZ-structalt", "KZ-note"] { XCTAssertEqual(Fixture.marks(in: data, mark), [], mark) }
        XCTAssertNil(try catalog(data).1["StructTreeRoot"])
    }

    // MARK: Black Out

    func testABlackedOutPageIsNowhereInTheFile() throws {
        let (model, undoManager, file) = try Fixtures.open(Fixture.contents)
        model.documentMode = .editing
        try blackOut(model, undoManager, page: 0)
        let data = try saved(file)
        keep(data, "Blacked out.pdf")
        // Told of before: the names of bookmarks, Document Info and the label of the page, which is still there.
        XCTAssertEqual(Fixture.marks(in: data), ["KZ-bookmark", "KZ-layername", "KZ-author", "KZ-pagelabel"])
        for mark in ["PublicImage", "PublicForm", "PublicNote", "PublicField", "PublicAlt"] { XCTAssertFalse(Fixture.marks(in: data, mark).isEmpty, mark) }
        let document = try XCTUnwrap(PDFDocument(data: data)), page = try XCTUnwrap(document.page(at: 0))
        XCTAssertEqual(page.annotations.count, 0)
        XCTAssertEqual(page.string?.trimmingCharacters(in: .whitespacesAndNewlines) ?? "", "")
        XCTAssertLessThan(try Fixtures.color(of: page, at: CGPoint(x: 150, y: 100)).brightnessComponent, 0.05)
        // Bookmarks and links still lead to the page, without the name it had.
        XCTAssertEqual(document.outlineRoot?.child(at: 0)?.destination?.page, page)
        XCTAssertEqual(try catalog(data).1["Lang"], .string(Data("(ja)".utf8)))

        // With a page number and a note made since, still nothing comes back.
        let note = PDFAnnotation(bounds: CGRect(x: 20, y: 20, width: 20, height: 20), forType: .text, withProperties: nil)
        note.contents = "Since"
        let shown = try XCTUnwrap(model.document.page(at: 0))
        Fixtures.asOneStep(undoManager) { model.apply(.add([PlacedAnnotation(annotation: note, page: shown)]), actionName: "Add") }
        let sources = PageRedraw.sources(for: [shown], in: model.document)
        let redrawn = try XCTUnwrap(PageRedraw.redraw(sources) { source, context in source.draw(in: context) })
        Fixtures.asOneStep(undoManager) { model.replacePages(redrawn, for: [shown], actionName: "Redraw") }
        let again = try saved(file)
        XCTAssertEqual(Fixture.marks(in: again), ["KZ-bookmark", "KZ-layername", "KZ-author", "KZ-pagelabel"])
        XCTAssertEqual(PDFDocument(data: again)?.page(at: 0)?.annotations.first?.contents, "Since")

        for _ in 0..<3 { undoManager.undo() }
        let undone = try file.savedData(keepingFile: false)
        XCTAssertEqual(undone, Fixture.contents)
    }

    /// A page that was inserted and then blacked out was never in the file.
    func testAnInsertedPageIsBlackedOut() throws {
        let (model, undoManager, file) = try Fixtures.open(InformationFixture.withTable)
        model.documentMode = .editing
        let other = try XCTUnwrap(PDFDocument(contents: Fixtures.handWrittenPDF(objects: [
            "<< /Type /Catalog /Pages 2 0 R >>", "<< /Type /Pages /Kids [3 0 R] /Count 1 >>",
            "<< /Type /Page /Parent 2 0 R /MediaBox [0 0 300 200] /Contents 4 0 R /Annots [5 0 R] >>", "<< /Length 12 >>\nstream\n(KZ-text) pop\nendstream",
            "<< /Type /Annot /Subtype /Text /Contents (KZ-note) /Rect [20 10 40 30] >>",
        ])))
        Fixtures.asOneStep(undoManager) { model.apply(.insert(pages: other.pageCopies, at: [0]), actionName: "Insert") }
        try blackOut(model, undoManager, page: 0)
        XCTAssertEqual(Fixture.marks(in: try saved(file)), [])
    }

    /// What is removed from a protected file is gone for those who can open it too, and its protection stays.
    func testAProtectedFileIsBlackedOut() throws {
        let password = UUID().uuidString
        let (first, steps, firstFile) = try Fixtures.open(Fixture.contents)
        first.documentMode = .editing
        Fixtures.asOneStep(steps) { first.setPasswordProtection(.protected(PasswordSettings(openPassword: password))) }
        let (model, undoManager, file) = try Fixtures.open(try saved(firstFile))
        XCTAssertTrue(model.unlock(password: password))
        model.documentMode = .editing
        try blackOut(model, undoManager, page: 0)
        XCTAssertNil(file.noticeForNewFile)
        let data = try saved(file)
        XCTAssertTrue(PDFDocument.usesAES256(data))
        XCTAssertEqual(PDFDocument(data: data)?.isLocked, true)
        // The objects as they are once decrypted, in the open.
        let plain = try XCTUnwrap(try catalog(data, password: password).0.fileData(version: "1.7", protection: nil))
        XCTAssertEqual(Fixture.marks(in: plain), ["KZ-bookmark", "KZ-layername", "KZ-author", "KZ-pagelabel"])
        XCTAssertFalse(Fixture.marks(in: plain, "PublicNote").isEmpty)
    }

    /// A page with a blend mode, a page object and a highlight, in a file of the version whose highlights PDFKit draws
    /// itself, looks as before once written here.
    func testPagesLookTheSame() throws {
        let content = "1 0 0 rg 20 100 60 60 re f q /G gs 1 1 0 rg 50 100 60 60 re f Q"
        var contents = Fixtures.handWrittenPDF(objects: [
            "<< /Type /Catalog /Pages 2 0 R >>", "<< /Type /Pages /Kids [3 0 R] /Count 1 >>",
            "<< /Type /Page /Parent 2 0 R /MediaBox [0 0 300 200] /Contents 4 0 R /Resources << /ExtGState << /G << /BM /Multiply >> >> >> >>",
            "<< /Length \(content.utf8.count) >>\nstream\n\(content)\nendstream",
        ])
        contents.replaceSubrange(0..<8, with: Data("%PDF-1.3".utf8))
        let (model, undoManager, file) = try Fixtures.open(contents)
        model.documentMode = .editing
        let page = try XCTUnwrap(file.pdf.page(at: 0))
        let highlight = PDFAnnotation(bounds: CGRect(x: 150, y: 120, width: 100, height: 30), forType: .highlight, withProperties: nil)
        highlight.color = NSColor(srgbRed: 1, green: 0.9, blue: 0, alpha: 0.5)
        model.pageObjectStyle.fill = PageObjectColor(red: 0, green: 0, blue: 1)
        model.pick(.rectangle)
        let (object, bounds) = try XCTUnwrap(model.drawnObject(on: page, from: CGPoint(x: 200, y: 40), to: CGPoint(x: 260, y: 80)))
        let (stamp, holder) = try XCTUnwrap(object.stamp(bounds: bounds, color: .black))
        model.document.keepAlive(holder)
        Fixtures.asOneStep(undoManager) { model.apply(.add([PlacedAnnotation(annotation: stamp, page: page)]), actionName: "Shape") }
        Fixtures.asOneStep(undoManager) { model.apply(.add([PlacedAnnotation(annotation: highlight, page: page)]), actionName: "Highlight") }
        func colors(_ page: PDFPage) throws -> [[CGFloat]] {
            try [(30, 130), (65, 130), (100, 130), (170, 135), (230, 60), (201, 60), (280, 180)].map { x, y in
                let color = try Fixtures.color(of: page, at: CGPoint(x: x, y: y))
                return [color.redComponent, color.greenComponent, color.blueComponent]
            }
        }
        let before = try colors(page)
        for protection in [PasswordProtection.removed, .protected(PasswordSettings(permissionsPassword: UUID().uuidString))] {
            Fixtures.asOneStep(undoManager) { model.setPasswordProtection(protection) }
            let data = try saved(file)
            keep(data, "Looks the same.pdf")
            let after = try colors(try XCTUnwrap(PDFDocument(data: data)?.page(at: 0)))
            for (color, other) in zip(after.joined(), before.joined()) { XCTAssertEqual(color, other, accuracy: 0.02) }
            // The shape is an object again when the file is opened here, though it is packed with others in it.
            let (_, _, opened) = try Fixtures.open(data)
            XCTAssertEqual(opened.pdf.page(at: 0)?.annotations.map(\.isPageObject), [true, false])
        }
    }

    // MARK: Fields and Document Info

    func testAnEmptiedFieldIsNowhereInTheFile() throws {
        let (model, undoManager, file) = try Fixtures.open(Fixture.contents)
        model.documentMode = .viewing
        let field = try XCTUnwrap(file.pdf.page(at: 1)?.annotations.first { $0.type == "Widget" })
        Fixtures.asOneStep(undoManager) { model.clearForm() }
        XCTAssertEqual(field.widgetStringValue ?? "", "")
        let data = try saved(file)
        keep(data, "Emptied field.pdf")
        XCTAssertEqual(Fixture.marks(in: data, "Held"), [])
        XCTAssertEqual(Fixture.marks(in: data, "KZ-field"), ["KZ-fieldname", "KZ-fieldjs"])
        // What the look has besides the letters is still drawn.
        XCTAssertTrue(Fixture.marks(in: data, "re").contains("re"))
        let (objects, catalog) = try catalog(data)
        XCTAssertNotNil(catalog["Names"])
        XCTAssertEqual(objects.objects.values.filter { $0.dictionary?["T"] == .string(Data("(PublicField)".utf8)) && $0.dictionary?["Subtype"]?.name == "Widget" }.count, 1)

        // The field is one object as before, so that filling it in again is added to the file.
        let (_, _, second) = try Fixtures.open(data)
        try XCTUnwrap(second.pdf.page(at: 1)?.annotations.first { $0.type == "Widget" }).widgetStringValue = "Typed"
        XCTAssertFalse(second.isOnlyWrittenAnew)
        let filled = try second.savedData(keepingFile: true)
        XCTAssertTrue(filled.starts(with: data))
    }

    func testEmptiedDocumentInfoIsNowhereInTheFile() throws {
        for contents in [InformationFixture.withTable, InformationFixture.withStreams, Fixture.contents] {
            let (model, undoManager, file) = try Fixtures.open(contents)
            model.documentMode = .editing
            var info = model.documentInfo
            let title = info.title
            info.title = ""
            Fixtures.asOneStep(undoManager) { model.setDocumentInfo(info) }
            let data = try saved(file)
            XCTAssertFalse(title.isEmpty)
            let (objects, catalog) = try catalog(data)
            XCTAssertNil(catalog["Metadata"])
            XCTAssertNil(objects.resolve(objects.trailer["Info"])?.dictionary?["Title"])
            XCTAssertEqual(Fixture.marks(in: data, "KZ-xmp"), [])
            XCTAssertEqual(DocumentInfo(attributes: PDFDocument(data: data)?.documentAttributes ?? [:]).title, "")
        }
    }

    // MARK: Protection

    func testPasswordsAreSetAndRemovedWithEverythingKept() throws {
        for contents in [InformationFixture.withTable, InformationFixture.withStreams] {
            let (model, undoManager, file) = try Fixtures.open(contents)
            model.documentMode = .editing
            let open = "あけて\(UUID().uuidString)", owner = UUID().uuidString
            let settings = PasswordSettings(openPassword: open, permissionsPassword: owner, allowsPrinting: false, allowsCopying: true, allowsEditing: false)
            Fixtures.asOneStep(undoManager) { model.setPasswordProtection(.protected(settings)) }
            let data = try saved(file)
            XCTAssertTrue(PDFDocument.usesAES256(data))
            XCTAssertFalse(PDFDocument.allowsContentChanges(data))
            XCTAssertNil(data.range(of: Data("Helvetica".utf8)))
            let document = try XCTUnwrap(PDFDocument(data: data))
            XCTAssertTrue(document.isLocked)
            XCTAssertFalse(document.unlock(withPassword: "wrong"))
            XCTAssertTrue(document.unlock(withPassword: open))
            XCTAssertFalse(document.allowsPrinting)
            XCTAssertFalse(document.allowsDocumentAssembly)
            XCTAssertFalse(document.allowsCommenting)
            XCTAssertTrue(document.allowsCopying)
            XCTAssertTrue(document.unlock(withPassword: owner))
            XCTAssertEqual(document.permissionsStatus, .owner)

            // Opened with the password and freed of it again, the file has all it had.
            let (second, undo, secondFile) = try Fixtures.open(data)
            second.documentMode = .editing
            XCTAssertTrue(second.unlock(password: open))
            XCTAssertTrue(second.unlockPermissions(password: owner))
            Fixtures.asOneStep(undo) { second.setPasswordProtection(.removed) }
            let free = try saved(secondFile)
            XCTAssertNil(free.range(of: Data("/Encrypt".utf8)))
            XCTAssertFalse(try XCTUnwrap(PDFDocument(data: free)).isEncrypted)
            let missing = try InformationFixture.missing(in: free)
            XCTAssertEqual(missing, [])

            undoManager.undo()
            let undone = try file.savedData(keepingFile: false)
            XCTAssertEqual(undone, contents)
        }
    }

    /// Written anew for another reason, a file keeps its own protection, with passwords that were never typed here.
    func testAnotherPasswordKeepsOpeningTheFile() throws {
        let owner = UUID().uuidString, open = UUID().uuidString
        let aes256 = AES256Fixture.data(openPassword: open, permissionsPassword: owner, permissions: 1 << 2 | 1 << 10)
        let aes128 = try XCTUnwrap(Fixtures.document(pages: [{ _ in }]).dataRepresentation(options: [
            PDFDocumentWriteOption.userPasswordOption: open, PDFDocumentWriteOption.ownerPasswordOption: owner, PDFDocumentWriteOption.accessPermissionsOption: PDFAccessPermissions.allowsLowQualityPrinting.rawValue | PDFAccessPermissions.allowsDocumentAssembly.rawValue]))
        for contents in [aes256, aes128] {
            let (model, undoManager, file) = try Fixtures.open(contents)
            model.documentMode = .editing
            XCTAssertTrue(model.unlock(password: open))
            let other = try XCTUnwrap(PDFDocument(contents: InformationFixture.withTable)), page = try XCTUnwrap(other.pageCopies.last)
            Fixtures.asOneStep(undoManager) { model.apply(.insert(pages: [page], at: [0]), actionName: "Insert") }
            try blackOut(model, undoManager, page: 0)
            XCTAssertNil(model.editFailure)
            let data = try saved(file)
            XCTAssertEqual(PDFDocument.usesAES256(data), PDFDocument.usesAES256(contents))
            for password in [open, owner] {
                let document = try XCTUnwrap(PDFDocument(data: data))
                XCTAssertTrue(document.unlock(withPassword: password))
                XCTAssertEqual(document.pageCount, 2)
                XCTAssertEqual(document.permissionsStatus, password == owner ? .owner : .user)
            }
            XCTAssertFalse(try XCTUnwrap(PDFDocument(data: data)).unlock(withPassword: "wrong"))
        }
    }

    // MARK: Files that cannot be read to the end

    func testABrokenFileIsLeftToPDFKit() throws {
        // An object that is not where the table says: PDFKit mends that.
        var contents = Fixture.contents
        let place = try XCTUnwrap(contents.range(of: Data("57 0 obj".utf8)))
        contents.replaceSubrange(place, with: Data("99 0 obj".utf8))
        let (model, undoManager, file) = try Fixtures.open(contents)
        model.documentMode = .editing
        Fixtures.asOneStep(undoManager) { model.apply(.remove(pageIndices: [0]), actionName: "Delete") }
        let data = try file.savedData(keepingFile: false)
        XCTAssertTrue(file.isWrittenByPDFKit)
        XCTAssertEqual(PDFDocument(data: data)?.pageCount, 1)
        XCTAssertEqual(Fixture.marks(in: data, "KZ-pagetext"), [])
    }

    /// Tags that lead around in a circle cannot be told apart, and all go.
    func testTagsThatDoNotHoldTogetherAllGo() throws {
        let text = String(decoding: Fixture.contents, as: UTF8.self).replacing("/K << /Type /MCR /Pg 4 0 R /MCID 1 >>", with: "/K 41 0 R                             ")
        let (model, undoManager, file) = try Fixtures.open(Data(text.utf8))
        model.documentMode = .editing
        Fixtures.asOneStep(undoManager) { model.apply(.remove(pageIndices: [0]), actionName: "Delete") }
        let data = try saved(file)
        XCTAssertNil(try catalog(data).1["StructTreeRoot"])
        XCTAssertEqual(Fixture.marks(in: data, "KZ-struct"), [])
        XCTAssertEqual(Fixture.marks(in: data, "KZ-parent"), [])
    }
}
