import Foundation
import PDFKit

/// Page objects in a file. Open, each is a Stamp (PageObject.swift); saved, its look is drawn by the page's
/// own content, so that every app shows it as part of the page and none as an annotation.
///
/// Both ways work on the bytes of a file and add to them (AppendedSave.swift):
/// - `drawnIntoPages` takes the stamps off their pages. The page's content gets a stream before it and one
///   after it, which draws the looks the stamps had. What it takes to go back is kept in the page's
///   /PieceInfo, the place PDF has for the data of the app a page was made in.
/// - `liftedOut` goes back when such a file is opened: the streams go, and the stamps are on the page again.
///   A page another app has written new content for is left as it is, its objects part of the page for good.
///
/// Neither changes a file it cannot read to the end. Stamps that stay in one are still known when it is opened.
enum PageObjectFile {
    private static let pieceName = "KaruwazaPDF"
    private static let drawingName = "KaruwazaObject"
    /// How far up a page's resources are looked for, against a tree that leads back to itself.
    private static let deepestPage = 64

    // MARK: Saving

    /// The file with its page objects drawn by its pages. The same bytes when it has none, or cannot be added to.
    static func drawnIntoPages(_ contents: Data, password: String = "") -> Data {
        // The key is there to be seen, unless the annotations are packed into an object stream.
        guard contents.range(of: Data(PageObject.markerKey.rawValue.utf8)) != nil || contents.range(of: Data("/ObjStm".utf8)) != nil,
              let file = PDFStructure(contents, password: password), let pages = file.pages() else { return contents }
        var save = AppendedSave(to: file)
        for page in pages {
            guard drawObjects(ofPage: page, into: &save) else { return contents }
        }
        return checked(save, instead: contents, password: password)
    }

    private static func drawObjects(ofPage reference: PDFStructure.Reference, into save: inout AppendedSave) -> Bool {
        let file = save.file
        guard var page = file.dictionary(of: reference) else { return false }
        guard let list = file.resolved(page["Annots"]).flatMap(PDFScanner.elements) else { return page["Annots"] == nil }
        var objects: [(reference: PDFStructure.Reference, matrix: CGAffineTransform, look: PDFStructure.Reference)] = []
        var others: [Data] = []
        for value in list {
            if let object = PDFStructure.Reference(value), let annotation = file.dictionary(of: object), isObject(annotation),
               let look = look(of: annotation, in: file) {
                objects.append((object, look.matrix, look.reference))
            } else {
                others.append(value)
            }
        }
        guard !objects.isEmpty else { return true }

        // The looks get names among what the page's content can draw.
        guard var resources = inherited("Resources", by: page, in: file).map({ PDFRawDictionary($0) }) ?? PDFRawDictionary(),
              var drawings = resources["XObject"].map({ file.resolved($0).flatMap(PDFRawDictionary.init) }) ?? PDFRawDictionary(),
              let content = contentStreams(of: page, in: file) else { return false }
        var number = 1
        // The page's own content is closed off first: what it left set must not reach the objects.
        var drawing = "Q\n"
        for object in objects {
            while drawings["\(drawingName)\(number)"] != nil { number += 1 }
            let name = "\(drawingName)\(number)"
            drawings.set(name, to: object.look.written)
            drawing += "q \(object.matrix.written) cm /\(name) Do Q\n"
        }
        resources.set("XObject", to: drawings.written)
        page.set("Resources", to: resources.written)

        let before = save.newReference(), after = save.newReference()
        guard save.set(before, to: PDFRawDictionary().written, stream: Data("q\n".utf8)),
              save.set(after, to: PDFRawDictionary().written, stream: Data(drawing.utf8)) else { return false }
        page.set("Contents", to: array([before.written] + content + [after.written]))
        page.set("Annots", to: array(others))

        var kept = PDFRawDictionary(), piece = PDFRawDictionary()
        kept.set("Before", to: before.written)
        kept.set("After", to: after.written)
        kept.set("Objects", to: array(objects.map(\.reference.written)))
        let now = AppendedSave.text(AppendedSave.date(.now))
        piece.set("LastModified", to: now)
        piece.set("Private", to: kept.written)
        // The data of other apps stays beside it.
        var pieces = file.resolved(page["PieceInfo"]).flatMap(PDFRawDictionary.init) ?? PDFRawDictionary()
        pieces.set(pieceName, to: piece.written)
        page.set("PieceInfo", to: pieces.written)
        page.set("LastModified", to: now)
        return save.set(reference, to: page.written)
    }

