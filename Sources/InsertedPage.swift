import Foundation
import PDFKit

/// A page that was inserted, as it is added to the file: copied object by object out of the file it comes from, so its
/// fonts, its text and its pictures are the ones it had there.
///
/// Only what belongs to the page itself comes along: what it draws, its size, and its annotations. What belongs to the
/// other document stays behind: its layers, its structure (tags), scripts, attached files, and what apps keep for
/// themselves. Form fields become fields of the form of this document (`addForms`). A page that draws with layers is drawn
/// again by Quartz, so that what they hide does not come to light.
struct InsertedPage {
    /// The boxes of a page, and how large its unit is.
    private static let boxKeys = ["MediaBox", "CropBox", "BleedBox", "TrimBox", "ArtBox"]
    /// An annotation in the file a page comes from, as it is written there and as PDFKit reads it.
    typealias Annotation = (reference: PDFStructure.Reference?, dictionary: PDFRawDictionary, read: PDFAnnotation)

    /// The annotations of a page in its file. Nil when what PDFKit reads is not what is written there.
    static func annotations(of source: PageSource) -> [Annotation]? {
        guard let file = source.file.structure, source.place < source.file.pages.count,
              let page = file.dictionary(of: source.file.pages[source.place]) else { return nil }
        guard page["Annots"] != nil else { return [] }
        guard let list = file.resolved(page["Annots"]).flatMap(PDFScanner.elements),
              let read = source.file.document?.page(at: source.place)?.annotations, read.count == list.count else { return nil }
        var result: [Annotation] = []
        for (value, annotation) in zip(list, read) {
            guard let dictionary = file.resolved(value).flatMap(PDFRawDictionary.init), dictionary.name("Subtype") == annotation.type else { return nil }
            result.append((PDFStructure.Reference(value), dictionary, annotation))
        }
        return result
    }

    /// The copiers of all files that pages come from, each knowing what it has copied so far.
    struct Copiers {
        private var copiers: [ObjectIdentifier: ObjectCopier] = [:]
        /// What the PDFs Quartz wrote have in common, such as their color space.
        private var parts: [Data: PDFStructure.Reference] = [:]
        /// The forms the fields on inserted pages are from, in the order they come in.
        fileprivate var forms: [Form] = []

        /// What is taken over of the form of one file.
        fileprivate struct Form {
            let file: PageSourceFile
            /// The fields that have others below them, by their place in that file: the ones here, with those copied so far.
            var groups: [PDFStructure.Reference: (copy: PDFStructure.Reference, dictionary: PDFRawDictionary, kids: [Data])] = [:]
            /// The fields at the top.
            var fields: [PDFStructure.Reference] = []
        }

        /// Says where a page of a file will be, before anything that may lead to it is copied.
        mutating func willCopy(_ source: PageSource, to reference: PDFStructure.Reference) {
            guard var copier = copier(for: source.file), source.place < source.file.pages.count else { return }
            copier.copies[source.file.pages[source.place]] = reference
            copiers[ObjectIdentifier(source.file)] = copier
        }

        private func copier(for file: PageSourceFile) -> ObjectCopier? {
            if let known = copiers[ObjectIdentifier(file)] { return known }
            guard let structure = file.structure else { return nil }
            // In another app's file, what looks the same may still be told apart by its place.
            return file.isDrawnHere ? ObjectCopier(source: structure, sharing: parts) : ObjectCopier(source: structure)
        }

        /// Gives a page what the source draws. False, with nothing changed, when that leads out of the page, or cannot be read.
        mutating func setContent(of page: inout PDFRawDictionary, to source: PageSource, _ save: inout AppendedSave) -> Bool {
            let (pageBefore, saveBefore) = (page, save)
            if content(of: &page, from: source, &save) { return true }
            (page, save) = (pageBefore, saveBefore)
            return false
        }

        private mutating func content(of page: inout PDFRawDictionary, from source: PageSource, _ save: inout AppendedSave) -> Bool {
            guard var copier = copier(for: source.file), source.place < source.file.pages.count,
                  let drawn = copier.source.dictionary(of: source.file.pages[source.place]) else { return false }
            let values: [(String, Data?)] = [("Contents", drawn["Contents"]), ("Group", drawn["Group"]),
                                             ("Resources", copier.source.entry("Resources", of: drawn) ?? Data("<< >>".utf8))]
            guard values.allSatisfy({ $0.1.map { copier.canCopy($0) } ?? true }) else { return false }
            for (key, value) in values {
                guard let value else { page.remove([key]); continue }
                guard let copied = copier.copy(value, to: &save) else { return false }
                page.set(key, to: copied)
            }
            guard copier.finish(&save) else { return false }
            keep(copier, of: source.file)
            return true
        }

