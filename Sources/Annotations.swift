import PDFKit
import SwiftUI

#if os(macOS)
typealias PlatformColor = NSColor
typealias PlatformBezierPath = NSBezierPath
#else
typealias PlatformColor = UIColor
typealias PlatformBezierPath = UIBezierPath
#endif

/// The categories the Annotate menu is divided into. Which one a tool or a text markup belongs to
/// is decided by their own `category`, here only, so that every list of tools is divided alike.
enum AnnotationCategory: String, CaseIterable, Identifiable {
    case markers = "Markers"
    case stickyNotes = "Sticky Notes"
    case proofreading = "Proofreading"
    case shapes = "Shapes"
    case fillIn = "Fill In"
    /// Shown as Signature & Stamp (`title`). The raw value stays as it was: it is kept with where the
    /// panels are, and another one would lose a person's panel.
    case signatureAndSeal = "Signature & Seal"
    /// The color of annotations added from now on, whatever their tool; it has no tools itself.
    case color = "Color"

    /// Those that a menu lists; the color is a panel, or a menu of its own.
    static let withTools = allCases.filter { $0 != .color }
    /// Whether it fills in the document, which is Viewing's, rather than annotating it.
    var isFillingIn: Bool { self == .fillIn || self == .signatureAndSeal }

    var id: Self { self }
    var title: LocalizedStringKey { self == .signatureAndSeal ? "Signature & Stamp" : LocalizedStringKey(rawValue) }
    #if os(macOS)
    /// The same name as `title`, for a window's title and for VoiceOver.
    var localizedName: String {
        self == .signatureAndSeal ? String(localized: "Signature & Stamp") : String(localized: String.LocalizationValue(rawValue))
    }
    #endif

    var systemImage: String {
        switch self {
        case .markers: "highlighter"
        case .stickyNotes: "note.text"
        case .proofreading: "text.badge.checkmark"
        case .shapes: "square.on.circle"
        case .fillIn: "square.and.pencil"
        case .signatureAndSeal: "signature"
        case .color: "paintpalette"
        }
    }

    /// The text markups listed in it.
    var markups: [TextMarkup] { TextMarkup.allCases.filter { $0.category == self } }
    /// The tools listed in it. The signature and stamp tools are picked by their sheets instead.
    var tools: [AnnotationTool] { AnnotationTool.allCases.filter { $0.category == self && !$0.placesPicture } }
}

/// The tools of the Annotate menu. The Hand Tool, which is in use until another is picked, moves the
/// pages and selects nothing, so that nothing is changed by mistake (HandTool.swift). Select Text leaves
/// the page to PDFKit (scrolling and text selection); the others turn it into a drawing area where a tap
/// or drag adds an annotation.
/// Select Annotation picks an annotation already on the page, to move, resize, recolor or delete it.
enum AnnotationTool: String, CaseIterable, Identifiable {
    case hand = "Hand Tool"
    case selectText = "Select Text"
    case selectAnnotation = "Select Annotation"
    case note = "Note"
    /// A sheet of paper with its text on it (PaperStickyNote.swift), in one of several sizes. It
    /// comes after Note.
    case paperStickyNote = "Paper Sticky Note"
    /// An arrow at the point pressed (ArrowStickyNote.swift).
    case arrowStickyNote = "Arrow Sticky Note"
    /// A clear strip over a line, with a colored tab at the page's edge (FilmStickyNote.swift).
    case filmStickyNote = "Film Sticky Note"
    /// A sheet with a text and a tail to the point the drag began at (Callout.swift).
    case callout = "Callout"
    /// A mark between two characters, with the text to insert there (Proofreading.swift).
    case insertText = "Insert Text"
    case freehand = "Freehand"
    case rectangle = "Rectangle"
    case oval = "Oval"
    case line = "Line"
    case arrow = "Arrow"
    // The marks of Viewing (FillMark.swift), named as there.
    case check = "Check"
    case fillSquare = "Fill with ■"
    case fillCircle = "Fill with ●"
    case circleAround = "Circle Around"
    case roundedBoxAround = "Rounded Box Around"
    case strikeLine = "Draw Strike Line"
    /// Text sized to fit the area dragged over (OneLineText.swift), also Viewing's.
    case oneLineText = "Fit Text on One Line"
    /// Text put one character to a box, in evenly spaced boxes (TextInBoxes.swift), also Viewing's.
    case textInBoxes = "Fit Text in Boxes"
    /// Placing a signature that becomes part of the page; Add Signature picks it, not the menu.
    case signature = "Signature"
    /// The same for a stamp, which Add Stamp picks.
    case seal = "Stamp"

    /// The tools that serve every category, listed before them.
    static let selecting = allCases.filter { $0.category == nil }

    /// The category it is listed in; nil for the Hand Tool and the two that select.
    var category: AnnotationCategory? {
        switch self {
        case .hand, .selectText, .selectAnnotation: nil
        case .note, .paperStickyNote, .arrowStickyNote, .filmStickyNote, .callout: .stickyNotes
        case .insertText: .proofreading
        case .freehand, .rectangle, .oval, .line, .arrow: .shapes
        case .check, .fillSquare, .fillCircle, .circleAround, .roundedBoxAround, .strikeLine,
             .oneLineText, .textInBoxes: .fillIn
        case .signature, .seal: .signatureAndSeal
        }
    }

    /// What can be chosen for what the tool adds from now on: which of the colors is its, and the pattern.
    var options: [AnnotationToolOption] {
        switch self {
        // A picture has the colors chosen in its sheet.
        case .hand, .selectText, .selectAnnotation, .signature, .seal: []
        case .note, .paperStickyNote, .filmStickyNote, .callout: [.stickyNoteColor]
        case .arrowStickyNote: [.stickyNoteColor, .pattern]
        case .insertText, .freehand, .rectangle, .oval, .line, .arrow, .check, .fillSquare, .fillCircle,
             .circleAround, .roundedBoxAround, .strikeLine, .oneLineText, .textInBoxes: [.color]
        }
    }

    /// Whether the clicks and drags go to the page view itself, with nothing of the app laid over it.
    var isForReading: Bool { self == .hand || self == .selectText }
    /// The mark this tool makes, or nil for another tool.
    var mark: FillMark? { FillMark(rawValue: rawValue) }
    /// Whether the tool fills in the document, which is Viewing's, rather than annotating it.
    var isFillIn: Bool { mark != nil || asksForText || placesPicture }
    /// Whether a drag with the tool opens the sheet that asks for text (FillInText.swift).
    var asksForText: Bool { self == .oneLineText || self == .textInBoxes }
    /// Whether the tool places a picture chosen in a sheet, rather than being picked in the menu.
    var placesPicture: Bool { self == .signature || self == .seal }

    var id: Self { self }
    var title: LocalizedStringKey { LocalizedStringKey(rawValue) }
    /// The same name where a string is needed: for Undo and in the comment list.
    var localizedName: String { String(localized: String.LocalizationValue(rawValue)) }

    var systemImage: String {
        switch self {
        case .hand: "hand.raised"
        case .selectText: "character.cursor.ibeam"
        case .selectAnnotation: "hand.point.up.left"
        case .note: "note.text"
        case .paperStickyNote: "note"
        case .arrowStickyNote: "arrowshape.left"
        case .filmStickyNote: "rectangle.trailingthird.inset.filled"
        case .callout: "bubble.left"
        case .insertText: "text.insert"
        case .freehand: "scribble"
        case .rectangle: "rectangle"
        case .oval: "circle"
        case .line: "line.diagonal"
        case .arrow: "arrow.up.right"
        case .check: "checkmark.square"
        case .fillSquare: "square.fill"
        case .fillCircle: "circle.fill"
        case .circleAround: "a.circle"
        case .roundedBoxAround: "a.square"
        case .strikeLine: "minus"
        case .oneLineText: "character.textbox"
        case .textInBoxes: "rectangle.split.3x1"
        case .signature: "signature"
        case .seal: "seal"
        }
    }
}

/// A choice that goes with a tool, for the annotations added from now on.
enum AnnotationToolOption: Identifiable {
    /// The color of annotations other than sticky notes (`AnnotationColor`).
    case color
    /// The color of every kind of sticky note (`StickyNoteColor`).
    case stickyNoteColor
    /// The arrow sticky note's.
    case pattern

    var id: Self { self }

