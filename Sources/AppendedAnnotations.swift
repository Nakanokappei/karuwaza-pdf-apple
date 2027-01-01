import CryptoKit
import Foundation
import PDFKit

/// What was done to the annotations of one page since the file was read.
struct PageAnnotationChanges {
    /// The number of the page in the document as it is now.
    let pageIndex: Int
    /// The annotations the page has now, and the place each had in the file, or nil for one that was added. On an
    /// inserted page, those that came with it count as being in the file.
    let annotations: [PDFAnnotation]
    let now: [Int?]
    /// The places in the file of those changed where they are, and of those taken off the page.
    let changed: Set<Int>
    let removed: Set<Int>
    /// The annotations as they were read, by their places in the file.
    let before: [PDFAnnotation]
    /// The kind and the text of the annotations the page has now, to compare with what was written.
    let kinds: [String]
    let contents: [String]
    /// Where in this list the pop-up of each annotation is, if it is on the page.
    let popups: [Int?]
    /// The look each annotation the page has now gets in the file.
    let looks: [Look]

    enum Look {
        /// The one it has in the file, or none if it has none there.
        case asInFile
        case drawn(AnnotationLook)
        /// The one an added annotation was made with here, or one drawn by PDFKit: of an annotation neither this app
        /// nor AnnotationLook draws, such as a text box of another app in another color, or one from another file.
        case brought(QuartzLook)

        /// The look of `annotation`. `before` is the annotation as it was read, if the file has it.
        init(of annotation: PDFAnnotation, before: PDFAnnotation?) {
            if annotation.hasAppearanceStream {
                // PDFKit drops the look that came with the file once the color or the size is changed, and shows
                // the annotation as it draws it itself.
                self = before != nil ? .asInFile : (annotation.quartzLook ?? QuartzLook(of: annotation)).map(Self.brought) ?? .asInFile
                return
            }
            let hadNone = before.map { !$0.hasAppearanceStream } ?? false
            if let look = AnnotationLook(of: annotation) {
                self = hadNone && before.flatMap(AnnotationLook.init(of:))?.isAlike(look) == true ? .asInFile : .drawn(look)
            } else if let look = QuartzLook(of: annotation) {
                self = hadNone && before.map({ look.isLook(of: $0, movedTo: annotation.bounds.origin) }) == true ? .asInFile : .brought(look)
            } else {
                self = .asInFile
            }
        }
    }

    var isEmpty: Bool { changed.isEmpty && removed.isEmpty && !now.contains(nil) && savedPlaces == places }

    /// The place of each annotation in the file, with the added ones behind those that were there.
    fileprivate var places: [Int] {
        var next = now.count { $0 != nil } + removed.count
        return now.map { place in
            if let place { return place }
            defer { next += 1 }
            return next
        }
    }

    /// The place each annotation gets in the saved file. They share out their places as they lie on the page;
    /// only a form field keeps its own (`StackingOrder`).
    fileprivate var savedPlaces: [Int] {
        var result = places
        let ordered = now.indices.filter { kinds[$0] != "Widget" }
        for (index, place) in zip(ordered, ordered.map { result[$0] }.sorted()) { result[index] = place }
        return result
    }

    /// The annotations in the order of the saved file.
    private var savedOrder: [Int] {
        let places = savedPlaces
        return now.indices.sorted { places[$0] < places[$1] }
    }

    /// Whether the written document has these annotations on the page.
    func areIn(_ written: PDFDocument) -> Bool {
        guard let annotations = written.page(at: pageIndex)?.annotations, annotations.count == now.count else { return false }
        return zip(annotations, savedOrder).allSatisfy { annotation, index in
            // A pop-up without a text of its own reads as its note's.
            annotation.type ?? "" == kinds[index]
                && (annotation.contents ?? "" == contents[index] || kinds[index] == "Popup" && contents[index].isEmpty)
        }
    }
}

/// Adds added and changed annotations to the file. Their entries are made from what PDFKit tells of them
/// (AnnotationEntries.swift), and their looks are written here (AnnotationLook.swift) or taken from Quartz (QuartzLook.swift).
///
/// A changed annotation keeps its object in the file, with every entry PDFKit does not know (who it
/// answers, its name). Only the entries are written that are different for the annotation as it was read and as it is now.
enum AppendedAnnotations {
    /// Where a link leads is never changed here, and the file may say it in other words, such as by a name.
    private static let neverChanged: Set<String> = ["Dest", "A"]

