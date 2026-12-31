import Foundation
import PDFKit

/// Adds changed pages to the file: turned, moved, inserted, and drawn again (Recognize Text, Page Numbers &
/// Watermark, what was filled in). A page that was read from the file keeps its object, so that bookmarks, links and
/// named places go on leading to it, and everything else its dictionary says stays.
///
/// A page that was deleted is not left to this: it would still be readable in the file.
enum AppendedPages {
    /// A page of the document as it is now.
    struct Page {
        let page: PDFPage
        /// Its place in the file, or that of the page it stands for; nil for an inserted one.
        let placeInFile: Int?
        /// True when it was drawn again and stands for a page in the file.
        let isDrawnAgain: Bool
    }

    /// What a page takes from the nodes of the page tree above it when it does not say it itself.
    private static let inheritedKeys = ["Resources", "MediaBox", "CropBox", "Rotate"]

    /// Whether PDFKit's pages are those of the file, so that changes can be added.
    static func canBeAdded(to file: PDFStructure, readAs original: PDFDocument) -> Bool {
        file.pages()?.count == original.pageCount && PageTree(of: file) != nil && PageLabels(of: file) != nil
    }

    /// Adds the changes, and returns the reference of each page of the document in the file. `now` is what PDFKit
    /// writes for the document, needed for pages that were inserted or drawn again. Nil when they cannot be added.
    static func add(_ pages: [Page], original: PDFDocument, from now: PDFDocument?, with copier: inout ObjectCopier?,
                    to save: inout AppendedSave) -> [PDFStructure.Reference]? {
        guard let inFile = save.file.pages(), inFile.count == original.pageCount,
              Set(pages.compactMap(\.placeInFile)) == Set(inFile.indices), pages.compactMap(\.placeInFile).count == inFile.count else { return nil }
        // Every page gets its reference first, as what is on them may lead to another.
        let references = pages.map { page in page.placeInFile.map { inFile[$0] } ?? save.newReference() }
        let writtenPages = copier?.source.pages() ?? []
        if copier != nil {
            guard writtenPages.count == pages.count else { return nil }
            for (written, reference) in zip(writtenPages, references) { copier?.copies[written] = reference }
        }

        for (index, page) in pages.enumerated() {
            guard let place = page.placeInFile else {
                guard var source = copier, let written = source.source.dictionary(of: writtenPages[index]),
                      !page.page.annotations.contains(where: { $0.type == "Widget" }) else { return nil }
                var result = PDFRawDictionary()
                for (key, writtenKey, value) in written.entries where key != "Parent" {
                    guard let value = source.copy(value, to: &save) else { return nil }
                    result.append(key: key, writtenKey: writtenKey, value: value)
                }
                copier = source
                guard save.set(references[index], to: result.written) else { return nil }
                continue
            }
            guard let before = original.page(at: place), var result = save.dictionary(of: references[index]) else { return nil }
            var isChanged = false
            if page.isDrawnAgain {
                // What is on the page counts from the same corner as before.
                guard let written = now?.page(at: index), var source = copier,
                      haveSameBoxes(page.page, before),
                      setContent(of: &result, to: writtenPages[index], box: written.bounds(for: .mediaBox),
                                 corner: before.bounds(for: .mediaBox).origin, with: &source, &save) else { return nil }
                copier = source
                isChanged = true
            }
            if page.page.rotation != before.rotation {
                result.set("Rotate", to: Data("\(page.page.rotation)".utf8))
                isChanged = true
            }
            if isChanged { guard save.set(references[index], to: result.written) else { return nil } }
        }

        let places = pages.map(\.placeInFile)
        if places != Array(inFile.indices) {
            guard let tree = PageTree(of: save.file), tree.arrange(references, places: places, &save),
                  let labels = PageLabels(of: save.file), labels.write(for: places, &save) else { return nil }
        }
        return references
    }

    /// Whether a page drawn again has the size of the one it stands for. Quartz rounds the numbers it writes.
    static func haveSameBoxes(_ page: PDFPage, _ other: PDFPage) -> Bool {
        [PDFDisplayBox.mediaBox, .cropBox].allSatisfy { box in
            let (a, b) = (page.bounds(for: box), other.bounds(for: box))
            return [a.minX - b.minX, a.minY - b.minY, a.width - b.width, a.height - b.height].allSatisfy { abs($0) < 0.01 }
        }
    }

