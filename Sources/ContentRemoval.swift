import Foundation

/// Takes out of a file what was removed from the document, before the file is written anew (WrittenAnew.swift).
///
/// What nothing leads to is not written, so for the most part this cuts what still leads to a page that was
/// deleted, an annotation or a field: bookmarks, links, named places, tags. Then there is what tells of the removed content
/// without leading to it: the texts of the tags around it, pictures in resources that pages share, and what other apps
/// keep for themselves.
///
/// Nothing is left standing when it cannot be told apart: then `apply` is false, and the file is not written here.
struct ContentRemoval {
    /// The file as it was read, and its pages.
    let before: PDFObjects
    let pagesBefore: [Int]
    /// The pages of the document now.
    let pages: [Int]
    /// Pages with something blacked out. They keep their object, and nothing else of what they were.
    let blackedOutPages: Set<Int>
    /// The form fields, as they are on their pages, whose text was taken out.
    let emptiedFields: Set<Int>
    /// Whether a field of Document Info was emptied.
    let isInformationEmptied: Bool
    /// Whether something was filled in, so that the form as XFA would say something else.
    let isFormChanged: Bool
    /// Whether the pages are taken out of the document, which stays behind: its information, bookmarks, attached files and
    /// scripts do not come along, nor do layers the pages do not use.
    let isOnlyPages: Bool

    private var deletedPages: Set<Int> { Set(pagesBefore).subtracting(pages) }
    /// The pages whose content is not to be found any more.
    private var lostPages: Set<Int> { deletedPages.union(blackedOutPages) }

    /// Whether only what is known stays of the document.
    private var isStrict: Bool { isOnlyPages || !blackedOutPages.isEmpty }

    /// The objects that go: pages, annotations, fields and tags.
    private var gone: Set<Int> = []
    /// Where names led that lead there no longer: to the place itself, or nowhere.
    private var formerNames: [Data: PDFObject?] = [:]

    init(before: PDFObjects, pagesBefore: [Int], pages: [Int], blackedOutPages: Set<Int>, emptiedFields: Set<Int>,
         isInformationEmptied: Bool = false, isFormChanged: Bool = false, isOnlyPages: Bool = false) {
        (self.before, self.pagesBefore, self.pages, self.blackedOutPages) = (before, pagesBefore, pages, blackedOutPages)
        (self.emptiedFields, self.isInformationEmptied, self.isFormChanged) = (emptiedFields, isInformationEmptied, isFormChanged)
        self.isOnlyPages = isOnlyPages
    }

    /// False when something cannot be taken out.
    mutating func apply(to file: inout PDFObjects) -> Bool {
        if isInformationEmptied { file.catalog?["Metadata"] = nil }
        findGoneAnnotations(in: file)
        guard removeFields(from: &file) else { return false }
        if !lostPages.isEmpty || isOnlyPages {
            guard removeNames(from: &file) else { return false }
            clearPages(of: &file)
            removePartsOfTheDocument(from: &file)
        }
        if !gone.isEmpty || !lostPages.isEmpty || isOnlyPages {
            if !removeTags(from: &file) {
                // Tags that cannot be told apart all go.
                file.catalog?["StructTreeRoot"] = nil
                file.catalog?["MarkInfo"] = nil
            }
            cutReferences(in: &file)
            if isOnlyPages { removeUnusedLayers(from: &file) }
        }
        return removeUnusedResources(from: &file)
    }

    // MARK: Annotations and fields

    private static func annotations(of page: Int, in file: PDFObjects) -> [Int] {
        file.resolve(file[page]?["Annots"])?.array?.compactMap(\.reference) ?? []
    }

    /// The page objects that are kept with a page for when it is opened again (PageObjectFile.swift).
    private static func pageObjects(of page: Int, in file: PDFObjects) -> [Int] {
        let piece = file.resolve(file.resolve(file[page]?["PieceInfo"])?.dictionary?[PageObjectFile.pieceName])?.dictionary
        return file.resolve(file.resolve(piece?["Private"])?.dictionary?["Objects"])?.array?.compactMap(\.reference) ?? []
    }

