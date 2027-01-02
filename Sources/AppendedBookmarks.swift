import Foundation
import PDFKit

/// Adds changed bookmarks to the file. A bookmark that was read from it keeps its object, with what PDFKit
/// does not know or would write otherwise (its color, a destination by name, other actions). Only its
/// name and how it hangs together with the others are written, and only where they changed.
///
/// A deleted bookmark is no longer in the document, but its name is still in the file, like the text of
/// a deleted annotation.
enum AppendedBookmarks {
    /// The object of each bookmark in the file, by its path, with the outline itself at the empty path (missing
    /// when there is none). Nil when the bookmarks do not hold together.
    private static func references(in file: PDFStructure) -> [[Int]: PDFStructure.Reference]? {
        guard let catalog = file.trailer.reference("Root").flatMap(file.dictionary) else { return nil }
        guard catalog["Outlines"] != nil else { return [:] }
        guard let root = catalog.reference("Outlines") else { return nil }
        var references: [[Int]: PDFStructure.Reference] = [[]: root]
        var visited: Set<PDFStructure.Reference> = [root]
        // The bookmarks whose children are still to look at.
        var pending: [[Int]] = [[]]
        while let path = pending.popLast() {
            guard let parent = references[path].flatMap(file.dictionary) else { return nil }
            var next = parent["First"], index = 0
            while let value = next {
                // A bookmark that comes twice would make the list endless.
                guard let reference = PDFStructure.Reference(value), visited.insert(reference).inserted,
                      let bookmark = file.dictionary(of: reference) else { return nil }
                references[path + [index]] = reference
                pending.append(path + [index])
                next = bookmark["Next"]
                index += 1
            }
        }
        return references
    }

    /// The bookmarks of a document by their paths, with the outline itself at the empty path.
    static func bookmarks(of document: PDFDocument) -> [[Int]: PDFOutline] {
        var bookmarks: [[Int]: PDFOutline] = [:]
        func add(_ outline: PDFOutline, at path: [Int]) {
            bookmarks[path] = outline
            for index in 0..<outline.numberOfChildren { outline.child(at: index).map { add($0, at: path + [index]) } }
        }
        document.outlineRoot.map { add($0, at: []) }
        return bookmarks
    }

    /// Whether every bookmark PDFKit read from the file has its object there, so that changes can be added.
    static func canBeAdded(to file: PDFStructure, readAs original: PDFDocument) -> Bool {
        guard let references = references(in: file) else { return false }
        // PDFKit may have no outline for one without bookmarks.
        return Set(references.keys).subtracting([[]]) == Set(bookmarks(of: original).keys).subtracting([[]])
    }

    /// Adds what differs from `original`. `asRead` tells the path each bookmark had in the file, `leading` how a
    /// place in the document is written. False when it cannot be added.
    static func add(_ document: PDFDocument, asRead: [ObjectIdentifier: [Int]], original: PDFDocument,
                    leading: (PDFDestination) -> Data?, to save: inout AppendedSave) -> Bool {
        guard canBeAdded(to: save.file, readAs: original), let inFile = references(in: save.file) else { return false }
        guard let root = document.outlineRoot, root.numberOfChildren > 0 || inFile[[]] != nil else { return true }
        let originals = bookmarks(of: original)
        let now = bookmarks(of: document).sorted { $0.key.lexicographicallyPrecedes($1.key) }

        // Every bookmark gets its reference first, as they lead to each other.
        var references: [[Int]: PDFStructure.Reference] = [:], placeInFile: [[Int]: [Int]] = [:]
        for (path, bookmark) in now {
            let place = path.isEmpty ? [] : asRead[ObjectIdentifier(bookmark)]
            if let place, let reference = inFile[place] {
                references[path] = reference
                placeInFile[path] = place
            } else {
                references[path] = save.newReference()
            }
        }

        for (path, bookmark) in now {
            let place = placeInFile[path], old = place.flatMap { originals[$0] }
            guard let reference = references[path], var result = place == nil ? PDFRawDictionary() : save.dictionary(of: reference)
            else { return false }
            var isChanged = place == nil
            func lead(_ key: String, to path: [Int]?) {
                let target = path.flatMap { references[$0] }
                guard result.reference(key) != target else { return }
                if let target { result.set(key, to: target.written) } else { result.remove([key]) }
                isChanged = true
            }
            if let index = path.last {
                let parent = Array(path.dropLast())
                if place == nil || bookmark.label != old?.label {
                    result.set("Title", to: AppendedSave.text(bookmark.label ?? ""))
                    isChanged = true
                }
                lead("Parent", to: parent)
                lead("Prev", to: index > 0 ? parent + [index - 1] : nil)
                lead("Next", to: parent + [index + 1])
                if place == nil {
                    if let destination = bookmark.destination {
                        guard let written = leading(destination) else { return false }
                        result.set("Dest", to: written)
                    } else if let url = (bookmark.action as? PDFActionURL)?.url {
                        var action = PDFRawDictionary()
                        action.set("S", to: Data("/URI".utf8))
                        action.set("URI", to: AppendedSave.text(url.absoluteString))
                        result.set("A", to: action.written)
                    } else if bookmark.action != nil {
                        return false
                    }
                }
            }
            lead("First", to: path + [0])
            lead("Last", to: path + [bookmark.numberOfChildren - 1])
            // How many are seen below it when it is open; less than zero says that it is closed.
            func count(_ bookmark: PDFOutline) -> Int { bookmark.countBelow * (path.isEmpty || bookmark.isOpen ? 1 : -1) }
            if place == nil || old.map(count) != count(bookmark) {
                if bookmark.countBelow == 0 { result.remove(["Count"]) } else { result.set("Count", to: Data("\(count(bookmark))".utf8)) }
                isChanged = true
            }
            if isChanged { guard save.set(reference, to: result.written) else { return false } }
        }

        if inFile[[]] == nil {
            guard let root = references[[]], let catalog = save.file.trailer.reference("Root"),
                  var dictionary = save.dictionary(of: catalog) else { return false }
            dictionary.set("Outlines", to: root.written)
            return save.set(catalog, to: dictionary.written)
        }
        return true
    }

    /// Whether the written document has the bookmarks of this one, leading to the same pages.
    static func areAlike(_ document: PDFDocument, _ written: PDFDocument) -> Bool {
        let now = bookmarks(of: document).filter { !$0.key.isEmpty }, then = bookmarks(of: written).filter { !$0.key.isEmpty }
        return now.count == then.count && now.allSatisfy { path, bookmark in
            guard let other = then[path], other.label ?? "" == bookmark.label ?? "" else { return false }
            guard let page = bookmark.place?.page, page.document === document else { return true }
            return other.place?.page.map(written.index) == document.index(for: page)
        }
    }
}

private extension PDFOutline {
    /// How many bookmarks are seen below this one when it is open.
    var countBelow: Int {
        (0..<numberOfChildren).compactMap(child).reduce(0) { $0 + 1 + ($1.isOpen ? $1.countBelow : 0) }
    }
}
