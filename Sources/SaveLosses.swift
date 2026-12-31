import PDFKit

// What a save leaves out. PDFKit writes the whole file again on every save, with only what it knows of; the
// rest is gone without a word (tried on macOS and iOS with a file that has all of these). The window says so
// as it opens such a file, while the file is still whole.

/// Something in a PDF that is not in it any more once it is saved here.
enum SaveLoss: CaseIterable {
    case attachedFiles, scripts, layers, multimedia, xfaForm, pageLabels, readingDirection, accessibilityTags, conformance, otherAppsData

    var name: String {
        switch self {
        case .attachedFiles: String(localized: "Attached files")
        case .scripts: String(localized: "Scripts, such as calculations in a form")
        case .layers: String(localized: "Layers, with everything on those that are hidden")
        case .multimedia: String(localized: "Video, sound and 3D")
        case .xfaForm: String(localized: "The XFA version of the form")
        case .pageLabels: String(localized: "Page numbers of its own, such as i, ii, iii")
        case .readingDirection: String(localized: "The setting to read from right to left")
        case .accessibilityTags: String(localized: "Accessibility tags")
        case .conformance: String(localized: "Conformance to PDF/A or PDF/X")
        case .otherAppsData: String(localized: "Editing data of the app it was made in")
        }
    }

    /// Those that a document has, in the order above. None while it is locked: it is asked again after the password.
    @MainActor
    static func all(in document: PDFDocument) -> [SaveLoss] {
        guard !document.isLocked, let file = document.documentRef, let catalog = file.catalog else { return [] }
        var found: Set<SaveLoss> = []
        let names = dictionary(catalog, "Names")
        if dictionary(names, "EmbeddedFiles") != nil { found.insert(.attachedFiles) }
        if dictionary(names, "JavaScript") != nil || isScript(dictionary(catalog, "OpenAction")) || hasScript(dictionary(catalog, "AA")) {
            found.insert(.scripts)
        }
        if array(dictionary(catalog, "OCProperties"), "OCGs").map(CGPDFArrayGetCount) ?? 0 > 0 { found.insert(.layers) }
        if let form = dictionary(catalog, "AcroForm"), has(form, "XFA") { found.insert(.xfaForm) }
        if name(dictionary(catalog, "ViewerPreferences"), "Direction") == "R2L" { found.insert(.readingDirection) }
        if dictionary(catalog, "StructTreeRoot") != nil { found.insert(.accessibilityTags) }
        if array(catalog, "OutputIntents").map(CGPDFArrayGetCount) ?? 0 > 0 { found.insert(.conformance) }
        if dictionary(catalog, "PieceInfo") != nil { found.insert(.otherAppsData) }

        // Numbers that only count the pages are not missed.
        let hasLabels = dictionary(catalog, "PageLabels") != nil
        for index in 0..<file.numberOfPages {
            guard let page = file.page(at: index + 1)?.dictionary else { continue }
            if hasLabels, !found.contains(.pageLabels), let label = document.page(at: index)?.label, label != "\(index + 1)" { found.insert(.pageLabels) }
            if hasScript(dictionary(page, "AA")) { found.insert(.scripts) }
            if dictionary(page, "PieceInfo") != nil { found.insert(.otherAppsData) }
            guard let annotations = array(page, "Annots") else { continue }
            for place in 0..<CGPDFArrayGetCount(annotations) {
                var entry: CGPDFDictionaryRef?
                guard CGPDFArrayGetDictionary(annotations, place, &entry), let annotation = entry else { continue }
                switch name(annotation, "Subtype") {
                case "FileAttachment": found.insert(.attachedFiles)
                case "Screen", "RichMedia", "Movie", "Sound", "3D": found.insert(.multimedia)
                default: break
                }
                // The scripts of a field may be kept with the field its widgets belong to.
                if isScript(dictionary(annotation, "A")) || hasScript(dictionary(annotation, "AA"))
                    || hasScript(dictionary(dictionary(annotation, "Parent"), "AA")) { found.insert(.scripts) }
            }
        }
        return allCases.filter(found.contains)
    }

    // MARK: Reading the file

    private static func dictionary(_ dictionary: CGPDFDictionaryRef?, _ key: String) -> CGPDFDictionaryRef? {
        var value: CGPDFDictionaryRef?
        return dictionary.flatMap { CGPDFDictionaryGetDictionary($0, key, &value) ? value : nil }
    }

    private static func array(_ dictionary: CGPDFDictionaryRef?, _ key: String) -> CGPDFArrayRef? {
        var value: CGPDFArrayRef?
        return dictionary.flatMap { CGPDFDictionaryGetArray($0, key, &value) ? value : nil }
    }

    private static func name(_ dictionary: CGPDFDictionaryRef?, _ key: String) -> String? {
        var value: UnsafePointer<CChar>?
        guard let dictionary, CGPDFDictionaryGetName(dictionary, key, &value) else { return nil }
        return value.map { String(cString: $0) }
    }

    private static func has(_ dictionary: CGPDFDictionaryRef, _ key: String) -> Bool {
        var value: CGPDFObjectRef?
        return CGPDFDictionaryGetObject(dictionary, key, &value)
    }

    private static func isScript(_ action: CGPDFDictionaryRef?) -> Bool { name(action, "S") == "JavaScript" }

    /// Whether one of the actions for different occasions is a script.
    private static func hasScript(_ actions: CGPDFDictionaryRef?) -> Bool {
        guard let actions else { return false }
        var found = false
        CGPDFDictionaryApplyBlock(actions, { _, value, _ in
            var action: CGPDFDictionaryRef?
            if CGPDFObjectGetValue(value, .dictionary, &action), isScript(action) { found = true }
            return !found
        }, nil)
        return found
    }
}

extension ViewerModel {
    /// Tells the person, once the window shows the pages, what of this PDF would be lost by saving it here.
    /// Called with the other notices about the file as it was opened.
    func showSaveLossNoticeIfNeeded() {
        let losses = SaveLoss.all(in: document)
        guard !losses.isEmpty else { return }
        saveLossNotice = String(localized: "If you save this PDF here, it loses the following, which Karuwaza PDF cannot keep:")
            + "\n\n" + losses.map { "• \($0.name)" }.joined(separator: "\n") + "\n\n"
            + String(localized: "Keep a copy of the original file if you need them.")
    }
}
