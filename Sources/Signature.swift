import ImageIO
import PDFKit
import SwiftUI
import UniformTypeIdentifiers
#if os(iOS)
import PencilKit
#endif

// Add Signature: a handwritten signature, drawn once or taken from a picture, and kept, placed on a page as a picture.
// It is only how the signature looks; nothing here signs the file cryptographically, and the
// sheet says so. How the picture goes on a page is in FillInPicture.swift.

/// Keeps the one signature between launches, as a PNG with a transparent background.
///
/// It lives in the app's Application Support folder (inside the app's container on the Mac and
/// on iOS): data the app makes for the person, not a document of theirs, so it is not shown in
/// Files or the Documents folder and is not mixed into any PDF until placed. A PNG file rather
/// than user defaults, because defaults are meant for small values, not pictures.
struct SignatureStore {
    /// Where the PNG is written.
    let fileURL: URL

    /// The store the app uses; tests make their own in a temporary folder.
    static var standard: SignatureStore {
        let folder = URL.applicationSupportDirectory.appending(path: "Signature", directoryHint: .isDirectory)
        return SignatureStore(fileURL: folder.appending(path: "Signature.png"))
    }

    /// The kept signature, or nil when there is none (or the file cannot be read).
    func load() -> CGImage? {
        guard let source = CGImageSourceCreateWithURL(fileURL as CFURL, nil) else { return nil }
        return CGImageSourceCreateImageAtIndex(source, 0, nil)
    }

    /// Writes the signature, replacing the one kept before.
    func save(_ image: CGImage) throws {
        try FileManager.default.createDirectory(at: fileURL.deletingLastPathComponent(),
                                                withIntermediateDirectories: true)
        let data = NSMutableData()
        // PNG keeps the alpha channel, so only the strokes cover the page.
        guard let destination = CGImageDestinationCreateWithData(data, UTType.png.identifier as CFString, 1, nil)
        else { throw CocoaError(.fileWriteUnknown) }
        CGImageDestinationAddImage(destination, image, nil)
        guard CGImageDestinationFinalize(destination) else { throw CocoaError(.fileWriteUnknown) }
        try (data as Data).write(to: fileURL, options: .atomic)
    }

    /// Forgets the kept signature; signatures already placed on pages stay.
    func delete() {
        try? FileManager.default.removeItem(at: fileURL)
    }
}

// MARK: - A signature from a picture

extension DarkParts {
    /// The signature in a picture file, such as a photo of one on paper: its ink, in the color it has, on a
    /// transparent background, without the paper and the margins. One pen wrote it, so it gets one color. It
    /// is a new picture, and so says nothing of where and when a photo was taken. It takes a moment.
    static func signature(in file: Data) throws -> CGImage {
        // A signature is often a small part of a photo, so the photo is looked at closely.
        let dark = try DarkParts(of: file, largestSide: 2400)
        let (red, green, blue) = (UInt8(dark.color.x * 255), UInt8(dark.color.y * 255), UInt8(dark.color.z * 255))
        var pixels = [UInt8]()
        pixels.reserveCapacity(Int(dark.area.width * dark.area.height) * 4)
        for y in Int(dark.area.minY)..<Int(dark.area.maxY) {
            for x in Int(dark.area.minX)..<Int(dark.area.maxX) { pixels += [red, green, blue, dark.covered[y * dark.width + x]] }
        }
        let width = Int(dark.area.width), height = Int(dark.area.height)
        guard let space = CGColorSpace(name: CGColorSpace.sRGB), let provider = CGDataProvider(data: Data(pixels) as CFData),
              let image = CGImage(width: width, height: height, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: width * 4,
                                  space: space, bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.last.rawValue),
                                  provider: provider, decode: nil, shouldInterpolate: true, intent: .defaultIntent)
        else { throw Failure.isUnreadable }
        return image
    }
}

// MARK: - Drawing the signature

