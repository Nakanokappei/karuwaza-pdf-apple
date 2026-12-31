import CryptoKit
import PDFKit
import SwiftUI

// The images Compress PDF can take out of the files, such as a logo on every page: they are listed, each once
// however often it is drawn, and those chosen are gone from the files, not only from sight.

/// An image drawn on the pages of the files in the list.
struct DiscardableImage: Identifiable, Sendable {
    /// Tells images apart by what they are, so that the same logo in several files is one.
    typealias ID = Data

    let id: ID
    let widthPx: Int, heightPx: Int
    /// How often it is drawn, in all files.
    fileprivate(set) var useCount: Int
    /// The room it takes in all files, with its transparency.
    fileprivate(set) var byteCount: Int
    /// Where it is found, to draw it for the list: the file, as numbered in `ImagesOfFiles`, and the object there.
    fileprivate let place: (file: Int, object: Int)

    /// The images of a file by their objects. The transparency of another image is a part of that one, not an image by itself.
    static func ids(in file: PDFObjects) -> [Int: ID] {
        let masks = Set(file.objects.values.compactMap(\.dictionary).flatMap { [$0["SMask"]?.reference, $0["Mask"]?.reference] }.compactMap { $0 })
        var ids: [Int: ID] = [:]
        for id in file.streams.keys where !masks.contains(id) && file[id]?["Subtype"]?.name == "Image" {
            var hash = SHA256()
            add(.reference(id), of: file, to: &hash)
            ids[id] = Data(hash.finalize())
        }
        return ids
    }

    /// Adds an object with all it leads to: two images of the same bytes can still differ in their colors or transparency.
    private static func add(_ object: PDFObject?, of file: PDFObjects, to hash: inout SHA256, depth: Int = 0) {
        guard depth < 12 else { return }
        switch object {
        case let .reference(id):
            add(file.objects[id], of: file, to: &hash, depth: depth + 1)
            if let stream = file.streams[id] { hash.update(data: stream) }
        case let .array(items):
            hash.update(data: Data("[\(items.count)".utf8))
            for item in items { add(item, of: file, to: &hash, depth: depth + 1) }
        case let .dictionary(entries):
            // How it is smoothed when enlarged is said differently for the same image on a page and in a stamp.
            for (key, value) in entries.sorted(by: { $0.key < $1.key }) where !["Interpolate", "Length", "Metadata", "Name"].contains(key) {
                hash.update(data: Data("/\(key) ".utf8))
                add(value, of: file, to: &hash, depth: depth + 1)
            }
        case let object:
            var written = Data()
            object?.write(to: &written)
            hash.update(data: written + [32])
        }
    }

    /// Whether a file, as PDFKit writes it, has any of these images.
    static func has(_ images: Set<ID>, _ written: Data) -> Bool {
        guard !images.isEmpty, let file = try? PDFObjects(written) else { return false }
        return !images.isDisjoint(with: ids(in: file).values)
    }

    /// Takes images out of a file. In the place of each comes a drawing of nothing: whatever draws the image, a
    /// page, a form used by many or a stamp, goes on finding something there.
    static func discard(_ discarded: Set<ID>, from file: inout PDFObjects) {
        guard !discarded.isEmpty else { return }
        for (object, id) in ids(in: file) where discarded.contains(id) {
            file[object] = ["Type": .name("XObject"), "Subtype": .name("Form"), "BBox": .array(["0", "0", "1", "1"].map(PDFObject.number))]
            file.streams[object] = Data()
        }
    }
}

/// The images of all files in the list, with what is needed to draw them.
struct ImagesOfFiles: Sendable {
    private var files: [PDFObjects] = []
    /// Those that take the most room come first.
    private(set) var images: [DiscardableImage] = []

    /// - Parameter written: The files as PDFKit writes them. One that cannot be read has no images.
    init(_ written: [Data]) {
        var found: [DiscardableImage.ID: DiscardableImage] = [:]
        for data in written {
            guard !Task.isCancelled, let file = try? PDFObjects(data) else { continue }
            let useCounts = ImagePlacement(file).useCounts
            for (object, id) in DiscardableImage.ids(in: file).sorted(by: { $0.key < $1.key }) {
                guard let useCount = useCounts[object], let entries = file[object] else { continue }
                let mask = entries["SMask"]?.reference.flatMap { file.streams[$0]?.count } ?? 0
                var image = found[id] ?? DiscardableImage(id: id, widthPx: file.resolve(entries["Width"])?.int ?? 0,
                                                          heightPx: file.resolve(entries["Height"])?.int ?? 0,
                                                          useCount: 0, byteCount: 0, place: (files.count, object))
                image.useCount += useCount
                image.byteCount += (file.streams[object]?.count ?? 0) + mask
                found[id] = image
            }
            files.append(file)
        }
        images = found.values.sorted {
            // Those of the same size always in the same order.
            $0.byteCount != $1.byteCount ? $0.byteCount > $1.byteCount : $0.id.lexicographicallyPrecedes($1.id)
        }
    }