    var title: LocalizedStringKey {
        switch self {
        case .color: AnnotationCategory.color.title
        case .stickyNoteColor: "Sticky Note Color"
        case .pattern: "Pattern"
        }
    }

    var systemImage: String { self == .pattern ? "circle.grid.2x2" : AnnotationCategory.color.systemImage }
}

/// The text markup commands, applied to the selected text.
enum TextMarkup: String, CaseIterable, Identifiable {
    case highlight = "Highlight"
    case underline = "Underline"
    /// Strikes the text out and asks for the one to put in its place (Proofreading.swift).
    case replaceText = "Replace Text"
    /// Strikes the text out, which is how a proofreader deletes; the text stays in the document.
    case deleteText = "Delete Text"

    var id: Self { self }
    var title: LocalizedStringKey { LocalizedStringKey(rawValue) }

    /// The category it is listed in.
    var category: AnnotationCategory {
        switch self {
        case .highlight, .underline: .markers
        case .replaceText, .deleteText: .proofreading
        }
    }

    var subtype: PDFAnnotationSubtype {
        switch self {
        case .highlight: .highlight
        case .underline: .underline
        case .replaceText, .deleteText: .strikeOut
        }
    }

    var systemImage: String {
        switch self {
        case .highlight: "highlighter"
        case .underline: "underline"
        case .replaceText: "arrow.left.arrow.right"
        case .deleteText: "strikethrough"
        }
    }

    /// The markup's color in the picked color; Standard keeps yellow highlights and red lines.
    func color(in picked: AnnotationColor) -> PlatformColor {
        switch self {
        case .highlight: picked.color(standard: .systemYellow).withAlphaComponent(0.5)
        case .underline, .replaceText, .deleteText: picked.color(standard: .systemRed)
        }
    }
}

/// The colors of the Annotate menu. Standard gives each kind its usual color: yellow highlights,
/// red lines and shapes. Sticky notes have colors of their own (`StickyNoteColor`).
enum AnnotationColor: String, CaseIterable, Identifiable {
    case standard = "Standard"
    case yellow = "Yellow"
    case red = "Red"
    case green = "Green"
    case blue = "Blue"
    case black = "Black"

    var id: Self { self }
    var title: LocalizedStringKey { LocalizedStringKey(rawValue) }

    /// The colors that can be given to an annotation already on the page (all but Standard).
    static let fixed = allCases.filter { $0 != .standard }

    /// This color, or `standard` for Standard.
    func color(standard: PlatformColor) -> PlatformColor {
        switch self {
        case .standard: standard
        case .yellow: .systemYellow
        case .red: .systemRed
        case .green: .systemGreen
        case .blue: .systemBlue
        case .black: .black
        }
    }

    /// The swatch shown beside the color's name (the name alone also tells the color).
    var swatch: Color {
        Color(color(standard: .systemRed))
    }
}

/// An annotation together with the page it sits on.
struct PlacedAnnotation {
    let annotation: PDFAnnotation
    let page: PDFPage
    /// For one that was taken off its page, the order of everything there before (`StackingOrder`), to put it
    /// back where it lay.
    var orderBefore: [PDFAnnotation] = []
}

/// How a drag with Select Annotation begins: what it does, and the selected annotation's outline
/// it starts from, in page view coordinates.
struct AnnotationDragStart: Equatable {
    enum Kind: Equatable {
        case move
        /// Resizing by the corner opposite `anchor`, which stays put.
        case resize(anchor: CGPoint)
    }

    let kind: Kind
    let rect: CGRect
}

/// One change to annotations. Applying it returns the change that undoes it.
enum AnnotationEdit {
    case add([PlacedAnnotation])
    case remove([PlacedAnnotation])
    /// Sets the text of each annotation: a comment and, where it has one, its pop-up.
    case setContents([(annotation: PDFAnnotation, contents: String?)])
    /// Moves or resizes the annotation to the bounds; a resized drawing is stretched to fit and
    /// drawn again from its own geometry.
    case setBounds(PDFAnnotation, CGRect)
    case setColor(PDFAnnotation, PlatformColor)
    /// Puts what was drawn anew, in another size or color or with other text, in the place of what
    /// was there: a mark, text or paper sticky note, both parts of an arrow sticky note, or an
    /// insertion mark with the text struck out for it.
    case swap([(old: PlacedAnnotation, new: PlacedAnnotation)])
    /// Gives what the Layers panel lists a name of the person's own, or takes it away.
    case setName(PDFAnnotation, String?)
    /// Sets what the file says of each annotation, to unlock it.
    case setFlags([(annotation: PDFAnnotation, flags: AnnotationFlags)])
    /// Gives the page this stacking order, in which the annotation has another place.
    case arrange(PDFAnnotation, on: PDFPage, order: [PDFAnnotation])

    @MainActor
    func apply() -> AnnotationEdit {
        switch self {
        case let .add(placed):
            for item in placed { Self.addToPage(item, among: placed) }
            // Once for each page, as putting the annotations in order takes them off and on again.
            for page in Set(placed.map(\.page)) {
                let before = placed.first { $0.page === page && !$0.orderBefore.isEmpty }?.orderBefore
                StackingOrder.arrange(page, as: before ?? StackingOrder.order(of: page))
            }
            return .remove(placed)
        case let .remove(placed):
            // Looked for before any of them is gone.
            let kept = placed.map { PlacedAnnotation(annotation: $0.annotation, page: $0.page, orderBefore: StackingOrder.order(of: $0.page)) }
            for item in placed { Self.removeFromPage(item) }
            return .add(kept)
        case let .setContents(texts):
            // Read every text before changing any: PDFKit may pass a comment's text on to its pop-up.
            let previous = texts.map { (annotation: $0.annotation, contents: $0.annotation.contents) }
            for (annotation, contents) in texts {
                annotation.contents = contents
                annotation.modificationDate = Date()
            }
            return .setContents(previous)
        case let .setBounds(annotation, bounds):
            let previous = annotation.bounds
            Self.stretchDrawing(of: annotation, from: previous.size, to: bounds.size)
            annotation.bounds = bounds
            annotation.modificationDate = Date()
            return .setBounds(annotation, previous)
        case let .setColor(annotation, color):
            let previous = annotation.color
            annotation.color = color
            annotation.modificationDate = Date()
            return .setColor(annotation, previous)
        case let .swap(changes):
            for (old, new) in changes {
                let order = StackingOrder.order(of: old.page).map { $0 === old.annotation ? new.annotation : $0 }
                Self.removeFromPage(old)
                new.annotation.takeStateHere(from: old.annotation)
                Self.addToPage(new, among: [new])
                StackingOrder.arrange(new.page, as: order)
            }
            return .swap(changes.map { (old: $0.new, new: $0.old) })
        // Neither changes what the annotation shows or says, so its date stays.
        case let .setName(annotation, name):
            let previous = annotation.layerName
            annotation.layerName = name
            return .setName(annotation, previous)
        case let .setFlags(changes):
            let previous = changes.map { (annotation: $0.annotation, flags: $0.annotation.flagsInFile) }
            for (annotation, flags) in changes { annotation.flagsInFile = flags }
            return .setFlags(previous)
        case let .arrange(annotation, page, order):
            let previous = StackingOrder.order(of: page)
            StackingOrder.arrange(page, as: order)
            return .arrange(annotation, on: page, order: previous)
        }
    }

    /// Puts an annotation on its page.
    ///
    /// PDFKit gives a note a pop-up of its own as it is added. A deleted note read from a file
    /// comes back together with the pop-up it had there, so the one PDFKit makes would be a
    /// second copy of its text, which the next Delete Comment would leave behind.
    @MainActor
    private static func addToPage(_ item: PlacedAnnotation, among placed: [PlacedAnnotation]) {
        item.page.addAnnotation(item.annotation)
        // A new note, added alone, keeps the pop-up PDFKit gave it.
        guard placed.contains(where: { $0.annotation.type == "Popup" }), let extra = item.annotation.popup,
              !placed.contains(where: { $0.annotation === extra }),
              item.page.annotations.contains(where: { $0 === extra }) else { return }
        item.page.removeAnnotation(extra)
    }

