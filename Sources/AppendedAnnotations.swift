import CryptoKit
import Foundation
import PDFKit

/// What was done to the annotations of one page since the file was read.
struct PageAnnotationChanges {
    /// The number of the page in the document as it is now, and in the file.
    let pageIndex: Int
    let placeInFile: Int
    /// The corner of the page's media box in the file.
    let corner: CGPoint
    /// The annotations the page has now: the place each had in the file, or nil for one that was added.
    let now: [Int?]
    /// The places in the file of those changed where they are, and of those taken off the page.
    let changed: Set<Int>
    let removed: Set<Int>
    /// The kind and the text of the annotations the page has now, to compare with what was written.
    let kinds: [String]
    let contents: [String]
    /// Where in this list the pop-up of each annotation is, if it is on the page. What PDFKit writes does not
    /// tell: it links notes and pop-ups to copies of each other that are on no page, and such a copy would
    /// keep the text when that is changed.
    let popups: [Int?]

    var isEmpty: Bool { changed.isEmpty && removed.isEmpty && !now.contains(nil) }

    /// The places of the annotations in the saved file: those that were there first, in their old order.
    fileprivate var savedOrder: [Int] {
        let kept = now.indices.filter { now[$0] != nil }.sorted { now[$0]! < now[$1]! }
        return kept + now.indices.filter { now[$0] == nil }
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

/// Takes added and changed annotations out of a PDF that PDFKit wrote and adds them to the file. PDFKit
/// draws the look of an annotation as it writes it, so an annotation added this way looks as it did when
/// PDFKit still wrote the whole file.
///
/// A changed annotation keeps its object in the file, with every entry PDFKit does not know (who it
/// answers, its name). Only the entries are taken over that PDFKit writes differently for the annotation
/// as it was read and as it is now.
enum AppendedAnnotations {
    /// Entries that lead from one annotation to another, or to the page. The file has its own.
    private static let links: Set<String> = ["P", "Popup", "Parent", "IRT"]
    /// The entries whose coordinates PDFKit moves when it writes a page. It puts the corner of every media
    /// box at zero, and leaves the coordinates of the other entries (an ink's strokes) as they were.
    private static let movedEntries: Set<String> = ["Rect", "QuadPoints", "L"]

    /// A page in a file that PDFKit wrote.
    struct WrittenPage {
        let structure: PDFStructure
        let page: PDFStructure.Reference
    }

    /// Adds the changes. `now` is what PDFKit writes for the document as it is; `before`, by page index, what it
    /// writes for the pages as they were read where annotations were changed in place. `pages` are the pages in the
    /// file, in the order of the document. False when an annotation cannot be found again in one of the files.
    static func add(_ changes: [PageAnnotationChanges], from now: (structure: PDFStructure, document: PDFDocument),
                    before: [Int: WrittenPage], pages: [PDFStructure.Reference], with copier: inout ObjectCopier, to save: inout AppendedSave) -> Bool {
        guard let nowPages = now.structure.pages(), pages.count == nowPages.count,
              pages.count == now.document.pageCount else { return false }

        // First every annotation of these pages gets its reference, as they may lead to each other.
        var pagesToWrite: [(change: PageAnnotationChanges, page: PDFRawDictionary, inFile: [Data], now: [Data], references: [Int: PDFStructure.Reference])] = []
        for change in changes {
            let index = change.pageIndex
            guard let page = save.dictionary(of: pages[index]), let inFile = annotations(of: page, in: save.file),
                  let nowPage = now.structure.dictionary(of: nowPages[index]),
                  let nowAnnotations = annotations(of: nowPage, in: now.structure), nowAnnotations.count == change.now.count,
                  change.now.compactMap({ $0 }).allSatisfy({ $0 < inFile.count }),
                  inFile.count == change.now.compactMap({ $0 }).count + change.removed.count else { return false }
            var references: [Int: PDFStructure.Reference] = [:]
            for (place, annotation) in nowAnnotations.enumerated() {
                // An annotation written into the page itself gets an object of its own when it changes.
                let known = change.now[place].flatMap { PDFStructure.Reference(inFile[$0]) }
                let isWritten = change.now[place].map(change.changed.contains) ?? true
                guard let reference = known ?? (isWritten ? save.newReference() : nil) else { continue }
                references[place] = reference
                if let source = PDFStructure.Reference(annotation) { copier.copies[source] = reference }
            }
            pagesToWrite.append((change, page, inFile, nowAnnotations, references))
        }

        let nowSpelling = Spelling(now.structure)
        for (change, page, inFile, nowAnnotations, references) in pagesToWrite {
            let index = change.pageIndex
            guard let nowCorner = now.document.page(at: index)?.bounds(for: .mediaBox).origin else { return false }
            let offset = CGPoint(x: change.corner.x - nowCorner.x, y: change.corner.y - nowCorner.y)
            var beforeAnnotations: [PDFRawDictionary?] = [], beforeSpelling = nowSpelling
            if !change.changed.isEmpty {
                guard let before = before[index], let page = before.structure.dictionary(of: before.page),
                      let list = annotations(of: page, in: before.structure), list.count == inFile.count else { return false }
                beforeAnnotations = list.map { before.structure.resolved($0).flatMap(PDFRawDictionary.init) }
                beforeSpelling = Spelling(before.structure)
            }

            /// An entry of an annotation as the file is to have it.
            func entry(_ key: String, _ value: Data) -> Data? {
                guard let copied = copier.copy(value, to: &save) else { return nil }
                return movedEntries.contains(key) ? moved(copied, by: offset) : copied
            }

            let removed = Set(change.removed.compactMap { PDFStructure.Reference(inFile[$0]) })
            let onPage = Set(inFile.compactMap(PDFStructure.Reference.init))
            var written = inFile
            /// Where each page object is in `written`, in the order they lie on the page.
            var objects: [Int] = []
            for (place, value) in nowAnnotations.enumerated() {
                guard let annotation = now.structure.resolved(value).flatMap(PDFRawDictionary.init) else { return false }
                if annotation[String(PageObject.markerKey.rawValue.dropFirst())] != nil { objects.append(change.now[place] ?? written.count) }
                guard let placeInFile = change.now[place] else {
                    guard let reference = references[place], let kind = annotation.name("Subtype"), kind == change.kinds[place],
                          kind != "Widget" else { return false }
                    var result = PDFRawDictionary()
                    for (key, writtenKey, value) in annotation.entries where !links.contains(key) {
                        guard let value = entry(key, value) else { return false }
                        result.append(key: key, writtenKey: writtenKey, value: value)
                    }
                    result.set("P", to: pages[index].written)
                    if let popup = change.popups[place].flatMap({ references[$0] }) { result.set("Popup", to: popup.written) }
                    if let note = change.popups.firstIndex(of: place).flatMap({ references[$0] }) { result.set("Parent", to: note.written) }
                    guard save.set(reference, to: result.written) else { return false }
                    written.append(reference.written)
                    continue
                }

                guard var result = save.file.resolved(inFile[placeInFile]).flatMap(PDFRawDictionary.init) else { return false }
                var isChanged = false
                if change.changed.contains(placeInFile) {
                    guard let old = beforeAnnotations[placeInFile],
                          let kind = result.name("Subtype"), kind == change.kinds[place], kind == annotation.name("Subtype"),
                          kind == old.name("Subtype") else { return false }
                    var keys: Set<String> = []
                    for key in Set((annotation.entries + old.entries).map(\.key)).subtracting(links) {
                        // What cannot be compared must not pass for unchanged.
                        guard let isAlike = nowSpelling.isAlike(annotation[key], beforeSpelling, old[key]) else { return false }
                        if !isAlike { keys.insert(key) }
                    }
                    // Changed and changed back, only the time differs.
                    if !keys.subtracting(["M"]).isEmpty {
                        isChanged = true
                        for key in keys {
                            guard let new = annotation.entries.last(where: { $0.key == key }) else { result.remove([key]); continue }
                            guard let value = entry(key, new.value) else { return false }
                            result.set(key, writtenKey: new.writtenKey, to: value)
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

            // What covers what is part of a drawing: the objects share out their places as they lie.
            let inOrder = objects.map { written[$0] }
            for (place, object) in zip(objects.sorted(), inOrder) { written[place] = object }
            let list = written.enumerated().filter { !change.removed.contains($0.offset) }.map(\.element)
            guard list != inFile else { continue }
            // The list is written into the page, also where it was an object, which pages may share.
            var result = page
            result.set("Annots", to: Data("[".utf8) + Data(list.joined(separator: Data(" ".utf8))) + Data("]".utf8))
            guard save.set(pages[index], to: result.written) else { return false }
        }
        return true
    }

    /// Whether every annotation PDFKit read from the file has its place there, so that changes can be added.
    static func canBeAdded(to file: PDFStructure, readAs original: PDFDocument) -> Bool {
        guard let pages = file.pages(), pages.count == original.pageCount else { return false }
        return pages.enumerated().allSatisfy { index, reference in
            guard let page = file.dictionary(of: reference), let annotations = annotations(of: page, in: file) else { return false }
            return annotations.count == original.page(at: index)?.annotations.count
        }
    }

    /// The annotations of a page, each a reference or, seldom, the dictionary itself.
    private static func annotations(of page: PDFRawDictionary, in structure: PDFStructure) -> [Data]? {
        guard let list = page["Annots"] else { return [] }
        return structure.resolved(list).flatMap(PDFScanner.elements)
    }

    /// Coordinates, x and y in turn, moved by an offset.
    private static func moved(_ coordinates: Data, by offset: CGPoint) -> Data? {
        guard offset != .zero else { return coordinates }
        guard let numbers = PDFScanner.elements(of: coordinates)?.map({ Double(String(decoding: $0, as: UTF8.self)) }),
              !numbers.contains(nil) else { return nil }
        let moved = numbers.enumerated().map { index, number in
            // Rounded to what PDFKit itself writes.
            PDFScanner.number(number! + (index.isMultiple(of: 2) ? offset.x : offset.y))
        }
        return Data("[\(moved.joined(separator: " "))]".utf8)
    }
}

/// Values spelled in one way only, so that those of two files can be compared: PDFKit breaks lines and orders
/// entries as it comes. A digest of what is referred to stands for each reference, as the objects of the files
/// have other numbers. Other annotations and pages are only named.
private final class Spelling {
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

    private func digest(_ reference: PDFStructure.Reference) -> Data? {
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

    init(source: PDFStructure) { self.source = source }

    /// The value with references into the file. What they lead to is copied by `finish`.
    mutating func copy(_ value: Data, to save: inout AppendedSave) -> Data? {
        PDFScanner.rewriting(value, reference: { reference, _ in
            if let copy = copies[reference] { return copy.written }
            let new = save.newReference()
            copies[reference] = new
            pending.append(reference)
            return new.written
        })
    }

    /// Copies the objects referred to, and those that they refer to. False when one leads out of the
    /// pages into the document as a whole.
    mutating func finish(_ save: inout AppendedSave) -> Bool {
        while let reference = pending.popLast() {
            guard let object = source.object(reference), let new = copies[reference] else { return false }
            if let type = PDFRawDictionary(object.value)?.name("Type"), ["Catalog", "Pages", "Page"].contains(type) { return false }
            guard let value = copy(object.value, to: &save), save.set(new, to: value, stream: object.stream) else { return false }
        }
        return true
    }
}