        fileprivate mutating func withCopier<Result>(for file: PageSourceFile, _ body: (inout ObjectCopier) -> Result?) -> Result? {
            guard var copier = copier(for: file), let result = body(&copier) else { return nil }
            keep(copier, of: file)
            return result
        }

        private mutating func keep(_ copier: ObjectCopier, of file: PageSourceFile) {
            copiers[ObjectIdentifier(file)] = copier
            if file.isDrawnHere { parts.merge(copier.parts) { $1 } }
        }
    }

    /// What is not taken over with a field: its place in the form, and scripts.
    private static let leftOfFields: Set<String> = ["Kids", "Parent", "AA"]

    /// Puts a field on a page into the form: below copies of those it is below in its own, or at the top. False when they do
    /// not hold together.
    private static func addField(_ annotation: Annotation, as new: PDFStructure.Reference, _ result: inout PDFRawDictionary, of file: PageSourceFile,
                                 to forms: inout [Copiers.Form], with copier: inout ObjectCopier, _ save: inout AppendedSave) -> Bool {
        guard let structure = file.structure, let old = annotation.reference, let chain = AppendedForms.fields(above: old, in: structure) else { return false }
        // A signature is one of the other document.
        if chain.lazy.compactMap({ $0.dictionary.name("FT") }).first == "Sig" { result.remove(["V"]) }
        let index = forms.firstIndex { $0.file === file } ?? forms.count
        if index == forms.count { forms.append(.init(file: file)) }
        var kid = new
        for (place, field) in chain.dropFirst().enumerated() {
            guard field.dictionary.name("FT") != "Sig" else { return false }
            let isKnown = forms[index].groups[field.reference] != nil
            if !isKnown {
                var dictionary = PDFRawDictionary()
                for (key, writtenKey, value) in field.dictionary.entries where !leftOfFields.contains(key) {
                    guard copier.canCopy(value), let copied = copier.copy(value, to: &save) else { return false }
                    dictionary.append(key: key, writtenKey: writtenKey, value: copied)
                }
                forms[index].groups[field.reference] = (save.newReference(), dictionary, [])
            }
            guard let group = forms[index].groups[field.reference]?.copy else { return false }
            if place == 0 { result.set("Parent", to: group.written) } else { forms[index].groups[chain[place].reference]?.dictionary.set("Parent", to: group.written) }
            forms[index].groups[field.reference]?.kids.append(kid.written)
            if isKnown { return true }
            kid = group
        }
        forms[index].fields.append(kid)
        return true
    }

    /// The page as it is in the document now, and where it comes from. Without that, what Quartz and PDFKit tell of the
    /// page is all there is.
    let page: PDFPage
    let origin: PDFPage
    /// The annotations to copy. What was done to them since is added behind them (AppendedAnnotations.swift).
    let annotations: [Annotation]

    /// Adds the page. `drawing` is what was drawn for it since, if it was drawn again.
    func add(as reference: PDFStructure.Reference, drawing: PageSource?, with copiers: inout Copiers, to save: inout AppendedSave) -> Bool {
        var result = PDFRawDictionary()
        result.set("Type", to: Data("/Page".utf8))
        setBoxes(of: &result)
        if page.rotation != 0 { result.set("Rotate", to: Data("\(page.rotation)".utf8)) }

        if let drawing {
            guard copiers.setContent(of: &result, to: drawing, &save) else { return false }
        } else if let source = origin.source, copiers.setContent(of: &result, to: source, &save) {
            // As it was in its file.
        } else {
            // Drawn again, only what is seen of it is there.
            guard let drawn = origin.source.flatMap({ $0.file.drawnAgain($0.place) }) ?? origin.pageRef.flatMap(PageSourceFile.drawnAgain),
                  copiers.setContent(of: &result, to: PageSource(file: drawn, place: 0), &save) else { return false }
        }

        if !annotations.isEmpty, let file = origin.source?.file {
            var forms = copiers.forms
            guard let references = copiers.withCopier(for: file, { copyAnnotations(from: file, onto: reference, with: &$0, forms: &forms, to: &save) }) else { return false }
            copiers.forms = forms
            result.set("Annots", to: Data("[".utf8) + Data(references.map(\.written).joined(separator: Data(" ".utf8))) + Data("]".utf8))
        }
        return save.set(reference, to: result.written)
    }