    /// Adds the changes. `pages` are the pages in the file, in the order of the document, and `leading` tells how a place
    /// in the document is written. False when an annotation cannot be found again in the file.
    static func add(_ changes: [PageAnnotationChanges], pages: [PDFStructure.Reference], leading: (PDFDestination) -> Data?, to save: inout AppendedSave) -> Bool {
        // What the looks of added annotations have in common.
        var parts: [Data: PDFStructure.Reference] = [:]
        for change in changes {
            let index = change.pageIndex
            guard let page = save.dictionary(of: pages[index]), let inFile = annotations(of: page, in: save),
                  change.now.compactMap({ $0 }).allSatisfy({ $0 < inFile.count }), inFile.count == change.before.count,
                  inFile.count == change.now.compactMap({ $0 }).count + change.removed.count else { return false }
            // First every annotation of the page gets its reference, as they may lead to each other.
            var references: [Int: PDFStructure.Reference] = [:]
            for (place, placeInFile) in change.now.enumerated() {
                // An annotation written into the page itself gets an object of its own when it changes.
                let isWritten = placeInFile.map(change.changed.contains) ?? true
                references[place] = placeInFile.flatMap { PDFStructure.Reference(inFile[$0]) } ?? (isWritten ? save.newReference() : nil)
            }

            let removed = Set(change.removed.compactMap { PDFStructure.Reference(inFile[$0]) })
            let onPage = Set(inFile.compactMap(PDFStructure.Reference.init))
            var written = inFile
            for (place, annotation) in change.annotations.enumerated() {
                guard let placeInFile = change.now[place] else {
                    guard let reference = references[place], change.kinds[place] != "Widget" else { return false }
                    var result = PDFRawDictionary()
                    for (key, value) in AnnotationEntries(of: annotation, leading: leading).values { result.append(key: key, writtenKey: AnnotationEntries.name(key), value: value) }
                    switch change.looks[place] {
                    case let .drawn(look): guard add(look, to: &result, in: &save) else { return false }
                    case let .brought(look): guard look.add(to: &result, sharing: &parts, in: &save) else { return false }
                    case .asInFile: break
                    }
                    result.set("P", to: pages[index].written)
                    if let popup = change.popups[place].flatMap({ references[$0] }) { result.set("Popup", to: popup.written) }
                    if let note = change.popups.firstIndex(of: place).flatMap({ references[$0] }) { result.set("Parent", to: note.written) }
                    guard save.set(reference, to: result.written) else { return false }
                    written.append(reference.written)
                    continue
                }

                guard var result = save.resolved(inFile[placeInFile]).flatMap(PDFRawDictionary.init) else { return false }
                var isChanged = false
                if change.changed.contains(placeInFile) {
                    guard let kind = result.name("Subtype"), kind == change.kinds[place], kind == change.before[placeInFile].type else { return false }
                    let new = AnnotationEntries(of: annotation), old = AnnotationEntries(of: change.before[placeInFile])
                    let keys = Set((new.values + old.values).map(\.key)).subtracting(neverChanged).filter { new[$0] != old[$0] }
                    let isDrawnAnew = switch change.looks[place] {
                    case .asInFile: false
                    case let .drawn(look): !has(look, result, in: save.file)
                    case .brought: true
                    }
                    // Changed and changed back, only the time differs.
                    if !keys.subtracting(["M"]).isEmpty || isDrawnAnew {
                        isChanged = true
                        switch change.looks[place] {
                        case let .drawn(look) where isDrawnAnew: guard add(look, to: &result, in: &save) else { return false }
                        case let .brought(look): guard look.add(to: &result, sharing: &parts, in: &save) else { return false }
                        default: break
                        }
                        for key in keys {
                            if let value = new[key] { result.set(key, writtenKey: AnnotationEntries.name(key), to: value) } else { result.remove([key]) }
                        }
                        // The same text with its fonts, which other apps would go on showing.
                        if keys.contains("Contents") {
                            result.remove(["RC"])
                            // So has a pop-up on no page, which PDFKit made in an earlier save.
                            if let popup = result.reference("Popup"), !onPage.contains(popup) { result.remove(["Popup"]) }
                        }
                    }
                }
                // Nothing leads to an annotation that was removed: a reply to it becomes a comment of its own.
                for (key, together) in [("Popup", ["Popup"]), ("IRT", ["IRT", "RT"])] as [(String, Set<String>)] {
                    guard let target = result.reference(key), removed.contains(target) else { continue }
                    result.remove(together)
                    isChanged = true
                }
                if result["Popup"] == nil, let popup = change.popups[place],
                   isChanged || change.now[popup] == nil, let reference = references[popup] {
                    result.set("Popup", to: reference.written)
                    isChanged = true
                }
                guard isChanged else { continue }
                if let reference = references[place] {
                    guard save.set(reference, to: result.written) else { return false }
                    written[placeInFile] = reference.written
                } else {
                    written[placeInFile] = result.written
                }
            }

            // What was added is at the end of `written`; now everything gets its place.
            var ordered = written
            for (place, savedPlace) in zip(change.places, change.savedPlaces) { ordered[savedPlace] = written[place] }
            let list = ordered.enumerated().filter { !change.removed.contains($0.offset) }.map(\.element)
            guard list != inFile else { continue }
            // The list is written into the page, also where it was an object, which pages may share.
            var result = page
            result.set("Annots", to: Data("[".utf8) + Data(list.joined(separator: Data(" ".utf8))) + Data("]".utf8))
            guard save.set(pages[index], to: result.written) else { return false }
        }
        return true
    }