    /// Takes an annotation off its page so that it also leaves the screen.
    ///
    /// iOS and iPadOS PDFKit draw an annotation added while its page is shown on a layer of its
    /// own over the page. Its page view takes that layer away again when the annotation is
    /// removed, except for a Stamp: there it only looks among its own stamp pictures and leaves
    /// the layer in place (seen on iOS 26.2 in -[PDFPageView removeAnnotation:]). A deleted or
    /// undone signature, which is a Stamp, stayed drawn on the page although it was gone from the
    /// document. Hiding the stamp while it is still on the page makes PDFKit blank that layer;
    /// it is shown again once off the page, where PDFKit no longer reaches the layer, so the
    /// stamp is visible when Undo puts it back. macOS PDFKit has no such layers; the round trip
    /// changes nothing there, and the tests run it on macOS.
    @MainActor
    static func removeFromPage(_ item: PlacedAnnotation) {
        // A stamp the file already hides needs nothing; it must stay hidden when put back.
        guard item.annotation.type == "Stamp", item.annotation.shouldDisplay else {
            item.page.removeAnnotation(item.annotation)
            return
        }
        item.annotation.shouldDisplay = false
        item.page.removeAnnotation(item.annotation)
        item.annotation.shouldDisplay = true
    }

    /// Scales what is drawn relative to the bounds (freehand strokes, a line's ends) to new
    /// bounds of another size, and makes shapes and text boxes fill the new bounds.
    ///
    /// An annotation read from a file brings the look saved there (its appearance stream, /AP).
    /// PDFKit keeps drawing that look after the bounds change, scaled evenly into the new bounds,
    /// so a square widened to twice its width stayed a square in the middle and a text box kept
    /// its old lines (B25). Setting the bounds does not make PDFKit draw it again; dropping the
    /// saved look does, from the annotation's own color, border and text, on the page and in the
    /// next save. Undo resizes back the same way, so the old shape returns drawn by PDFKit: a
    /// look another app wrote (a cloudy border, say) is not restored, as PDFKit keeps no copy of
    /// it that could be put back.
    @MainActor
    private static func stretchDrawing(of annotation: PDFAnnotation, from oldSize: CGSize, to newSize: CGSize) {
        // An unchanged size is a move; a flat old size cannot be scaled from.
        guard oldSize != newSize, oldSize.width > 0, oldSize.height > 0 else { return }
        // A stamp's look is its picture (a signature), which should stretch with its bounds.
        if annotation.type != "Stamp" {
            annotation.removeValue(forAnnotationKey: .appearanceDictionary)
        }
        let scaleX = newSize.width / oldSize.width
        let scaleY = newSize.height / oldSize.height
        switch annotation.type {
        case "Ink":
            // Paths are replaced by scaled copies; PDFKit keeps no other copy of the strokes.
            for path in annotation.paths ?? [] {
                guard let scaled = path.copy() as? PlatformBezierPath else { continue }
                #if os(macOS)
                scaled.transform(using: AffineTransform(scaleByX: scaleX, byY: scaleY))
                #else
                scaled.apply(CGAffineTransform(scaleX: scaleX, y: scaleY))
                #endif
                annotation.remove(path)
                annotation.add(scaled)
            }
        case "Line":
            annotation.startPoint = CGPoint(x: annotation.startPoint.x * scaleX, y: annotation.startPoint.y * scaleY)
            annotation.endPoint = CGPoint(x: annotation.endPoint.x * scaleX, y: annotation.endPoint.y * scaleY)
        default:
            break
        }
    }

    /// The annotations that stay on their page and change there.
    var changedInPlace: [PDFAnnotation] {
        switch self {
        case .add, .remove, .swap, .arrange: []
        case let .setContents(texts): texts.map(\.annotation)
        case let .setFlags(changes): changes.map(\.annotation)
        case let .setBounds(annotation, _), let .setColor(annotation, _), let .setName(annotation, _): [annotation]
        }
    }

    /// The pages whose drawing changes.
    var pages: [PDFPage] {
        switch self {
        case let .add(placed), let .remove(placed): placed.map(\.page)
        case let .setContents(texts): texts.compactMap(\.annotation.page)
        case let .setFlags(changes): changes.compactMap(\.annotation.page)
        case let .setBounds(annotation, _), let .setColor(annotation, _), let .setName(annotation, _):
            annotation.page.map { [$0] } ?? []
        case let .swap(changes): changes.map(\.old.page)
        case let .arrange(_, page, _): [page]
        }
    }

    /// Where the change shows: the page and the area of it in page space, so Undo and Redo can
    /// scroll there. Taken from the edit itself, since an annotation taken off its page no longer
    /// knows the page.
    var place: (page: PDFPage, bounds: CGRect)? {
        switch self {
        case let .add(placed), let .remove(placed):
            placed.first.map { ($0.page, $0.annotation.bounds) }
        case let .setContents(texts):
            texts.first.flatMap { text in text.annotation.page.map { ($0, text.annotation.bounds) } }
        case let .setBounds(annotation, bounds):
            annotation.page.map { ($0, bounds) }
        case let .setFlags(changes):
            changes.first.flatMap { change in change.annotation.page.map { ($0, change.annotation.bounds) } }
        case let .setColor(annotation, _), let .setName(annotation, _):
            annotation.page.map { ($0, annotation.bounds) }
        case let .swap(changes): changes.last.map { ($0.new.page, $0.new.annotation.bounds) }
        case let .arrange(annotation, page, _): (page, annotation.bounds)
        }
    }

    /// The annotations it takes off the page.
    var removed: [PDFAnnotation] {
        if case let .remove(placed) = self { placed.map(\.annotation) } else { [] }
    }
}

/// The comment open in the comment editor.
struct CommentEditing: Identifiable {
    let annotation: PDFAnnotation
    var id: ObjectIdentifier { ObjectIdentifier(annotation) }

    /// The words of an arrow sticky note with a tab are on that, also when they are edited from its arrow,
    /// and those of a replacement on its mark, also from the text struck out.
    @MainActor
    init(annotation: PDFAnnotation) {
        self.annotation = ArrowStickyNote.tab(ofArrow: annotation) ?? InsertionMark.mark(ofStruck: annotation) ?? annotation
    }
}

/// One row of the comment list: an annotation a person added, with where it is.
struct CommentItem: Identifiable {
    let annotation: PDFAnnotation
    let pageIndex: Int
    /// Copied when the list is built, so a row redraws when its text changes; the annotation
    /// itself is a reference SwiftUI cannot compare.
    let contents: String
    let author: String
    var id: ObjectIdentifier { ObjectIdentifier(annotation) }

    init(annotation: PDFAnnotation, pageIndex: Int) {
        self.annotation = annotation
        self.pageIndex = pageIndex
        contents = annotation.contents ?? ""
        author = annotation.userName ?? ""
    }

    /// The annotation kind as the Annotate menu names it, or the PDF name for kinds it cannot add.
    @MainActor
    var kindName: String {
        if let object = PageObject(of: annotation) { return object.localizedName }
        return switch annotation.type {
        case "Highlight": String(localized: "Highlight")
        case "Underline": String(localized: "Underline")
        case "StrikeOut": String(localized: "Delete Text")
        case "Caret": String(localized: String.LocalizationValue(proofreadingCommand.name))
        case "Text": String(localized: "Note")
        case "Ink": String(localized: "Freehand")
        case "Square": String(localized: "Rectangle")
        case "Circle": String(localized: "Oval")
        // PDF has no arrow kind: an arrow is a line with an arrowhead at its end.
        case "Line": annotation.endLineStyle == .none ? String(localized: "Line") : String(localized: "Arrow")
        case "FreeText": stickyNoteTool?.localizedName ?? String(localized: "Text Box")
        case "Stamp": stampTool?.localizedName ?? String(localized: "Stamp")
        case "Widget": formField.name
        case "Link": String(localized: "Link")
        default: annotation.type ?? String(localized: "Annotation")
        }
    }

    @MainActor
    var systemImage: String {
        if let object = PageObject(of: annotation) { return object.systemImage }
        return switch annotation.type {
        case "Highlight": "highlighter"
        case "Underline": "underline"
        case "StrikeOut": "strikethrough"
        case "Caret": proofreadingCommand.systemImage
        case "Text": "note.text"
        case "Ink": "scribble"
        case "Square": "rectangle"
        case "Circle": "circle"
        case "Line": annotation.endLineStyle == .none ? "line.diagonal" : "arrow.up.right"
        case "FreeText": stickyNoteTool?.systemImage ?? "text.bubble"
        case "Stamp": stampTool?.systemImage ?? "seal"
        case "Widget": formField.systemImage
        case "Link": "link"
        default: "text.bubble"
        }
    }

