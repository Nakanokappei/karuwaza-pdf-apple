import PDFKit
import XCTest
@testable import KaruwazaPDF

/// A look in a file: what it draws, and the fonts it does that with.
struct SavedLook {
    /// A font embedded with the letters it is used for.
    struct Font {
        let tag: String
        let name: String
        let encoding: String?
        let hasToUnicode: Bool
        let program: Data

        /// Whether both show the same and let the same be copied.
        func isAlike(_ other: Font) -> Bool {
            (name, encoding, hasToUnicode) == (other.name, other.encoding, other.hasToUnicode) && program == other.program
        }
    }

    let annotation: PDFRawDictionary
    let form: PDFRawDictionary
    let operators: String
    let fonts: [Font]
    let reference: PDFStructure.Reference

    /// What is written, by the numbers of the letters in their fonts.
    var letters: [Substring] { operators.matches(of: /<([0-9a-f]+)>/).map(\.output.1) }
}

/// Reads the looks in a saved file.
@MainActor
extension XCTestCase {
    /// The first page of a file.
    func page(of data: Data) throws -> PDFPage {
        let document = try XCTUnwrap(PDFDocument(data: data))
        addTeardownBlock { withExtendedLifetime(document) {} }
        return try XCTUnwrap(document.page(at: 0))
    }

    /// The first page of a file with its looks as they are in it. PDFKit draws the text of a field by itself, from what is
    /// typed in it, whatever its look has; that of a stamp it draws as it is.
    func pageWithLooksOfFields(in data: Data) throws -> PDFPage {
        var data = data
        while let place = data.range(of: Data("/Widget".utf8)) { data.replaceSubrange(place, with: Data("/Stamp ".utf8)) }
        let page = try page(of: data)
        XCTAssertFalse(page.annotations.contains { $0.type == "Widget" })
        return page
    }

    /// The document with the looks PDFKit draws.
    func writtenByPDFKitAlone(_ document: PDFDocument) throws -> Data {
        var data: Data?
        try inLightMode { data = document.dataRepresentation() }
        return try XCTUnwrap(data)
    }

    private func dictionary(_ value: Data?, in file: PDFStructure) -> PDFRawDictionary? { file.resolved(value).flatMap(PDFRawDictionary.init) }

    private func look(of annotation: PDFRawDictionary, in file: PDFStructure) throws -> SavedLook {
        // A button has a look for each of its states.
        let looks = try XCTUnwrap(dictionary(annotation["AP"], in: file)), state = annotation.name("AS")
        let reference = try XCTUnwrap(state.flatMap { dictionary(looks["N"], in: file)?.reference($0) } ?? looks.reference("N"))
        let object = try XCTUnwrap(file.object(reference)), form = try XCTUnwrap(PDFRawDictionary(object.value))
        let content = try XCTUnwrap(object.stream), decoded = form["Filter"] == nil ? content : try XCTUnwrap(Flate.decompress(content))
        let resources = dictionary(form["Resources"], in: file)
        let fonts = try (dictionary(resources?["Font"], in: file)?.entries ?? []).map { _, _, value in
            let font = try XCTUnwrap(dictionary(value, in: file))
            // A font with Latin letters only describes itself.
            let described = try XCTUnwrap(font["DescendantFonts"] == nil ? font : dictionary(file.resolved(font["DescendantFonts"]).flatMap(PDFScanner.elements)?.first, in: file))
            let descriptor = try XCTUnwrap(dictionary(described["FontDescriptor"], in: file))
            let program = try XCTUnwrap((descriptor.reference("FontFile3") ?? descriptor.reference("FontFile2")).flatMap(file.object)?.stream)
            let name = try XCTUnwrap(font.name("BaseFont"))
            XCTAssertEqual(descriptor.name("FontName"), name)
            XCTAssertEqual(described.name("BaseFont"), name)
            let parts = name.split(separator: "+")
            XCTAssertEqual(parts.first?.count, 6, name)
            return SavedLook.Font(tag: String(parts[0]), name: String(parts[1]), encoding: font.name("Encoding"), hasToUnicode: font["ToUnicode"] != nil, program: program)
        }
        // Lines are broken anywhere. PDFKit cuts each part off at the bounds, which the box of the look does by itself.
        let words = String(decoding: decoded, as: UTF8.self).split(whereSeparator: \.isWhitespace).joined(separator: " ")
        let cut = try NSRegularExpression(pattern: #"(?<= )0 0 [0-9.]+ [0-9.]+ re W n "#)
        var operators = cut.stringByReplacingMatches(in: words, range: NSRange(words.startIndex..., in: words), withTemplate: "")
        // PDFKit counts the resources of all looks together.
        for kind in ["Cs", "C", "Gs", "Im"] {
            let names = operators.split(separator: " ").filter { $0.hasPrefix("/\(kind)") && Int($0.dropFirst(kind.count + 1)) != nil }.map(String.init)
            var known: [String: String] = [:]
            for name in names where known[name] == nil { known[name] = "/\(kind)#\(known.count + 1)" }
            operators = operators.split(separator: " ").map { known[String($0)] ?? String($0) }.joined(separator: " ")
        }
        return SavedLook(annotation: annotation, form: form, operators: operators, fonts: fonts, reference: reference)
    }

    /// The looks on the first page of a file, those of page objects first.
    func savedLooks(in data: Data, password: String = "") throws -> [SavedLook] {
        let file = try XCTUnwrap(PDFStructure(data, password: password)), page = try XCTUnwrap(file.pages()?.first.flatMap(file.dictionary))
        let kept = dictionary(dictionary(dictionary(page["PieceInfo"], in: file)?["KaruwazaPDF"], in: file)?["Private"], in: file)
        return try [kept?["Objects"], page["Annots"]].flatMap { file.resolved($0).flatMap(PDFScanner.elements) ?? [] }
            .compactMap { dictionary($0, in: file) }.filter { $0["AP"] != nil }.map { try look(of: $0, in: file) }
    }
}
