import CoreGraphics
import CryptoKit
import Foundation
import PDFKit

/// The look (`/AP` `/N`) of an annotation that brings a drawing of its own: what Fill In places, sticky notes,
/// callouts, insertion marks and page objects (FillInStamp.make); and of a form field with text (FormFieldLook.swift).
///
/// It is drawn with Core Graphics as the only page of a PDF. What Quartz writes for a page, its content and the
/// resources that needs, is all that a Form has too, so it is taken over as it is: the letters stay text, with the
/// font Quartz embedded, and pictures keep their pixels. PDFKit has no part in it. AnnotationLook.swift writes the
/// looks of annotations without text.
final class QuartzLook {
    /// The PDF with the drawing, for the objects its resources lead to.
    private let drawn: PDFStructure
    private let form: PDFRawDictionary
    private let content: Data

    /// Draws into an area of this size whose corner is at zero. Nil when Quartz does not write it as expected.
    init?(size: CGSize, drawing: (CGContext, CGRect) -> Void) {
        let area = CGRect(origin: .zero, size: size)
        guard let pdf = NewPDF() else { return nil }
        pdf.addPage(mediaBox: area) { drawing($0, area) }
        guard let drawn = PDFStructure(Self.withOwnFontTags(pdf.finishedContents())), let pages = drawn.pages(), pages.count == 1,
              let page = drawn.dictionary(of: pages[0]), let resources = page["Resources"],
              let stream = page.reference("Contents").flatMap(drawn.object), let content = stream.stream,
              let encoding = PDFRawDictionary(stream.value) else { return nil }
        var form = PDFRawDictionary()
        form.set("Type", to: Data("/XObject".utf8))
        form.set("Subtype", to: Data("/Form".utf8))
        // What reaches out of it is cut off.
        form.set("BBox", to: Data("[0 0 \(PDFScanner.number(size.width)) \(PDFScanner.number(size.height))]".utf8))
        form.set("Resources", to: resources)
        for key in ["Filter", "DecodeParms"] {
            if let value = encoding[key] { form.set(key, to: value) }
        }
        (self.drawn, self.form, self.content) = (drawn, form, content)
    }

    /// The PDF with other names for its embedded fonts. A font with only some of its letters has six capitals
    /// before its name, and no two in a file may have the same, but Quartz starts with the same ones in every PDF. Here
    /// they come from the font's data, so that only fonts with the same letters are named alike.
    private static func withOwnFontTags(_ contents: Data) -> Data {
        guard let file = PDFStructure(contents) else { return contents }
        var result = contents
        for number in 1..<file.firstUnusedNumber {
            guard let descriptor = file.dictionary(of: .init(number: number, generation: 0)), let name = descriptor["FontName"],
                  name.count > 8, name[name.startIndex + 7] == UInt8(ascii: "+"),
                  let font = ["FontFile", "FontFile2", "FontFile3"].compactMap(descriptor.reference).first.flatMap(file.object)?.stream else { continue }
            let tag = SHA256.hash(data: font).prefix(6).map { UInt8(ascii: "A") + $0 % 26 }
            // As long as the one before, so everything stays in its place.
            let newName = Data("/".utf8) + Data(tag) + name.dropFirst(7)
            var place = result.startIndex
            while let found = result.range(of: name, in: place..<result.endIndex) {
                result.replaceSubrange(found, with: newName)
                place = found.upperBound
            }
        }
        return result
    }

    /// Gives an annotation this look and no other. `parts` are the objects that looks added before brought along,
    /// by their content: many marks need the same color space, which is in the file once then. `background` is drawn first.
    func add(to annotation: inout PDFRawDictionary, over background: FormFieldBackground.Placed? = nil,
             sharing parts: inout [Data: PDFStructure.Reference], in save: inout AppendedSave) -> Bool {
        var copier = ObjectCopier(source: drawn, sharing: parts)
        let reference = save.newReference()
        guard var form = copier.copy(form.written, to: &save).flatMap(PDFRawDictionary.init), copier.finish(&save) else { return false }
        parts = copier.parts
        var content = content
        if let background {
            guard let resources = form["Resources"], form.name("Filter") == "FlateDecode", form["DecodeParms"] == nil, let drawing = Flate.decompress(content),
                  var entries = PDFStructure.Reference(resources).map({ save.dictionary(of: $0) }) ?? PDFRawDictionary(resources), entries["XObject"] == nil else { return false }
            var drawings = PDFRawDictionary()
            drawings.set(FormFieldBackground.name, to: background.form.written)
            entries.set("XObject", to: drawings.written)
            form.set("Resources", to: entries.written)
            content = Flate.compress(Data("q \(background.matrix.written) cm /\(FormFieldBackground.name) Do Q\n".utf8) + drawing)
        }
        guard save.set(reference, to: form.written, stream: content) else { return false }
        var looks = PDFRawDictionary()
        looks.set("N", to: reference.written)
        annotation.set("AP", to: looks.written)
        return true
    }

    /// The PDF with this as the look of the only annotation on its first page.
    func given(toAnnotationIn contents: Data) -> Data? {
        guard let file = PDFStructure(contents), let page = file.pages()?.first.flatMap(file.dictionary),
              let list = file.resolved(page["Annots"]).flatMap(PDFScanner.elements), list.count == 1,
              let reference = PDFStructure.Reference(list[0]), var annotation = file.dictionary(of: reference) else { return nil }
        var save = AppendedSave(to: file), parts: [Data: PDFStructure.Reference] = [:]
        guard add(to: &annotation, sharing: &parts, in: &save), save.set(reference, to: annotation.written) else { return nil }
        return save.data()
    }
}

extension PDFAnnotation {
    nonisolated(unsafe) private static var quartzLookKey: UInt8 = 0

    /// The look it was made with here; nil for one read from a file, whose look is in that. PDFKit's copies come
    /// without. It is no longer the annotation's look once PDFKit dropped that (`hasAppearanceStream`).
    var quartzLook: QuartzLook? {
        get { objc_getAssociatedObject(self, &Self.quartzLookKey) as? QuartzLook }
        set { objc_setAssociatedObject(self, &Self.quartzLookKey, newValue, .OBJC_ASSOCIATION_RETAIN) }
    }
}
