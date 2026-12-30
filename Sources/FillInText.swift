import CoreText
import PDFKit
import SwiftUI

// The text filled in with Fit Text on One Line (OneLineText.swift) and Fit Text in Boxes
// (TextInBoxes.swift): a drag marks an area of the page, a sheet asks for the text, and it is
// placed as the marks are (FillIn.swift). It goes into the file as text, not as a picture, and can
// be typed again. This file has what the two share: laying text out, the sheet, and editing.

/// Text filled in, with all it takes to draw it again in another size, color or wording.
protocol FillInText: FillInDrawing {
    /// The tool that places it. Its name is the sheet's title and the undo step's.
    static var tool: AnnotationTool { get }
    /// The text as typed.
    var text: String { get }
    /// The page's rotation when it was placed, which the text is turned against to be upright.
    var rotation: Int { get }
}

/// Text laid out on one line in a large size, to be scaled to its place. Scaling the finished line,
/// rather than laying it out again smaller, keeps its proportions exact: some fonts, such as
/// the emoji's, are not as wide at a small size as their large size says.
struct FillInTextLine {
    /// The size it is laid out in.
    static let fontSize: CGFloat = 100

    let line: CTLine
    /// The font's own height and the line's width, measured from the line's start on the baseline.
    let fontBox: CGRect
    /// The fontBox with any ink that reaches past it, as a slanting or low-hanging letter's does.
    let box: CGRect

    init(_ text: String, color: CGColor = CGColor(gray: 0, alpha: 1)) {
        line = CTLineCreateWithAttributedString(NSAttributedString(string: text, attributes: [
            .init(kCTFontAttributeName as String): PageFont.regular(size: Self.fontSize),
            .init(kCTForegroundColorAttributeName as String): color,
        ]))
        let ink = CTLineGetBoundsWithOptions(line, .useGlyphPathBounds)
        // Without the room between lines, which one line has no use for.
        fontBox = CTLineGetBoundsWithOptions(line, .excludeTypographicLeading)
        box = ink.isNull || ink.isEmpty ? fontBox : fontBox.union(ink)
    }
}

/// What the text sheet is open for: a new text for an area, or the text of one already placed.
struct FillInTextEntry: Identifiable {
    let id = UUID()
    let page: PDFPage
    /// The area as dragged, or that of the placed text, in the page's own space.
    let givenArea: CGRect
    /// The tool the text is for.
    let tool: AnnotationTool
    /// The given area fitted to the lines printed there; nil when none were found.
    var fitted: FittedArea?
    /// Whether the text goes in the fitted area. Turned off where the wrong lines were found.
    var fitsPrintedLines = true
    /// The placed text being edited, with its annotation; nil for a new one.
    var edited: (text: any FillInText, annotation: PDFAnnotation)?

    /// Where the text goes, in the page's own space.
    var area: CGRect { fitsPrintedLines ? fitted?.area ?? givenArea : givenArea }
    /// The page's rotation the text is turned against; a placed one keeps its own.
    @MainActor var rotation: Int { edited?.text.rotation ?? page.rotation.withinFullTurn }
}

extension ViewerModel {
    /// Opens the sheet for new text in the area dragged over (page space), fitted to the lines
    /// printed there. They are looked for apart from the main thread, as a page can be slow to
    /// draw; the sheet opens when that is done, or with the area as dragged when it takes long.
    func askForFillInText(in area: CGRect, on page: PDFPage) {
        let tool = annotationTool
        printedLinesSearch?.cancel()
        var search: Task<Void, Never>?
        func open(_ fitted: FittedArea?) {
            // Whichever comes first opens it, unless another drag, tool or change of the document
            // came in between.
            guard let search, printedLinesSearch == search, !search.isCancelled else { return }
            printedLinesSearch = nil
            guard fillInTextEntry == nil, annotationTool == tool, fillInPlacement != nil,
                  document.index(for: page) != NSNotFound else { return }
            fillInTextEntry = FillInTextEntry(page: page, givenArea: area, tool: tool, fitted: fitted)
        }
        let finding = findPrintedLines(around: area, on: page, for: tool == .textInBoxes ? .boxes : .oneLine)
        let limit = Task {
            try? await Task.sleep(for: longestPrintedLinesSearch)
            open(nil)
        }
        search = Task {
            open(await finding.value)
            limit.cancel()
        }
        printedLinesSearch = search
    }