    /// Whether an annotation in a file is a page object, in its own object.
    private static func isObject(_ annotation: PDFRawDictionary) -> Bool {
        annotation.name("Subtype") == "Stamp" && annotation[String(PageObject.markerKey.rawValue.dropFirst())] != nil
    }

    /// The stream that draws an annotation, and where it goes on the page (ISO 32000, 12.5.5): the box it is
    /// drawn in, turned by its matrix, is stretched to the annotation's rectangle.
    private static func look(of annotation: PDFRawDictionary, in file: PDFStructure) -> (reference: PDFStructure.Reference, matrix: CGAffineTransform)? {
        guard let looks = file.resolved(annotation["AP"]).flatMap(PDFRawDictionary.init), let reference = looks.reference("N"),
              let matrix = matrix(fitting: reference, into: annotation, in: file) else { return nil }
        return (reference, matrix)
    }

    /// How a Form is shown as the look of an annotation: moved and stretched to its place on the page.
    static func matrix(fitting reference: PDFStructure.Reference, into annotation: PDFRawDictionary, in file: PDFStructure) -> CGAffineTransform? {
        guard let object = file.object(reference), object.stream != nil, let form = PDFRawDictionary(object.value),
              form.name("Subtype") == "Form",
              let place = rect(of: annotation, in: file), let box = numbers(form["BBox"], count: 4, in: file) else { return nil }
        var matrix = CGAffineTransform.identity
        if let entry = form["Matrix"] {
            guard let m = numbers(entry, count: 6, in: file) else { return nil }
            matrix = CGAffineTransform(a: m[0], b: m[1], c: m[2], d: m[3], tx: m[4], ty: m[5])
        }
        let drawn = CGRect(from: CGPoint(x: box[0], y: box[1]), to: CGPoint(x: box[2], y: box[3])).applying(matrix)
        guard drawn.width > 0, drawn.height > 0 else { return nil }
        let scale = (x: place.width / drawn.width, y: place.height / drawn.height)
        return CGAffineTransform(a: scale.x, b: 0, c: 0, d: scale.y, tx: place.minX - drawn.minX * scale.x, ty: place.minY - drawn.minY * scale.y)
    }

    /// The place of an annotation on its page.
    static func rect(of annotation: PDFRawDictionary, in file: PDFStructure) -> CGRect? {
        numbers(annotation["Rect"], count: 4, in: file).map { CGRect(from: CGPoint(x: $0[0], y: $0[1]), to: CGPoint(x: $0[2], y: $0[3])) }
    }

    private static func numbers(_ value: Data?, count: Int, in file: PDFStructure) -> [CGFloat]? {
        guard let elements = file.resolved(value).flatMap(PDFScanner.elements) else { return nil }
        let numbers = elements.compactMap { Double(String(decoding: $0, as: UTF8.self)) }.filter(\.isFinite)
        return numbers.count == count && elements.count == count ? numbers.map { CGFloat($0) } : nil
    }

    /// An entry of a page, or of the nearest group of pages above it that has one.
    private static func inherited(_ key: String, by page: PDFRawDictionary, in file: PDFStructure) -> Data? {
        var node = page
        for _ in 0..<deepestPage {
            if let value = file.resolved(node[key]) { return value }
            guard let parent = node.reference("Parent").flatMap(file.dictionary) else { return nil }
            node = parent
        }
        return nil
    }