    /// Gives an annotation this look and no other, such as one for the moment it is clicked.
    private static func add(_ look: AnnotationLook, to annotation: inout PDFRawDictionary, in save: inout AppendedSave) -> Bool {
        let reference = save.newReference(), form = look.form
        var looks = PDFRawDictionary()
        looks.set("N", to: reference.written)
        annotation.set("AP", to: looks.written)
        return save.set(reference, to: form.dictionary.written, stream: form.content)
    }

    /// Whether an annotation in the file has this look already, as after a change that was taken back.
    private static func has(_ look: AnnotationLook, _ annotation: PDFRawDictionary, in file: PDFStructure) -> Bool {
        guard let looks = file.resolved(annotation["AP"]).flatMap(PDFRawDictionary.init), looks.entries.count == 1,
              let form = looks.reference("N").flatMap(file.object), var dictionary = PDFRawDictionary(form.value) else { return false }
        dictionary.remove(["Length"])
        let new = look.form
        return dictionary.written == new.dictionary.written && form.stream == new.content
    }

    /// The annotations of a page, each a reference or, seldom, the dictionary itself.
    private static func annotations(of page: PDFRawDictionary, in save: AppendedSave) -> [Data]? {
        guard let list = page["Annots"] else { return [] }
        return save.resolved(list).flatMap(PDFScanner.elements)
    }
}

extension AnnotationLook {
    /// The look an annotation has on its page, or nil for a kind that is not drawn here. Nor is one whose file says
    /// nothing of its color, which the property does not allow for: PDFKit has colors of its own for these.
    fileprivate init?(of annotation: PDFAnnotation) {
        guard let paint = annotation.value(forAnnotationKey: .color) as? PlatformColor else { return nil }
        /// The places of a markup's text, measured from its bounds.
        func textPlaces() -> [TextPlace] {
            let bounds = annotation.bounds
            // Not `quadrilateralPoints`, which answers for the page view (MarkupLineFix.swift).
            let points = (annotation.value(forAnnotationKey: .quadPoints) as? [NSValue])?.map(\.quadPoint) ?? ViewerModel.quadPoints(of: bounds)
            return TextPlace.places(points.map { CGPoint(x: $0.x - bounds.minX, y: $0.y - bounds.minY) })
        }
        let shape: Shape
        switch annotation.type {
        case "Highlight": shape = .highlight(textPlaces())
        case "Underline": shape = .underline(textPlaces())
        case "StrikeOut": shape = .strikeOut(textPlaces())
        case "Ink": shape = .ink((annotation.paths ?? []).map(\.cgPath))
        case "Square": shape = .square
        case "Circle": shape = .circle
        case "Line": shape = .line(from: annotation.startPoint, to: annotation.endPoint,
                                   startStyle: .init(annotation.startLineStyle), endStyle: .init(annotation.endLineStyle))
        case "Text": shape = .note(.init(annotation.iconType))
        default: return nil
        }
        self.init(size: annotation.bounds.size, shape: shape)
        color = Paint(paint)
        interiorColor = annotation.interiorColor.flatMap(Paint.init)
        if let border = annotation.border {
            // PDFKit draws a line also where the file asks for none, and so it is on the page.
            if border.lineWidth > 0 { lineWidth = border.lineWidth }
            if border.style == .dashed { dashes = (border.dashPattern ?? []).compactMap { ($0 as? NSNumber).map { CGFloat($0.doubleValue) } } }
        }
    }
}