    /// The kind of a form field, and its symbol.
    private var formField: (name: String, systemImage: String) {
        switch annotation.widgetFieldType {
        case .text: (String(localized: "Text Field"), "character.cursor.ibeam")
        case .choice: (String(localized: "Choice Field"), "list.bullet.rectangle")
        case .signature: (String(localized: "Signature Field"), "signature")
        case .button:
            switch annotation.widgetControlType {
            case .checkBoxControl: (String(localized: "Check Box"), "checkmark.square")
            case .radioButtonControl: (String(localized: "Radio Button"), "circle.inset.filled")
            default: (String(localized: "Button"), "button.horizontal")
            }
        default: (String(localized: "Form Field"), "rectangle.and.pencil.and.ellipsis")
        }
    }

    /// What made this insertion mark; one of another app's is an insertion.
    @MainActor
    private var proofreadingCommand: (name: String, systemImage: String) {
        InsertionMark.command(for: annotation) ?? (AnnotationTool.insertText.rawValue, AnnotationTool.insertText.systemImage)
    }

    /// The tool that made this text box, when it is a sticky note of this app's.
    private var stickyNoteTool: AnnotationTool? { FillInStamp.stickyNote(of: annotation).map { type(of: $0).tool } }

    /// The tool that made this stamp, when it is a signature, a seal, a mark or text of this app's.
    private var stampTool: AnnotationTool? {
        if let kind = FillInPicture.Kind(of: annotation) { return kind.tool }
        if let text = FillInStamp.text(of: annotation) { return type(of: text).tool }
        return FillMark.Drawing(of: annotation).flatMap { AnnotationTool(rawValue: $0.mark.rawValue) }
    }
}

extension ViewerModel {
    /// Whether anything in the category can be used now: the mode and the file's permissions decide.
    func canUse(_ category: AnnotationCategory) -> Bool {
        switch category {
        case .markers, .stickyNotes, .proofreading, .shapes: canAnnotate
        case .fillIn, .signatureAndSeal: fillInPlacement != nil
        case .color: true
        }
    }
}

extension ViewerModel {
    /// Annotation kinds that are not comments: links, form fields and the pop-ups other comments own.
    private static let nonCommentTypes: Set<String> = ["Link", "Widget", "Popup"]

    /// Every comment in the document, in page order. An arrow sticky note with a tab is one, listed as the tab,
    /// and so is a replacement, listed as its mark.
    var comments: [CommentItem] {
        _ = revision
        return (0..<document.pageCount).flatMap(comments(onPage:))
    }

    /// Those on one page, the lowest first.
    func comments(onPage index: Int) -> [CommentItem] {
        guard let page = document.page(at: index) else { return [] }
        return page.annotations
            .filter { !Self.nonCommentTypes.contains($0.type ?? "") && !$0.isPageObject && ArrowStickyNote.tab(ofArrow: $0) == nil
                && InsertionMark.mark(ofStruck: $0) == nil }
            .map { CommentItem(annotation: $0, pageIndex: index) }
    }

    // MARK: - Adding

    /// Marks up the selected text; for Replace Text, the new text is asked for first.
    func markUpSelection(_ markup: TextMarkup) {
        guard markup != .replaceText else { return askForReplacement() }
        let placed = markupOfSelection(markup)
        guard !placed.isEmpty else { return }
        apply(.add(placed), actionName: String(localized: String.LocalizationValue(markup.rawValue)))
        pdfView?.clearSelection()
    }

    /// The markup of the selected text, not yet on its pages: one annotation per line, so wrapped
    /// text is covered exactly.
    func markupOfSelection(_ markup: TextMarkup) -> [PlacedAnnotation] {
        guard let selection = pdfView?.currentSelection else { return [] }
        var placed: [PlacedAnnotation] = []
        let places = SelectionPlaces()
        for page in selection.pages {
            // Empty lines (e.g. a selected paragraph break) have no place, so nothing to mark.
            for bounds in places.linePlaces(of: selection, on: page) {
                let line = ProofreadLine(at: CGPoint(x: bounds.midX, y: bounds.midY), on: page, places: places)
                let annotation = Self.markup(markup, covering: bounds, turn: line.turn, color: markup.color(in: annotationColor))
                placed.append(PlacedAnnotation(annotation: annotation, page: page))
            }
        }
        return placed
    }

    /// A markup of one line of text, which is turned that far from left to right in the page's own
    /// space (`InsertionMark.turn`).
    static func markup(_ markup: TextMarkup, covering bounds: CGRect, turn: Int, color: PlatformColor) -> PDFAnnotation {
        // The look PDFKit saves for an underline is cut off at the annotation's bounds, and the line is
        // moved up the page by its own thickness (0.08 of the letters' height), whichever way the text
        // runs. On text that is not upright in the page's own space that took it over the edge: in
        // Adobe Acrobat half the line was gone, or all of it. So the bounds get the room it needs.
        let height = PageRedraw.shownSize(of: bounds.size, turnedBy: turn).height
        let room = markup == .underline && turn != 0 ? height * 0.12 : 0
        let annotation = PDFAnnotation(bounds: bounds.insetBy(dx: -room, dy: -room), forType: markup.subtype, withProperties: nil)
        annotation.color = color
        // Quad points tell which area the markup covers, and which way its line runs. They are
        // relative to the annotation's bounds.
        annotation.quadrilateralPoints = quadPoints(covering: bounds, turn: turn).map {
            NSValue(quadPoint: CGPoint(x: $0.quadPoint.x + room, y: $0.quadPoint.y + room))
        }
        return annotation
    }

    /// Adds what the current tool draws from a tap or drag in the page view.
    /// `viewPoints` are in the page view's coordinates, top-left origin, in drag order.
    func addDrawing(from viewPoints: [CGPoint]) {
        // Drawing on the pages takes the keyboard there, as a click on the page view does. The
        // drawing layer over the pages moves no first responder, so the Delete key went on to the
        // thumbnails clicked before and deleted the page drawn on. Now it deletes what was drawn,
        // which stays selected (`selectPlaced`).
        returnKeysToPages()
        guard let first = viewPoints.first, let (page, start) = pagePoint(fromView: first) else { return }
        let points = viewPoints.compactMap { pagePoint(fromView: $0, on: page) }
        guard let end = points.last else { return }
        // A drag may start or run into the grey space around the pages, which the page does not
        // show. What is drawn there is pulled onto the page's edge, so nothing invisible is saved.
        let box = page.shownArea
        let keptPoints = points.map { Self.point($0, keptInside: box) }
        let annotation: PDFAnnotation
        switch annotationTool {
        case .hand, .selectText, .selectAnnotation:
            return
        case .check, .fillSquare, .fillCircle, .circleAround, .roundedBoxAround, .strikeLine, .oneLineText, .textInBoxes,
             .signature, .seal:
            return fillIn(on: page, from: start, to: end)
        case .paperStickyNote, .arrowStickyNote, .filmStickyNote, .callout:
            // It goes where a drag takes it, as the preview showed.
            return placeStickyNote(annotationTool, on: page, from: start, to: end)
        case .insertText:
            return askForInsertion(on: page, at: end)
        case .note:
            // A tap in the grey space around the pages is taken for the nearest page, so the note
            // goes just inside that page's edge, beside the tap. Outside the page it could not be
            // seen, yet it would still be saved. PDFKit saves a note as a 24-point icon from its
            // top-left corner, so it is made that size here, and the kept-inside note is the saved one.
            let bounds = Self.rect(CGRect(x: start.x - 12, y: start.y - 12, width: 24, height: 24),
                                   keptInside: page.shownArea)
            annotation = PDFAnnotation(bounds: bounds, forType: .text, withProperties: nil)
            annotation.color = stickyNoteColor.color
        case .freehand:
            guard keptPoints.count > 1 else { return }
            annotation = Self.inkAnnotation(through: keptPoints, color: annotationColor.color(standard: .systemRed))
        case .rectangle, .oval:
            // The shape is the part of the dragged rectangle that lies on the page.
            let rect = CGRect(from: start, to: end).intersection(box)
            // A click without a drag, or a drag wholly off the page, would make an invisible shape.
            guard !rect.isNull, rect.width > 2, rect.height > 2 else { return }
            annotation = PDFAnnotation(bounds: rect, forType: annotationTool == .rectangle ? .square : .circle,
                                       withProperties: nil)
            annotation.color = annotationColor.color(standard: .systemRed)
            annotation.border = Self.border(width: 2)
        case .line, .arrow:
            // The line keeps its direction and stops at the page's edge; pulling each end onto the
            // edge instead would bend it.
            guard let (lineStart, lineEnd) = Self.segment(from: start, to: end, clippedTo: box),
                  hypot(lineEnd.x - lineStart.x, lineEnd.y - lineStart.y) > 2 else { return }
            annotation = Self.lineAnnotation(from: lineStart, to: lineEnd, withArrow: annotationTool == .arrow,
                                             color: annotationColor.color(standard: .systemRed))
        }
        annotation.modificationDate = Date()
        // A refused note has nothing to write into, so its text is not asked for.
        let placed = PlacedAnnotation(annotation: annotation, page: page)
        guard apply(.add([placed]), actionName: annotationTool.localizedName) else { return }
        selectPlaced(placed)
        // A new note asks for its text right away; then the person is back to reading.
        if annotationTool == .note {
            endAnnotationTool()
            editingComment = CommentEditing(annotation: annotation)
        }
    }

