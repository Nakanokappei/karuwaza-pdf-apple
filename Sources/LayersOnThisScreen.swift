import ObjectiveC
import PDFKit

// What the Layers panel does to an annotation on this screen only: hide it, or lock it against changes. Neither
// is an edit. Nothing of it reaches the file, another document or the printer, there is nothing to undo, and it
// is gone when the document is closed.
//
// The state is kept with the annotation, as PDFKit's annotations are the only ones to say what is on a page. An
// annotation drawn anew, in another color or size, takes it over from the one before (`AnnotationEdit.swap`).

/// Something that is so for the current thread while it does one thing.
struct ThreadFlag {
    let key: String

    var isSet: Bool { Thread.current.threadDictionary[key] != nil }

    func set<Result>(during body: () -> Result) -> Result {
        // What is done may come here again, so only the outermost call ends it.
        guard !isSet else { return body() }
        Thread.current.threadDictionary[key] = true
        defer { Thread.current.threadDictionary.removeObject(forKey: key) }
        return body()
    }
}

/// Keeps what is hidden on this screen off the page view.
///
/// Setting `shouldDisplay` would do that too, but PDFKit writes it into the flags of the annotation (/F), and so
/// into every file and copy made meanwhile. So only the answer is changed. The page view asks for it; writing,
/// copying and thumbnails go by the flags and have everything (seen on macOS 26). `PDFPage.draw` asks as well, so
/// pictures of pages that are to be kept are drawn within `showingAll`. So does `PDFView` when it prints, for which
/// the print panel's preview and the printed page are told apart from the screen by the print operation.
///
/// The property is replaced on PDFKit's class, as in `MarkupLineFix`: PDFKit has a class of its own for each kind
/// of annotation, and one of ours could not stand in for all of them.
enum LayersHiddenHere {
    private static let allShown = ThreadFlag(key: "KaruwazaPDF.LayersShown")

    /// Whether everything is to be drawn: for a file made from the page, or for paper.
    fileprivate static var areAllShown: Bool {
        #if os(macOS)
        allShown.isSet || NSPrintOperation.current != nil
        #else
        allShown.isSet
        #endif
    }

    static func showingAll<Result>(_ body: () -> Result) -> Result { allShown.set(during: body) }

    /// Has the page view ask again which annotations of a page it shows. It remembers the answers until an annotation
    /// or this setting of the page changes, whatever `annotationsChanged(on:)` is told (seen on macOS 26).
    @MainActor
    static func showAgain(on page: PDFPage) {
        let displayed = page.displaysAnnotations
        page.displaysAnnotations = !displayed
        page.displaysAnnotations = displayed
    }

    /// Replaces the property once, when something is hidden for the first time.
    fileprivate static let installed: Void = {
        let selector = #selector(getter: PDFAnnotation.shouldDisplay)
        guard let method = class_getInstanceMethod(PDFAnnotation.self, selector) else { return }
        typealias ShouldDisplay = @convention(c) (PDFAnnotation, Selector) -> Bool
        let original = unsafeBitCast(method_getImplementation(method), to: ShouldDisplay.self)
        let replacement: @convention(block) (PDFAnnotation) -> Bool = { annotation in
            original(annotation, selector) && (!annotation.isHiddenHere || areAllShown)
        }
        method_setImplementation(method, imp_implementationWithBlock(replacement))
    }()
}

extension PDFAnnotation {
    nonisolated(unsafe) private static var hiddenKey: UInt8 = 0
    nonisolated(unsafe) private static var lockedKey: UInt8 = 0

    /// Whether it is hidden on this screen only. What the file says is `isHiddenInFile`.
    var isHiddenHere: Bool {
        get { objc_getAssociatedObject(self, &Self.hiddenKey) != nil }
        set {
            if newValue { LayersHiddenHere.installed }
            objc_setAssociatedObject(self, &Self.hiddenKey, newValue ? true : nil, .OBJC_ASSOCIATION_RETAIN)
        }
    }

    /// Whether it is locked against changes here only. What the file says is `isLockedInFile`.
    var isLockedHere: Bool {
        get { objc_getAssociatedObject(self, &Self.lockedKey) != nil }
        set { objc_setAssociatedObject(self, &Self.lockedKey, newValue ? true : nil, .OBJC_ASSOCIATION_RETAIN) }
    }

    /// Takes over both from the annotation it stands in for. PDFKit's copies come without.
    func takeStateHere(from annotation: PDFAnnotation) {
        if isHiddenHere != annotation.isHiddenHere { isHiddenHere = annotation.isHiddenHere }
        if isLockedHere != annotation.isLockedHere { isLockedHere = annotation.isLockedHere }
    }
}
