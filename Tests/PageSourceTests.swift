import PDFKit
import XCTest
@testable import KaruwazaPDF

/// A page or a stamp made from a PDF of its own keeps reading that PDF. The window's model can go
/// first (Keep My Changes makes a new one for the same pages), so these look at what is left in
/// the document once the model is gone: it must still be shown and saved.
@MainActor
final class PageSourceTests: XCTestCase {
    func testSignatureOutlivesTheModel() throws {
        let document = Fixtures.document(pages: [{ _ in }])
        try changeAndLetGoOfTheModel(of: document) { model in
            model.placePicture(.signature(self.blackImage), on: document.page(at: 0)!, centeredAt: CGPoint(x: 100, y: 100))
        }
        try assertBlack(in: document, page: 0, at: CGPoint(x: 100, y: 100))
    }

    func testPagesFromImagesOutliveTheModel() throws {
        let document = Fixtures.document(pages: [{ _ in }])
        let png = try XCTUnwrap(NSBitmapImageRep(cgImage: blackImage).representation(using: .png, properties: [:]))
        let file = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString + ".png")
        try png.write(to: file)
        try changeAndLetGoOfTheModel(of: document, mode: .organizing) { $0.insertPages(fromImages: [file]) }
        XCTAssertEqual(document.pageCount, 2)
        try assertBlack(in: document, page: 1, at: CGPoint(x: 100, y: 50))
    }

    func testBlankPageOutlivesTheModel() throws {
        let document = Fixtures.document(pages: [{ _ in }])
        try changeAndLetGoOfTheModel(of: document, mode: .organizing) { $0.insertBlankPage() }
        XCTAssertEqual(document.pageCount, 2)
        let saved = try XCTUnwrap(document.dataRepresentation().flatMap(PDFDocument.init(data:)))
        XCTAssertEqual(saved.page(at: 1)?.bounds(for: .mediaBox), Fixtures.pageBox)
    }

    func testRedrawnPagesOutliveTheModel() throws {
        let document = Fixtures.document(pages: [{ _ in }])
        let data = try XCTUnwrap(document.dataRepresentation())
        let drawing = try XCTUnwrap(CGDataProvider(data: data as CFData).flatMap(CGPDFDocument.init)?.page(at: 1))
        try changeAndLetGoOfTheModel(of: document) { model in
            let page = document.page(at: 0)!
            let redrawn = PageRedraw.redraw([PageRedraw.Source(page: page, drawing: drawing)]) { _, context in
                context.fill(CGRect(x: 50, y: 50, width: 100, height: 100))
            }!
            model.replacePages(redrawn, for: [page], actionName: "Redraw")
        }
        try assertBlack(in: document, page: 0, at: CGPoint(x: 100, y: 100))
        _ = document.page(at: 0)?.string
        _ = document.page(at: 0)?.string
    }

    /// Insert Pages takes copies out of a file and lets the file go at once. A signature saved in
    /// that file reads its picture from it too.
    func testSignatureInInsertedPagesOutlivesTheirFile() throws {
        let file = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString + ".pdf")
        try autoreleasepool {
            let signed = Fixtures.document(pages: [{ _ in }])
            let (model, undoManager) = Fixtures.model(for: signed, mode: .viewing)
            Fixtures.asOneStep(undoManager) {
                model.placePicture(.signature(blackImage), on: signed.page(at: 0)!, centeredAt: CGPoint(x: 100, y: 100))
            }
            try XCTUnwrap(signed.dataRepresentation()).write(to: file)
        }
        let document = Fixtures.document(pages: [{ _ in }])
        try changeAndLetGoOfTheModel(of: document, mode: .organizing) { $0.insertPages(from: [file]) }
        XCTAssertEqual(document.pageCount, 2)
        try assertBlack(in: document, page: 1, at: CGPoint(x: 100, y: 100))
    }

    /// Extract Page and Split File write copies of the pages; a signature not saved yet goes along,
    /// and the file needs nothing of the window it came from.
    func testSignatureGoesAlongWithExtractedPages() throws {
        let extracted = try autoreleasepool {
            let (model, _) = try signedDocument(encrypted: false)
            return try XCTUnwrap(model.pdfData(ofPagesAt: [1]))
        }
        try assertBlack(in: try XCTUnwrap(PDFDocument(data: extracted)), page: 0, at: CGPoint(x: 100, y: 100))
    }

    /// Removing the password writes an unencrypted copy of the document.
    func testSignatureGoesAlongWhenTheProtectionIsRemoved() throws {
        let written = try autoreleasepool {
            let (model, _) = try signedDocument(encrypted: true)
            XCTAssertTrue(model.document.isEncrypted)
            return try XCTUnwrap(PasswordProtection.removed.savedData(of: model.document))
        }
        let saved = try XCTUnwrap(PDFDocument(data: written))
        XCTAssertFalse(saved.isEncrypted)
        try assertBlack(in: saved, page: 1, at: CGPoint(x: 100, y: 100))
    }

    /// Two pages with a signature just placed on the second.
    private func signedDocument(encrypted: Bool) throws -> (ViewerModel, UndoManager) {
        var document = Fixtures.document(pages: [{ _ in }, { _ in }])
        if encrypted {
            let data = try XCTUnwrap(document.dataRepresentation(options: [PDFDocumentWriteOption.userPasswordOption: "open",
                                                                          PDFDocumentWriteOption.ownerPasswordOption: "owner"]))
            document = try XCTUnwrap(PDFDocument(data: data))
            XCTAssertTrue(document.unlock(withPassword: "owner"))
        }
        let (model, undoManager) = Fixtures.model(for: document)
        let page = try XCTUnwrap(document.page(at: 1))
        Fixtures.asOneStep(undoManager) { model.placePicture(.signature(blackImage), on: page, centeredAt: CGPoint(x: 100, y: 100)) }
        return (model, undoManager)
    }

    /// Makes one change through a model, undoes and redoes it, and checks that the model is gone.
    private func changeAndLetGoOfTheModel(of document: PDFDocument, mode: DocumentMode = .editing, _ change: (ViewerModel) -> Void) throws {
        weak var letGo: ViewerModel?
        autoreleasepool {
            let (model, undoManager) = Fixtures.model(for: document, mode: mode)
            letGo = model
            Fixtures.asOneStep(undoManager) { change(model) }
            undoManager.undo()
            undoManager.redo()
            undoManager.removeAllActions()
        }
        XCTAssertNil(letGo, "the model is still there, so this would show nothing")
    }

    private var blackImage: CGImage {
        let context = CGContext(data: nil, width: 200, height: 100, bitsPerComponent: 8, bytesPerRow: 0,
                                space: CGColorSpaceCreateDeviceRGB(),
                                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        context.fill(CGRect(x: 0, y: 0, width: 200, height: 100))
        return context.makeImage()!
    }

    /// The point is black on the page as it is shown now and as it is saved.
    private func assertBlack(in document: PDFDocument, page index: Int, at point: CGPoint, line: UInt = #line) throws {
        let saved = try XCTUnwrap(document.dataRepresentation().flatMap(PDFDocument.init(data:)), line: line)
        for (state, shown) in [("shown", document), ("saved", saved)] {
            let page = try XCTUnwrap(shown.page(at: index), line: line)
            let size = page.bounds(for: .mediaBox).size
            let bitmap = try XCTUnwrap(page.thumbnail(of: size, for: .mediaBox).tiffRepresentation
                .flatMap(NSBitmapImageRep.init(data:)), line: line)
            let scale = CGFloat(bitmap.pixelsWide) / size.width
            let color = try XCTUnwrap(bitmap.colorAt(x: Int(point.x * scale), y: bitmap.pixelsHigh - 1 - Int(point.y * scale))?
                .usingColorSpace(.deviceRGB), line: line)
            XCTAssertLessThan(color.brightnessComponent, 0.2, state, line: line)
        }
    }
}