    // MARK: - Changing and deleting

    /// Changes a comment's text, and the copy of it in the comment's pop-up.
    func setContents(_ contents: String, of annotation: PDFAnnotation) {
        // Saving unchanged text adds nothing to undo.
        guard contents != (annotation.contents ?? "") else { return }
        // A sticky note shows its text, so another text draws it anew.
        if var note = FillInStamp.stickyNote(of: annotation) {
            note.text = contents
            redraw(annotation, as: note, actionName: String(localized: "Edit Text"))
            return
        }
        let popup = annotation.page.flatMap { Self.popup(of: annotation, on: $0) }
        var texts: [(annotation: PDFAnnotation, contents: String?)] = [(annotation, contents)]
        // A pop-up read from a file holds its own copy of the text, which would keep the old text
        // in the file. One without a text, as PDFKit makes for a new note, shows the comment's.
        if let popup, popup.contents?.isEmpty == false { texts.append((popup, contents)) }
        guard apply(.setContents(texts), actionName: String(localized: "Edit Comment")) else { return }
        // PDFKit links a note read from a file to a copy of the pop-up that is on no page. Once
        // the document was saved, that copy keeps the old text and is written into the next file
        // even though its `contents` read as the new text. Linking the note to its real pop-up, or
        // to none, drops the copy.
        if annotation.popup !== popup {
            annotation.popup = popup
            // Taking the copy away from a note without a pop-up also empties the note.
            annotation.contents = contents
        }
    }

    /// Deletes a comment together with the pop-up window it owns, if any, and an arrow sticky note
    /// or a replacement with all its parts.
    func deleteComment(_ annotation: PDFAnnotation) {
        guard let page = annotation.page else { return }
        var placed = [PlacedAnnotation(annotation: annotation, page: page)]
        if let partner = ArrowStickyNote.partner(of: annotation) {
            placed.append(PlacedAnnotation(annotation: partner, page: page))
        }
        placed += InsertionMark.struckText(of: annotation).map { PlacedAnnotation(annotation: $0, page: page) }
        // The pop-up holds a copy of the text, so leaving it would leave the text in the file.
        if !annotation.isPageObject, let popup = Self.popup(of: annotation, on: page) {
            placed.append(PlacedAnnotation(annotation: popup, page: page))
        }
        apply(.remove(placed), actionName: annotation.isPageObject ? String(localized: "Delete Object") : String(localized: "Delete Comment"))
        returnToSelectText()
    }

    /// The pop-up on the page that belongs to a comment, if any.
    ///
    /// `PDFAnnotation.popup` alone does not find it. When PDFKit saves a comment it writes the
    /// pop-up on the page without a link to its comment, and links the comment to a copy that is
    /// on no page. Once such a file is opened again, `popup` is that copy for a note and nil for
    /// the other kinds. What is left to go by is the order of the page's annotations, which
    /// PDFKit keeps, and the text. The text alone is not enough: two notes may say the same, and
    /// in files edited by other apps or earlier versions the pop-up may still have an older text.
    ///
    /// So the page is read as runs of comments, each followed by its pop-ups: PDFKit puts a
    /// pop-up right after its note, and some apps put all comments first and then all pop-ups in
    /// the same order. Every comment of a run is paired, not only the one asked for, so that a
    /// pop-up of another comment is not taken for this one's.
    static func popup(of comment: PDFAnnotation, on page: PDFPage) -> PDFAnnotation? {
        let annotations = page.annotations.filter { !$0.isPageObject }
        let linkedPopups = annotations.compactMap(\.popup).filter { popup in annotations.contains { $0 === popup } }
        func isLinked(_ popup: PDFAnnotation?) -> Bool { linkedPopups.contains { $0 === popup } }
        // A link that works needs no guessing: a note added since the file was opened has one.
        if isLinked(comment.popup) { return comment.popup }

        // Split what has no working link into runs; a comment after a pop-up begins the next one.
        var runs: [(comments: [PDFAnnotation], popups: [PDFAnnotation])] = [([], [])]
        for annotation in annotations {
            if annotation.type == "Popup" {
                if !isLinked(annotation) { runs[runs.count - 1].popups.append(annotation) }
            } else if !nonCommentTypes.contains(annotation.type ?? ""), !isLinked(annotation.popup) {
                if !runs[runs.count - 1].popups.isEmpty { runs.append(([], [])) }
                runs[runs.count - 1].comments.append(annotation)
            }
        }

        var popupOfComment: [ObjectIdentifier: PDFAnnotation] = [:]
        /// Gives each comment still without a pop-up the first one left, or the first with its text.
        func pair(_ comments: [PDFAnnotation], with popups: inout [PDFAnnotation], byText: Bool) {
            for comment in comments where popupOfComment[ObjectIdentifier(comment)] == nil {
                // An empty text is common and says nothing about which pop-up is whose.
                if byText, (comment.contents ?? "").isEmpty { continue }
                guard let index = popups.firstIndex(where: { !byText || $0.contents == comment.contents }) else { continue }
                popupOfComment[ObjectIdentifier(comment)] = popups.remove(at: index)
            }
        }
        // Within a run the text goes first, then the order. Notes go before the other kinds,
        // because a note always has a pop-up and a highlight or shape mostly has none.
        var popupsLeft: [PDFAnnotation] = []
        for var run in runs {
            let notes = run.comments.filter { $0.type == "Text" }
            for byText in [true, false] {
                pair(notes, with: &run.popups, byText: byText)
                pair(run.comments, with: &run.popups, byText: byText)
            }
            popupsLeft += run.popups
        }
        // Some files keep a pop-up before or far from its comment; only the text can tell then.
        pair(runs.flatMap(\.comments), with: &popupsLeft, byText: true)
        return popupOfComment[ObjectIdentifier(comment)]
    }

    /// Scrolls to a comment; its page becomes the current one. For an arrow sticky note with a tab, that
    /// is to the arrow, at the point the note is about.
    func go(to comment: CommentItem) {
        let annotation = ArrowStickyNote.arrow(ofTab: comment.annotation) ?? comment.annotation
        guard let page = annotation.page else { return }
        // Placed as a search match is, so the top bar never hides the top of a note's icon.
        navigate(to: page) { view in
            go(view, toShow: annotation.bounds, on: page)
        }
    }

    // MARK: - Moving, resizing and recoloring

    /// Whether Select Annotation can move the annotation. Text markup belongs to its text and
    /// stays; links, form fields and pop-ups are not comments.
    static func canMove(_ annotation: PDFAnnotation) -> Bool {
        ["Text", "Ink", "Square", "Circle", "Line", "FreeText", "Stamp"].contains(annotation.type ?? "")
    }

    /// Whether Select Annotation can select the annotation: what it can move, and an insertion mark
    /// or a replacement, which belongs to its text and stays, to recolor, rewrite or delete it.
    static func canSelect(_ annotation: PDFAnnotation) -> Bool {
        canMove(annotation) || InsertionMark(of: annotation) != nil || InsertionMark.mark(ofStruck: annotation) != nil
    }