    /// Draws an image small. Quartz does it, from a page with nothing else on it: that knows every kind of color and packing.
    func thumbnail(of image: DiscardableImage, sidePx: CGFloat) -> CGImage? {
        guard image.widthPx > 0, image.heightPx > 0,
              let provider = CGDataProvider(data: files[image.place.file].fileShowing(image.place.object) as CFData),
              let page = CGPDFDocument(provider)?.page(at: 1) else { return nil }
        let scale = min(1, sidePx / CGFloat(max(image.widthPx, image.heightPx)))
        let width = max(1, CGFloat(image.widthPx) * scale), height = max(1, CGFloat(image.heightPx) * scale)
        guard let context = CGContext(data: nil, width: Int(width), height: Int(height), bitsPerComponent: 8, bytesPerRow: 0,
                                      space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        context.scaleBy(x: CGFloat(context.width), y: CGFloat(context.height))
        context.drawPDFPage(page)
        return context.makeImage()
    }
}

extension CompressPDFSession {
    /// The images in the files, looked for anew each time: the list may have changed.
    func imagesOfFiles() async -> ImagesOfFiles? {
        var written: [Data] = []
        for source in sources {
            guard let data = await original(of: source)?.data, !Task.isCancelled else { continue }
            written.append(data)
        }
        let files = written
        let work = Task.detached(priority: .userInitiated) { ImagesOfFiles(files) }
        let found = await withTaskCancellationHandler { await work.value } onCancel: { work.cancel() }
        return Task.isCancelled ? nil : found
    }
}

/// The list of images to choose those to discard from.
struct DiscardImagesSheet: View {
    @Bindable var session: CompressPDFSession
    @Environment(\.dismiss) private var dismiss
    @State private var found: ImagesOfFiles?

    var body: some View {
        VStack(spacing: 0) {
            Text("Images to Discard").font(.headline).padding(.top, 16)
            Text("A scanned page is an image itself: without it, the page is empty.")
                .font(.caption).foregroundStyle(.secondary).multilineTextAlignment(.center).padding(.horizontal, 16).padding(.vertical, 6)
            Divider()
            if let found {
                if found.images.isEmpty {
                    ContentUnavailableView("No Images", systemImage: "photo")
                } else {
                    List(found.images) { image in
                        DiscardableImageRow(image: image, files: found, isChosen: isChosen(image.id))
                    }
                    .listStyle(.plain)
                }
            } else {
                ProgressView().frame(maxWidth: .infinity, maxHeight: .infinity)
            }
            Divider()
            HStack {
                Spacer()
                Button("Done") { dismiss() }.keyboardShortcut(.defaultAction)
            }
            .padding(12)
        }
        #if os(macOS)
        .frame(width: 440, height: 520)
        #endif
        .task {
            guard let images = await session.imagesOfFiles() else { return }
            // Some may have been in a file that is off the list.
            session.settings.discardedImages.formIntersection(images.images.map(\.id))
            found = images
        }
    }

    private func isChosen(_ id: DiscardableImage.ID) -> Binding<Bool> {
        Binding(get: { session.settings.discardedImages.contains(id) },
                set: { if $0 { session.settings.discardedImages.insert(id) } else { session.settings.discardedImages.remove(id) } })
    }
}

private struct DiscardableImageRow: View {
    let image: DiscardableImage
    let files: ImagesOfFiles
    @Binding var isChosen: Bool
    @State private var thumbnail: CGImage?
    private nonisolated static let side: CGFloat = 56

    var body: some View {
        Button { isChosen.toggle() } label: {
            HStack(spacing: 12) {
                Image(systemName: isChosen ? "checkmark.circle.fill" : "circle")
                    .font(.title3)
                    .foregroundStyle(isChosen ? AnyShapeStyle(.tint) : AnyShapeStyle(.secondary))
                // On gray, both black and white images can be seen.
                ZStack {
                    Color(white: 0.65)
                    if let thumbnail { Image(decorative: thumbnail, scale: 1).resizable().scaledToFit().padding(3) }
                }
                .frame(width: Self.side, height: Self.side)
                .clipShape(.rect(cornerRadius: 4))
                VStack(alignment: .leading, spacing: 2) {
                    Text("Used \(image.useCount) times")
                    Text("\(Int64(image.byteCount).formatted(.byteCount(style: .file))) · \(image.widthPx.formatted()) × \(image.heightPx.formatted()) px")
                        .font(.caption).foregroundStyle(.secondary)
                }
                Spacer(minLength: 0)
            }
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(isChosen ? .isSelected : [])
        .task {
            guard thumbnail == nil else { return }
            let (image, files) = (image, files)
            thumbnail = await Task.detached { files.thumbnail(of: image, sidePx: Self.side * 3) }.value
        }
    }
}