    /// An annotation is gone when it was on a page and is on none now.
    private mutating func findGoneAnnotations(in file: PDFObjects) {
        var staying = Set(pages)
        for page in pages { staying.formUnion(Self.annotations(of: page, in: file) + Self.pageObjects(of: page, in: file)) }
        gone = deletedPages
        for annotation in pagesBefore.flatMap({ Self.annotations(of: $0, in: before) }) where !staying.contains(annotation) {
            gone.insert(annotation)
            if let popup = before[annotation]?["Popup"]?.reference, !staying.contains(popup) { gone.insert(popup) }
        }
    }

    /// Takes the fields out of the form that are on no page any more. One that is on other pages as well stays.
    private mutating func removeFields(from file: inout PDFObjects) -> Bool {
        guard let entry = file.catalog?["AcroForm"], var form = file.resolve(entry)?.dictionary else { return true }
        if isFormChanged || !emptiedFields.isEmpty || !lostPages.isEmpty || isOnlyPages { form["XFA"] = nil }
        if !gone.isEmpty, let fields = file.resolve(form["Fields"])?.array {
            var visited: Set<Int> = []
            var staying: [PDFObject] = []
            for field in fields {
                guard let stays = self.stays(field, in: &file, &visited, depth: 0) else { return false }
                if stays { staying.append(field) }
            }
            form["Fields"] = .array(staying)
        }
        file.put(form, backAt: entry, orInCatalogAs: "AcroForm")
        return true
    }

    /// Whether anything of a field stays. Nil when the fields do not hold together.
    private mutating func stays(_ field: PDFObject, in file: inout PDFObjects, _ visited: inout Set<Int>, depth: Int) -> Bool? {
        guard let id = field.reference, let entries = file[id] else { return true }
        guard depth < 64, visited.insert(id).inserted else { return nil }
        guard let kids = file.resolve(entries["Kids"])?.array, !kids.isEmpty else {
            // A field may say on which page it is without being among that page's annotations.
            if let page = entries["P"]?.reference, deletedPages.contains(page) { gone.insert(id) }
            return !gone.contains(id)
        }
        var staying: [PDFObject] = []
        for kid in kids {
            guard let stays = stays(kid, in: &file, &visited, depth: depth + 1) else { return nil }
            if stays { staying.append(kid) }
        }
        if staying.isEmpty { gone.insert(id) } else { file[id]?["Kids"] = .array(staying) }
        return !staying.isEmpty
    }

    // MARK: Names of places

    /// A name has to go with the page it was given to. Where the page stays, what used the name leads there itself.
    private mutating func removeNames(from file: inout PDFObjects) -> Bool {
        /// Whether the name for this place goes; if so, where it led.
        func formerPlace(_ value: PDFObject) -> PDFObject?? {
            let named = file.resolve(value)
            guard let place = named?.dictionary.map({ file.resolve($0["D"]) }) ?? named, let page = place.array?.first?.reference else { return nil }
            if deletedPages.contains(page) { return .some(nil) }
            return blackedOutPages.contains(page) ? .some(place) : nil
        }
        if let entry = file.catalog?["Names"], var names = file.resolve(entry)?.dictionary {
            for (kind, tree) in names {
                guard let pairs = file.pairs(ofTree: tree, "Names") else { return false }
                var staying: [PDFObject] = []
                for (key, value) in pairs {
                    if kind != "Dests" {
                        // Such as a page that is a template for others.
                        if !(value.reference.map(gone.contains) ?? false) { staying += [key, value] }
                        continue
                    }
                    guard let former = formerPlace(value) else { staying += [key, value]; continue }
                    guard let name = key.string else { return false }
                    formerNames[name] = .some(former)
                }
                if staying.count < pairs.count * 2 { names[kind] = staying.isEmpty ? nil : .dictionary(["Names": .array(staying)]) }
            }
            file.put(names, backAt: entry, orInCatalogAs: "Names")
        }
        // Names of this kind were in the catalog before PDF 1.2.
        if let entry = file.catalog?["Dests"], var names = file.resolve(entry)?.dictionary {
            for (key, value) in names {
                guard let former = formerPlace(value) else { continue }
                formerNames[Data("/\(key)".utf8)] = .some(former)
                names[key] = nil
            }
            file.put(names, backAt: entry, orInCatalogAs: "Dests")
        }
        return true
    }

    // MARK: Pages and the document

