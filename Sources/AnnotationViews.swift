import PDFKit
import SwiftUI

/// The Tools menu in the menu bar, for the focused window: the Hand Tool and Select Text, on the Mac the tools of the vertical
/// toolbar, those that fill in, and a submenu Annotate with all that is for annotations only.
struct ToolCommands: Commands {
    @MenuViewerModel private var model

    var body: some Commands {
        CommandMenu("Tools") {
            // Without a focused, unlocked document there is nothing to use them on.
            if let model, !model.isLocked {
                AnnotationToolToggle(model: model, tool: .hand)
                AnnotationToolToggle(model: model, tool: .selectText)
                #if os(macOS)
                ForEach(PageObjectTool.groups, id: \.self) { group in
                    if group == [.eyedropper] || group == [.selection] { Divider() }
                    ForEach(group) { PageObjectToolToggle(model: model, tool: $0) }
                }
                #endif
                Divider()
                Menu("Annotate", systemImage: "pencil.tip.crop.circle") {
                    AnnotationToolToggle(model: model, tool: .selectAnnotation)
                    Divider()
                    AnnotationCategorySubmenus(model: model, categories: AnnotationCategory.withTools.filter { !$0.isFillingIn })
                    Divider()
                    AnnotationToolOptionPicker(model: model, option: .color).pickerStyle(.menu)
                }
                // Viewing fills in the document, which is no annotating.
                AnnotationCategorySubmenus(model: model, categories: AnnotationCategory.withTools.filter(\.isFillingIn))
            } else {
                Button("Hand Tool") {}.disabled(true)
                Button("Select Text") {}.disabled(true)
            }
        }
    }
}

/// The Hand Tool and the tools that select, then a submenu for each category: the iOS annotate menu. The Mac's panels (ToolPanels.swift) list the same categories, and the iOS tool
/// strip (AnnotationToolStrip.swift) the one of the picked tool.
struct AnnotationActions: View {
    let model: ViewerModel

    var body: some View {
        // Never dimmed: Viewing needs Select Annotation too, for what was filled in.
        ForEach(AnnotationTool.selecting) { AnnotationToolToggle(model: model, tool: $0) }
        Divider()
        AnnotationCategorySubmenus(model: model, categories: AnnotationCategory.withTools)
        Divider()
        // The color of annotations added from now on; a selected one is recolored from its own bar.
        AnnotationToolOptionPicker(model: model, option: .color)
        .pickerStyle(.menu)
    }
}

/// A submenu for each of the categories; one that cannot be used now stays in its place as a dimmed row.
private struct AnnotationCategorySubmenus: View {
    let model: ViewerModel
    let categories: [AnnotationCategory]

    var body: some View {
        ForEach(categories) { submenu(for: $0) }
        // Dimmed items do not say why; the permissions are something the person can lift.
        if model.isFillingInForbidden, categories.contains(where: \.isFillingIn) { ForbiddenFillingInButton(model: model) }
    }

    /// A category's submenu, dimmed while nothing in it can be used.
    @ViewBuilder
    private func submenu(for category: AnnotationCategory) -> some View {
        let menu = Menu(category.title, systemImage: category.systemImage) {
            AnnotationCategoryItems(model: model, category: category, hasKeys: true)
            // The panels show it as a row of swatches.
            if category == .stickyNotes {
                Divider()
                ForEach([AnnotationToolOption.stickyNoteColor, .pattern]) { option in
                    AnnotationToolOptionPicker(model: model, option: option)
                        .pickerStyle(.menu)
                }
            }
        }
        #if os(iOS)
        // An iOS menu draws a disabled submenu as if it could be opened, but dims a disabled button.
        if model.canUse(category) {
            menu
        } else {
            Button(category.title, systemImage: category.systemImage) {}.disabled(true)
        }
        #else
        menu.disabled(!model.canUse(category))
        #endif
    }
}

/// Says why nothing can be filled in, where the file's permissions are the reason.
struct ForbiddenFillingInButton: View {
    let model: ViewerModel
    var afterPress: () -> Void = {}

    var body: some View {
        Button("Why Filling In Is Unavailable…", systemImage: "questionmark.circle") {
            model.explainForbiddenFillingIn()
            afterPress()
        }
    }
}

