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
}

extension PDFAnnotation {
    var flagsInFile: AnnotationFlags {
        let value = value(forAnnotationKey: PDFAnnotationKey(rawValue: "/F"))
        return AnnotationFlags(rawValue: (value as? NSNumber)?.intValue ?? 0)
    }

    /// Whether the file says that it is not to be changed. The file can lock its place and its text apart;
    /// here either locks all of it, as most changes draw an annotation anew with both. A form field has a flag
    /// of its own for what is filled in, and a pop-up goes with its note.
    var isLockedInFile: Bool {
        switch type {
        case "Widget": isReadOnly
        case "Popup": false
        default: !flagsInFile.isDisjoint(with: [.readOnly, .locked, .lockedContents])
        }
    }

    /// Whether the file says that it is not to be shown. What is really seen here `shouldDisplay` tells.
    var isHiddenInFile: Bool { !flagsInFile.isDisjoint(with: [.hidden, .noView]) }

    /// Whether the file lets it be printed.
    var isPrintedFromFile: Bool { flagsInFile.contains(.print) && !flagsInFile.contains(.hidden) }
}