/// The strokes being drawn in the signature pad, and the picture made from them.
@MainActor
@Observable
final class SignaturePad {
    /// True until something has been drawn.
    private(set) var isEmpty = true

    #if os(iOS)
    /// PencilKit's canvas, taking both fingers and Apple Pencil.
    @ObservationIgnored let canvas = PKCanvasView()
    @ObservationIgnored private var delegate: CanvasDelegate?

    init() {
        canvas.drawingPolicy = .anyInput
        canvas.tool = PKInkingTool(.pen, color: .black, width: 4)
        // Clear, so the line to sign on shows through; the sheet's paper is white.
        canvas.backgroundColor = .clear
        canvas.isOpaque = false
        // In dark mode PencilKit would show black ink as white; the pad stays like paper.
        canvas.overrideUserInterfaceStyle = .light
        let delegate = CanvasDelegate { [weak self] drawing in self?.isEmpty = drawing.strokes.isEmpty }
        canvas.delegate = delegate
        self.delegate = delegate
    }

    func clear() {
        canvas.drawing = PKDrawing()
    }

    /// The strokes cropped to their extent, black on a transparent background.
    func image() -> CGImage? {
        let drawing = canvas.drawing
        guard !drawing.strokes.isEmpty else { return nil }
        var picture: UIImage?
        // Render in light mode so the ink stays black whatever the system appearance.
        UITraitCollection(userInterfaceStyle: .light).performAsCurrent {
            picture = drawing.image(from: drawing.bounds.insetBy(dx: -4, dy: -4), scale: 3)
        }
        return picture?.cgImage
    }

    /// Passes PencilKit's change notices on to the pad.
    private final class CanvasDelegate: NSObject, PKCanvasViewDelegate {
        let onChange: @MainActor (PKDrawing) -> Void
        init(onChange: @escaping @MainActor (PKDrawing) -> Void) { self.onChange = onChange }
        func canvasViewDrawingDidChange(_ canvasView: PKCanvasView) {
            MainActor.assumeIsolated { onChange(canvasView.drawing) }
        }
    }
    #else
    /// Each stroke's points in the pad's coordinates, top-left origin.
    private(set) var strokes: [[CGPoint]] = []
    /// True while the pointer is down, so the next point continues the same stroke.
    @ObservationIgnored private var isStroking = false
    /// The stroke width, in points.
    static let lineWidth: CGFloat = 3

    /// Adds a point of the stroke being drawn, starting a stroke when the pointer went down.
    func addPoint(_ point: CGPoint) {
        if isStroking {
            strokes[strokes.count - 1].append(point)
        } else {
            strokes.append([point])
            isStroking = true
        }
        isEmpty = false
    }

    /// The pointer went up: the next point starts a new stroke.
    func endStroke() {
        isStroking = false
    }

    func clear() {
        strokes = []
        isEmpty = true
    }

    /// The path of all strokes; a single click becomes a dot.
    static func path(of strokes: [[CGPoint]]) -> Path {
        Path { path in
            for stroke in strokes {
                guard let first = stroke.first else { continue }
                path.move(to: first)
                path.addLines(stroke.count > 1 ? stroke : [first, CGPoint(x: first.x + 0.1, y: first.y)])
            }
        }
    }

