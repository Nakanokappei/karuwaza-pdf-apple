import PDFKit
import XCTest
@testable import KaruwazaPDF

/// The looks written for annotations without text are those PDFKit draws: in a saved file they look as they do
/// when PDFKit writes the whole of it, and as on the page before it was saved.
@MainActor
final class AnnotationLookTests: XCTestCase {
    /// A page with something under the annotations, so that it shows what they let through.
    private static func page(box: String, rotation: Int, annotations: [String] = []) -> Data {
        let content = "0 g 100 0 20 1000 re f 0 0.5 0 rg 220 0 20 1000 re f"
        let form = "1 0 1 rg 10 5 20 10 re f"
        return Fixtures.handWrittenPDF(objects: [
            "<< /Type /Catalog /Pages 2 0 R >>", "<< /Type /Pages /Kids [3 0 R] /Count 1 >>",
            """
            << /Type /Page /Parent 2 0 R /MediaBox [\(box)] /Rotate \(rotation) /Contents 4 0 R
            /Annots [\(annotations.indices.map { "\($0 + 6) 0 R" }.joined(separator: " "))] >>
            """,
            "<< /Length \(content.utf8.count) >>\nstream\n\(content)\nendstream",
            "<< /Type /XObject /Subtype /Form /BBox [0 0 60 20] /Length \(form.utf8.count) >>\nstream\n\(form)\nendstream",
        ] + annotations.map { "<< /Type /Annot \($0) >>" })
    }

    private static let pages = [("upright", "0 0 300 400", 0), ("turned", "0 0 300 400", 270), ("shifted", "100 200 400 600", 0),
                                ("turned and shifted", "-50 20 250 420", 90)]

    private func border(_ width: CGFloat, dashes: [NSNumber]? = nil) -> PDFBorder {
        let border = PDFBorder()
        border.lineWidth = width
        if let dashes { (border.style, border.dashPattern) = (.dashed, dashes) }
        return border
    }

    /// Everything the app makes that is drawn here, and what it can change into, apart from one another.
    private func samples(from corner: CGPoint) -> [PDFAnnotation] {
        func area(_ column: CGFloat, _ row: CGFloat, _ width: CGFloat, _ height: CGFloat) -> CGRect {
            CGRect(x: corner.x + 10 + column * 70, y: corner.y + 10 + row * 50, width: width, height: height)
        }
        func shape(_ type: PDFAnnotationSubtype, _ bounds: CGRect, _ set: (PDFAnnotation) -> Void) -> PDFAnnotation {
            let annotation = PDFAnnotation(bounds: bounds, forType: type, withProperties: nil)
            annotation.color = .systemRed
            set(annotation)
            return annotation
        }
        func line(_ bounds: CGRect, _ width: CGFloat, _ start: PDFLineStyle, _ end: PDFLineStyle, falling: Bool = false) -> PDFAnnotation {
            shape(.line, bounds) {
                $0.startPoint = CGPoint(x: 10, y: falling ? 30 : 10)
                $0.endPoint = CGPoint(x: 45, y: falling ? 10 : 25)
                ($0.startLineStyle, $0.endLineStyle, $0.border) = (start, end, border(width))
            }
        }
        func ink(_ bounds: CGRect, _ border: PDFBorder?, curved: Bool) -> PDFAnnotation {
            shape(.ink, bounds) {
                let path = NSBezierPath()
                path.move(to: NSPoint(x: 5, y: 5))
                if curved {
                    path.curve(to: NSPoint(x: 50, y: 8), controlPoint1: NSPoint(x: 10, y: 40), controlPoint2: NSPoint(x: 30, y: 40))
                } else {
                    for x in 1...20 { path.line(to: NSPoint(x: 5 + Double(x) * 2, y: x.isMultiple(of: 2) ? 8 : 30)) }
                }
                $0.add(path)
                if let border { $0.border = border }
            }
        }
        let yellow = TextMarkup.highlight.color(in: .standard), red = TextMarkup.underline.color(in: .standard)
        var result = [
            ViewerModel.markup(.highlight, covering: area(0, 0, 60, 14), turn: 0, color: yellow),
            ViewerModel.markup(.underline, covering: area(1, 0, 60, 14), turn: 0, color: red),
            ViewerModel.markup(.deleteText, covering: area(2, 0, 60, 14), turn: 0, color: red),
            ViewerModel.markup(.replaceText, covering: area(3, 0, 60, 30), turn: 180, color: .systemBlue),
        ]
        for (column, markup) in [TextMarkup.highlight, .underline, .deleteText].enumerated() {
            result += [90, 180, 270].enumerated().map { place, turn in
                ViewerModel.markup(markup, covering: area(CGFloat(column), 1, 14, 40).offsetBy(dx: CGFloat(place) * 20, dy: 0), turn: turn,
                                   color: markup.color(in: .green))
            }
        }
        result += [
            ink(area(0, 2, 60, 40), border(2), curved: false), ink(area(1, 2, 60, 40), nil, curved: true),
            ink(area(2, 2, 60, 40), border(3, dashes: [6, 3]), curved: true),
            shape(.square, area(0, 3, 50, 30)) { $0.border = border(2) },
            shape(.square, area(1, 3, 50, 30)) { ($0.border, $0.interiorColor, $0.color) = (border(5), .systemBlue.withAlphaComponent(0.5), .black.withAlphaComponent(0.4)) },
            shape(.square, area(2, 3, 50, 30)) { $0.border = border(3, dashes: [4, 2]) },
            shape(.square, area(3, 3, 50, 30)) { _ in },
            shape(.circle, area(0, 4, 50, 30)) { $0.border = border(2) },
            shape(.circle, area(1, 4, 50, 30)) { ($0.border, $0.interiorColor) = (border(6), .systemGreen) },
            shape(.circle, area(2, 4, 50, 30)) { $0.border = border(0) },
            line(area(0, 5, 60, 40), 2, .none, .none), line(area(1, 5, 60, 40), 2, .none, .openArrow),
            line(area(2, 5, 60, 40), 2, .none, .openArrow, falling: true), line(area(3, 5, 60, 40), 3, .closedArrow, .circle),
            line(area(0, 6, 60, 40), 2, .square, .diamond), line(area(1, 6, 60, 40), 1, .openArrow, .closedArrow),
        ]
        result[result.count - 2].interiorColor = .systemYellow
        for (index, type) in [PDFTextAnnotationIconType.note, .comment, .key, .help, .newParagraph, .paragraph, .insert].enumerated() {
            result.append(shape(.text, area(0, 7, 24, 24).offsetBy(dx: CGFloat(index) * 30, dy: 0)) {
                ($0.iconType, $0.color) = (type, StickyNoteColor.yellow.color)
            })
        }
        return result
    }