    private static let boxes: Set<String> = ["MediaBox", "CropBox", "BleedBox", "TrimBox", "ArtBox"]
    /// What a blacked out page is now. Its annotations are those made since.
    private static let pageKeys = boxes.union(["Type", "Parent", "Rotate", "UserUnit", "Contents", "Resources", "Group", "Annots", "PieceInfo", "LastModified"])
    /// What the other pages of such a document keep: everything that is known to be seen or used.
    private static let knownPageKeys = pageKeys.union(["Trans", "Dur", "Tabs", "StructParents", "BoxColorInfo"])
    private static let knownCatalogKeys: Set<String> = [
        "Type", "Version", "Extensions", "Pages", "PageLabels", "Names", "Dests", "ViewerPreferences", "PageLayout", "PageMode", "Outlines", "OpenAction",
        "AcroForm", "StructTreeRoot", "MarkInfo", "Lang", "OutputIntents", "OCProperties",
    ]
    private static let catalogKeysOfPages: Set<String> = [
        "Type", "Version", "Extensions", "Pages", "Names", "Dests", "AcroForm", "StructTreeRoot", "MarkInfo", "Lang", "OutputIntents", "OCProperties",
    ]
    private static let knownFormKeys: Set<String> = ["Fields", "NeedAppearances", "SigFlags", "CO", "DR", "DA", "Q"]
    private static let knownInformationKeys: Set<String> = ["Title", "Author", "Subject", "Keywords", "Creator", "Producer", "CreationDate", "ModDate", "Trapped"]

    /// The pages say what they take from the page tree themselves, so that each can go without what it does not use.
    private func clearPages(of file: inout PDFObjects) {
        var nodes: Set<Int> = []
        for page in pages {
            var node = file[page]?["Parent"]?.reference, resources = file[page]?["Resources"], above: Set<Int> = []
            while let id = node, above.insert(id).inserted {
                resources = resources ?? file[id]?["Resources"]
                node = file[id]?["Parent"]?.reference
            }
            nodes.formUnion(above)
            file[page]?["Resources"] = resources
            // An article leads from page to page, with a title and through all that was on them.
            file[page]?["B"] = nil
            if blackedOutPages.contains(page) {
                file[page] = file[page]?.filter { Self.pageKeys.contains($0.key) }
            } else if isStrict {
                file[page] = file[page]?.filter { Self.knownPageKeys.contains($0.key) }
            }
        }
        for node in nodes { file[node]?["Resources"] = nil }
    }

    private func removePartsOfTheDocument(from file: inout PDFObjects) {
        file.catalog?["Threads"] = nil
        if !isStrict {
            removePicturesOfPages(from: &file)
            return
        }
        // After Black Out only what is known stays: nobody could see what else the document says of the page.
        file.catalog = file.catalog?.filter { (isOnlyPages ? Self.catalogKeysOfPages : Self.knownCatalogKeys).contains($0.key) }
        if let entry = file.catalog?["Names"], let names = file.resolve(entry)?.dictionary {
            file.catalog?["Names"] = names["Dests"].map { .dictionary(["Dests": $0]) }
        }
        if let entry = file.catalog?["AcroForm"], let form = file.resolve(entry)?.dictionary {
            file.catalog?["AcroForm"] = .dictionary(form.filter { Self.knownFormKeys.contains($0.key) })
        }
        if let action = file.resolve(file.catalog?["OpenAction"])?.dictionary, action["S"]?.name != "GoTo" { file.catalog?["OpenAction"] = nil }
        if let id = file.trailer["Info"]?.reference { file[id] = file[id]?.filter { Self.knownInformationKeys.contains($0.key) } }
        file.trailer = file.trailer.filter { ["Root", "ID"].contains($0.key) || $0.key == "Info" && !isOnlyPages }
    }

    /// The metadata of a document may have small pictures of its pages.
    private func removePicturesOfPages(from file: inout PDFObjects) {
        guard let id = file.catalog?["Metadata"]?.reference, file.streams[id] != nil else { return }
        guard let content = file.contents(ofStream: id), let text = String(data: content, encoding: .utf8) else {
            file.catalog?["Metadata"] = nil
            return
        }
        let rest = text.replacing(/<(?<prefix>[\w.\-]+:)?Thumbnails\b.*?<\/\k<prefix>?Thumbnails\s*>/.dotMatchesNewlines(), with: "")
        // In another form, or in letters of more than one byte.
        guard !rest.contains("Thumbnails"), !rest.contains("xmpGImg"), !rest.contains("/xap/1.0/g/img/"), !rest.contains("\0") else {
            file.catalog?["Metadata"] = nil
            return
        }
        guard rest != text else { return }
        file.streams[id] = Data(rest.utf8)
        file[id]?["Filter"] = nil
    }