    /// Fits an area of the page (page space) to the lines printed around it, off the main thread.
    private func findPrintedLines(around area: CGRect, on page: PDFPage,
                                  for purpose: PrintedLines.Purpose) -> Task<FittedArea?, Never> {
        let cropBox = page.bounds(for: .cropBox)
        let shownSpace = PageRedraw.shownSpace(of: page)
        // The page's own drawing, without annotations: text filled in beside it is no line. Quartz
        // draws a page from any thread, as PDFView's own do, so it is handed over unchecked.
        guard let drawing = page.pageRef.map(UncheckedDrawing.init) else { return Task { nil } }
        return Task.detached(priority: .userInitiated) {
            guard var fitted = PrintedLines.fit(area.applying(shownSpace.inverted()), for: purpose, on: drawing.page,
                                                cropBox: cropBox, shownSpace: shownSpace) else { return nil }
            fitted.area = fitted.area.applying(shownSpace).intersection(cropBox)
            return fitted
        }
    }

    /// A page's drawing handed to another thread to be read; see findPrintedLines.
    private struct UncheckedDrawing: @unchecked Sendable {
        let page: CGPDFPage
    }

    /// Opens the sheet with a placed text, to type it again.
    func editFillInText(_ text: any FillInText, of annotation: PDFAnnotation) {
        guard let page = annotation.page, canChange(annotation) else { return }
        fillInTextEntry = FillInTextEntry(page: page, givenArea: annotation.bounds, tool: type(of: text).tool,
                                          edited: (text, annotation))
    }

    /// Puts what the sheet made of the typed text on the page, as one undo step, and closes the
    /// sheet; with nil, for text that cannot be placed, it stays open. The tool stays picked, as
    /// several blanks are filled in in a row.
    func finishFillInText(_ text: (any FillInText)?) {
        // Return may press the sheet's button and end the field as well; the first closes the entry.
        guard let entry = fillInTextEntry, let text else { return }
        fillInTextEntry = nil
        if let (old, annotation) = entry.edited {
            // Unchanged text adds nothing to undo.
            guard text.markerValue != old.markerValue else { return }
            redraw(annotation, as: text, bounds: entry.area, color: annotation.color,
                   actionName: String(localized: "Edit Text"))
        } else {
            place(text, in: entry.area, on: entry.page,
                  actionName: String(localized: String.LocalizationValue(entry.tool.rawValue)),
                  failure: String(localized: "The text could not be added to the pages."))
        }
    }
}

/// Asks for the text of Fit Text on One Line, and for Fit Text in Boxes also for the number of
/// boxes and how they are filled.
struct FillInTextSheet: View {
    private enum Field { case boxCount, text }

    let model: ViewerModel
    let entry: FillInTextEntry
    @State private var text: String
    /// The number of boxes as typed, or as found in the printed lines. It is not guessed: a wrong
    /// guess would look like an answer.
    @State private var typedBoxCount = ""
    @State private var alignment = TextInBoxes.Alignment.left
    @State private var leavesOutHyphens = true
    @State private var fitsPrintedLines = true
    @FocusState private var focusedField: Field?
    #if os(macOS)
    /// The text field's words during a Japanese conversion, which macOS keeps out of `text` until
    /// it ends; nil at other times. iOS puts them in `text` at once.
    @State private var textInConversion: String?
    @Environment(\.controlActiveState) private var controlActiveState
    #endif

    init(model: ViewerModel, entry: FillInTextEntry) {
        self.model = model
        self.entry = entry
        _text = State(initialValue: entry.edited?.text.text ?? "")
        if let edited = entry.edited?.text as? TextInBoxes {
            _typedBoxCount = State(initialValue: String(edited.boxCount))
            _alignment = State(initialValue: edited.alignment)
            _leavesOutHyphens = State(initialValue: edited.leavesOutHyphens)
        } else {
            _typedBoxCount = State(initialValue: Self.foundBoxCount(entry))
        }
    }

    /// The number of boxes the printed lines make, as it is typed; empty when they do not tell.
    private static func foundBoxCount(_ entry: FillInTextEntry) -> String {
        entry.fitted?.boxCount.map(String.init) ?? ""
    }

    private var isInBoxes: Bool { entry.tool == .textInBoxes }
    /// The text as the field shows it, with the words still being converted.
    private var shownText: String {
        #if os(macOS)
        textInConversion ?? text
        #else
        text
        #endif
    }
    private var boxCount: Int? { TextInBoxes.boxCount(typed: typedBoxCount) }

    /// What would be placed; nil while something is missing or characters overflow.
    private var fillInText: (any FillInText)? {
        guard isInBoxes else { return OneLineText(text, rotation: entry.rotation) }
        return boxCount.flatMap {
            TextInBoxes(text, boxCount: $0, alignment: alignment, leavesOutHyphens: leavesOutHyphens, rotation: entry.rotation)
        }
    }

