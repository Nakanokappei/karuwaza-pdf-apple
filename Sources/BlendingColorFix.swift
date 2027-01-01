import PDFKit

/// Keeps the colors of pages with a blend mode, such as that of a highlight or the print of a stamp, when PDFKit
/// writes them.
///
/// PDFKit puts all such a page draws into one Form, to be mixed by itself. Where the page does not say in which colors,
/// it has the Form mixed in Generic RGB, and sRGB red (255, 0, 0) comes out as (255, 37, 0), on all of the page (seen on
/// macOS 26). An opacity alone does not do that. Mixed in the RGB of the device, the colors are the ones that were
/// seen before, those for printing (CMYK) too, and they stay when the file is written again, also by another app.
///
/// So the bytes are changed right after they are written. Write a document with `writtenInOwnColors`, never with
/// `dataRepresentation`, where its pages are saved, shown or drawn again.
enum BlendingColorFix {
    /// The bytes PDFKit wrote for a document, with the Forms it made mixed in the RGB of the device. As many bytes as
    /// before, so everything stays in its place. A page whose Form is not as expected stays as PDFKit wrote it.
    static func corrected(_ contents: Data, of document: PDFDocument) -> Data {
        corrected(contents, drawnFrom: (0..<document.pageCount).map { document.page(at: $0)?.pageRef })
    }

    /// The same for what Quartz wrote when these pages were drawn, each into a page of its own.
    static func corrected(_ contents: Data, drawnFrom drawings: [CGPDFPage?]) -> Data {
        let wrapped = drawings.indices.filter { drawings[$0].map(isPutIntoAForm) ?? false }
        // Only what is never encrypted is read, so no password is needed.
        guard !wrapped.isEmpty, let file = PDFStructure(contents, password: nil), let pages = file.pages(),
              pages.count == drawings.count else { return contents }
        var result = file.bytes
        for index in wrapped {
            guard let resources = file.resolved(file.dictionary(of: pages[index])?["Resources"]).flatMap(PDFRawDictionary.init),
                  let drawings = file.resolved(resources["XObject"]).flatMap(PDFRawDictionary.init), drawings.entries.count == 1,
                  let form = PDFStructure.Reference(drawings.entries[0].value), let group = file.dictionary(of: form)?["Group"],
                  let corrected = corrected(group: group), let start = file.offset(of: form),
                  let place = file.bytes.range(of: group, in: start..<file.bytes.count) else { continue }
            result.replaceSubrange(place, with: corrected)
        }
        return result
    }

    /// The group of a Form, mixed in the RGB of the device, in as many bytes. Nil when it is not one PDFKit makes.
    private static func corrected(group: Data) -> Data? {
        guard let entries = PDFRawDictionary(group), Set(entries.entries.map(\.key)) == ["S", "CS", "I", "K"],
              entries.reference("CS") != nil, entries["I"] == Data("true".utf8), entries["K"] == Data("false".utf8) else { return nil }
        // /K is false when it is left out, which makes the room.
        let start = Data("<< /S /Transparency /CS /DeviceRGB /I true".utf8), end = Data(">>".utf8)
        let room = group.count - start.count - end.count
        return room < 0 ? nil : start + Data(repeating: UInt8(ascii: " "), count: room) + end
    }

    /// Whether PDFKit puts the drawing of a page into a Form and chooses the colors it is mixed in. It looks at what the
    /// page has among its resources, used or not. A page that was written like that before has the blend mode inside its
    /// Form, and keeps the look it has in its file.
    private static func isPutIntoAForm(_ page: CGPDFPage) -> Bool {
        guard let dictionary = page.dictionary else { return false }
        var group: CGPDFDictionaryRef?, colors: CGPDFObjectRef?
        if CGPDFDictionaryGetDictionary(dictionary, "Group", &group), let group, CGPDFDictionaryGetObject(group, "CS", &colors) { return false }

        var states: CGPDFDictionaryRef?
        guard let resources = resources(of: dictionary), CGPDFDictionaryGetDictionary(resources, "ExtGState", &states), let states else { return false }
        var isFound = false
        CGPDFDictionaryApplyBlock(states, { _, object, _ in
            var state: CGPDFDictionaryRef?
            if CGPDFObjectGetValue(object, .dictionary, &state), let state, hasBlendMode(state) { isFound = true }
            return !isFound
        }, nil)
        return isFound
    }

    private static func hasBlendMode(_ state: CGPDFDictionaryRef) -> Bool {
        var name: UnsafePointer<CChar>?, names: CGPDFArrayRef?
        // A list names several, of which the first one known counts.
        if !CGPDFDictionaryGetName(state, "BM", &name), CGPDFDictionaryGetArray(state, "BM", &names), let names { CGPDFArrayGetName(names, 0, &name) }
        return name.map { !["Normal", "Compatible"].contains(String(cString: $0)) } ?? false
    }

    /// What the page draws with, which a node of the page tree above it may say.
    private static func resources(of page: CGPDFDictionaryRef) -> CGPDFDictionaryRef? {
        var node = page
        // A broken file may lead around in a circle.
        for _ in 0..<64 {
            var resources: CGPDFDictionaryRef?, parent: CGPDFDictionaryRef?
            if CGPDFDictionaryGetDictionary(node, "Resources", &resources) { return resources }
            guard CGPDFDictionaryGetDictionary(node, "Parent", &parent), let parent else { return nil }
            node = parent
        }
        return nil
    }
}

extension PDFDocument {
    /// The document as PDFKit writes the whole of it, in the colors its pages have here. See `BlendingColorFix`.
    func writtenInOwnColors(options: [PDFDocumentWriteOption: Any] = [:]) -> Data? {
        dataRepresentation(options: options).map { BlendingColorFix.corrected($0, of: self) }
    }
}