/// What a category lists: its tools, its text markups, and the sheets of Signature & Stamp. The same
/// in a submenu and in a panel, which differ in the styles they give the buttons and toggles.
struct AnnotationCategoryItems: View {
    let model: ViewerModel
    let category: AnnotationCategory
    /// Whether the text markups take their keys here. Only the menu does, so each key has one owner.
    let hasKeys: Bool
    /// Runs after each press; the panels give the keys back to the pages. It is part of every
    /// button's own action and not of a button style, as VoiceOver's press runs the action only.
    var afterPress: @MainActor () -> Void = {}
    /// Whether Ink the Stamp is among them; the panel has it under its list of stamps.
    var hasInkButton = true

    var body: some View {
        // Both lists are made by `@Sendable` closures, which belong to no actor: in the iOS tool strip
        // `ViewThatFits` measures them, and SwiftUI then can run a `ForEach`'s closure on its rendering
        // thread. A closure of the main actor stops the app there (iPadOS 26.2, when another tool was
        // picked in the strip). What needs the main actor is in the views they make.
        // Tools first, so that Proofreading, the one with both, lists inserting, replacing and deleting.
        ForEach(category.tools) { @Sendable [model, afterPress] tool in
            AnnotationToolItem(model: model, tool: tool, afterPress: afterPress)
        }
        ForEach(category.markups) { @Sendable [model, hasKeys, afterPress] markup in
            TextMarkupButton(model: model, markup: markup, hasKey: hasKeys, afterPress: afterPress)
        }
        // These open a sheet, which picks the tool where one is needed.
        if category == .signatureAndSeal {
            SignatureButton(model: model, afterPress: afterPress)
                .environment(\.isPickedTool, model.annotationTool == .signature)
            SealButton(model: model, afterPress: afterPress)
                .environment(\.isPickedTool, model.annotationTool == .seal)
            if hasInkButton { InkStampButton(model: model, afterPress: afterPress) }
        }
    }
}

/// A tool in the list of its category.
private struct AnnotationToolItem: View {
    let model: ViewerModel
    let tool: AnnotationTool
    let afterPress: @MainActor () -> Void

    /// Outside the main actor, as the list can be made on SwiftUI's rendering thread.
    nonisolated init(model: ViewerModel, tool: AnnotationTool, afterPress: @escaping @MainActor () -> Void) {
        self.model = model
        self.tool = tool
        self.afterPress = afterPress
    }

    var body: some View {
        // The paper is picked by its size.
        if tool == .paperStickyNote {
            PaperStickyNoteToggles(model: model, afterPress: afterPress)
        } else {
            AnnotationToolToggle(model: model, tool: tool, afterPress: afterPress)
        }
    }
}

/// A text markup in the list of its category, applied to the selected text.
private struct TextMarkupButton: View {
    let model: ViewerModel
    let markup: TextMarkup
    let hasKey: Bool
    let afterPress: @MainActor () -> Void

    /// Outside the main actor, as in `AnnotationToolItem`.
    nonisolated init(model: ViewerModel, markup: TextMarkup, hasKey: Bool,
                     afterPress: @escaping @MainActor () -> Void) {
        self.model = model
        self.markup = markup
        self.hasKey = hasKey
        self.afterPress = afterPress
    }

    var body: some View {
        Button(markup.title, systemImage: markup.systemImage) {
            model.markUpSelection(markup)
            afterPress()
        }
            .keyboardShortcut(hasKey ? key : nil)
            .disabled(!model.hasTextSelection || !model.canAnnotate)
    }

    private var key: KeyboardShortcut? {
        let key: KeyEquivalent
        switch markup {
        case .highlight: key = "h"
        case .underline: key = "u"
        case .replaceText: return nil
        case .deleteText: key = "k"
        }
        return KeyboardShortcut(key, modifiers: [.command, .control])
    }
}

extension EnvironmentValues {
    /// Whether the tool a button leads to is the one picked. Unlike a toggle, a button cannot say so
    /// itself; the tool strip on iOS marks it.
    @Entry var isPickedTool = false
}

/// The choices of a color or pattern for what is added from now on, as a menu's items.
struct AnnotationToolOptionPicker: View {
    @Bindable var model: ViewerModel
    let option: AnnotationToolOption