    // MARK: Tags

    /// What an element says of its content by itself.
    private static let textsOfElements = ["ActualText", "Alt", "E", "T", "ID"]
    private enum Tag { case gone, stays(PDFObject, isCut: Bool) }

    /// Takes out the tags of what is gone, and the texts of those around it, which may say the same. False when they do
    /// not hold together.
    private mutating func removeTags(from file: inout PDFObjects) -> Bool {
        guard let entry = file.catalog?["StructTreeRoot"] else { return true }
        guard let id = entry.reference, var root = file[id] else { return false }
        var visited: Set<Int> = [id], isCut = false
        guard let kids = kids(of: root, page: nil, in: &file, &visited, depth: 0, &isCut) else { return false }
        guard isCut || gone.contains(where: { file.objects[$0] != nil }) || !lostPages.isEmpty else { return true }
        guard !kids.isEmpty else { return false }
        root["K"] = .array(kids)
        // From the numbers in the pages back to the elements. An element keeps its place in the list of its page.
        if let tree = root["ParentTree"] {
            guard let pairs = file.pairs(ofTree: tree, "Nums") else { return false }
            var staying: [PDFObject] = []
            for (key, value) in pairs {
                if let elements = file.resolve(value)?.array {
                    let left = elements.map { $0.reference.map(gone.contains) ?? false ? .null : $0 }
                    if !left.isEmpty, left.allSatisfy({ $0 == .null }) { continue }
                    staying += [key, .array(left)]
                } else if !(value.reference.map(gone.contains) ?? false) {
                    staying += [key, value]
                }
            }
            root["ParentTree"] = .dictionary(["Nums": .array(staying)])
        }
        if let tree = root["IDTree"] {
            guard let pairs = file.pairs(ofTree: tree, "Names") else { return false }
            let staying = pairs.filter { pair in !(pair.value.reference.map(gone.contains) ?? false) && file.resolve(pair.value)?.dictionary?["ID"] != nil }
            root["IDTree"] = staying.isEmpty ? nil : .dictionary(["Names": .array(staying.flatMap { [$0.key, $0.value] })])
        }
        file[id] = root
        return true
    }

    /// What is left below an element. Nil when it does not hold together.
    private mutating func kids(of element: [String: PDFObject], page: Int?, in file: inout PDFObjects, _ visited: inout Set<Int>,
                               depth: Int, _ isCut: inout Bool) -> [PDFObject]? {
        guard let value = element["K"] else { return [] }
        var staying: [PDFObject] = [], unplaced: [PDFObject] = []
        for kid in file.resolve(value)?.array ?? [value] {
            guard let tag = tag(kid, page: page, in: &file, &visited, depth: depth) else { return nil }
            guard case let .stays(rest, isCutInside) = tag else { isCut = true; continue }
            isCut = isCut || isCutInside
            staying.append(rest)
            // An element of nothing may stand for what is gone.
            if let entries = file.resolve(rest)?.dictionary, entries["S"] != nil, entries["K"] == nil, entries["Pg"] == nil { unplaced.append(rest) }
        }
        guard isCut, !lostPages.isEmpty, !unplaced.isEmpty else { return staying }
        gone.formUnion(unplaced.compactMap(\.reference))
        return staying.filter { !unplaced.contains($0) }
    }