    /// The streams of a page's content, each a reference. Nil when they cannot be read.
    private static func contentStreams(of page: PDFRawDictionary, in file: PDFStructure) -> [Data]? {
        guard let contents = page["Contents"] else { return [] }
        if let streams = PDFScanner.elements(of: contents) { return streams }
        guard let object = PDFStructure.Reference(contents).flatMap(file.object) else { return nil }
        return object.stream != nil ? [contents] : PDFScanner.elements(of: object.value)
    }

    private static func array(_ elements: [Data]) -> Data {
        Data("[".utf8) + Data(elements.joined(separator: Data(" ".utf8))) + Data("]".utf8)
    }

    // MARK: Opening

    /// The file as it is edited, with the page objects on their pages again. The same bytes when it has none,
    /// or needs a password to be read.
    static func liftedOut(_ contents: Data) -> Data {
        guard contents.range(of: Data("/\(pieceName)".utf8)) != nil, let file = PDFStructure(contents),
              let pages = file.pages() else { return contents }
        var save = AppendedSave(to: file)
        for page in pages {
            // One that was changed by another app stays as it is; the others are lifted all the same.
            guard liftObjects(ofPage: page, in: &save) else { return contents }
        }
        return checked(save, instead: contents, password: "")
    }

    private static func liftObjects(ofPage reference: PDFStructure.Reference, in save: inout AppendedSave) -> Bool {
        let file = save.file
        guard var page = file.dictionary(of: reference), var pieces = file.resolved(page["PieceInfo"]).flatMap(PDFRawDictionary.init),
              let piece = file.resolved(pieces[pieceName]).flatMap(PDFRawDictionary.init),
              let kept = file.resolved(piece["Private"]).flatMap(PDFRawDictionary.init),
              let before = kept.reference("Before"), let after = kept.reference("After"),
              let objects = file.resolved(kept["Objects"]).flatMap(PDFScanner.elements)?.map(PDFStructure.Reference.init),
              var content = contentStreams(of: page, in: file)?.map(PDFStructure.Reference.init),
              // Both streams are where they were put: the first and the last of the page's content.
              content.count >= 2, content.first == before, content.last == after else { return true }
        let annotations = objects.map { $0.flatMap(file.dictionary) }
        guard !objects.isEmpty, annotations.allSatisfy({ $0.map(isObject) ?? false }), !content.contains(nil) else { return true }
        content.removeFirst()
        content.removeLast()

        let looks = Set(annotations.compactMap { $0.flatMap { look(of: $0, in: file)?.reference } })
        if var resources = file.resolved(page["Resources"]).flatMap(PDFRawDictionary.init),
           var drawings = file.resolved(resources["XObject"]).flatMap(PDFRawDictionary.init) {
            drawings.remove(Set(drawings.entries.map(\.key).filter { key in
                key.hasPrefix(drawingName) && drawings.reference(key).map(looks.contains) ?? false
            }))
            resources.set("XObject", to: drawings.written)
            page.set("Resources", to: resources.written)
        }
        page.set("Contents", to: array(content.compactMap { $0?.written }))
        // They lie on the page and under its annotations, as they did.
        let others = file.resolved(page["Annots"]).flatMap(PDFScanner.elements) ?? []
        page.set("Annots", to: array(objects.compactMap { $0?.written } + others))
        pieces.remove([pieceName])
        if pieces.entries.isEmpty { page.remove(["PieceInfo"]) } else { page.set("PieceInfo", to: pieces.written) }
        return save.set(reference, to: page.written)
    }

    // MARK: Both

    /// The file with what was added, if it opens with the same pages.
    private static func checked(_ save: AppendedSave, instead contents: Data, password: String) -> Data {
        guard !save.isEmpty, let data = save.data(), let pages = save.file.pages(),
              PDFStructure(data, password: password)?.pages() == pages, let document = PDFDocument(data: data),
              !document.isLocked || document.unlock(withPassword: password), document.pageCount == pages.count else { return contents }
        return data
    }
}

extension CGAffineTransform {
    /// The six numbers the operator `cm` takes.
    var written: String { [a, b, c, d, tx, ty].map(PDFScanner.number).joined(separator: " ") }
}