    var body: some View {
        switch option {
        case .color:
            Picker(option.title, systemImage: option.systemImage, selection: $model.annotationColor) {
                ForEach(AnnotationColor.allCases) { ColorLabel(color: $0).tag($0) }
            }
        case .stickyNoteColor:
            Picker(option.title, systemImage: option.systemImage, selection: $model.stickyNoteColor) {
                ForEach(StickyNoteColor.allCases) { ColorLabel(stickyNoteColor: $0).tag($0) }
            }
        case .pattern:
            Picker(option.title, systemImage: option.systemImage, selection: $model.arrowStickyNotePattern) {
                ForEach(ArrowStickyNote.Pattern.allCases) { ArrowStickyNotePatternLabel(pattern: $0).tag($0) }
            }
        }
    }
}

/// Picks a tool. One toggle per tool rather than an inline `Picker`, as in `DocumentModeOptions`: a
/// menu draws a toggle's check mark and its disabled state on both platforms.
struct AnnotationToolToggle: View {
    let model: ViewerModel
    let tool: AnnotationTool
    /// Runs after a press, also on the tool already picked.
    var afterPress: () -> Void = {}

    var body: some View {
        Toggle(isOn: Binding(get: { model.annotationTool == tool && model.pageObjectTool == nil }, set: { isOn in
            if isOn { model.annotationTool = tool }
            afterPress()
        })) {
            Label(tool.title, systemImage: tool.systemImage)
        }
    }
}

/// A color's name with a swatch; the name is there so color is not the only signal.
struct ColorLabel: View {
    private let title: LocalizedStringKey
    /// The swatch's color, or nil for Standard, which is several.
    private let tint: PlatformColor?

    init(color: AnnotationColor) {
        title = color.title
        tint = color == .standard ? nil : color.color(standard: .systemRed)
    }

    init(stickyNoteColor: StickyNoteColor) {
        title = stickyNoteColor.title
        tint = stickyNoteColor.color
    }

    var body: some View {
        Label {
            Text(title)
        } icon: {
            swatch
        }
    }

    /// A filled circle in the color. Menus draw symbols in the text color, so the color is
    /// baked into the image; Standard, being several colors, gets a neutral half-filled circle.
    private var swatch: Image {
        let name = tint == nil ? "circle.lefthalf.filled" : "circle.fill"
        #if os(macOS)
        let tint = tint ?? .secondaryLabelColor
        let configuration = NSImage.SymbolConfiguration(paletteColors: [tint])
        if let image = NSImage(systemSymbolName: name, accessibilityDescription: nil)?
            .withSymbolConfiguration(configuration) {
            return Image(nsImage: image)
        }
        #else
        let tint = tint ?? .secondaryLabel
        if let image = UIImage(systemName: name)?.withTintColor(tint, renderingMode: .alwaysOriginal) {
            return Image(uiImage: image)
        }
        #endif
        return Image(systemName: name)
    }
}

/// Lies over the page view while a drawing tool is picked: a tap or drag adds the annotation,
/// and the stroke is previewed while the finger or pointer moves.
struct AnnotationCanvas: View {
    let model: ViewerModel
    @State private var points: [CGPoint] = []
    /// Whether the notice about drawing into the page was put away, until another kind of tool is picked.
    @State private var isNoticeRead = false

