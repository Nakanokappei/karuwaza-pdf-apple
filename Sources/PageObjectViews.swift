import PDFKit
import SwiftUI

/// Lies over the page view while a tool of the vertical toolbar is picked, but for Selection, which has the
/// layer of Select Annotation (`AnnotationSelectionCanvas`): a drag draws or measures, a click places text
/// or takes a color.
struct PageObjectCanvas: View {
    let model: ViewerModel
    /// The drag under way, in the page view's coordinates.
    @State private var dragged: (start: CGPoint, end: CGPoint)?

    var body: some View {
        Color.clear
            .overlay { preview.allowsHitTesting(false) }
            .clipped()
            .contentShape(Rectangle())
            .pageDrag(model: model) { start, location in
                dragged = (start, end(of: location, from: start))
            } onEnded: { start, location in
                dragged = nil
                model.usePageObjectTool(from: start, to: end(of: location, from: start))
            } onDiscarded: {
                dragged = nil
            }
            .accessibilityElement()
            .accessibilityLabel(Text("Drawing Area"))
            .accessibilityValue(Text(model.pageObjectTool?.title ?? ""))
            // Away during a drag, whose own outline shows then.
            .overlay { if dragged == nil, model.pageObjectTool != .measure { PlacedAnnotationSelection(model: model) } }
    }

    /// Where a drag ends: with Shift, a shape is as wide as it is high and a line runs in a multiple of 45°.
    private func end(of location: CGPoint, from start: CGPoint) -> CGPoint {
        guard ShiftKey.isDown, let tool = model.pageObjectTool else { return location }
        return tool.constrained(location, from: start)
    }

    @ViewBuilder
    private var preview: some View {
        if model.pageObjectTool == .measure {
            MeasurementView(model: model, measurement: measured)
        } else if let dragged, let (page, from) = model.pagePoint(fromView: dragged.start),
                  let to = model.pagePoint(fromView: dragged.end, on: page),
                  let (object, bounds) = model.drawnObject(on: page, from: from, to: to) {
            if object.kind == .areaText {
                if let rect = model.viewRect(of: bounds, on: page) {
                    Rectangle().path(in: rect).stroke(Color.accentColor, lineWidth: 1)
                }
            } else if object.kind != .text {
                DrawingPreview(model: model, drawing: object, area: bounds, page: page, color: .black)
            }
        } else if let entry = model.pageObjectTextEntry, entry.object.kind == .areaText, entry.edited == nil,
                  let rect = model.viewRect(of: entry.area, on: entry.page) {
            // The area stays to be seen while its text is typed.
            Rectangle().path(in: rect).stroke(Color.accentColor, lineWidth: 2)
        }
    }

    /// The distance dragged over, or the one measured last.
    private var measured: PageMeasurement? {
        guard let dragged else { return model.measurement }
        guard let (page, start) = model.pagePoint(fromView: dragged.start),
              let end = model.pagePoint(fromView: dragged.end, on: page) else { return nil }
        return PageMeasurement(page: page, start: start, end: end)
    }
}

/// Whether Shift is held down; never on iOS, where the tools are not offered.
enum ShiftKey {
    @MainActor
    static var isDown: Bool {
        #if os(macOS)
        NSEvent.modifierFlags.contains(.shift)
        #else
        false
        #endif
    }
}

extension PageObjectTool {
    /// The end of a drag held to even proportions, or for a line and Measure to the nearest 45°.
    func constrained(_ end: CGPoint, from start: CGPoint) -> CGPoint {
        let width = end.x - start.x, height = end.y - start.y
        if self == .line || self == .measure {
            let step = CGFloat.pi / 4
            let angle = (atan2(height, width) / step).rounded() * step
            // As far as the pointer went in that direction.
            let length = width * cos(angle) + height * sin(angle)
            return CGPoint(x: start.x + cos(angle) * length, y: start.y + sin(angle) * length)
        }
        let side = max(abs(width), abs(height))
        return CGPoint(x: start.x + (width < 0 ? -side : side), y: start.y + (height < 0 ? -side : side))
    }
}

/// A measured distance over the pages: the line, and its length, width, height and angle.
private struct MeasurementView: View {
    let model: ViewerModel
    let measurement: PageMeasurement?
    @AppStorage(LengthUnit.key) private var unit = LengthUnit.usual