    private static let scale: CGFloat = 4

    /// The page as it is drawn in its own space, one row after another from the top.
    private func pixels(of page: PDFPage) throws -> (bytes: [UInt8], width: Int, height: Int) {
        // Not turned, to find each annotation again by its bounds.
        let box = page.bounds(for: .mediaBox)
        let (width, height) = (Int(box.width * Self.scale), Int(box.height * Self.scale))
        var bytes = [UInt8](repeating: 255, count: width * height * 4)
        let rotation = page.rotation
        page.rotation = 0
        defer { page.rotation = rotation }
        try bytes.withUnsafeMutableBytes { buffer in
            let context = try XCTUnwrap(CGContext(data: buffer.baseAddress, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4,
                                                  space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue))
            context.scaleBy(x: Self.scale, y: Self.scale)
            page.draw(with: .mediaBox, to: context)
        }
        return (bytes, width, height)
    }

    /// Checks each annotation by itself, as a small one that is wrong is lost in a whole page.
    private func assertAlike(_ page: PDFPage, _ other: PDFPage, _ annotations: [PDFAnnotation], _ name: String, line: UInt = #line) throws {
        let (a, b) = (try pixels(of: page), try pixels(of: other)), corner = annotations.first?.page?.bounds(for: .mediaBox).origin ?? .zero
        XCTAssertEqual(a.bytes.count, b.bytes.count, name, line: line)
        for (index, annotation) in annotations.enumerated() where annotation.type != "Popup" {
            let area = annotation.bounds.offsetBy(dx: -corner.x, dy: -corner.y).insetBy(dx: -2, dy: -2)
            let (left, right) = (max(0, Int(area.minX * Self.scale)), min(a.width, Int(area.maxX * Self.scale)))
            let (top, bottom) = (max(0, a.height - Int(area.maxY * Self.scale)), min(a.height, a.height - Int(area.minY * Self.scale)))
            var different = 0
            for y in top..<bottom {
                for x in left..<right {
                    let place = (y * a.width + x) * 4
                    if (0..<3).contains(where: { abs(Int(a.bytes[place + $0]) - Int(b.bytes[place + $0])) > 40 }) { different += 1 }
                }
            }
            XCTAssertLessThanOrEqual(different, (right - left) * (bottom - top) / 1000, "\(name), \(index) \(annotation.type ?? "")", line: line)
        }
    }