    /// Gives a page the drawing PDFKit wrote for it. PDFKit puts the corner of the page at zero, so where that is
    /// elsewhere in the file, the drawing goes into a form that is moved there with all it holds.
    private static func setContent(of page: inout PDFRawDictionary, to written: PDFStructure.Reference, box: CGRect, corner: CGPoint,
                                   with copier: inout ObjectCopier, _ save: inout AppendedSave) -> Bool {
        guard let new = copier.source.dictionary(of: written), let drawing = new.reference("Contents"),
              let resources = copier.copy(new["Resources"] ?? Data("<< >>".utf8), to: &save) else { return false }
        let offset = CGPoint(x: corner.x - box.minX, y: corner.y - box.minY)
        if offset == .zero {
            guard let content = copier.copy(drawing.written, to: &save) else { return false }
            page.set("Contents", to: content)
            page.set("Resources", to: resources)
        } else {
            guard let object = copier.source.object(drawing), let stream = object.stream,
                  var form = PDFRawDictionary(object.value) else { return false }
            let formReference = save.newReference(), content = save.newReference()
            form.set("Type", to: Data("/XObject".utf8))
            form.set("Subtype", to: Data("/Form".utf8))
            form.set("BBox", to: Data("[\([box.minX, box.minY, box.maxX, box.maxY].map(PDFScanner.number).joined(separator: " "))]".utf8))
            form.set("Resources", to: resources)
            let placing = "q 1 0 0 1 \(PDFScanner.number(offset.x)) \(PDFScanner.number(offset.y)) cm /Page Do Q"
            guard save.set(formReference, to: form.written, stream: stream),
                  save.set(content, to: Data("<< >>".utf8), stream: Data(placing.utf8)) else { return false }
            page.set("Contents", to: content.written)
            page.set("Resources", to: Data("<< /XObject << /Page ".utf8) + formReference.written + Data(" >> >>".utf8))
        }
        if let group = new["Group"] {
            guard let group = copier.copy(group, to: &save) else { return false }
            page.set("Group", to: group)
        } else {
            page.remove(["Group"])
        }
        // A picture of the page as it was, and where its old drawing had its parts in the document's structure.
        page.remove(["Thumb", "StructParents"])
        return true
    }

    /// Whether the written document has as many pages, of the same size and turned alike.
    static func areAlike(_ document: PDFDocument, _ written: PDFDocument) -> Bool {
        guard document.pageCount == written.pageCount else { return false }
        return (0..<document.pageCount).allSatisfy { index in
            guard let page = document.page(at: index), let other = written.page(at: index), page.rotation == other.rotation else { return false }
            let (size, otherSize) = (page.bounds(for: .mediaBox).size, other.bounds(for: .mediaBox).size)
            return abs(size.width - otherSize.width) < 0.01 && abs(size.height - otherSize.height) < 0.01
        }
    }

    /// The tree a file holds its pages in. Pages are moved in it with as few of its nodes written as it takes.
    private final class PageTree {
        private final class Node {
            let reference: PDFStructure.Reference
            weak var parent: Node?
            /// Nil for a page.
            var children: [Node]?
            init(_ reference: PDFStructure.Reference, children: [Node]? = nil) {
                (self.reference, self.children) = (reference, children)
            }
            var pageCount: Int { children?.reduce(0) { $0 + $1.pageCount } ?? 1 }
        }

        private let file: PDFStructure
        private let root: Node
        private var pages: [Node] = []
        private var nodes: [(node: Node, children: [PDFStructure.Reference], pageCount: Int)] = []

        init?(of file: PDFStructure) {
            self.file = file
            guard let first = file.trailer.reference("Root").flatMap(file.dictionary)?.reference("Pages"),
                  file.pages() != nil else { return nil }
            root = Node(first)
            // Every node leads to its children once, which `pages()` has made sure of.
            var pending = [root]
            while let node = pending.popLast() {
                guard let dictionary = file.dictionary(of: node.reference) else { return nil }
                guard let children = file.resolved(dictionary["Kids"]).flatMap(PDFScanner.elements) else { pages.append(node); continue }
                node.children = children.compactMap(PDFStructure.Reference.init).map { Node($0) }
                node.children?.forEach { $0.parent = node }
                pending += (node.children ?? []).reversed()
                nodes.append((node, [], 0))
            }
            guard root.children != nil else { return nil }
            nodes = nodes.map { ($0.node, $0.node.children?.map(\.reference) ?? [], $0.node.pageCount) }
        }

