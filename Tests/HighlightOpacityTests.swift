import PDFKit
import XCTest
@testable import KaruwazaPDF

/// A highlight is as see-through in the page view after its file was opened again as before (HighlightOpacityFix.swift).
@MainActor
final class HighlightOpacityTests: XCTestCase {
    private static let quad = CGRect(x: 120, y: 260, width: 100, height: 20)

    override func setUp() async throws { HighlightOpacityFix.install() }

    /// A page with highlights, each with the resources of its look, or none for a highlight without a look.
    private func page(version: String = "1.7", highlights: [String?] = []) -> Data {
        var objects = ["<< /Type /Catalog /Pages 2 0 R >>", "<< /Type /Pages /Kids [3 0 R] /Count 1 >>"], annotations: [String] = []
        let first = 4
        for (index, resources) in highlights.enumerated() {
            let y = 260 + index * 30
            annotations.append("""
            << /Type /Annot /Subtype /Highlight /Rect [120 \(y) 220 \(y + 20)] /C [1 1 0] /F 4
            /QuadPoints [120 \(y + 20) 220 \(y + 20) 120 \(y) 220 \(y)] \(resources == nil ? "" : "/AP << /N \(first + highlights.count + index) 0 R >>") >>
            """)
        }
        let content = "/G gs 1 1 0 rg 0 0 100 20 re f"
        let looks = highlights.map { resources in
            "<< /Type /XObject /Subtype /Form /BBox [0 0 100 20] /Resources << \(resources ?? "") >> /Length \(content.utf8.count) >>\nstream\n\(content)\nendstream"
        }
        objects.append("<< /Type /Page /Parent 2 0 R /MediaBox [100 200 400 600] /Annots [\(highlights.indices.map { "\(first + $0) 0 R" }.joined(separator: " "))] >>")
        var data = Fixtures.handWrittenPDF(objects: objects + annotations + looks)
        data.replaceSubrange(0..<8, with: Data("%PDF-\(version)".utf8))
        return data
    }

    /// The opacity of the bars the page view lays over a page, from the top of the page down.
    private func shownOpacities(_ document: PDFDocument, count: Int) throws -> [CGFloat] {
        let window = NSWindow(contentRect: CGRect(x: 0, y: 0, width: 500, height: 500), styleMask: .borderless, backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        defer { window.close() }
        let view = PDFView(frame: CGRect(x: 0, y: 0, width: 500, height: 500))
        window.contentView?.addSubview(view)
        view.document = document
        view.scaleFactor = 1
        view.layoutDocumentView()
        func bars(_ layer: CALayer) -> [CALayer] {
            let own = String(describing: type(of: layer)).contains("MarkupAnnotationEffect") ? layer.sublayers ?? [] : []
            return own + (layer.sublayers ?? []).flatMap(bars)
        }
        // PDFKit reads the annotations of a page on another thread first.
        let end = Date.now.addingTimeInterval(10)
        while Date.now < end {
            RunLoop.main.run(until: .now.addingTimeInterval(0.05))
            let shown = view.layer.map(bars)?.filter { !$0.frame.isEmpty } ?? []
            if shown.count == count { return shown.sorted { $0.frame.minY > $1.frame.minY }.compactMap { $0.backgroundColor?.alpha } }
        }
        return try XCTUnwrap(nil, "not \(count) highlights on the page")
    }

    func testAHighlightIsShownAsBeforeWhenItsFileIsOpenedAgain() throws {
        for version in ["1.3", "1.7"] {
            let contents = page(version: version)
            let (model, undoManager, file) = try Fixtures.open(contents)
            model.documentMode = .reviewing
            let onPage = try XCTUnwrap(file.pdf.page(at: 0))
            let highlight = ViewerModel.markup(.highlight, covering: Self.quad, turn: 0, color: TextMarkup.highlight.color(in: .standard))
            Fixtures.asOneStep(undoManager) { model.apply(.add([PlacedAnnotation(annotation: highlight, page: onPage)]), actionName: "Add") }
            XCTAssertEqual(try shownOpacities(file.pdf, count: 1), [0.5], version)

            let added = try file.savedData(keepingFile: false)
            XCTAssertTrue(added.starts(with: contents))
            let anew = try XCTUnwrap(PasswordProtection.unchanged.savedData(of: file.pdf))
            for (name, data) in [("added", added), ("anew", anew)] {
                let (_, _, reopened) = try Fixtures.open(data)
                XCTAssertEqual(try shownOpacities(reopened.pdf, count: 1), [0.5], "\(version), \(name)")
                // Showing it is no change.
                XCTAssertEqual(try reopened.savedData(keepingFile: false), data, "\(version), \(name)")
            }
        }
    }

    /// Undo gives back the color that was seen, and it is saved like that.
    func testAnotherColorAndBack() throws {
        let (model, undoManager, file) = try Fixtures.open(page(highlights: ["/ExtGState << /G << /ca 0.5 >> >>"]))
        model.documentMode = .reviewing
        let highlight = try XCTUnwrap(file.pdf.page(at: 0)?.annotations.first)
        Fixtures.asOneStep(undoManager) { model.setColor(.red, of: highlight) }
        XCTAssertEqual(try shownOpacities(file.pdf, count: 1), [0.5])
        undoManager.undo()
        XCTAssertEqual(try shownOpacities(file.pdf, count: 1), [0.5])
        let (_, _, reopened) = try Fixtures.open(try file.savedData(keepingFile: false))
        XCTAssertEqual(try shownOpacities(reopened.pdf, count: 1), [0.5])
    }

    /// Those of other apps too: each has its own opacity, and one that has none stays as it is.
    func testEachHighlightHasItsOwnOpacity() throws {
        // The fourth has its drawing in a form within the look: the look of the first, which comes after the page
        // (object 3) and the five highlights.
        let data = page(highlights: ["/ExtGState << /G << /ca 0.25 >> >>", "/ExtGState << /G << /BM /Multiply >> >>", nil,
                                     "/ExtGState << /A << /BM /Multiply >> >> /XObject << /F 9 0 R >>", "/ExtGState << /G << /ca 0.75 >> >>"])
        let (_, _, file) = try Fixtures.open(data)
        XCTAssertEqual(try shownOpacities(file.pdf, count: 5).sorted(), [0.25, 0.25, 0.75, 1, 1])
        let annotations = try XCTUnwrap(file.pdf.page(at: 0)).annotations
        XCTAssertEqual(annotations.map { $0.color.alphaComponent }, [0.25, 1, 1, 0.25, 0.75])
        // What saving reads is what the file says.
        XCTAssertEqual(annotations.compactMap { ($0.value(forAnnotationKey: .color) as? NSColor)?.alphaComponent }, [1, 1, 1, 1, 1])
        XCTAssertEqual(try file.savedData(keepingFile: false), data)
    }
}