    /// Whether Select Annotation can resize the annotation; a note is an icon of fixed size, and an
    /// arrow or film sticky note has one size.
    static func canResize(_ annotation: PDFAnnotation) -> Bool {
        canMove(annotation) && annotation.type != "Text"
            && FillInStamp.stickyNote(of: annotation).map { type(of: $0).canResize } != false
            // As large as its lines; the size of its letters is changed where it is typed.
            && PageObject(of: annotation)?.kind != .text
    }

    /// Gives an annotation new bounds in its page's space: Move when only the place changes,
    /// Resize otherwise. A drawing is stretched to the new size. For a callout they are its sheet's.
    func setBounds(_ bounds: CGRect, of annotation: PDFAnnotation) {
        let old = Callout.movablePart(of: annotation)
        let bounds = placeAfterMove(bounds, of: annotation)
        // A tap without a drag changes nothing and adds nothing to undo.
        guard abs(bounds.minX - old.minX) > 0.5 || abs(bounds.minY - old.minY) > 0.5
                || abs(bounds.width - old.width) > 0.5 || abs(bounds.height - old.height) > 0.5 else { return }
        let isMove = abs(bounds.width - old.width) <= 0.5 && abs(bounds.height - old.height) <= 0.5
        // The tail reaches from the sheet's new place to the same tip, so also a move draws it anew.
        if let callout = Callout(of: annotation) {
            setSheet(isMove ? CGRect(origin: bounds.origin, size: old.size) : bounds, of: callout, annotation,
                     actionName: isMove ? String(localized: "Move Annotation") : String(localized: "Resize Annotation"))
            return
        }
        // A stretched mark would have lines thicker one way than the other, and stretched text
        // distorted letters, so they are drawn anew; text gets the size that fits the new bounds.
        if !isMove, let drawing = FillInStamp.redrawable(annotation) {
            redraw(annotation, as: drawing, bounds: bounds, color: annotation.color,
                   actionName: annotation.isPageObject ? String(localized: "Resize Object") : String(localized: "Resize Annotation"))
            return
        }
        let moving = annotation.isPageObject ? String(localized: "Move Object") : String(localized: "Move Annotation")
        apply(.setBounds(annotation, isMove ? CGRect(origin: bounds.origin, size: old.size) : bounds),
              actionName: isMove ? moving : String(localized: "Resize Annotation"))
    }

    /// Whether the annotation can be given another color. A stamp's look is a picture, which PDFKit
    /// drops for a crossed box when the annotation's color is set, and Undo does not bring it back;
    /// so only the stamps drawn here can: marks, text and the signature. A seal's color is chosen
    /// where the seal is made, and a sticky note (StickyNote.swift) has colors of its own
    /// (`setStickyNoteColor`).
    static func canRecolor(_ annotation: PDFAnnotation) -> Bool {
        guard FillInStamp.stickyNote(of: annotation) == nil else { return false }
        return annotation.type != "Stamp" || FillInStamp.drawing(of: annotation) != nil
            || FillInPicture.Kind(of: annotation) == .signature
    }

    /// Recolors an annotation; a highlight stays see-through so the text shows.
    func setColor(_ color: AnnotationColor, of annotation: PDFAnnotation) {
        guard Self.canRecolor(annotation) else { return }
        var platformColor = color.color(standard: .systemRed)
        if annotation.type == "Highlight" { platformColor = platformColor.withAlphaComponent(0.5) }
        if let mark = InsertionMark(of: annotation) {
            setColor(platformColor, of: mark, annotation)
            return
        }
        // The color of a mark or text is in its look, which only drawing it anew changes.
        if let drawing = FillInStamp.drawing(of: annotation) {
            redraw(annotation, as: drawing, bounds: annotation.bounds, color: platformColor,
                   actionName: String(localized: "Change Color"))
            return
        }
        if FillInPicture.Kind(of: annotation) == .signature {
            guard let made = FillInPicture.recolored(annotation, in: platformColor) else { return }
            swap(annotation, for: made, bounds: annotation.bounds, actionName: String(localized: "Change Color"))
            return
        }
        apply(.setColor(annotation, platformColor), actionName: String(localized: "Change Color"))
    }

    /// The topmost annotation Select Annotation can select under a point of the page view, if any.
    /// For the text struck out in a replacement, that is its mark.
    func selectableAnnotation(atView point: CGPoint) -> PlacedAnnotation? {
        guard let (page, pagePoint) = pagePoint(fromView: point) else { return nil }
        // The last annotation is drawn on top, so it is the one a tap means.
        // Only those the mode lets be changed: in Viewing, a mark, text, a signature or a seal. One that
        // is not seen cannot be meant.
        guard let annotation = page.annotations.last(where: { annotation in
            // An insertion mark is smaller than a finger, so beside it still counts.
            // Page objects are for the Selection tool, and everything else for Select Annotation.
            Self.canSelect(annotation) && canChange(annotation) && annotation.shouldDisplay && annotation.bounds.insetBy(dx: -6, dy: -6).contains(pagePoint)
                && annotation.isPageObject == (pageObjectTool == .selection)
                && (InsertionMark(of: annotation) != nil
                    || PageObject(of: annotation)?.isHit(at: pagePoint, in: annotation.bounds) ?? false
                    || (Callout(of: annotation)?.isHit(at: pagePoint, in: annotation.bounds) ?? annotation.bounds.contains(pagePoint)))
        })
        else { return nil }
        return PlacedAnnotation(annotation: InsertionMark.mark(ofStruck: annotation) ?? annotation, page: page)
    }

    /// What a click with Select Text at a point of the page view selects: what Select Annotation
    /// would, so that something placed can be deleted without looking for that tool first. A form
    /// field drawn over it, or under a mark, is still the page view's. The Hand Tool selects nothing.
    func annotationToSelectWithClick(atView point: CGPoint) -> PlacedAnnotation? {
        guard annotationTool == .selectText, pageObjectTool == nil, !isMarkingBlackOut, let placed = selectableAnnotation(atView: point),
              let (page, pagePoint) = pagePoint(fromView: point),
              !page.annotations.contains(where: { $0.type == "Widget" && $0.bounds.contains(pagePoint) }) else { return nil }
        return placed
    }

    /// Selects what was clicked with Select Text, which Select Annotation takes over from until
    /// nothing is selected any more.
    func selectWithClick(_ placed: PlacedAnnotation) {
        annotationTool = .selectAnnotation
        selectedAnnotation = placed
        returnsToSelectText = true
    }

    /// Goes back to Select Text when a click had left it and nothing is selected any more.
    func returnToSelectText() {
        if returnsToSelectText, selectedAnnotation == nil { annotationTool = .selectText }
    }

    /// Selects what a drawing tool has just placed, so that the Delete key and the bar over the
    /// pages act on it. The tool stays picked, and the next drag places another.
    func selectPlaced(_ placed: PlacedAnnotation) {
        guard annotationTool.category != nil else { return }
        selectedAnnotation = placed
    }

    /// How far from a corner of the selection a drag may start and still resize, generous
    /// enough for a finger.
    static let resizeHandleReach: CGFloat = 22

    /// The corner of a selection's outline that a drag from a point resizes, if any. Inside the
    /// outline the corners reach at most a quarter of its shorter side: a mark in a check box is
    /// smaller than the reach, and its middle must be left to move it by.
    static func resizeCorner(of rect: CGRect, at start: CGPoint) -> CGPoint? {
        let reach = rect.contains(start) ? min(resizeHandleReach, min(rect.width, rect.height) / 4) : resizeHandleReach
        return corners(of: rect)
            .map { (corner: $0, distance: hypot($0.x - start.x, $0.y - start.y)) }
            .filter { $0.distance <= reach }
            .min { $0.distance < $1.distance }?.corner
    }