    private func setBoxes(of result: inout PDFRawDictionary) {
        let file = origin.source?.file.structure
        let source = origin.source.flatMap { source in source.place < source.file.pages.count ? file?.dictionary(of: source.file.pages[source.place]) : nil }
        for key in Self.boxKeys {
            // Only the first two may be said by the page tree.
            let value = ["MediaBox", "CropBox"].contains(key) ? source.flatMap { file?.entry(key, of: $0) } : source?[key]
            guard let numbers = file?.resolved(value).flatMap(PDFScanner.elements)?.compactMap({ file?.resolved($0) }), numbers.count == 4,
                  numbers.allSatisfy({ Double(String(decoding: $0, as: UTF8.self)) != nil }) else { continue }
            result.set(key, to: Data("[".utf8) + Data(numbers.joined(separator: Data(" ".utf8))) + Data("]".utf8))
        }
        if result["MediaBox"] == nil {
            for (key, box) in [("MediaBox", PDFDisplayBox.mediaBox), ("CropBox", .cropBox)] {
                let bounds = page.bounds(for: box)
                result.set(key, to: Data("[\([bounds.minX, bounds.minY, bounds.maxX, bounds.maxY].map(PDFScanner.number).joined(separator: " "))]".utf8))
            }
        }
        if let unit = file?.resolved(source?["UserUnit"]), Double(String(decoding: unit, as: UTF8.self)).map({ $0 > 0 }) ?? false { result.set("UserUnit", to: unit) }
    }

    private func copyAnnotations(from file: PageSourceFile, onto page: PDFStructure.Reference, with copier: inout ObjectCopier,
                                 forms: inout [Copiers.Form], to save: inout AppendedSave) -> [PDFStructure.Reference]? {
        // They lead to each other, so each gets its reference first.
        let references = annotations.map { annotation in
            let new = save.newReference()
            if let old = annotation.reference { copier.copies[old] = new }
            return new
        }
        for (annotation, reference) in zip(annotations, references) {
            var result = PDFRawDictionary()
            for (key, writtenKey, value) in annotation.dictionary.entries where !AnnotationEntries.ofItsDocument.contains(key) {
                var value = value
                switch key {
                case "Parent" where annotation.read.type == "Widget": continue
                case "Popup", "Parent", "IRT":
                    guard PDFStructure.Reference(value).map({ copier.copies[$0] != nil }) ?? false else { continue }
                case "Dest":
                    guard let place = Self.place(value, in: file) else { continue }
                    value = place
                case "A":
                    guard annotation.read.type == "Link", let action = Self.action(value, in: file) else { continue }
                    value = action
                default: break
                }
                if copier.canCopy(value) {
                    guard let copied = copier.copy(value, to: &save) else { return nil }
                    result.append(key: key, writtenKey: writtenKey, value: copied)
                } else if key == "AP", let look = QuartzLook(of: annotation.read) {
                    // A look with layers, as PDFKit shows it.
                    var parts: [Data: PDFStructure.Reference] = [:]
                    guard look.add(to: &result, sharing: &parts, in: &save) else { return nil }
                }
            }
            result.set("P", to: page.written)
            if annotation.read.type == "Widget" {
                guard Self.addField(annotation, as: reference, &result, of: file, to: &forms, with: &copier, &save) else { return nil }
            }
            guard save.set(reference, to: result.written) else { return nil }
        }
        return copier.finish(&save) ? references : nil
    }

    /// The place a link leads to, without the name the other document has for it.
    private static func place(_ value: Data, in file: PageSourceFile) -> Data? {
        guard let value = file.structure?.resolved(value) else { return nil }
        return PDFScanner.elements(of: value) != nil ? value : file.place(named: value)
    }

    /// What a link does, if it only leads somewhere: no script, no program, and nothing that follows.
    private static func action(_ value: Data, in file: PageSourceFile) -> Data? {
        guard let action = file.structure?.resolved(value).flatMap(PDFRawDictionary.init), let kind = action.name("S") else { return nil }
        let keys: [String]
        switch kind {
        case "GoTo": keys = ["D"]
        case "GoToR": keys = ["F", "D", "NewWindow"]
        case "URI": keys = ["URI", "IsMap"]
        case "Named": keys = ["N"]
        default: return nil
        }
        var result = PDFRawDictionary()
        result.set("S", to: Data("/\(kind)".utf8))
        for key in keys {
            guard let value = action[key] else { continue }
            if kind == "GoTo" {
                guard let place = place(value, in: file) else { return nil }
                result.set(key, to: place)
            } else if key == "F", var file = file.structure?.resolved(value).flatMap(PDFRawDictionary.init) {
                file.remove(["EF", "RF"])
                result.set(key, to: file.written)
            } else {
                result.set(key, to: value)
            }
        }
        return result.written
    }
}