extension AnnotationLook.LineEnd {
    fileprivate init(_ style: PDFLineStyle) {
        self = switch style {
        case .square: .square
        case .circle: .circle
        case .diamond: .diamond
        case .openArrow: .openArrow
        case .closedArrow: .closedArrow
        default: .none
        }
    }
}

extension AnnotationLook.Icon {
    fileprivate init(_ type: PDFTextAnnotationIconType) {
        self = switch type {
        case .comment: .comment
        case .key: .key
        case .help: .help
        case .newParagraph: .newParagraph
        case .paragraph: .paragraph
        case .insert: .insert
        default: .note
        }
    }
}

extension AnnotationLook.Paint {
    /// The numbers PDFKit writes in `/C`, whatever color space they are of.
    init?(_ color: PlatformColor) {
        // The last one is the opacity. A pattern has no others.
        guard let numbers = color.cgColor.components, numbers.count > 1 else { return nil }
        self.init(components: Array(numbers.dropLast()), opacity: numbers[numbers.count - 1])
    }
}

/// Values spelled in one way only, so that those of two files can be compared: PDFKit breaks lines and orders
/// entries as it comes. A digest of what is referred to stands for each reference, as the objects of the files
/// have other numbers. Other annotations and pages are only named.
final class Spelling {
    private let structure: PDFStructure
    /// An object is spelled out once, however often it is referred to: a file could make that endless.
    private var digests: [PDFStructure.Reference: Data] = [:]
    /// The objects being spelled out, each referring to the next.
    private var open: Set<PDFStructure.Reference> = []
    /// Against a file made to exhaust the stack.
    private static let longestChain = 64

    init(_ structure: PDFStructure) { self.structure = structure }

    /// Whether the value says the same as another file's; nil when that cannot be told.
    func isAlike(_ value: Data?, _ other: Spelling, _ otherValue: Data?) -> Bool? {
        guard let value, let otherValue else { return value == nil && otherValue == nil }
        guard let spelled = spelled(value), let otherSpelled = other.spelled(otherValue) else { return nil }
        return spelled == otherSpelled
    }

    private func spelled(_ value: Data) -> Data? {
        if let dictionary = PDFRawDictionary(value) {
            var result = Data("<<".utf8)
            for (key, _, value) in dictionary.entries.sorted(by: { $0.key < $1.key }) {
                guard let value = spelled(value) else { return nil }
                result += Data("/\(key) ".utf8) + value
            }
            return result + Data(">>".utf8)
        }
        if let elements = PDFScanner.elements(of: value) {
            var result = Data("[".utf8)
            for element in elements {
                guard let element = spelled(element) else { return nil }
                result += element + Data(" ".utf8)
            }
            return result + Data("]".utf8)
        }
        if let reference = PDFStructure.Reference(value) { return digest(reference) }
        var scanner = PDFScanner(value, at: 0)
        return scanner.string().map(PDFScanner.literal) ?? value
    }

    /// The same for two objects that say the same, with all they refer to. Nil when that cannot be told.
    func digest(_ reference: PDFStructure.Reference) -> Data? {
        if let known = digests[reference] { return known }
        if open.contains(reference) { return Data("(again)".utf8) }
        guard open.count < Self.longestChain else { return nil }
        guard let object = structure.object(reference) else { return Data("null".utf8) }
        if let type = PDFRawDictionary(object.value)?.name("Type"), ["Annot", "Page", "Pages"].contains(type) {
            return Data("(\(type))".utf8)
        }
        open.insert(reference)
        defer { open.remove(reference) }
        guard var content = spelled(object.value) else { return nil }
        if let stream = object.stream { content += Data(SHA256.hash(data: stream)) }
        let digest = Data("(\(SHA256.hash(data: content).map(PDFScanner.hexadecimal).joined()))".utf8)
        digests[reference] = digest
        return digest
    }
}