    /// Begins a drag of Select Annotation at a point of the page view. A corner handle of the
    /// selection resizes it and its body moves it; on another annotation the drag selects that
    /// one and moves it, if it can be moved; on empty page it clears the selection and does nothing.
    func startAnnotationDrag(at start: CGPoint) -> AnnotationDragStart? {
        // A click on the pages takes the keyboard there, so the Delete key reaches the selection.
        returnKeysToPages()
        // The drag keeps the current selection when it starts on it.
        if let selected = selectedAnnotation, let rect = viewRect(of: selected) {
            if Self.canResize(selected.annotation),
               let corner = Self.resizeCorner(of: rect, at: start) {
                let anchor = CGPoint(x: corner.x == rect.minX ? rect.maxX : rect.minX,
                                     y: corner.y == rect.minY ? rect.maxY : rect.minY)
                return AnnotationDragStart(kind: .resize(anchor: anchor), rect: rect)
            }
            if rect.contains(start), Self.canMove(selected.annotation) { return AnnotationDragStart(kind: .move, rect: rect) }
        }
        // Otherwise it selects what is under it, and starts from that annotation's own place:
        // the outline drawn before belongs to the one selected until now, and starting from it
        // would put the newly tapped annotation where the old one was.
        selectedAnnotation = selectableAnnotation(atView: start)
        guard let selected = selectedAnnotation, Self.canMove(selected.annotation), let rect = viewRect(of: selected) else { return nil }
        return AnnotationDragStart(kind: .move, rect: rect)
    }

    /// Where a drag of Select Annotation that began as `dragStart` at `start` and is now at
    /// `location` puts the selection's outline, in page view coordinates.
    func draggedRect(for dragStart: AnnotationDragStart, from start: CGPoint, to location: CGPoint) -> CGRect {
        let rect = dragStart.rect
        // Moving and resizing both stop at the page's edge, as a new drawing does: the page does
        // not show what lies past it. What the outline already reaches past the edge, such as the
        // room a line keeps for its width or its arrowhead, it keeps, so the page is widened by
        // the outline the drag started from.
        let pageRect = selectedAnnotation.flatMap { viewRect(of: $0.page.shownArea, on: $0.page) }
        switch dragStart.kind {
        case .move:
            // The whole outline slides to the nearest place inside, keeping its size (B24).
            let distance = allowedMove(CGSize(width: location.x - start.x, height: location.y - start.y),
                                       of: selectedAnnotation)
            let moved = rect.offsetBy(dx: distance.width, dy: distance.height)
            return pageRect.map { Self.rect(moved, keptInside: $0.union(rect)) } ?? moved
        case let .resize(anchor):
            // Only the dragged corner is held; the anchored one stays where it is. The corner moves
            // as far as the drag does, so a click beside it does not make it jump there.
            let dragged = CGPoint(x: (anchor.x == rect.minX ? rect.maxX : rect.minX) + location.x - start.x,
                                  y: (anchor.y == rect.minY ? rect.maxY : rect.minY) + location.y - start.y)
            let corner = pageRect.map { Self.point(dragged, keptInside: $0.union(rect)) } ?? dragged
            // At least a few points each way, so the annotation cannot vanish.
            var width = max(abs(corner.x - anchor.x), 8), height = max(abs(corner.y - anchor.y), 8)
            // A seal stays in proportion, and an object while Shift is down, inside the outline the drag asks for.
            if let selected = selectedAnnotation, FillInPicture.Kind(of: selected.annotation)?.keepsProportions == true
                || selected.annotation.isPageObject && ShiftKey.isDown {
                let scale = min(width / rect.width, height / rect.height)
                (width, height) = (rect.width * scale, rect.height * scale)
            }
            return CGRect(x: corner.x < anchor.x ? anchor.x - width : anchor.x,
                          y: corner.y < anchor.y ? anchor.y - height : anchor.y,
                          width: width, height: height)
        }
    }

    /// The corners of a selection's outline, where its resize handles are.
    static func corners(of rect: CGRect) -> [CGPoint] {
        [CGPoint(x: rect.minX, y: rect.minY), CGPoint(x: rect.maxX, y: rect.minY),
         CGPoint(x: rect.minX, y: rect.maxY), CGPoint(x: rect.maxX, y: rect.maxY)]
    }

    /// Where an annotation, or the sheet of a callout, is drawn in the page view (top-left origin),
    /// or nil when it is no longer on a page of the document.
    func viewRect(of placed: PlacedAnnotation) -> CGRect? {
        guard document.index(for: placed.page) != NSNotFound,
              placed.page.annotations.contains(where: { $0 === placed.annotation }) else { return nil }
        return viewRect(of: Callout.movablePart(of: placed.annotation), on: placed.page)
    }

    /// Where a rectangle of a page's space is in the page view (top-left origin); Black Out
    /// shows its marked areas with it.
    func viewRect(of bounds: CGRect, on page: PDFPage) -> CGRect? {
        guard let view = pdfView, document.index(for: page) != NSNotFound else { return nil }
        let rect = view.convert(bounds, from: page)
        #if os(macOS)
        return view.isFlipped ? rect : CGRect(x: rect.minX, y: view.bounds.height - rect.maxY,
                                              width: rect.width, height: rect.height)
        #else
        return rect
        #endif
    }

    /// Whether any of a rectangle from `viewRect(of:)` lies inside the page view, rather than on
    /// a part of the pages scrolled out of sight.
    func isInView(_ rect: CGRect) -> Bool {
        guard let view = pdfView else { return false }
        return rect.intersects(CGRect(origin: .zero, size: view.bounds.size))
    }

    /// How far in from each edge of the page view Select Annotation stops taking clicks: on
    /// macOS, the width of the scroll bars PDFKit shows along its edges, so they still scroll the
    /// pages instead of clearing the selection. Elsewhere, and with no bars shown, nothing.
    func scrollBarInsets() -> EdgeInsets {
        var insets = EdgeInsets()
        #if os(macOS)
        guard let view = pdfView, let scrollView = view.documentView?.enclosingScrollView else { return insets }
        // Each shown bar sits along one edge; leave out the strip it covers.
        if scrollView.hasVerticalScroller, let scroller = scrollView.verticalScroller, !scroller.isHidden {
            let frame = view.convert(scroller.bounds, from: scroller)
            if frame.midX > view.bounds.midX {
                insets.trailing = max(0, view.bounds.maxX - frame.minX)
            } else {
                // A right-to-left layout puts the bar on the left.
                insets.leading = max(0, frame.maxX - view.bounds.minX)
            }
        }
        if scrollView.hasHorizontalScroller, let scroller = scrollView.horizontalScroller, !scroller.isHidden {
            let frame = view.convert(scroller.bounds, from: scroller)
            // In an unflipped page view the bottom edge is at y = 0.
            insets.bottom = max(0, view.isFlipped ? view.bounds.maxY - frame.minY : frame.maxY - view.bounds.minY)
        }
        #endif
        return insets
    }

    /// A rectangle of the page view converted to the page's space.
    func pageRect(fromView rect: CGRect, on page: PDFPage) -> CGRect? {
        guard let corner = pagePoint(fromView: CGPoint(x: rect.minX, y: rect.minY), on: page),
              let opposite = pagePoint(fromView: CGPoint(x: rect.maxX, y: rect.maxY), on: page) else { return nil }
        return CGRect(from: corner, to: opposite)
    }

    /// Applies an annotation edit and registers its inverse, so Undo and Redo walk back and forth.
    /// Signatures and seals (FillInPicture.swift) are added through it too.
    /// A document whose permissions do not allow comments is left as it is and the reason is
    /// shown: PDFKit refuses to add, move, resize, recolor, rewrite or delete an annotation there
    /// without telling the caller, so the edit would otherwise become an undo step that did
    /// nothing and mark the document as changed. Returns whether the edit was applied.
    @discardableResult
    func apply(_ edit: AnnotationEdit, actionName: String) -> Bool {
        // Reviewing and Editing change annotations, Viewing only marks, text, signatures and seals (DocumentMode.swift).
        guard modePermits(edit) else { return false }
        // The permissions password, entered in Password Protection, lifts the restriction.
        guard document.allowsCommenting else {
            editFailure = String(localized: "This document's permissions do not allow annotations to be added or changed. To change them, enter the permissions password in Password Protection.")
            return false
        }
        document.fileAsRead?.annotationsWillChange(on: edit.pages, changed: edit.changedInPlace)
        let inverse = edit.apply()
        // A selected annotation that left the page (deleted, or its adding undone) is no longer selected.
        if let selected = selectedAnnotation, edit.removed.contains(where: { $0 === selected.annotation }) {
            selectedAnnotation = nil
        }
        // What was drawn anew stays selected.
        if case let .swap(changes) = edit,
           let change = changes.first(where: { $0.old.annotation === selectedAnnotation?.annotation }) {
            selectedAnnotation = change.new
        }
        registerUndo(actionName: actionName, isAddedToFile: true) { $0.apply(inverse, actionName: actionName) }
        for page in edit.pages { pdfView?.annotationsChanged(on: page) }
        showAnnotationsInHiddenMargins(of: edit.pages)
        // Undo and Redo may change an annotation on a page scrolled out of sight, where the
        // person would see nothing happen; they go there, as a page edit does. A change made
        // by hand is always in sight, so it leaves the view where it is.
        if undoManager?.isUndoing == true || undoManager?.isRedoing == true, let (page, bounds) = edit.place,
           let rect = viewRect(of: bounds, on: page), let clear = clearViewArea(), !rect.intersects(clear) {
            navigate(to: page) { go($0, toShow: bounds, on: page) }
        }
        return true
    }