        /// Puts the pages in this order. `places` tells where each was; those that were nowhere are put in.
        func arrange(_ order: [PDFStructure.Reference], places: [Int?], _ save: inout AppendedSave) -> Bool {
            let staying = longestRun(of: places)
            guard let firstStaying = places.first(where: { $0.map(staying.contains) ?? false }).flatMap({ $0 }).map({ pages[$0] }) else { return false }
            var arranged: [(node: Node, oldParent: Node?)] = []
            for (place, page) in pages.enumerated() where !staying.contains(place) {
                arranged.append((page, page.parent))
                page.parent?.children?.removeAll { $0 === page }
            }
            // Each page that does not stay goes behind the one before it, and into the same node.
            var previous: Node?
            for (reference, place) in zip(order, places) {
                let node = place.map { pages[$0] } ?? Node(reference)
                defer { previous = node }
                if let place, staying.contains(place) { continue }
                let neighbour = previous ?? firstStaying
                guard let parent = neighbour.parent, let index = parent.children?.firstIndex(where: { $0 === neighbour }) else { return false }
                parent.children?.insert(node, at: previous == nil ? index : index + 1)
                node.parent = parent
                if place == nil { arranged.append((node, nil)) }
            }

            for (page, oldParent) in arranged where page.parent !== oldParent {
                guard let parent = page.parent, var dictionary = save.dictionary(of: page.reference) else { return false }
                // What came from the nodes above is said by the page itself from now on.
                for key in AppendedPages.inheritedKeys where dictionary[key] == nil {
                    if let value = inherited(key, from: oldParent) { dictionary.set(key, to: value) }
                }
                guard let box = dictionary["MediaBox"] else { return false }
                for (key, value) in [("Resources", Data("<< >>".utf8)), ("CropBox", box), ("Rotate", Data("0".utf8))] where dictionary[key] == nil {
                    dictionary.set(key, to: value)
                }
                dictionary.set("Parent", to: parent.reference.written)
                guard save.set(page.reference, to: dictionary.written) else { return false }
            }

            // A node that has lost all its pages goes as well, the innermost first.
            for (node, _, _) in nodes.reversed() where node.pageCount == 0 { node.parent?.children?.removeAll { $0 === node } }
            for (node, oldChildren, oldCount) in nodes where node.pageCount > 0 {
                let children = node.children?.map(\.reference) ?? []
                guard children != oldChildren || node.pageCount != oldCount else { continue }
                guard var dictionary = save.dictionary(of: node.reference) else { return false }
                dictionary.set("Kids", to: Data("[".utf8) + Data(children.map(\.written).joined(separator: Data(" ".utf8))) + Data("]".utf8))
                dictionary.set("Count", to: Data("\(node.pageCount)".utf8))
                guard save.set(node.reference, to: dictionary.written) else { return false }
            }
            return true
        }

        private func inherited(_ key: String, from node: Node?) -> Data? {
            var node = node
            while let above = node {
                if let value = file.dictionary(of: above.reference)?[key] { return value }
                node = above.parent
            }
            return nil
        }

        /// The places of the most pages that are still in the order they had.
        private func longestRun(of places: [Int?]) -> Set<Int> {
            // The smallest place each length of run can end with, and the place before each one in its run.
            var ends: [Int] = [], before: [Int: Int] = [:]
            for place in places.compactMap({ $0 }) {
                var (low, high) = (0, ends.count)
                while low < high { let middle = (low + high) / 2; if ends[middle] < place { low = middle + 1 } else { high = middle } }
                if low > 0 { before[place] = ends[low - 1] }
                if low == ends.count { ends.append(place) } else { ends[low] = place }
            }
            var run: Set<Int> = [], next = ends.last
            while let place = next { run.insert(place); next = before[place] }
            return run
        }
    }

    /// The labels of a file's pages ("iv", "A-3"), which are kept by the number of the page. A page takes its label
    /// along when it moves; an inserted one has none.
    private struct PageLabels {
        /// Where each run of labels starts, and how its pages are labeled.
        private var runs: [(start: Int, style: PDFRawDictionary)] = []

        /// Nil when the labels cannot be read. A file without any has no runs.
        init?(of file: PDFStructure) {
            guard let catalog = file.trailer.reference("Root").flatMap(file.dictionary) else { return nil }
            guard let labels = catalog["PageLabels"] else { return }
            // The runs may be spread over a tree.
            var pending = [labels], visited: Set<PDFStructure.Reference> = []
            while let value = pending.popLast() {
                if let reference = PDFStructure.Reference(value), !visited.insert(reference).inserted { return nil }
                guard let node = file.resolved(value).flatMap(PDFRawDictionary.init) else { return nil }
                if node["Kids"] != nil {
                    guard let children = file.resolved(node["Kids"]).flatMap(PDFScanner.elements) else { return nil }
                    pending += children
                }
                guard node["Nums"] != nil else { continue }
                guard let pairs = file.resolved(node["Nums"]).flatMap(PDFScanner.elements), pairs.count.isMultiple(of: 2) else { return nil }
                for index in stride(from: 0, to: pairs.count, by: 2) {
                    guard let start = Int(String(decoding: pairs[index], as: UTF8.self)),
                          let style = file.resolved(pairs[index + 1]).flatMap(PDFRawDictionary.init) else { return nil }
                    runs.append((start, style))
                }
            }
            runs.sort { $0.start < $1.start }
        }

        /// Writes the labels for the pages that were at these places.
        func write(for places: [Int?], _ save: inout AppendedSave) -> Bool {
            guard !runs.isEmpty else { return true }
            guard let root = save.file.trailer.reference("Root"), var catalog = save.dictionary(of: root) else { return false }
            var written = Data("<< /Nums [".utf8)
            for (index, place) in places.enumerated() {
                let run = place.flatMap { place in runs.last { $0.start <= place } }
                if index > 0 {
                    let previous = places[index - 1]
                    // The labels just go on.
                    if place == nil, previous == nil { continue }
                    if let place, let previous, place == previous + 1, run?.start != place { continue }
                }
                var style = run?.style ?? PDFRawDictionary()
                if let place, let run, style["S"] != nil, place > run.start {
                    style.set("St", to: Data("\((style.integer("St") ?? 1) + place - run.start)".utf8))
                }
                written += Data("\(index) ".utf8) + style.written + Data(" ".utf8)
            }
            catalog.set("PageLabels", to: written + Data("] >>".utf8))
            return save.set(root, to: catalog.written)
        }
    }
}
