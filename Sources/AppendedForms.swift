import Foundation
import PDFKit

/// A form field on a page that holds something else than in the file. Where a field is on several pages, or a
/// choice has several buttons, each of these is one.
struct FormFieldChange {
    /// The number of the page in the file, and the place among its annotations there.
    let pageInFile: Int
    let placeInFile: Int
    let content: Content
    /// What the field looks like now. Nil when that is not known.
    let look: FormFieldLook?

    enum Content {
        case text(String)
        /// A check box or a radio button.
        case button(isOn: Bool)
    }
}

/// Adds what was filled into a form to the file. A field keeps its object, with what PDFKit does not know or
/// writes otherwise (its scripts, its name within others, its default). Only what it holds and how that looks is
/// written, and the look is made by FormFieldLook.swift.
///
/// A text that was taken out would still be readable in the file, which is then written anew (WrittenAnew.swift).
enum AppendedForms {
    /// Whether what is filled in can be added. A form that is in the file a second time as XFA cannot: other apps
    /// would go on showing what that says.
    static func canBeAdded(to file: PDFStructure) -> Bool {
        guard let catalog = file.trailer.reference("Root").flatMap(file.dictionary) else { return false }
        guard let form = catalog["AcroForm"] else { return true }
        return file.resolved(form).flatMap(PDFRawDictionary.init).map { $0["XFA"] == nil } ?? false
    }

    /// Adds the changes. False when a field cannot be found again. Only a file that is then written anew can have a field
    /// emptied, and loses its XFA.
    static func add(_ changes: [FormFieldChange], isWrittenAnew: Bool = false, to save: inout AppendedSave) -> Bool {
        guard isWrittenAnew || canBeAdded(to: save.file), let pages = save.file.pages() else { return false }
        /// What the looks have in common, such as a color space, which is in the file once then.
        var parts: [Data: PDFStructure.Reference] = [:]
        let off = Data("/Off".utf8)
        /// The buttons that changed, by the field they belong to: how each was and is.
        var buttons: [PDFStructure.Reference: [(before: Data?, now: Data)]] = [:]
        for change in changes {
            guard let inFile = annotations(of: pages[change.pageInFile], in: save.file), change.placeInFile < inFile.count,
                  let reference = PDFStructure.Reference(inFile[change.placeInFile]),
                  let widget = save.file.dictionary(of: reference), widget.name("Subtype") == "Widget",
                  let field = field(of: reference, in: save.file), var result = save.dictionary(of: reference) else { return false }
            switch change.content {
            case let .text(text):
                guard isWrittenAnew || !text.isEmpty, let fieldLook = change.look, let found = fieldLook.isTyped ? FormFieldBackground.find(for: widget, in: &save) : .noLook else { return false }
                var background: FormFieldBackground.Placed?, hasLook = true
                switch found {
                case .noLook: hasLook = false
                case .nothing: break
                case let .drawing(placed): background = placed
                }
                guard let look = fieldLook.drawing(isOverBackground: hasLook), look.add(to: &result, over: background, sharing: &parts, in: &save) else { return false }
                guard save.set(reference, to: result.written), var dictionary = save.dictionary(of: field) else { return false }
                if text.isEmpty {
                    // PDFKit writes what a field holds as its default as well. Any other default is the form's own.
                    func said(_ key: String) -> Data? {
                        var scanner = PDFScanner(save.file.resolved(dictionary[key]) ?? Data(), at: 0)
                        return scanner.string()
                    }
                    if said("DV") == said("V") { dictionary.remove(["DV"]) }
                    dictionary.remove(["V", "RV", "I"])
                    guard save.set(field, to: dictionary.written), !(fields(above: field, in: save.file)?.dropFirst().contains { $0.dictionary["V"] != nil } ?? true)
                    else { return false }
                    continue
                }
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
                        // A button without a look gets one, and with it the name PDFKit gives it.
                        guard result["AP"] == nil, let look = change.look else { return false }
                        state = Data("/Yes".utf8)
                        guard add([(state, look.button(isOn: true)), (off, look.button(isOn: false))], to: &result, in: &save) else { return false }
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

    /// Gives a button its looks, each by the name of its state.
    private static func add(_ looks: [(state: Data, look: AnnotationLook?)], to button: inout PDFRawDictionary, in save: inout AppendedSave) -> Bool {
        var states = Data()
        for (state, look) in looks {
            guard let form = look?.form else { return false }
            let reference = save.newReference()
            guard save.set(reference, to: form.dictionary.written, stream: form.content) else { return false }
            states += Data(" ".utf8) + state + Data(" ".utf8) + reference.written
        }
        button.set("AP", to: Data("<< /N <<".utf8) + states + Data(" >> >>".utf8))
        return true
    }

    private static func annotations(of page: PDFStructure.Reference, in file: PDFStructure) -> [Data]? {
        file.resolved(file.dictionary(of: page)?["Annots"]).flatMap(PDFScanner.elements)
    }

    /// The texts of all fields at the top of the form, by which they are told apart.
    static func names(of fields: [Data], in save: AppendedSave) -> Set<String> {
        Set(fields.compactMap { save.resolved($0).flatMap(PDFRawDictionary.init)?["T"] }.compactMap { name in
            var scanner = PDFScanner(save.resolved(name) ?? name, at: 0)
            return scanner.string().map(AppendedSave.decoded)
        })
    }

    /// A field on a page and those above it, from the innermost out. Nil when they do not hold together.
    static func fields(above widget: PDFStructure.Reference, in file: PDFStructure) -> [(reference: PDFStructure.Reference, dictionary: PDFRawDictionary)]? {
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