    /// The strokes cropped to their extent, black on a transparent background, at three times
    /// the pad's resolution so the signature stays sharp when it is enlarged on the page.
    func image() -> CGImage? {
        let path = Self.path(of: strokes)
        guard !strokes.isEmpty else { return nil }
        let extent = path.boundingRect.insetBy(dx: -Self.lineWidth * 2, dy: -Self.lineWidth * 2)
        let scale: CGFloat = 3
        guard let context = CGContext(data: nil, width: Int(extent.width * scale), height: Int(extent.height * scale),
                                      bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(),
                                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        // The pad measures from the top and the bitmap from the bottom, so flip it over.
        context.scaleBy(x: scale, y: -scale)
        context.translateBy(x: -extent.minX, y: -extent.maxY)
        context.addPath(path.cgPath)
        context.setStrokeColor(CGColor(gray: 0, alpha: 1))
        context.setLineWidth(Self.lineWidth)
        context.setLineCap(.round)
        context.setLineJoin(.round)
        context.strokePath()
        return context.makeImage()
    }
    #endif
}

#if os(iOS)
/// Shows the pad's PencilKit canvas.
private struct SignatureCanvas: UIViewRepresentable {
    let pad: SignaturePad
    func makeUIView(context: Context) -> PKCanvasView { pad.canvas }
    func updateUIView(_ view: PKCanvasView, context: Context) {}
}
#else
/// Draws the pad's strokes and takes new ones from the trackpad or mouse.
private struct SignatureCanvas: View {
    let pad: SignaturePad

    var body: some View {
        SignaturePad.path(of: pad.strokes)
            .stroke(.black, style: StrokeStyle(lineWidth: SignaturePad.lineWidth, lineCap: .round, lineJoin: .round))
            .contentShape(Rectangle())
            .gesture(
                DragGesture(minimumDistance: 0)
                    .onChanged { value in pad.addPoint(value.location) }
                    .onEnded { _ in pad.endStroke() }
            )
    }
}
#endif

// MARK: - The sheet

/// Add Signature: shows the kept signature to place, a pad to draw one, or one taken from a picture.
struct SignatureSheet: View {
    let model: ViewerModel
    let store: SignatureStore
    /// The signature kept from before, read when the sheet opens.
    @State private var saved: CGImage?
    /// True while drawing a new signature instead of placing the kept one.
    @State private var isDrawing: Bool
    /// The signature taken from a picture, shown instead of both; it is kept once it is placed.
    @State private var taken: CGImage?
    /// Counts the pictures chosen, so that one read slowly does not replace a later one.
    @State private var choices = 0
    @State private var isDropTarget = false
    @State private var pictureFailure: DarkParts.Failure?
    @State private var pad = SignaturePad()
    @Environment(\.dismiss) private var dismiss

    init(model: ViewerModel, store: SignatureStore = .standard) {
        self.model = model
        self.store = store
        let kept = store.load()
        _saved = State(initialValue: kept)
        _isDrawing = State(initialValue: kept == nil)
    }

    var body: some View {
        SheetFrame("Signature", confirm: "Place on Page", minimumSize: CGSize(width: 440, height: 440),
                   isConfirmDisabled: taken == nil && (isDrawing ? pad.isEmpty : saved == nil), onConfirm: place) {
            VStack(alignment: .leading, spacing: 12) {
                paper
                    .frame(maxWidth: .infinity)
                    .frame(height: 200)
                    .clipShape(RoundedRectangle(cornerRadius: 8))
                    .overlay(RoundedRectangle(cornerRadius: 8).stroke(.secondary.opacity(0.5)))
                // Large text on a small iPhone needs more height than there is. Only what is below
                // the paper scrolls then, as a finger on the paper draws. The Mac's sheet has
                // the room, yet ViewThatFits picked the scrolling version there and cut the notice off.
                #if os(iOS)
                ViewThatFits(in: .vertical) {
                    actionsAndNotice
                    ScrollView { actionsAndNotice }
                }
                #else
                actionsAndNotice
                #endif
                Spacer(minLength: 0)
            }
            .padding()
            .takesDroppedFiles(isTargeted: $isDropTarget) { files in
                if let file = files.first { takeSignature(from: file.data) }
            }
            .alertOfUnusablePicture($pictureFailure)
        }
    }

