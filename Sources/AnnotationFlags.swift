import PDFKit

// What a file says of an annotation in its flags (/F; ISO 32000, 12.5.3). PDFKit keeps them but does not act on
// all of them: it lets a locked annotation be changed, and on the Mac a page view shows one with the Hidden
// flag, for which `shouldDisplay` is true. Only No View keeps one off the page there.

/// The flags of an annotation that this app looks at.
struct AnnotationFlags: OptionSet {
    let rawValue: Int

    /// Neither shown nor printed.
    static let hidden = AnnotationFlags(rawValue: 1 << 1)
    static let print = AnnotationFlags(rawValue: 1 << 2)
    /// Not shown, but printed if `print` is there too.
    static let noView = AnnotationFlags(rawValue: 1 << 5)
    static let readOnly = AnnotationFlags(rawValue: 1 << 6)
    static let locked = AnnotationFlags(rawValue: 1 << 7)
    static let lockedContents = AnnotationFlags(rawValue: 1 << 9)

    /// Any of these keeps an annotation from being changed here.
    static let locks: AnnotationFlags = [.readOnly, .locked, .lockedContents]
}

extension PDFAnnotation {
    var flagsInFile: AnnotationFlags {
        get {
            let value = value(forAnnotationKey: PDFAnnotationKey(rawValue: "/F"))
            return AnnotationFlags(rawValue: (value as? NSNumber)?.intValue ?? 0)
        }
        set { setValue(newValue.rawValue, forAnnotationKey: PDFAnnotationKey(rawValue: "/F")) }
    }

    /// Whether the file says that it is not to be changed. The file can lock its place and its text apart;
    /// here either locks all of it, as most changes draw an annotation anew with both. A form field has a flag
    /// of its own for what is filled in, and a pop-up goes with its note.
    var isLockedInFile: Bool {
        switch type {
        case "Widget": isReadOnly
        case "Popup": false
        default: !flagsInFile.isDisjoint(with: .locks)
        }
    }

    /// Whether the file says that it is not to be shown. What is really seen here `shouldDisplay` tells.
    var isHiddenInFile: Bool { !flagsInFile.isDisjoint(with: [.hidden, .noView]) }

    /// Whether the file lets it be printed.
    var isPrintedFromFile: Bool { flagsInFile.contains(.print) && !flagsInFile.contains(.hidden) }
}

// MARK: - The name in the Layers panel

extension PDFAnnotation {
    private static let nameKey = PDFAnnotationKey(rawValue: "/KaruwazaName")

    /// What the person calls it in the Layers panel, saved with it under a key of this app. The names PDF itself has
    /// say something else: /NM is the annotation's identity, /Name the picture of a note and /T the author.
    /// An object has it in its description, as it is no annotation in the file.
    var layerName: String? {
        get {
            let name = PageObject(of: self)?.name ?? value(forAnnotationKey: Self.nameKey) as? String
            return name.flatMap { $0.isEmpty ? nil : $0 }
        }
        set {
            if var object = PageObject(of: self) {
                object.name = newValue
                setValue(object.markerValue, forAnnotationKey: PageObject.markerKey)
            } else if let newValue {
                setValue(newValue, forAnnotationKey: Self.nameKey)
            } else {
                removeValue(forAnnotationKey: Self.nameKey)
            }
        }
    }
}