    private mutating func tag(_ kid: PDFObject, page: Int?, in file: inout PDFObjects, _ visited: inout Set<Int>, depth: Int) -> Tag? {
        guard let value = file.resolve(kid), depth < 200 else { return nil }
        // The number of something in the content of the page.
        if value.int != nil { return page.map(lostPages.contains) ?? false ? .gone : .stays(kid, isCut: false) }
        if value == .null { return .gone }
        guard var entries = value.dictionary else { return nil }
        let page = entries["Pg"]?.reference ?? page, isLost = page.map(lostPages.contains) ?? false
        if ["MCR", "OBJR"].contains(entries["Type"]?.name) {
            return isLost || entries["Obj"]?.reference.map(gone.contains) ?? false ? .gone : .stays(kid, isCut: false)
        }
        if let id = kid.reference, !visited.insert(id).inserted { return nil }
        var isCut = false
        guard let kids = kids(of: entries, page: page, in: &file, &visited, depth: depth + 1, &isCut) else { return nil }
        guard isCut || kids.isEmpty && isLost else { return .stays(kid, isCut: false) }
        if kids.isEmpty {
            if let id = kid.reference { gone.insert(id) }
            return .gone
        }
        entries["K"] = .array(kids)
        if !lostPages.isEmpty {
            for key in Self.textsOfElements { entries[key] = nil }
            // Such as the summary of a table.
            if let attributes = entries["A"], saysSomething(attributes, in: file) { entries["A"] = nil }
        }
        guard let id = kid.reference else { return .stays(.dictionary(entries), isCut: true) }
        file[id] = entries
        return .stays(kid, isCut: true)
    }

    /// Whether there is a text in a value.
    private func saysSomething(_ value: PDFObject, in file: PDFObjects) -> Bool {
        func hasText(_ value: PDFObject) -> Bool {
            switch value {
            case .string: true
            case let .array(items): items.contains(where: hasText)
            case let .dictionary(entries): entries.values.contains(where: hasText)
            default: false
            }
        }
        return hasText(value) || file.reachable(from: [value], stoppingAt: { ["Page", "StructElem", "StructTreeRoot"].contains($0["Type"]?.name) })
            .contains { file.objects[$0].map(hasText) ?? false }
    }

    // MARK: What leads to it

    /// Dictionaries whose keys are names someone gave, so that none of them says what its value is.
    private static let keysOfNamings: Set<String> = ["Font", "XObject", "ExtGState", "Pattern", "Shading", "ColorSpace", "Properties", "CharProcs",
                                                     "RoleMap", "ClassMap", "Colorants", "Dests", "N", "R", "D"]

    private func cutReferences(in file: inout PDFObjects) {
        var namings: Set<Int> = []
        func findNamings(_ value: PDFObject) {
            guard case let .dictionary(entries) = value else {
                value.array?.forEach(findNamings)
                return
            }
            for (key, value) in entries {
                if Self.keysOfNamings.contains(key), let id = value.reference, file.streams[id] == nil { namings.insert(id) }
                findNamings(value)
            }
        }
        file.objects.values.forEach(findNamings)
        for (id, value) in file.objects {
            let rest = cut(value, isNaming: namings.contains(id))
            file.objects[id] = rest ?? .null
            if rest == nil { file.streams[id] = nil }
        }
    }

    /// A value without what leads to something gone. Nil when nothing is left of its meaning.
    private func cut(_ value: PDFObject, isNaming: Bool = false) -> PDFObject? {
        switch value {
        case let .reference(id): return gone.contains(id) ? nil : value
        case let .array(items):
            // A place on a page, and not a list of things.
            if let page = items.first?.reference, deletedPages.contains(page) { return nil }
            return .array(items.compactMap { cut($0) })
        case let .dictionary(entries):
            var result = entries
            for (key, value) in entries {
                result[key] = isNaming ? cut(value) : entry(key, value, of: entries)
            }
            guard !isNaming else { return .dictionary(result) }
            // An action without its aim.
            if entries["S"]?.name == "GoTo", result["D"] == nil { return nil }
            if isStrict, entries["S"]?.name == "JavaScript" { return nil }
            return .dictionary(result)
        default: return value
        }
    }

    private func entry(_ key: String, _ value: PDFObject, of entries: [String: PDFObject]) -> PDFObject? {
        switch key {
        case "PieceInfo" where !lostPages.isEmpty || isOnlyPages:
            // What other apps keep for themselves.
            guard let own = value.dictionary?[PageObjectFile.pieceName] else { return nil }
            return cut(.dictionary([PageObjectFile.pieceName: own]))
        case "AA", "EF", "RF", "AF", "Metadata", "JS":
            guard !isStrict else { return nil }
        case "Dest", "D", "SD":
            // By name, unless the name is one of another file.
            if entries["S"]?.name != "GoToR", entries["S"]?.name != "GoToE", let name = value.string ?? value.name.map({ Data("/\($0)".utf8) }),
               let former = formerNames[name] { return former }
            if let first = value.array?.first?.reference, gone.contains(first) { return nil }
        default: break
        }
        return cut(value, isNaming: Self.keysOfNamings.contains(key))
    }