/// Copies values of one PDF into another together with all the objects they refer to.
struct ObjectCopier {
    let source: PDFStructure
    /// The references that stand in the file for those of the source. An object is copied once.
    var copies: [PDFStructure.Reference: PDFStructure.Reference] = [:]
    /// The objects referred to that still have to be copied.
    private var pending: [PDFStructure.Reference] = []
    /// What is in the file already, by its content (`Spelling`), where objects of several sources are to be shared.
    private(set) var parts: [Data: PDFStructure.Reference] = [:]
    private var spelling: Spelling?

    /// The layers of the source, which need not say themselves what they are.
    private let layers: Set<PDFStructure.Reference>

    init(source: PDFStructure) {
        (self.source, spelling) = (source, nil)
        let catalog = source.trailer.reference("Root").flatMap(source.dictionary)
        let properties = source.resolved(catalog?["OCProperties"]).flatMap(PDFRawDictionary.init)
        layers = Set(source.resolved(properties?["OCGs"]).flatMap(PDFScanner.elements)?.compactMap(PDFStructure.Reference.init) ?? [])
    }

    /// Copies no object that is among `parts`, and adds to them those it copies.
    init(source: PDFStructure, sharing parts: [Data: PDFStructure.Reference]) {
        self.init(source: source)
        (self.parts, spelling) = (parts, Spelling(source))
    }

    /// What belongs to a document as a whole, or to what is not seen of it, and does not come along with a page.
    private static let leadingOut: Set<String> = ["Catalog", "Pages", "Page", "OCG", "OCMD", "StructTreeRoot", "StructElem", "EmbeddedFile"]
    /// What a stream has besides its content that belongs to the document it is from or to another app. Its length is
    /// written anew.
    private static let leftBehind: Set<String> = ["Length", "StructParent", "StructParents", "PieceInfo", "Metadata", "LastModified", "AF"]
    /// The objects found by `canCopy` not to lead out.
    private var checked: Set<PDFStructure.Reference> = []

    /// An object as it is copied. Nil when it leads out of the pages, or cannot be read.
    private func copied(_ reference: PDFStructure.Reference) -> (value: Data, stream: Data?)? {
        guard !layers.contains(reference), let object = source.object(reference) else { return nil }
        guard var dictionary = PDFRawDictionary(object.value) else { return object }
        if dictionary.name("Type").map(Self.leadingOut.contains) ?? false || dictionary.name("S") == "JavaScript" { return nil }
        guard let stream = object.stream else { return object }
        dictionary.remove(Self.leftBehind)
        return (dictionary.written, stream)
    }

    /// Whether everything the value refers to can be copied.
    mutating func canCopy(_ value: Data) -> Bool {
        var pending: [PDFStructure.Reference] = [], visited: Set<PDFStructure.Reference> = []
        func look(at value: Data) -> Bool { PDFScanner.rewriting(value, reference: { pending.append($0); return $1 }) != nil }
        guard look(at: value) else { return false }
        while let reference = pending.popLast() {
            guard copies[reference] == nil, !checked.contains(reference), source.has(reference), visited.insert(reference).inserted else { continue }
            guard let object = copied(reference), look(at: object.value) else { return false }
        }
        checked.formUnion(visited)
        return true
    }

    /// The value with references into the file. What they lead to is copied by `finish`.
    mutating func copy(_ value: Data, to save: inout AppendedSave) -> Data? {
        PDFScanner.rewriting(value, reference: { reference, _ in
            if let copy = copies[reference] { return copy.written }
            // A file may refer to what it does not have, which stands for nothing.
            guard source.has(reference) else { return Data("null".utf8) }
            let content = spelling?.digest(reference)
            if let content, let part = parts[content] {
                copies[reference] = part
                return part.written
            }
            let new = save.newReference()
            if let content { parts[content] = new }
            copies[reference] = new
            pending.append(reference)
            return new.written
        })
    }

    /// Copies the objects referred to, and those that they refer to. False when one leads out of the
    /// pages into the document as a whole.
    mutating func finish(_ save: inout AppendedSave) -> Bool {
        while let reference = pending.popLast() {
            guard let object = copied(reference), let new = copies[reference], let value = copy(object.value, to: &save),
                  save.set(new, to: value, stream: object.stream) else { return false }
        }
        return true
    }
}