    var body: some View {
        SheetFrame(entry.tool.title, confirm: entry.edited == nil ? "Place on Page" : "Save",
                   minimumSize: CGSize(width: 360, height: (isInBoxes ? 240 : 120) + (entry.fitted == nil ? 0 : 32)),
                   isConfirmDisabled: fillInText == nil, onConfirm: finish) {
            ScrollView {
                VStack(alignment: .leading, spacing: 8) {
                    if isInBoxes {
                        boxCountField
                        // Above the text, as on the Mac the candidates of a Japanese conversion open below it.
                        boxesMessage
                    }
                    TextField("Text", text: $text)
                        .textFieldStyle(.roundedBorder)
                        .focused($focusedField, equals: .text)
                        // Return that ends a Japanese conversion stays in the field and does not come here.
                        .onSubmit(finish)
                    if isInBoxes {
                        Picker("Alignment", selection: $alignment) {
                            ForEach(TextInBoxes.Alignment.allCases) { Text($0.title).tag($0) }
                        }
                        .pickerStyle(.segmented)
                        Toggle("Leave Out Hyphens in Numbers", isOn: $leavesOutHyphens)
                    } else {
                        Text("The size of the text is set to fit the area.")
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                    }
                    if entry.fitted != nil {
                        Toggle("Fit to Printed Lines", isOn: $fitsPrintedLines)
                    }
                }
                .padding()
            }
            .scrollBounceBehavior(.basedOnSize)
            .onAppear { focusedField = isInBoxes && typedBoxCount.isEmpty ? .boxCount : .text }
            .onChange(of: fitsPrintedLines) {
                model.fillInTextEntry?.fitsPrintedLines = fitsPrintedLines
                // The number found goes and comes with the lines; one typed over it stays.
                let found = Self.foundBoxCount(entry)
                if typedBoxCount == (fitsPrintedLines ? "" : found) { typedBoxCount = fitsPrintedLines ? found : "" }
            }
            #if os(macOS)
            // Another window's sheet may be converting as well, so only the window in use listens.
            .onReceive(NotificationCenter.default.publisher(for: NSText.didChangeNotification)) { change in
                guard controlActiveState == .key, focusedField == .text,
                      let editor = change.object as? NSTextView, editor.isFieldEditor else { return }
                textInConversion = editor.hasMarkedText() ? editor.string : nil
            }
            #endif
        }
    }

    private var boxCountField: some View {
        LabeledContent("Number of Boxes") {
            // No example in the empty field: a number there looks typed already.
            TextField("Number of Boxes", text: $typedBoxCount, prompt: Text(verbatim: ""))
                .labelsHidden()
                .textFieldStyle(.roundedBorder)
                .monospacedDigit()
                .multilineTextAlignment(.trailing)
                .frame(width: 72)
                #if os(iOS)
                .keyboardType(.numberPad)
                #endif
                .focused($focusedField, equals: .boxCount)
                .onSubmit {
                    #if os(macOS)
                    // After Return is dealt with: moved at once, macOS leaves the number undrawn.
                    Task { focusedField = .text }
                    #else
                    focusedField = .text
                    #endif
                }
        }
    }

    /// How many boxes the text takes, or how many characters have none, said while it is typed.
    @ViewBuilder
    private var boxesMessage: some View {
        Group {
            if let boxCount {
                let count = TextInBoxes.characters(in: shownText, leavingOutHyphens: leavesOutHyphens).count
                if count > boxCount {
                    Label("Characters that do not fit: \(count - boxCount)", systemImage: "exclamationmark.triangle.fill")
                        .foregroundStyle(.red)
                } else {
                    Text("Boxes filled: \(count) of \(boxCount)").foregroundStyle(.secondary)
                }
            } else if fitsPrintedLines, entry.fitted?.hasUnevenBoxes == true {
                Text("The boxes here are not evenly spaced. Drag over each evenly spaced part by itself.")
                    .foregroundStyle(.secondary)
            } else {
                Text("The area is divided evenly into this many boxes, with one character in each.")
                    .foregroundStyle(.secondary)
            }
        }
        .font(.footnote)
        #if os(iOS)
        // Under the number at the right: with a hardware keyboard the candidates open upward from
        // where the typing begins, and would cover it at the left.
        .frame(maxWidth: .infinity, alignment: .trailing)
        #endif
    }

    private func finish() { model.finishFillInText(fillInText) }
}