extension InsertedPage.Copiers {
    /// Adds the fields that came with the pages to the form of the document. A field with a name that is there already gets
    /// another one, as two of one name would be one field. False when it cannot be done.
    mutating func addForms(to save: inout AppendedSave) -> Bool {
        guard !forms.isEmpty else { return true }
        guard AppendedForms.canBeAdded(to: save.file), let root = save.file.trailer.reference("Root"), var catalog = save.dictionary(of: root) else { return false }
        let place = catalog.reference("AcroForm") ?? save.newReference()
        var form = save.resolved(catalog["AcroForm"]).flatMap(PDFRawDictionary.init) ?? PDFRawDictionary()
        var fields = save.resolved(form["Fields"]).flatMap(PDFScanner.elements) ?? []
        var names = AppendedForms.names(of: fields, in: save)
        var resources = save.resolved(form["DR"]).flatMap(PDFRawDictionary.init) ?? PDFRawDictionary()
        var fonts = save.resolved(resources["Font"]).flatMap(PDFRawDictionary.init) ?? PDFRawDictionary()

        for taken in forms {
            for group in taken.groups.values {
                var dictionary = group.dictionary
                dictionary.set("Kids", to: Data("[".utf8) + Data(group.kids.joined(separator: Data(" ".utf8))) + Data("]".utf8))
                guard save.set(group.copy, to: dictionary.written) else { return false }
            }
            let catalog = taken.file.structure.flatMap { file in file.trailer.reference("Root").flatMap(file.dictionary) }
            let source = taken.file.structure?.resolved(catalog?["AcroForm"]).flatMap(PDFRawDictionary.init)
            for field in taken.fields {
                guard var dictionary = save.dictionary(of: field) else { return false }
                // What its own form said for all fields, it says itself.
                for key in ["DA", "Q"] where dictionary[key] == nil {
                    if let value = taken.file.structure?.resolved(source?[key]) { dictionary.set(key, to: value) }
                }
                if let name = AppendedForms.names(of: [field.written], in: save).first {
                    var (new, number) = (name, 2)
                    while !names.insert(new).inserted { (new, number) = ("\(name) \(number)", number + 1) }
                    if new != name { dictionary.set("T", to: AppendedSave.text(new)) }
                }
                guard save.set(field, to: dictionary.written) else { return false }
                fields.append(field.written)
            }
            // The fonts texts are typed in, by the names the fields have for them.
            let list = taken.file.structure?.resolved(source?["DR"]).flatMap(PDFRawDictionary.init)?["Font"]
            for (key, writtenKey, value) in taken.file.structure?.resolved(list).flatMap(PDFRawDictionary.init)?.entries ?? [] where fonts[key] == nil {
                let copied = withCopier(for: taken.file) { copier -> Data? in
                    guard copier.canCopy(value), let copied = copier.copy(value, to: &save), copier.finish(&save) else { return nil }
                    return copied
                }
                if let copied { fonts.set(key, writtenKey: writtenKey, to: copied) }
            }
        }
        if !fonts.entries.isEmpty {
            resources.set("Font", to: fonts.written)
            form.set("DR", to: resources.written)
        }
        form.set("Fields", to: Data("[".utf8) + Data(fields.joined(separator: Data(" ".utf8))) + Data("]".utf8))
        catalog.set("AcroForm", to: place.written)
        return save.set(place, to: form.written) && save.set(root, to: catalog.written)
    }
}

extension PDFPage {
    /// Takes off the pop-ups PDFKit gave the notes when it made this copy of an inserted page, so that its annotations are
    /// those in the file it comes from, in the same order. A page with other annotations is left as it is.
    func removePopupsOfCopy() {
        guard let kinds = source.flatMap(InsertedPage.annotations)?.map(\.read.type), kinds.count < annotations.count else { return }
        var made: [PDFAnnotation] = [], place = 0
        for annotation in annotations {
            if place < kinds.count, annotation.type == kinds[place] { place += 1 } else if annotation.type == "Popup" { made.append(annotation) } else { return }
        }
        if place == kinds.count { made.forEach(removeAnnotation) }
    }
}