    /// The looks of the annotations in a saved file.
    private func looks(in data: Data) throws -> [(annotation: PDFRawDictionary, reference: PDFStructure.Reference?, form: PDFRawDictionary?, content: String)] {
        let file = try XCTUnwrap(PDFStructure(data)), page = try XCTUnwrap(file.dictionary(of: try XCTUnwrap(file.pages()?.first)))
        return try XCTUnwrap(file.resolved(page["Annots"]).flatMap(PDFScanner.elements)).map { value in
            let annotation = try XCTUnwrap(file.resolved(value).flatMap(PDFRawDictionary.init))
            let reference = file.resolved(annotation["AP"]).flatMap(PDFRawDictionary.init)?.reference("N")
            let object = reference.flatMap(file.object), form = object.flatMap { PDFRawDictionary($0.value) }
            let content = object?.stream.flatMap { form?["Filter"] == nil ? $0 : Flate.decompress($0) } ?? Data()
            return (annotation, reference, form, String(decoding: content, as: UTF8.self))
        }
    }

    /// The document as PDFKit writes the whole of it.
    private func writtenByPDFKit(_ document: PDFDocument) throws -> PDFPage {
        let written = try XCTUnwrap(PDFDocument(data: try XCTUnwrap(document.writtenAnew())))
        addTeardownBlock { withExtendedLifetime(written) {} }
        return try XCTUnwrap(written.page(at: 0))
    }

    private func attach(_ data: Data, named name: String) {
        let attachment = XCTAttachment(data: data, uniformTypeIdentifier: "com.adobe.pdf")
        (attachment.name, attachment.lifetime) = (name, .keepAlways)
        add(attachment)
    }

    func testAddedAnnotationsLookAsPDFKitDrawsThem() throws {
        for (name, box, rotation) in Self.pages {
            let contents = Self.page(box: box, rotation: rotation)
            let (model, undoManager, file) = try Fixtures.open(contents)
            model.documentMode = .reviewing
            let page = try XCTUnwrap(file.pdf.page(at: 0)), new = samples(from: page.bounds(for: .mediaBox).origin)
            for annotation in new {
                annotation.userName = "Sample"
                Fixtures.asOneStep(undoManager) { model.apply(.add([PlacedAnnotation(annotation: annotation, page: page)]), actionName: "Add") }
            }
            let data = try file.savedData(keepingFile: false)
            XCTAssertTrue(data.starts(with: contents), name)
            attach(data, named: "Shapes, \(name).pdf")
            let written = try looks(in: data).filter { $0.annotation.name("Subtype") != "Popup" }
            XCTAssertEqual(written.map { $0.annotation.name("Subtype") }, new.map(\.type), name)
            for (look, annotation) in zip(written, new) {
                // Quartz names color spaces; here the numbers of /C are written as they are.
                XCTAssertFalse(look.content.isEmpty || look.content.contains("/Cs"), "\(name): \(look.content)")
                XCTAssertNil(look.form?["Resources"]?.range(of: Data("/ColorSpace".utf8)), name)
                XCTAssertEqual(look.form?["BBox"], Data("[0 0 \(PDFScanner.number(annotation.bounds.width)) \(PDFScanner.number(annotation.bounds.height))]".utf8), name)
            }
            let document = try XCTUnwrap(PDFDocument(data: data)), reread = try XCTUnwrap(document.page(at: 0))
            try assertAlike(reread, try writtenByPDFKit(file.pdf), new, "\(name), as PDFKit writes it")
            // PDFKit draws the dashes of a rectangle from another corner on the page than in a file.
            try assertAlike(reread, page, new.filter { $0.type != "Square" || $0.border?.style != .dashed }, "\(name), as before saving")
        }
    }

    /// Another app's annotations: some with a look of their own, some without, and one without a color.
    private static let foreign: [String] = [
        "/Subtype /Square /Rect [120 220 180 240] /C [1 0 0] /AP << /N 5 0 R /D 5 0 R >> /KZ (kept)",
        "/Subtype /Circle /Rect [200 220 260 250] /C [0.2 0.4 0.6 0.1] /BS << /W 3 >> /KZ (kept)",
        "/Subtype /Line /Rect [120 260 180 300] /L [125 265 170 290] /C [0 0 1] /LE [/None /ClosedArrow] /IC [0 1 0] /KZ (kept)",
        "/Subtype /Ink /Rect [200 260 260 300] /InkList [[205 265 220 290 250 270] [210 270 240 275]] /C [0.5] /BS << /W 4 >> /KZ (kept)",
        "/Subtype /Text /Rect [120 320 144 344] /C [1 1 0] /Name /Key /Contents (note) /KZ (kept)",
        "/Subtype /Square /Rect [200 320 260 340] /IC [0 1 1] /KZ (kept)",
        "/Subtype /StrikeOut /Rect [120 360 180 380] /QuadPoints [120 380 180 380 120 360 180 360] /C [1 0 0] /AP << /N 5 0 R >> /KZ (kept)",
    ]