    var body: some View {
        // The gesture is on an area that stays the same during a drag: on iOS, a drag on a view that
        // is replaced under the finger, as the preview is once there is something to show, is
        // called off.
        Color.clear
            .overlay { preview.allowsHitTesting(false) }
            .overlay { FillInTextArea(model: model).allowsHitTesting(false) }
            .contentShape(Rectangle())
            .pageDrag(model: model) { _, location in
                points.append(location)
            } onEnded: { _, _ in
                // What to do with a stamp is clear once it was pressed; that it cannot be moved stays said.
                if model.stampInHand != nil, model.fillInPlacement == .annotation { isNoticeRead = true }
                model.addDrawing(from: points)
                points = []
            } onDiscarded: {
                // Its points would stay on the screen and begin the next drawing.
                points = []
            }
            .accessibilityElement()
            .accessibilityLabel(Text("Drawing Area"))
            .accessibilityValue(Text(model.annotationTool.title))
            .accessibilityHint(Text("Tap or drag to add the annotation."))
            .accessibilityActions {
                if model.stampInHand != nil {
                    Button("Press in the Middle of the Page") { model.pressStampInTheMiddle() }
                }
            }
            .background {
                // Esc puts the stamp down.
                if model.stampInHand != nil {
                    Button("Stop Using Tool") { model.endAnnotationTool() }
                        .keyboardShortcut(.escape, modifiers: [])
                        .opacity(0)
                        .accessibilityHidden(true)
                }
            }
            .overlay(alignment: .top) {
                // Said before anything is drawn, as it cannot be moved afterwards.
                if model.annotationTool.isFillIn, model.fillInPlacement == .page || model.stampInHand != nil, !isNoticeRead {
                    FillInNotice(model: model, isRead: $isNoticeRead).padding(.top, 8)
                }
            }
            // Away during a drag, whose own outline shows then.
            .overlay { if points.isEmpty { PlacedAnnotationSelection(model: model) } }
            // Each picture and text have words of their own, which must not stay hidden after a mark's.
            .onChange(of: model.annotationTool.placesPicture ? model.annotationTool : nil) { isNoticeRead = false }
            .onChange(of: model.annotationTool.asksForText) { isNoticeRead = false }
    }

    /// What the finger or pointer is drawing, as it will look.
    @ViewBuilder
    private var preview: some View {
        if let start = points.first, let end = points.last, model.annotationTool.isFillIn {
            FillInPreview(model: model, start: start, end: end)
        } else if let start = points.first, let end = points.last, model.annotationTool.category == .stickyNotes {
            StickyNotePreview(model: model, start: start, end: end)
        } else if model.annotationTool == .insertText {
            InsertionPreview(model: model, location: points.last)
        } else {
            previewPath.stroke(model.annotationColor.swatch, lineWidth: 2)
        }
    }

    /// The shape the current tool will add, drawn in view coordinates.
    private var previewPath: Path {
        Path { path in
            guard let start = points.first, let end = points.last else { return }
            switch model.annotationTool {
            // FillInPreview shows what fills in the document; the sticky notes have previews of their own.
            case .hand, .selectText, .selectAnnotation, .note, .check, .fillSquare, .fillCircle, .circleAround,
                 .roundedBoxAround, .strikeLine, .oneLineText, .textInBoxes, .signature, .seal, .paperStickyNote,
                 .arrowStickyNote, .filmStickyNote, .callout, .insertText:
                break
            case .freehand:
                path.addLines(points)
            case .rectangle:
                path.addRect(CGRect(from: start, to: end))
            case .oval:
                path.addEllipse(in: CGRect(from: start, to: end))
            case .line, .arrow:
                path.addLines([start, end])
            }
        }
    }
}

/// The outline and the bar of what a drawing tool has just placed, an annotation or a page object: it can be deleted at once, also
/// with the Delete key, while a tap or drag beside the bar places the next one.
struct PlacedAnnotationSelection: View {
    let model: ViewerModel

    var body: some View {
        // Read for the same reason as in `AnnotationSelectionCanvas`.
        let _ = model.revision
        let _ = model.scrollPosition
        if let selected = model.selectedAnnotation, let rect = model.viewRect(of: selected), model.isInView(rect) {
            // No handles, as a drag from there draws.
            SelectionOutline(rect: rect)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .clipped()
                .allowsHitTesting(false)
                .overlay(alignment: .top) {
                    SelectedAnnotationBar(model: model, annotation: selected.annotation).padding(.top, 8)
                }
        }
    }
}

/// The dashed outline of the selected annotation, in the page view's coordinates.
struct SelectionOutline: View {
    let rect: CGRect

    var body: some View {
        Rectangle()
            .path(in: rect)
            .stroke(Color.accentColor, style: StrokeStyle(lineWidth: 1.5, dash: [5, 3]))
    }
}