    private mutating func removeUnusedLayers(from file: inout PDFObjects) {
        guard let properties = file.resolve(file.catalog?["OCProperties"])?.dictionary else { return }
        let used = file.reachable(from: pages.map { .reference($0) }) { ["Catalog", "Pages", "StructElem", "StructTreeRoot"].contains($0["Type"]?.name) }
        gone = Set(file.resolve(properties["OCGs"])?.array?.compactMap(\.reference) ?? []).subtracting(used)
        if !gone.isEmpty { cutReferences(in: &file) }
    }

    // MARK: Shared resources

    private static let categories = ["XObject", "Font", "Pattern", "Shading", "ExtGState", "Properties"]

    /// Pages may share their resources, or list all pictures of the document. So what was on the page that is gone is taken
    /// out of those of the others, unless they use it. False when that cannot be told.
    private func removeUnusedResources(from file: inout PDFObjects) -> Bool {
        var suspects: Set<Int> = [], written: [String: Set<PDFObject>] = [:]
        for page in lostPages where before[page] != nil {
            var node: Int? = page, visited: Set<Int> = [], resources: PDFObject?
            while resources == nil, let id = node, visited.insert(id).inserted {
                resources = before[id]?["Resources"]
                node = before[id]?["Parent"]?.reference
            }
            let looks = Self.annotations(of: page, in: before).compactMap { before[$0]?["AP"] }
            suspects.formUnion(before.reachable(from: [resources, before[page]?["Contents"]].compactMap { $0 } + looks) { ["Page", "Pages", "Catalog"].contains($0["Type"]?.name) })
            for category in Self.categories {
                for value in before.resolve(before.resolve(resources)?.dictionary?[category])?.dictionary?.values.map({ $0 }) ?? [] where value.reference == nil {
                    written[category, default: []].insert(value)
                }
            }
        }
        // What is drawn in a field without a text has no more than it uses.
        let emptied = file.reachable(from: emptiedFields.compactMap { file[$0]?["AP"] })
        guard !suspects.isEmpty || !emptied.isEmpty else { return true }

        for id in file.reachable(from: Array(file.trailer.values)).sorted() {
            guard let entries = file[id] else { continue }
            if let resources = entries["Resources"], entries["Type"]?.name != "Pages" {
                let isEmptied = emptied.contains(id)
                guard let rest = self.resources(resources, usedBy: id, in: file, isSuspect: { category, value in
                    isEmptied || value.reference.map(suspects.contains) ?? (written[category]?.contains(value) ?? false)
                }) else { return false }
                file[id]?["Resources"] = rest
            }
        }
        // What the form has for the looks of all its fields is used by letters only.
        if let entry = file.catalog?["AcroForm"], var form = file.resolve(entry)?.dictionary, var shared = file.resolve(form["DR"])?.dictionary {
            for category in Self.categories where category != "Font" {
                guard let values = file.resolve(shared[category])?.dictionary else { continue }
                shared[category] = .dictionary(values.filter { !($0.value.reference.map(suspects.contains) ?? (written[category]?.contains($0.value) ?? false)) })
            }
            form["DR"] = .dictionary(shared)
            file.put(form, backAt: entry, orInCatalogAs: "AcroForm")
        }
        return true
    }

    /// The resources of a page or a Form without the suspect ones it does not use. Nil when it cannot be told whether it does.
    private func resources(_ value: PDFObject, usedBy owner: Int, in file: PDFObjects, isSuspect: (String, PDFObject) -> Bool) -> PDFObject? {
        guard var resources = file.resolve(value)?.dictionary else { return value }
        var suspects: [String: [String]] = [:]
        for category in Self.categories {
            let names = file.resolve(resources[category])?.dictionary?.filter { isSuspect(category, $0.value) }.map(\.key) ?? []
            if !names.isEmpty { suspects[category] = names }
        }
        guard !suspects.isEmpty else { return value }
        var used = UsedResources()
        guard used.add(owner, in: file, resources) else {
            // A font tells no more than which letters were used.
            return suspects.keys.allSatisfy { $0 == "Font" } ? value : nil
        }
        for (category, names) in suspects {
            var rest = file.resolve(resources[category])?.dictionary ?? [:]
            for name in names where !(used.names[category]?.contains(name) ?? false) { rest[name] = nil }
            resources[category] = .dictionary(rest)
        }
        return .dictionary(resources)
    }
}