    func testTheLookInTheFileStaysUntilItIsDrawnAnew() throws {
        let contents = Self.page(box: "100 200 400 600", rotation: 90, annotations: Self.foreign)
        let (model, undoManager, file) = try Fixtures.open(contents)
        model.documentMode = .reviewing
        let page = try XCTUnwrap(file.pdf.page(at: 0)), annotations = page.annotations
        XCTAssertEqual(annotations.count, Self.foreign.count)
        let before = try looks(in: contents)

        // Moving and rewriting leave the look alone, also where there is none.
        for annotation in annotations {
            Fixtures.asOneStep(undoManager) { model.apply(.setBounds(annotation, annotation.bounds.offsetBy(dx: 20, dy: 10)), actionName: "Move") }
            Fixtures.asOneStep(undoManager) { model.apply(.setContents([(annotation, "text")]), actionName: "Text") }
        }
        let moved = try file.savedData(keepingFile: false)
        XCTAssertTrue(moved.starts(with: contents))
        for (now, before) in zip(try looks(in: moved), before) {
            XCTAssertNotEqual(now.annotation["Rect"], before.annotation["Rect"])
            XCTAssertEqual(now.annotation["AP"], before.annotation["AP"])
            XCTAssertEqual(now.annotation.string("KZ"), Data("kept".utf8))
        }
        for _ in 0..<annotations.count * 2 { undoManager.undo() }

        // Another color or size is drawn anew, in the place of every look there was.
        for annotation in annotations {
            Fixtures.asOneStep(undoManager) { model.apply(.setColor(annotation, .systemPurple), actionName: "Color") }
        }
        let first = annotations[0], ink = annotations[3]
        for annotation in [first, ink] {
            let bounds = CGRect(origin: annotation.bounds.origin, size: CGSize(width: 70, height: 30))
            Fixtures.asOneStep(undoManager) { model.apply(.setBounds(annotation, bounds), actionName: "Resize") }
        }
        let changed = try file.savedData(keepingFile: false)
        XCTAssertTrue(changed.starts(with: contents))
        for look in try looks(in: changed) {
            XCTAssertEqual(look.annotation.dictionary("AP")?.entries.map(\.key), ["N"])
            XCTAssertNotEqual(look.reference, .init(number: 5, generation: 0))
            XCTAssertFalse(look.content.contains("/Cs"), look.content)
            XCTAssertEqual(look.annotation.string("KZ"), Data("kept".utf8))
        }
        let document = try XCTUnwrap(PDFDocument(data: changed)), reread = try XCTUnwrap(document.page(at: 0))
        try assertAlike(reread, try writtenByPDFKit(file.pdf), annotations, "changed, as PDFKit writes it")
        try assertAlike(reread, page, annotations, "changed, as before saving")
    }