/// Lies over the page view while Select Annotation, or the Selection tool for page objects, is picked. A tap selects the annotation under
/// it; dragging the annotation moves it and dragging a corner handle resizes it. The change is
/// made, as one undoable step, when the finger or pointer lifts; until then an outline shows it.
struct AnnotationSelectionCanvas: View {
    let model: ViewerModel
    /// What the current drag does and the outline it starts from, decided where it starts.
    @State private var dragStart: AnnotationDragStart?
    /// The selected annotation's outline while it is dragged, in view coordinates.
    @State private var draggedRect: CGRect?
    /// What was selected before the current drag, which may select something else as it begins.
    @State private var selectionBeforeDrag: PlacedAnnotation??

    private static let handleSize: CGFloat = 12

    var body: some View {
        // A page edit (rotate, insert, delete, move) lays the pages out again and scrolls to the
        // page it touched, and scrolling or zooming moves the pages under the view, so the
        // selection's place is read again after each; the PDFView itself is not observable.
        let _ = model.revision
        let _ = model.scrollPosition
        let selectedRect = model.selectedAnnotation.flatMap { model.viewRect(of: $0) }
        // The selection stays while its page is scrolled away, but the bar only shows while the
        // annotation can be seen, so it never acts (Delete included) on something out of sight.
        let isSelectionInView = selectedRect.map { model.isInView($0) } ?? false
        ZStack(alignment: .topLeading) {
            Color.clear
            // Show the selection where it is, or where the drag would put it.
            if let rect = draggedRect ?? selectedRect {
                SelectionOutline(rect: rect)
                if let selected = model.selectedAnnotation, ViewerModel.canResize(selected.annotation) {
                    ForEach(Array(ViewerModel.corners(of: rect).enumerated()), id: \.offset) { _, corner in
                        Rectangle()
                            .fill(Color.accentColor)
                            .frame(width: Self.handleSize, height: Self.handleSize)
                            .position(corner)
                    }
                }
            }
        }
        // SwiftUI draws past a view's edges, so an outline on a part of the pages scrolled out
        // of sight would show over the navigation bar and the status bar; keep it inside the
        // page view, which is the area `isInView` checks. The bar below is added afterwards, so
        // it is not clipped.
        .clipped()
        // Clicks on the macOS scroll bars go on to the page view underneath.
        .contentShape(InsetRectangle(insets: model.scrollBarInsets()))
        .pageDrag(model: model) { start, location in
            drag(from: start, to: location)
        } onEnded: { _, _ in
            finishDrag()
        } onDiscarded: {
            discardDrag()
        }
        .overlay(alignment: .top) {
            if let selected = model.selectedAnnotation, isSelectionInView {
                SelectedAnnotationBar(model: model, annotation: selected.annotation)
                    .padding(.top, 8)
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel(selectsObjects ? Text("Object Area") : Text("Annotation Area"))
        .accessibilityValue(Text(selectedDescription))
        .accessibilityHint(selectsObjects ? Text("Click an object to select it, then drag it to move it or drag a corner to resize it.")
                           : Text("Tap an annotation to select it, then drag it to move it or drag a corner to resize it."))
    }

    /// Whether it lies there for the Selection tool of the vertical toolbar.
    private var selectsObjects: Bool { model.pageObjectTool == .selection }

    /// The selected annotation's kind, read out after the area's name.
    private var selectedDescription: String {
        guard let selected = model.selectedAnnotation else {
            return selectsObjects ? String(localized: "No object selected") : String(localized: "No annotation selected")
        }
        return CommentItem(annotation: selected.annotation, pageIndex: 0).kindName
    }

    /// Decides at the first event what the drag does, then follows it with the outline.
    private func drag(from start: CGPoint, to location: CGPoint) {
        if selectionBeforeDrag == nil { selectionBeforeDrag = .some(model.selectedAnnotation) }
        // The first event decides; a drag on empty page has no start and draws nothing.
        if dragStart == nil {
            dragStart = model.startAnnotationDrag(at: start)
        }
        guard let dragStart else { return }
        draggedRect = model.draggedRect(for: dragStart, from: start, to: location)
    }

    /// Leaves the annotation where it is, and selected what was before: scrolling with two fingers is
    /// not a tap on what the first of them landed on.
    private func discardDrag() {
        if let selectionBeforeDrag { model.selectedAnnotation = selectionBeforeDrag }
        selectionBeforeDrag = nil
        dragStart = nil
        draggedRect = nil
    }

    /// Puts the annotation where the outline is, as one undoable step.
    private func finishDrag() {
        defer {
            selectionBeforeDrag = nil
            dragStart = nil
            draggedRect = nil
            // A tap beside everything ends a selection made with Select Text. Only now, as this
            // layer goes with its tool.
            model.returnToSelectText()
            #if os(iOS)
            // A selection partly under a bar, tapped or moved there, comes out from under it,
            // so all its handles can be reached.
            model.bringSelectionClearOfBars()
            #endif
        }
        guard let rect = draggedRect, let selected = model.selectedAnnotation,
              let bounds = model.pageRect(fromView: rect, on: selected.page) else { return }
        model.setBounds(bounds, of: selected.annotation)
    }
}

/// A rectangle with its edges pulled in, so a hit area can leave out the scroll bars while
/// still following the size of the view it shapes.
private struct InsetRectangle: Shape {
    var insets: EdgeInsets

    func path(in rect: CGRect) -> Path {
        Path(CGRect(x: rect.minX + insets.leading, y: rect.minY + insets.top,
                    width: max(0, rect.width - insets.leading - insets.trailing),
                    height: max(0, rect.height - insets.top - insets.bottom)))
    }
}

/// Color, comment and delete for the selected annotation, or text and delete for a page object, floating at the top of the page view
/// while the annotation is in sight.
private struct SelectedAnnotationBar: View {
    let model: ViewerModel
    let annotation: PDFAnnotation

    /// A sticky note of any kind but Note, whose words are its comment.
    private var isStickyNote: Bool { FillInStamp.stickyNote(of: annotation) != nil }

    var body: some View {
        HStack(spacing: 16) {
            if ViewerModel.hasStickyNoteColor(annotation) {
                Menu("Sticky Note Color", systemImage: "paintpalette") {
                    ForEach(StickyNoteColor.allCases) { color in
                        Button { model.setStickyNoteColor(color, of: annotation) } label: { ColorLabel(stickyNoteColor: color) }
                    }
                }
            } else if ViewerModel.canRecolor(annotation) {
                Menu("Color", systemImage: "paintpalette") {
                    ForEach(AnnotationColor.fixed) { color in
                        Button { model.setColor(color, of: annotation) } label: { ColorLabel(color: color) }
                    }
                }
            }
            if isStickyNote {
                if let look = ArrowStickyNote(of: annotation)?.look {
                    Menu("Pattern", systemImage: "circle.grid.2x2") {
                        ForEach(ArrowStickyNote.Pattern.allCases) { pattern in
                            Button {
                                model.setLook(.init(stickyNoteColor: look.stickyNoteColor, pattern: pattern), ofPairOf: annotation)
                            } label: {
                                ArrowStickyNotePatternLabel(pattern: pattern)
                            }
                        }
                    }
                }
                // Its text is the comment, so there is no other comment to edit.
                Button("Edit Text…", systemImage: "character.cursor.ibeam") {
                    model.editingComment = CommentEditing(annotation: annotation)
                }
            }
            if let text = FillInStamp.text(of: annotation) {
                Button("Edit Text…", systemImage: "character.cursor.ibeam") { model.editFillInText(text, of: annotation) }
            }
            let object = PageObject(of: annotation)
            if object?.isText == true {
                Button("Edit Text…", systemImage: "character.cursor.ibeam") { model.editText(of: annotation) }
            }
            // So is the text to insert. An object is part of the page and has no comment.
            if object != nil {
                EmptyView()
            } else if InsertionMark(of: annotation) != nil {
                Button("Edit Text…", systemImage: "character.cursor.ibeam") {
                    model.editingComment = CommentEditing(annotation: annotation)
                }
            } else if !isStickyNote {
                Button("Edit Comment…", systemImage: "text.bubble") {
                    model.editingComment = CommentEditing(annotation: annotation)
                }
            }
            Button(object == nil ? "Delete Comment" : "Delete Object", systemImage: "trash", role: .destructive) {
                // Read when pressed: on macOS the Delete key went on running the action of the
                // annotation selected first, and removed that one instead of the selected one.
                if let selected = model.selectedAnnotation { model.deleteComment(selected.annotation) }
            }
            #if os(macOS)
            .keyboardShortcut(.delete, modifiers: [])
            #endif
        }
        // What the mode does not let be changed (DocumentMode.swift).
        .disabled(!model.canChange(annotation))
        .labelStyle(.iconOnly)
        .padding(.horizontal, 16)
        .padding(.vertical, 8)
        .background(.regularMaterial, in: Capsule())
    }
}

/// Edits the text of a comment: a note's text, what another sticky note says or the remark attached to any other annotation.
struct CommentEditor: View {
    let model: ViewerModel
    let annotation: PDFAnnotation
    @State private var text: String
    @Environment(\.dismiss) private var dismiss

    init(model: ViewerModel, annotation: PDFAnnotation) {
        self.model = model
        self.annotation = annotation
        _text = State(initialValue: annotation.contents ?? "")
    }

    var body: some View {
        let title = FillInStamp.stickyNote(of: annotation).map { type(of: $0).tool.title }
            ?? InsertionMark.command(for: annotation).map { LocalizedStringKey($0.name) } ?? "Comment"
        SheetFrame(title, confirm: "Save", minimumSize: CGSize(width: 360, height: 240)) {
            model.setContents(text, of: annotation)
            dismiss()
        } content: {
            CommentTextEditor(title: title, text: $text)
        }
    }
}

/// The text area of the sheets that ask for a comment's text.
struct CommentTextEditor: View {
    let title: LocalizedStringKey
    @Binding var text: String
    /// Whether the text area has the keyboard; it takes it when the sheet opens.
    @FocusState private var isTextFocused: Bool

    var body: some View {
        TextEditor(text: $text)
            .font(.body)
            .padding(8)
            .accessibilityLabel(Text(title))
            // A new note is typed at once, so the keyboard comes up with the editor.
            .focused($isTextFocused)
            .onAppear { isTextFocused = true }
    }
}

/// The document's comments, in page order; choosing one scrolls to it.
struct CommentList: View {
    let model: ViewerModel
    let onChoose: () -> Void
    @State private var selectedID: CommentItem.ID?

    var body: some View {
        let comments = model.comments
        // A document without comments gets an explanation instead of an empty list.
        if comments.isEmpty {
            ContentUnavailableView("No Comments", systemImage: "text.bubble",
                                   description: Text("Use the Annotate menu to add highlights, notes and drawings."))
        } else {
            List(comments, selection: $selectedID) { comment in
                CommentRow(comment: comment)
                    #if os(iOS)
                    // iOS lists select only in edit mode, so a tap chooses the comment instead.
                    .contentShape(Rectangle())
                    .onTapGesture { choose(comment) }
                    // A tap goes to the comment, so VoiceOver offers it as a button.
                    .accessibilityAddTraits(.isButton)
                    #endif
                    .contextMenu {
                        Group {
                            Button("Edit Comment…", systemImage: "pencil") {
                                model.editingComment = CommentEditing(annotation: comment.annotation)
                            }
                            Button("Delete Comment", systemImage: "trash", role: .destructive) {
                                model.deleteComment(comment.annotation)
                            }
                        }
                        // What the mode does not let be changed (DocumentMode.swift).
                        .disabled(!model.canChange(comment.annotation))
                    }
            }
            .onChange(of: selectedID) { _, id in
                // Selecting a comment (click or arrow keys) scrolls to it.
                if let comment = comments.first(where: { $0.id == id }) { choose(comment) }
            }
            #if os(macOS)
            // The Delete key deletes the selected comment.
            .onDeleteCommand {
                if let comment = comments.first(where: { $0.id == selectedID }) {
                    model.deleteComment(comment.annotation)
                }
            }
            #endif
        }
    }

    private func choose(_ comment: CommentItem) {
        model.go(to: comment)
        onChoose()
    }
}

/// Kind, page, text and author of one comment.
private struct CommentRow: View {
    let comment: CommentItem

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            HStack {
                Label(comment.kindName, systemImage: comment.systemImage)
                    .font(.subheadline.weight(.semibold))
                Spacer()
                Text("Page \(comment.pageIndex + 1)")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .monospacedDigit()
            }
            if !comment.contents.isEmpty {
                Text(comment.contents)
                    .font(.callout)
                    .lineLimit(3)
            }
            if !comment.author.isEmpty {
                Text(comment.author)
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
        .padding(.vertical, 2)
        .accessibilityElement(children: .combine)
    }
}