    /// The part of the page view no bar covers, in view coordinates (top-left origin). On iOS the
    /// pages reach under the navigation bar, the page controls and the Find field, which the
    /// page view counts in its safe area; on macOS nothing lies over the pages.
    func clearViewArea() -> CGRect? {
        guard let view = pdfView else { return nil }
        let area = CGRect(origin: .zero, size: view.bounds.size)
        #if os(iOS)
        return area.inset(by: view.safeAreaInsets)
        #else
        return area
        #endif
    }

    #if os(iOS)
    /// Scrolls the selected annotation out from under a bar or the Find field, the least that
    /// shows it whole. Touches there reach the bar instead of the pages, so a corner handle
    /// under it could not be dragged. One out of sight altogether is left alone.
    func bringSelectionClearOfBars() {
        guard let view = pdfView, let selected = selectedAnnotation, let rect = viewRect(of: selected),
              let clear = clearViewArea(), rect.intersects(clear) else { return }
        // Room for the half of each corner handle that lies outside the outline.
        let margin: CGFloat = 8
        let wantedTop: CGFloat
        if rect.minY < clear.minY + margin {
            wantedTop = clear.minY + margin
        } else if rect.maxY > clear.maxY - margin {
            // One taller than the clear area shows its top, where its upper handles are.
            wantedTop = max(clear.minY + margin, clear.maxY - margin - rect.height)
        } else {
            return
        }
        scroll(view, toPutTopOf: Callout.movablePart(of: selected.annotation), on: selected.page, at: wantedTop, animated: true)
    }
    #endif

    // MARK: - Geometry

    /// Converts a point of the page view (top-left origin) to the page under it, in page space.
    func pagePoint(fromView point: CGPoint) -> (PDFPage, CGPoint)? {
        guard let view = pdfView,
              let page = view.page(for: flipped(point, in: view), nearest: true) else { return nil }
        return (page, view.convert(flipped(point, in: view), to: page))
    }

    /// Converts a point of the page view to the given page's space, even outside the page.
    func pagePoint(fromView point: CGPoint, on page: PDFPage) -> CGPoint? {
        guard let view = pdfView else { return nil }
        return view.convert(flipped(point, in: view), to: page)
    }

    /// SwiftUI measures from the top; the macOS page view measures from the bottom.
    private func flipped(_ point: CGPoint, in view: PDFView) -> CGPoint {
        #if os(macOS)
        view.isFlipped ? point : CGPoint(x: point.x, y: view.bounds.height - point.y)
        #else
        point
        #endif
    }

    /// Moves a rectangle the least it takes to lie inside `box` (a page's crop box), keeping its
    /// size. Notes and signatures use it, so neither is placed where the page does not show it.
    static func rect(_ rect: CGRect, keptInside box: CGRect) -> CGRect {
        let x = min(max(rect.minX, box.minX), box.maxX - rect.width)
        let y = min(max(rect.minY, box.minY), box.maxY - rect.height)
        return CGRect(origin: CGPoint(x: x, y: y), size: rect.size)
    }

    /// The nearest point of `box` (a page's crop box) to `point`; a point inside is kept as it is.
    nonisolated static func point(_ point: CGPoint, keptInside box: CGRect) -> CGPoint {
        CGPoint(x: min(max(point.x, box.minX), box.maxX), y: min(max(point.y, box.minY), box.maxY))
    }

    /// The part of the line from `start` to `end` that lies inside `box`, in the same direction,
    /// or nil when none of it does (Liang–Barsky clipping).
    nonisolated static func segment(from start: CGPoint, to end: CGPoint, clippedTo box: CGRect) -> (CGPoint, CGPoint)? {
        let dx = end.x - start.x, dy = end.y - start.y
        var enter: CGFloat = 0, leave: CGFloat = 1
        // Each edge of the box cuts the line at some fraction of its length; the line is inside
        // from the last edge it crosses inwards to the first it crosses outwards.
        for (step, room) in [(-dx, start.x - box.minX), (dx, box.maxX - start.x),
                             (-dy, start.y - box.minY), (dy, box.maxY - start.y)] {
            if step == 0 {
                // Parallel to this edge: wholly outside it, or never crossing it.
                if room < 0 { return nil }
                continue
            }
            let cut = room / step
            if step < 0 { enter = max(enter, cut) } else { leave = min(leave, cut) }
        }
        guard enter <= leave else { return nil }
        return (CGPoint(x: start.x + enter * dx, y: start.y + enter * dy),
                CGPoint(x: start.x + leave * dx, y: start.y + leave * dy))
    }

    private static func border(width: CGFloat) -> PDFBorder {
        let border = PDFBorder()
        border.lineWidth = width
        return border
    }

    /// Corner points of `bounds`, relative to its origin, in the order PDF quad points use: the top
    /// left, top right, bottom left and bottom right as the text is read. PDFKit draws a strike-out
    /// or an underline from left to right by this order in files and thumbnails, so on a turned page
    /// the page's own corners would put it across the letters. The page view needs `MarkupLineFix`.
    private static func quadPoints(covering bounds: CGRect, turn: Int) -> [NSValue] {
        let size = PageRedraw.shownSize(of: bounds.size, turnedBy: turn)
        let space = PageRedraw.shownSpace(of: CGRect(origin: .zero, size: bounds.size), turnedBy: turn)
        return quadPoints(of: CGRect(origin: .zero, size: size)).map { NSValue(quadPoint: $0.applying(space)) }
    }

    /// The corners of a rectangle that holds text from left to right, in that order.
    nonisolated static func quadPoints(of rect: CGRect) -> [CGPoint] {
        [CGPoint(x: rect.minX, y: rect.maxY), CGPoint(x: rect.maxX, y: rect.maxY),
         CGPoint(x: rect.minX, y: rect.minY), CGPoint(x: rect.maxX, y: rect.minY)]
    }

    /// A freehand stroke through page points; PDFKit wants the path relative to the bounds.
    private static func inkAnnotation(through points: [CGPoint], color: PlatformColor) -> PDFAnnotation {
        let lineWidth: CGFloat = 2
        let bounds = CGRect(holding: points).insetBy(dx: -lineWidth, dy: -lineWidth)
        let path = PlatformBezierPath()
        for (index, point) in points.enumerated() {
            let local = CGPoint(x: point.x - bounds.minX, y: point.y - bounds.minY)
            if index == 0 {
                path.move(to: local)
            } else {
                #if os(macOS)
                path.line(to: local)
                #else
                path.addLine(to: local)
                #endif
            }
        }
        path.lineWidth = lineWidth
        let annotation = PDFAnnotation(bounds: bounds, forType: .ink, withProperties: nil)
        annotation.color = color
        annotation.border = border(width: lineWidth)
        annotation.add(path)
        return annotation
    }

    /// A straight line, optionally ending in an arrowhead; its points are relative to the bounds.
    private static func lineAnnotation(from start: CGPoint, to end: CGPoint, withArrow: Bool,
                                       color: PlatformColor) -> PDFAnnotation {
        // Leave room around the line for the arrowhead.
        let bounds = CGRect(from: start, to: end).insetBy(dx: -10, dy: -10)
        let annotation = PDFAnnotation(bounds: bounds, forType: .line, withProperties: nil)
        annotation.startPoint = CGPoint(x: start.x - bounds.minX, y: start.y - bounds.minY)
        annotation.endPoint = CGPoint(x: end.x - bounds.minX, y: end.y - bounds.minY)
        annotation.endLineStyle = withArrow ? .openArrow : .none
        annotation.color = color
        annotation.border = border(width: 2)
        return annotation
    }
}
