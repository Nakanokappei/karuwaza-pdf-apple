import PDFKit
import XCTest
@testable import KaruwazaPDF

/// Pages that are written to a file of their own (Extract Page, Split File, Organize & Combine Pages, OCR) or by a shortcut,
/// without PDFKit writing them.
@MainActor
final class PagesTakenOutTests: XCTestCase {
    /// PDFKit never packs objects.
    private func assertWrittenHere(_ data: Data, line: UInt = #line) { XCTAssertNotNil(data.range(of: Data("/ObjStm".utf8)), line: line) }

    private func fieldNames(_ document: PDFDocument?) -> [String] {
        guard let document else { return [] }
        return (0..<document.pageCount).compactMap(document.page).flatMap(\.annotations).filter { $0.type == "Widget" }.map { $0.fieldName ?? "" }
    }

    /// A page with a choice of two buttons and a text within a group.
    private static let form: Data = {
        func look(_ content: String) -> String { "<< /Type /XObject /Subtype /Form /BBox [0 0 20 20] /Length \(content.utf8.count) >>\nstream\n\(content)\nendstream" }
        return Fixtures.handWrittenPDF(objects: [
            "<< /Type /Catalog /Pages 2 0 R /AcroForm << /Fields [5 0 R 8 0 R] /DA (/Helv 11 Tf 0 g) /DR << /Font << /Helv 11 0 R >> >> >> >>",
            "<< /Type /Pages /Kids [3 0 R] /Count 1 >>",
            "<< /Type /Page /Parent 2 0 R /MediaBox [0 0 300 200] /Annots [6 0 R 7 0 R 9 0 R] >>",
            look("0 0 20 20 re S"),
            "<< /FT /Btn /Ff 49152 /T (Choice) /V /B /Kids [6 0 R 7 0 R] >>",
            "<< /Type /Annot /Subtype /Widget /Parent 5 0 R /Rect [10 10 30 30] /P 3 0 R /AS /Off /AP << /N << /A 10 0 R /Off 4 0 R >> >> >>",
            "<< /Type /Annot /Subtype /Widget /Parent 5 0 R /Rect [40 10 60 30] /P 3 0 R /AS /B /AP << /N << /B 10 0 R /Off 4 0 R >> >> >>",
            "<< /T (Group) /Kids [9 0 R] >>",
            "<< /Type /Annot /Subtype /Widget /FT /Tx /T (Name) /V (Held) /Parent 8 0 R /Rect [10 50 110 70] /P 3 0 R >>",
            look("0 0 20 20 re f"),
            "<< /Type /Font /Subtype /Type1 /BaseFont /Helvetica >>",
        ])
    }()

    // MARK: Extract Page and Split File

    func testAnExtractedPageTellsNothingOfTheOthers() throws {
        let (model, _, _) = try Fixtures.open(RemovedContentFixture.contents)
        let second = try XCTUnwrap(model.pdfData(ofPagesAt: [1]))
        assertWrittenHere(second)
        // The resources both pages share name the layer, so it is still one of this page.
        XCTAssertEqual(RemovedContentFixture.marks(in: second), ["KZ-layername"])
        for mark in ["PublicImage", "PublicForm", "PublicNote", "PublicField", "PublicAlt"] { XCTAssertFalse(RemovedContentFixture.marks(in: second, mark).isEmpty, mark) }
        let document = try XCTUnwrap(PDFDocument(data: second))
        XCTAssertEqual(document.page(at: 0)?.bounds(for: .mediaBox).size, CGSize(width: 300, height: 200))
        XCTAssertNil(document.outlineRoot?.child(at: 0))
        XCTAssertEqual(document.documentAttributes?[PDFDocumentAttribute.titleAttribute] as? String ?? "", "")

        // The first has what is on it, and nothing of the document.
        let first = try XCTUnwrap(model.pdfData(ofPagesAt: [0])), marks = RemovedContentFixture.marks(in: first)
        XCTAssertTrue(marks.isSuperset(of: ["KZ-pagetext", "KZ-sharedimg", "KZ-sharedform", "KZ-note", "KZ-fieldvalue", "KZ-structalt"]))
        XCTAssertEqual(marks.intersection(["KZ-attachment", "KZ-jscode", "KZ-xmptitle", "KZ-author", "KZ-infocustom", "KZ-catalogunknown", "KZ-bookmark",
                                           "KZ-pagepiece", "KZ-fieldjs", "KZ-thread", "KZ-parentactual", "KZ-trailer"]), [])
        XCTAssertEqual(RemovedContentFixture.marks(in: first, "Public"), [])
    }

    func testEditsAndProtectedFilesAreInTheExtractedPages() throws {
        let password = UUID().uuidString
        let (source, steps, sourceFile) = try Fixtures.open(Self.form)
        source.documentMode = .editing
        Fixtures.asOneStep(steps) { source.setPasswordProtection(.protected(PasswordSettings(openPassword: password))) }
        let (model, undoManager, file) = try Fixtures.open(try sourceFile.savedData(keepingFile: false))
        model.documentMode = .editing
        XCTAssertTrue(model.unlock(password: password))
        Fixtures.asOneStep(undoManager) { model.apply(.rotate(pageIndices: [0], degrees: 90), actionName: "Rotate") }
        try XCTUnwrap(file.pdf.page(at: 0)?.annotations.last).widgetStringValue = "Typed"
        let data = try XCTUnwrap(model.pdfData(ofPagesAt: [0]))
        assertWrittenHere(data)
        let document = try XCTUnwrap(PDFDocument(data: data))
        XCTAssertFalse(document.isEncrypted)
        XCTAssertEqual(document.page(at: 0)?.rotation, 90)
        XCTAssertEqual(document.page(at: 0)?.annotations.last?.widgetStringValue, "Typed")
        XCTAssertEqual(fieldNames(document), ["Choice", "Choice", "Group.Name"])
    }

    func testSplitFileWritesEachPart() throws {
        let (model, _, _) = try Fixtures.open(RemovedContentFixture.contents)
        model.splitFile(with: SplitFileOptions(mode: .everyNPages))
        model.showPendingSplitFiles()
        XCTAssertFalse(model.splitFiles.isEmpty)
        for file in model.splitFiles { assertWrittenHere(file.data) }
    }

    // MARK: Forms on inserted pages

    func testFormsAreCombinedWithTheirGroupsAndValues() throws {
        let (model, undoManager, file) = try Fixtures.open(Self.form)
        model.documentMode = .editing
        for _ in 0..<2 {
            let other = try XCTUnwrap(PDFDocument(contents: Self.form))
            Fixtures.asOneStep(undoManager) { model.apply(.insert(pages: other.pageCopies, at: [1]), actionName: "Insert") }
        }
        let data = try file.savedData(keepingFile: true)
        XCTAssertTrue(data.starts(with: Self.form))
        let document = try XCTUnwrap(PDFDocument(data: data))
        XCTAssertEqual(fieldNames(document), ["Choice", "Choice", "Group.Name", "Choice 2", "Choice 2", "Group 2.Name", "Choice 3", "Choice 3", "Group 3.Name"])
        for index in 0..<3 {
            let fields = try XCTUnwrap(document.page(at: index)?.annotations)
            XCTAssertEqual(fields.map(\.buttonWidgetState), [.offState, .onState, fields[2].buttonWidgetState])
            XCTAssertEqual(fields[2].widgetStringValue, "Held")
        }
        // Each can be filled in by itself, and that is added again.
        let (_, _, second) = try Fixtures.open(data)
        try XCTUnwrap(second.pdf.page(at: 1)?.annotations.last).widgetStringValue = "Typed"
        let filled = try second.savedData(keepingFile: true)
        XCTAssertTrue(filled.starts(with: data))
        let texts = try XCTUnwrap(PDFDocument(data: filled)).pageCopies.map { $0.annotations.last?.widgetStringValue }
        XCTAssertEqual(texts, ["Held", "Typed", "Held"])
    }

    // MARK: Organize & Combine Pages

    func testFilesAreCombinedOutOfTheirOwnBytes() throws {
        let session = OrganizePagesSession()
        session.add(files: [AddedFile(name: "a.pdf", data: RemovedContentFixture.contents), AddedFile(name: "b.pdf", data: Self.form)])
        XCTAssertNil(session.notice)
        session.model.apply(.rotate(pageIndices: [2], degrees: 90), actionName: "Rotate")
        session.model.apply(.remove(pageIndices: [0]), actionName: "Delete")
        let data = try XCTUnwrap(session.newPDF()).data
        assertWrittenHere(data)
        XCTAssertEqual(RemovedContentFixture.marks(in: data).subtracting(["KZ-bookmark"]), [])
        XCTAssertFalse(RemovedContentFixture.marks(in: data, "PublicUnknown").isEmpty)
        let document = try XCTUnwrap(PDFDocument(data: data))
        XCTAssertEqual(document.pageCount, 2)
        XCTAssertEqual(document.page(at: 1)?.rotation, 90)
        XCTAssertEqual(fieldNames(document), ["PublicField", "Choice", "Choice", "Group.Name"])
        XCTAssertEqual(document.outlineRoot?.numberOfChildren, 2)
        XCTAssertEqual(document.outlineRoot?.child(at: 1)?.destination?.page.map(document.index), 1)
    }

    func testAnEditedOpenDocumentIsCombinedAsItIsNow() throws {
        let (model, undoManager, _) = try Fixtures.open(RemovedContentFixture.contents)
        model.documentMode = .editing
        Fixtures.asOneStep(undoManager) { model.apply(.remove(pageIndices: [0]), actionName: "Delete") }
        let session = OrganizePagesSession()
        session.add(OpenDocument(model: model, name: "a"))
        let data = try XCTUnwrap(session.newPDF()).data
        assertWrittenHere(data)
        XCTAssertTrue(PDFDocument(data: data)?.page(at: 0)?.string?.contains("Public") ?? false)
        XCTAssertEqual(RemovedContentFixture.marks(in: data, "KZ-page"), [])
    }

    func testBookmarksToWebPagesAreCombined() throws {
        let document = Fixtures.document(pages: [{ Fixtures.drawText("One", in: $0) }]), root = PDFOutline(), bookmark = PDFOutline()
        bookmark.label = "Web"
        bookmark.action = PDFActionURL(url: try XCTUnwrap(URL(string: "https://example.com/a?b=c")))
        root.insertChild(bookmark, at: 0)
        document.outlineRoot = root
        let session = OrganizePagesSession()
        session.add(files: [AddedFile(name: "a.pdf", data: try XCTUnwrap(document.dataRepresentation()))])
        let data = try XCTUnwrap(session.newPDF()).data
        assertWrittenHere(data)
        let combined = try XCTUnwrap(PDFDocument(data: data))
        let written = combined.outlineRoot?.child(at: 0)?.action as? PDFActionURL
        XCTAssertEqual(written?.url?.absoluteString, "https://example.com/a?b=c")
    }

    // MARK: Shortcuts

    func testShortcutsKeepWhatIsInTheFile() throws {
        let combined = try ShortcutsActions.insertPages(from: [(Self.form, "b.pdf")], into: InformationFixture.withTable, fileName: "a.pdf")
        let missing = try InformationFixture.missing(in: combined)
        XCTAssertEqual(missing, [])
        XCTAssertTrue(fieldNames(PDFDocument(data: combined)).contains("Group.Name"))
        let rotated = try ShortcutsActions.rotate(InformationFixture.withStreams, fileName: "a.pdf", direction: .right)
        let missingRotated = try InformationFixture.missing(in: rotated)
        XCTAssertEqual(missingRotated, [])
        XCTAssertEqual(PDFDocument(data: rotated)?.page(at: 0)?.rotation, 90)

        // A file whose permissions password is not known keeps it.
        let owner = UUID().uuidString
        let protected = AES256Fixture.data(openPassword: "", permissionsPassword: owner, permissions: 1 << 2 | 1 << 10)
        let turned = try ShortcutsActions.rotate(protected, fileName: "c.pdf", direction: .right)
        let document = try XCTUnwrap(PDFDocument(data: turned))
        XCTAssertTrue(PDFDocument.usesAES256(turned))
        XCTAssertTrue(document.unlock(withPassword: owner))
        XCTAssertEqual(document.permissionsStatus, .owner)
    }
}
