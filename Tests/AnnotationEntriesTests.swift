import PDFKit
import XCTest
@testable import KaruwazaPDF

/// The entries of an annotation as they are written here (AnnotationEntries.swift) are the ones PDFKit writes.
@MainActor
final class AnnotationEntriesTests: XCTestCase {
    private func annotations() -> [PDFAnnotation] {
        func annotation(_ type: PDFAnnotationSubtype, _ x: CGFloat, _ change: (PDFAnnotation) -> Void = { _ in }) -> PDFAnnotation {
            let result = PDFAnnotation(bounds: CGRect(x: x, y: 20.5, width: 60, height: 40.25), forType: type, withProperties: nil)
            result.color = NSColor(srgbRed: 0.25, green: 0.5, blue: 1, alpha: 0.5)
            change(result)
            return result
        }
        let path = NSBezierPath()
        path.move(to: CGPoint(x: 5, y: 5))
        path.line(to: CGPoint(x: 30, y: 20))
        path.line(to: CGPoint(x: 50, y: 10))
        let solid = PDFBorder(), none = PDFBorder(), dashed = PDFBorder()
        solid.lineWidth = 2.5
        none.lineWidth = 0
        (dashed.lineWidth, dashed.style, dashed.dashPattern) = (1, .dashed, [4, 2])
        return [
            annotation(.highlight, 0) { $0.quadrilateralPoints = [CGPoint(x: 0, y: 40), CGPoint(x: 60, y: 40), .zero, CGPoint(x: 60, y: 0)].map { NSValue(point: $0) } },
            annotation(.underline, 10), annotation(.strikeOut, 20),
            annotation(.ink, 30) { $0.add(path); $0.border = solid },
            annotation(.square, 40) { $0.interiorColor = .init(srgbRed: 1, green: 0, blue: 0, alpha: 1); $0.border = dashed; $0.contents = "text (with) 文字" },
            annotation(.circle, 50) { $0.border = solid; $0.color = .clear; $0.userName = "Name" },
            annotation(.line, 60) { $0.startPoint = CGPoint(x: 5, y: 5); $0.endPoint = CGPoint(x: 50, y: 30); $0.endLineStyle = .closedArrow; $0.border = solid },
            annotation(.text, 70) { $0.contents = "/not a name"; $0.iconType = .key; $0.modificationDate = Date(timeIntervalSince1970: 1_700_000_000) },
            annotation(.freeText, 80) { $0.contents = "Written\nin two lines"; $0.font = NSFont(name: "Helvetica", size: 14); $0.fontColor = .blue; $0.alignment = .right; $0.border = none },
            annotation(.stamp, 90) { $0.stampName = "Draft"; $0.setValue("/value", forAnnotationKey: .init(rawValue: "/KaruwazaName")) },
            annotation(.freeText, 95) { $0.contents = "No font" },
            annotation(.link, 100) { $0.url = URL(string: "https://example.com/a(b)"); $0.border = none },
        ]
    }

    /// Each value spelled in one way, with numbers as short as they can be.
    private func plain(_ value: Data, in file: PDFStructure?) -> String {
        let value = file?.resolved(value) ?? value
        if let dictionary = PDFRawDictionary(value) {
            return "<<\(dictionary.entries.sorted { $0.key < $1.key }.map { "\($0.key) \(plain($0.value, in: file))" }.joined(separator: ", "))>>"
        }
        if let elements = PDFScanner.elements(of: value) { return "[\(elements.map { plain($0, in: file) }.joined(separator: " "))]" }
        var scanner = PDFScanner(value, at: 0)
        if let text = scanner.string() { return "(\(AppendedSave.decoded(text)))" }
        return Double(String(decoding: value, as: UTF8.self)).map { String(format: "%.3f", $0) } ?? String(decoding: value, as: UTF8.self)
    }

    func testTheEntriesAreThoseOfPDFKit() throws {
        let document = Fixtures.document(pages: [{ _ in }]), page = try XCTUnwrap(document.page(at: 0))
        annotations().forEach(page.addAnnotation)
        let file = try XCTUnwrap(PDFStructure(try XCTUnwrap(document.dataRepresentation())))
        let list = try XCTUnwrap(file.resolved(file.dictionary(of: try XCTUnwrap(file.pages())[0])?["Annots"]).flatMap(PDFScanner.elements))
        XCTAssertEqual(list.count, page.annotations.count)
        for (value, annotation) in zip(list, page.annotations) {
            let kind = annotation.type ?? "", written = try XCTUnwrap(file.resolved(value).flatMap(PDFRawDictionary.init))
            // What leads elsewhere and the look are written by others.
            var expected = Dictionary(uniqueKeysWithValues: written.entries.filter { !["AP", "P", "Popup", "Parent"].contains($0.key) }.map { ($0.key, plain($0.value, in: file)) })
            let entries = Dictionary(uniqueKeysWithValues: AnnotationEntries(of: annotation).values.map { ($0.key, plain($0.value, in: nil)) })
            // Times without an offset of zero, and a border with what it is without saying so.
            expected["M"] = expected["M"]?.replacingOccurrences(of: "Z00'00'", with: "Z")
            if expected["BS"]?.contains("S /") == false { expected["BS"] = expected["BS"]?.replacingOccurrences(of: "<<", with: "<<S /S, ") }
            if expected["BS"]?.contains("W") == false { expected["BS"] = expected["BS"]?.replacingOccurrences(of: ">>", with: ", W 1.000>>") }
            // How text looks is written only where there is text on the page.
            if kind != "FreeText" { XCTAssertNotNil(expected.removeValue(forKey: "DA"), kind) }
            // PDFKit puts the dashes where the corners are, writes a text with a slash as a name, and leaves out this stamp's name.
            let slips = ["Square": ["Border": "[0.000 0.000 1.000 [4.000 2.000]]"], "Stamp": ["KaruwazaName": "(/value)", "Name": "/Draft"]][kind] ?? [:]
            for (key, value) in slips { XCTAssertNotEqual(expected.updateValue(value, forKey: key), value, "\(kind) \(key)") }
            for key in Set(expected.keys).union(entries.keys).sorted() { XCTAssertEqual(entries[key], expected[key], "\(kind) \(key)") }
        }
    }
}