    /// PDFKit shows the look of text markup only in a file that says a version with transparency (PDFVersion.swift).
    func testTextMarkupIsShownInAFileOfAnOldVersion() throws {
        func old(_ contents: Data) -> Data {
            var contents = contents
            contents.replaceSubrange(0..<8, with: Data("%PDF-1.3".utf8))
            return contents
        }
        func catalogVersion(_ data: Data) throws -> String? {
            let file = try XCTUnwrap(PDFStructure(data))
            return try XCTUnwrap(file.dictionary(of: try XCTUnwrap(file.trailer.reference("Root")))).name("Version")
        }
        let contents = old(Self.page(box: "0 0 300 400", rotation: 0))
        XCTAssertEqual(PDFVersion(headerOf: contents)?.text, "1.3")
        for markup in [TextMarkup.highlight, .underline, .deleteText] {
            let (model, undoManager, file) = try Fixtures.open(contents)
            model.documentMode = .reviewing
            let page = try XCTUnwrap(file.pdf.page(at: 0))
            let annotation = ViewerModel.markup(markup, covering: CGRect(x: 90, y: 50, width: 160, height: 20), turn: 0, color: markup.color(in: .standard))
            Fixtures.asOneStep(undoManager) { model.apply(.add([PlacedAnnotation(annotation: annotation, page: page)]), actionName: "Add") }

            // Added to the file, and written anew.
            let added = try file.savedData(keepingFile: false)
            XCTAssertTrue(added.starts(with: contents))
            XCTAssertEqual(try catalogVersion(added), "1.7")
            let anew = try XCTUnwrap(PasswordProtection.unchanged.savedData(of: file.pdf))
            XCTAssertEqual(PDFVersion(headerOf: anew)?.text, "1.7")
            XCTAssertNotNil(PDFStructure(anew))
            for (name, data) in [("added", added), ("anew", anew)] {
                let document = try XCTUnwrap(PDFDocument(data: data)), reread = try XCTUnwrap(document.page(at: 0))
                try assertAlike(reread, page, [annotation], name)
            }
            attach(added, named: "\(annotation.type ?? "") in a file of version 1.3.pdf")

            // Taken back, nothing is left to add.
            undoManager.undo()
            XCTAssertEqual(try file.savedData(keepingFile: false), contents)
        }

        // Nothing else raises the version: not a shape, and not text markup that keeps its look.
        let withMarkup = old(Self.page(box: "0 0 300 400", rotation: 0, annotations: [Self.foreign[6]]))
        let (model, undoManager, file) = try Fixtures.open(withMarkup)
        model.documentMode = .reviewing
        let page = try XCTUnwrap(file.pdf.page(at: 0)), markup = try XCTUnwrap(page.annotations.first)
        let square = PDFAnnotation(bounds: CGRect(x: 20, y: 20, width: 60, height: 40), forType: .square, withProperties: nil)
        Fixtures.asOneStep(undoManager) { model.apply(.add([PlacedAnnotation(annotation: square, page: page)]), actionName: "Add") }
        Fixtures.asOneStep(undoManager) { model.apply(.setContents([(markup, "text")]), actionName: "Text") }
        let changed = try file.savedData(keepingFile: false)
        XCTAssertNotEqual(changed, withMarkup)
        XCTAssertNil(try catalogVersion(changed))

        // A file of a later version, by its header or its catalog, keeps what it says.
        for (name, contents, version) in [("header", Self.page(box: "0 0 300 400", rotation: 0), String?.none), ("catalog", try raised(contents, to: "1.5"), "1.5")] {
            let (model, undoManager, file) = try Fixtures.open(contents)
            model.documentMode = .reviewing
            let page = try XCTUnwrap(file.pdf.page(at: 0))
            let annotation = ViewerModel.markup(.highlight, covering: CGRect(x: 90, y: 50, width: 160, height: 20), turn: 0, color: .yellow)
            Fixtures.asOneStep(undoManager) { model.apply(.add([PlacedAnnotation(annotation: annotation, page: page)]), actionName: "Add") }
            XCTAssertEqual(try catalogVersion(try file.savedData(keepingFile: false)), version, name)
        }
    }

    /// The file with this version in its catalog.
    private func raised(_ contents: Data, to version: String) throws -> Data {
        var save = AppendedSave(to: try XCTUnwrap(PDFStructure(contents)))
        let root = try XCTUnwrap(save.file.trailer.reference("Root"))
        var catalog = try XCTUnwrap(save.dictionary(of: root))
        catalog.set("Version", to: Data("/\(version)".utf8))
        XCTAssertTrue(save.set(root, to: catalog.written))
        return try XCTUnwrap(save.data())
    }

    /// A change taken back leaves nothing to add where the file has the very look that would be written.
    func testAChangeTakenBackLeavesTheLook() throws {
        let (model, undoManager, file) = try Fixtures.open(Self.page(box: "0 0 300 400", rotation: 0))
        model.documentMode = .reviewing
        let page = try XCTUnwrap(file.pdf.page(at: 0)), square = PDFAnnotation(bounds: CGRect(x: 20, y: 20, width: 60, height: 40), forType: .square, withProperties: nil)
        square.color = .systemRed
        Fixtures.asOneStep(undoManager) { model.apply(.add([PlacedAnnotation(annotation: square, page: page)]), actionName: "Add") }
        let contents = try file.savedData(keepingFile: false)

        let (model2, undoManager2, file2) = try Fixtures.open(contents)
        model2.documentMode = .reviewing
        let read = try XCTUnwrap(file2.pdf.page(at: 0)?.annotations.first)
        Fixtures.asOneStep(undoManager2) { model2.apply(.setColor(read, .blue), actionName: "Color") }
        let changed = try file2.savedData(keepingFile: false)
        XCTAssertNotEqual(changed, contents)
        undoManager2.undo()
        let undone = try file2.savedData(keepingFile: false)
        XCTAssertEqual(undone, contents)
    }
}