    var body: some View {
        // The pages move under it; see `AnnotationSelectionCanvas`.
        let _ = model.revision
        let _ = model.scrollPosition
        if let measurement, let start = place(measurement.start, on: measurement.page), let end = place(measurement.end, on: measurement.page) {
            ZStack(alignment: .topLeading) {
                Path { $0.addLines([start, end]) }.stroke(Color.accentColor, lineWidth: 1.5)
                ForEach([start, end], id: \.x) { point in
                    Circle().fill(Color.accentColor).frame(width: 7, height: 7).position(point)
                }
            }
            .overlay(alignment: .top) {
                Text(words(measurement))
                    .font(.callout)
                    .monospacedDigit()
                    .padding(.horizontal, 16)
                    .padding(.vertical, 8)
                    .background(.regularMaterial, in: Capsule())
                    .padding(.top, 8)
            }
        }
    }

    private func place(_ point: CGPoint, on page: PDFPage) -> CGPoint? {
        model.viewRect(of: CGRect(origin: point, size: .zero), on: page)?.origin
    }

    private func words(_ measurement: PageMeasurement) -> String {
        func length(_ points: CGFloat) -> String { unit.description(ofPoints: abs(points), precision: .fine) }
        let extent = measurement.extent
        let angle = measurement.degrees.formatted(.number.precision(.fractionLength(0...1)))
        return String(localized: "Distance \(length(measurement.distance))   Width \(length(extent.width))   Height \(length(extent.height))   Angle \(angle)°")
    }
}

/// Asks for the words and the size of a text object.
struct PageObjectTextSheet: View {
    let model: ViewerModel
    let entry: PageObjectTextEntry
    @State private var object: PageObject
    /// Whether the text has more lines than its area holds.
    @State private var isTooLong = false
    /// The size as it is typed, in the unit chosen in Settings.
    @State private var typedSize = ""
    @AppStorage(TextSizeUnit.key) private var unit = TextSizeUnit.points

    private static let sizes = 1.0...500.0

    init(model: ViewerModel, entry: PageObjectTextEntry) {
        self.model = model
        self.entry = entry
        _object = State(initialValue: entry.object)
    }

    var body: some View {
        SheetFrame(entry.object.tool.title, confirm: entry.edited == nil ? "Place on Page" : "Save",
                   minimumSize: CGSize(width: 400, height: 260), isConfirmDisabled: object.text.isEmpty) {
            model.finishText(object, of: entry)
        } content: {
            VStack(alignment: .leading, spacing: 8) {
                CommentTextEditor(title: "Text Tool", text: $object.text)
                HStack {
                    Text("Text Size")
                    TextField("Text Size", text: $typedSize)
                        .textFieldStyle(.roundedBorder)
                        .monospacedDigit()
                        .multilineTextAlignment(.trailing)
                        .labelsHidden()
                        .frame(width: 56)
                    Text(unit.title)
                    UnitStepper(title: "Text Size", value: fontSize, step: unit.points, range: Self.sizes).labelsHidden()
                    Spacer()
                    if isTooLong {
                        Label("The text does not fit in the area.", systemImage: "exclamationmark.triangle.fill")
                            .font(.footnote)
                            .foregroundStyle(.red)
                    }
                }
                .padding([.horizontal, .bottom])
            }
            .onAppear {
                showSize()
                measure()
            }
            .onChange(of: typedSize) { takeTypedSize() }
            .onChange(of: object) { measure() }
        }
    }

    private var fontSize: Binding<Double> {
        Binding { Double(object.fontSize) } set: { size in
            object.fontSize = size
            showSize()
        }
    }

    private static let sizeFormat = FloatingPointFormatStyle<Double>.number.precision(.fractionLength(0...1)).grouping(.never)

    private func showSize() { typedSize = (Double(object.fontSize) / Double(unit.points)).formatted(Self.sizeFormat) }

    /// Takes the size while it is typed; one that is none yet, or not possible, leaves the last.
    private func takeTypedSize() {
        guard let number = try? Self.sizeFormat.parseStrategy.parse(typedSize) else { return }
        let size = number * Double(unit.points)
        // The size shown is rounded, and must not replace the one it was rounded from.
        guard Self.sizes.contains(size), abs(size - Double(object.fontSize)) > 0.05 * Double(unit.points) else { return }
        object.fontSize = size
    }

    /// It can be placed all the same, as the area can be made larger afterwards.
    private func measure() {
        isTooLong = object.kind == .areaText
            && !object.fits(in: PageRedraw.shownSize(of: entry.area.size, turnedBy: object.rotation))
    }
}
