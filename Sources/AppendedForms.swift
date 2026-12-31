import Foundation
import PDFKit

/// A form field on a page that holds something else than in the file. Where a field is on several pages, or a
/// choice has several buttons, each of these is one.
struct FormFieldChange {
    /// The number of the page in the document as it is now, and in the file.
    let pageIndex: Int
    let pageInFile: Int
    /// The place among the annotations of the page, in the document as it is now and in the file.
    let place: Int
    let placeInFile: Int
    let content: Content

    enum Content {
        case text(String)
        /// A check box or a radio button.
        case button(isOn: Bool)
    }
}

/// Adds what was filled into a form to the file. A field keeps its object, with what PDFKit does not know or
/// writes otherwise (its scripts, its name within others, its default). Only what it holds and how that looks is
/// written, and the look is the one PDFKit draws.
///
/// A text that was taken out is not left to this: it would still be readable in the file.
enum AppendedForms {
    /// Whether what is filled in can be added. A form that is in the file a second time as XFA cannot: other apps
    /// would go on showing what that says.
    static func canBeAdded(to file: PDFStructure) -> Bool {
        guard let catalog = file.trailer.reference("Root").flatMap(file.dictionary) else { return false }
        guard let form = catalog["AcroForm"] else { return true }
        return file.resolved(form).flatMap(PDFRawDictionary.init).map { $0["XFA"] == nil } ?? false
    }

    /// Adds the changes. `now` is what PDFKit writes for the document. False when a field cannot be found again.
    static func add(_ changes: [FormFieldChange], from now: PDFStructure, with copier: inout ObjectCopier, to save: inout AppendedSave) -> Bool {
        guard canBeAdded(to: save.file), let pages = save.file.pages(), let nowPages = now.pages() else { return false }
        let off = Data("/Off".utf8)
        /// The buttons that changed, by the field they belong to: how each was and is.
        var buttons: [PDFStructure.Reference: [(before: Data?, now: Data)]] = [:]
        for change in changes {
            guard let inFile = annotations(of: pages[change.pageInFile], in: save.file), change.placeInFile < inFile.count,
                  let onNowPage = annotations(of: nowPages[change.pageIndex], in: now), change.place < onNowPage.count,
                  let reference = PDFStructure.Reference(inFile[change.placeInFile]),
                  let widget = save.file.dictionary(of: reference), widget.name("Subtype") == "Widget",
                  let written = now.resolved(onNowPage[change.place]).flatMap(PDFRawDictionary.init), written.name("Subtype") == "Widget",
                  let field = field(of: reference, in: save.file), var result = save.dictionary(of: reference) else { return false }
            switch change.content {
            case let .text(text):
                guard !text.isEmpty, let look = written["AP"].flatMap({ copier.copy($0, to: &save) }) else { return false }
                result.set("AP", to: look)
                guard save.set(reference, to: result.written), var dictionary = save.dictionary(of: field) else { return false }
                let choice = choice(shownAs: text, for: reference, in: save.file)
                dictionary.set("V", to: AppendedSave.text(choice?.stored ?? text))
                // The same text with its fonts, and the place of the choice: other apps would go on showing those.
                dictionary.remove(["RV", "I"])
                if let choice { dictionary.set("I", to: Data("[\(choice.place)]".utf8)) }
                guard save.set(field, to: dictionary.written) else { return false }
            case let .button(isOn):
                var state = off
                if isOn {
                    // By the name its look has in the file. PDFKit writes one that is not ASCII, as in many Japanese
                    // forms, as another.
                    let looks = save.file.resolved(result["AP"]).flatMap(PDFRawDictionary.init)?["N"]
                    let names = save.file.resolved(looks).flatMap(PDFRawDictionary.init)?.entries.map(\.writtenKey).filter { $0 != off }
                    if let name = names?.first, names?.count == 1 {
                        state = name
                    } else {
                        guard result["AP"] == nil, let name = written["AS"],
                              let look = written["AP"].flatMap({ copier.copy($0, to: &save) }) else { return false }
                        result.set("AP", to: look)
                        state = name
                    }
                }
                buttons[field, default: []].append((result["AS"], state))
                result.set("AS", to: state)
                guard save.set(reference, to: result.written) else { return false }
            }
        }

        for (field, states) in buttons {
            guard var dictionary = save.dictionary(of: field) else { return false }
            if let on = states.first(where: { $0.now != off })?.now {
                dictionary.set("V", to: on)
            } else if dictionary["V"] == nil || states.contains(where: { $0.before == dictionary["V"] }) {
                dictionary.set("V", to: off)
            }
            guard save.set(field, to: dictionary.written) else { return false }
        }
        return true
    }

    private static func annotations(of page: PDFStructure.Reference, in file: PDFStructure) -> [Data]? {
        file.resolved(file.dictionary(of: page)?["Annots"]).flatMap(PDFScanner.elements)
    }

    /// A field on a page and those above it, from the innermost out. Nil when they do not hold together.
    private static func fields(above widget: PDFStructure.Reference, in file: PDFStructure) -> [(reference: PDFStructure.Reference, dictionary: PDFRawDictionary)]? {
        var fields: [(reference: PDFStructure.Reference, dictionary: PDFRawDictionary)] = []
        var next: PDFStructure.Reference? = widget
        while let reference = next {
            guard !fields.contains(where: { $0.reference == reference }), let dictionary = file.dictionary(of: reference) else { return nil }
            fields.append((reference, dictionary))
            next = dictionary.reference("Parent")
        }
        return fields
    }

    /// The object that holds what the field holds: the innermost one with a name.
    private static func field(of widget: PDFStructure.Reference, in file: PDFStructure) -> PDFStructure.Reference? {
        fields(above: widget, in: file)?.first { $0.dictionary["T"] != nil }?.reference
    }

    /// The choice of a field that is shown as this text: its place, and what the file stores for it, which may be
    /// another text. PDFKit itself writes the shown one. Nil for a text that is typed.
    private static func choice(shownAs text: String, for widget: PDFStructure.Reference, in file: PDFStructure) -> (place: Int, stored: String)? {
        guard let options = fields(above: widget, in: file)?.lazy.compactMap({ $0.dictionary["Opt"] }).first,
              let choices = file.resolved(options).flatMap(PDFScanner.elements) else { return nil }
        for (place, choice) in choices.enumerated() {
            // Either the text alone, or what is stored and what is shown.
            let texts = (file.resolved(choice).flatMap(PDFScanner.elements) ?? [choice]).map { value -> String? in
                var scanner = PDFScanner(file.resolved(value) ?? value, at: 0)
                return scanner.string().map(AppendedSave.decoded)
            }
            if texts.last == text, let stored = texts.first { return stored.map { (place, $0) } }
        }
        return nil
    }
}