/// What the content of a page or a Form uses of its resources, by their kinds.
private struct UsedResources {
    private(set) var names: [String: Set<String>] = [:]
    private var visited: Set<Int> = []
    private static let categories = ["Do": "XObject", "Tf": "Font", "gs": "ExtGState", "scn": "Pattern", "SCN": "Pattern", "sh": "Shading",
                                     "BDC": "Properties", "DP": "Properties"]

    /// Adds what an object uses, and what those use that it draws without resources of their own, as these are the ones
    /// they use then. False when a content cannot be read.
    mutating func add(_ owner: Int, in file: PDFObjects, _ resources: [String: PDFObject]) -> Bool {
        guard visited.insert(owner).inserted, let entries = file[owner] else { return true }
        var streams: [Int] = []
        if file.streams[owner] != nil {
            streams = [owner]
        } else if let drawings = file.resolve(entries["CharProcs"])?.dictionary {
            streams = drawings.values.compactMap(\.reference)
        } else if let contents = entries["Contents"] {
            streams = file.resolve(contents)?.array?.compactMap(\.reference) ?? [contents.reference].compactMap { $0 }
        }
        var content = Data()
        for stream in streams where file.streams[stream] != nil {
            guard let part = file.contents(ofStream: stream) else { return false }
            content += part + Data("\n".utf8)
        }
        let found = Self.names(in: content)
        names.merge(found) { $0.union($1) }
        for category in ["XObject", "Pattern", "Font"] {
            guard let listed = file.resolve(resources[category])?.dictionary else { continue }
            for name in found[category] ?? [] {
                guard let id = listed[name]?.reference, let drawn = file[id], drawn["Resources"] == nil else { continue }
                let draws = switch category {
                case "XObject": drawn["Subtype"]?.name == "Form"
                case "Pattern": drawn["PatternType"]?.int == 1
                default: drawn["Subtype"]?.name == "Type3"
                }
                if draws { guard add(id, in: file, resources) else { return false } }
            }
        }
        return true
    }

    private static func names(in content: Data) -> [String: Set<String>] {
        [UInt8](content).withUnsafeBufferPointer { bytes in
            var reader = PDFObjectReader(bytes: bytes, position: 0), result: [String: Set<String>] = [:]
            /// The last name before the operator.
            var name: String?
            while true {
                reader.skipSpace()
                guard reader.position < bytes.count else { return result }
                switch bytes[reader.position] {
                case UInt8(ascii: "("): reader.skipString()
                case UInt8(ascii: "/"):
                    reader.position += 1
                    name = PDFObject.plainName(reader.word())
                case UInt8(ascii: "<") where reader.position + 1 < bytes.count && bytes[reader.position + 1] != UInt8(ascii: "<"):
                    while reader.position < bytes.count, bytes[reader.position] != UInt8(ascii: ">") { reader.position += 1 }
                case let byte where PDFObjectReader.isDelimiter(byte): reader.position += 1
                case UInt8(ascii: "0")...UInt8(ascii: "9"), UInt8(ascii: "-"), UInt8(ascii: "+"), UInt8(ascii: "."): _ = reader.word()
                default:
                    let word = reader.word()
                    if ["true", "false", "null"].contains(word) { continue }
                    if word == "ID" { ImagePlacement.skipInlineImage(&reader) }
                    if let category = categories[word], let name { result[category, default: []].insert(name) }
                    name = nil
                }
            }
        }
    }
}

private extension PDFObjects {
    /// Writes a dictionary of the catalog back where it was read: into the object the entry refers to, which
    /// others may refer to as well, or into the catalog itself.
    mutating func put(_ dictionary: [String: PDFObject], backAt entry: PDFObject, orInCatalogAs key: String) {
        if let id = entry.reference { self[id] = dictionary } else { catalog?[key] = .dictionary(dictionary) }
    }
}