    /// What is below the paper: its buttons, and what a drawn signature is not.
    private var actionsAndNotice: some View {
        VStack(alignment: .leading, spacing: 12) {
            actions
            VStack(alignment: .leading, spacing: 4) {
                PictureChoice(use: takeSignature)
                Text("You can also drop a picture of your signature here. Its ink is taken in its own color. The light paper, the margins and where a photo was taken are left out.")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            // A drawn signature only looks like one; say plainly what it does not do.
            Label("This places a picture of your handwriting on the page. It is not a digital signature: it does not prove who signed or that the file has not been changed.",
                  systemImage: "info.circle")
                .font(.footnote)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    /// The white paper: the kept signature, or the pad with a line to sign on.
    @ViewBuilder
    private var paper: some View {
        ZStack {
            Color.white
            if let shown = taken ?? (isDrawing ? nil : saved) {
                Image(decorative: shown, scale: 1)
                    .resizable()
                    .scaledToFit()
                    .padding(16)
                    .accessibilityLabel(Text("Your Signature"))
            } else if isDrawing {
                // The line and the hint are behind the pad's ink and are not part of the picture.
                VStack {
                    Spacer()
                    Rectangle().fill(.gray.opacity(0.4)).frame(height: 1).padding(.horizontal, 24)
                    Text("Sign above the line")
                        .font(.caption)
                        .foregroundStyle(.gray)
                        .padding(.bottom, 12)
                }
                .allowsHitTesting(false)
                SignatureCanvas(pad: pad)
                    .accessibilityLabel(Text("Signature Pad"))
                    .accessibilityHint(Text("Draw your signature with a finger, Apple Pencil, trackpad or mouse."))
            }
        }
    }

    /// Clear while drawing; otherwise draw a new signature, or delete the kept one while it is the one shown.
    @ViewBuilder
    private var actions: some View {
        HStack {
            if isDrawing, taken == nil {
                Button("Clear", systemImage: "eraser") { pad.clear() }
                    .disabled(pad.isEmpty)
                Spacer()
                if saved != nil {
                    Button("Use Kept Signature") { isDrawing = false }
                }
            } else {
                Button("Draw New Signature", systemImage: "signature") {
                    pad.clear()
                    forgetPicture()
                    isDrawing = true
                }
                Spacer()
                if taken == nil {
                    Button("Delete Signature", systemImage: "trash", role: .destructive) {
                        store.delete()
                        saved = nil
                        isDrawing = true
                    }
                } else if saved != nil {
                    Button("Use Kept Signature") {
                        forgetPicture()
                        isDrawing = false
                    }
                }
            }
        }
    }

    /// Shows the signature in a picture, to be placed; a picture that has none changes nothing.
    private func takeSignature(from picture: Data) {
        choices += 1
        let choice = choices
        Task {
            let made = await Task.detached(priority: .userInitiated) { Result { try DarkParts.signature(in: picture) } }.value
            guard choice == choices else { return }
            switch made {
            case .success(let signature): taken = signature
            case .failure(let error): pictureFailure = error as? DarkParts.Failure ?? .isUnreadable
            }
        }
    }

    /// Goes back from the picture, also from one still being read.
    private func forgetPicture() {
        choices += 1
        taken = nil
    }

    /// Keeps a new signature, drawn or taken from a picture, for next time, then places it and closes the sheet.
    private func place() {
        let image: CGImage?
        if isDrawing || taken != nil {
            image = taken ?? pad.image()
            if let image {
                // A signature that cannot be kept is still placed; the person is told.
                do { try store.save(image) } catch {
                    model.editFailure = String(localized: "The signature could not be kept for next time.")
                }
            }
        } else {
            image = saved
        }
        guard let image else { return }
        model.placePictureOnCurrentPage(.signature(image))
        dismiss()
    }
}

/// The Add Signature command, shared by the Annotate menus.
struct SignatureButton: View {
    let model: ViewerModel
    var afterPress: () -> Void = {}

    var body: some View {
        Button("Add Signature…", systemImage: "signature") {
            model.isShowingSignature = true
            afterPress()
        }
            .disabled(model.fillInPlacement == nil)
    }
}
