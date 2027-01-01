import ImageIO
import PDFKit
import SwiftUI
import UniformTypeIdentifiers

/// The image formats of Export Page as Image.
enum ImageFormat: String, CaseIterable, Identifiable {
    case png = "PNG"
    case jpeg = "JPEG"

    var id: Self { self }
    var contentType: UTType { self == .png ? .png : .jpeg }
}

/// What Export Page as Image is asked to do, set in its options sheet.
struct ImageExportOptions: Identifiable {
    let id = UUID()
    /// The pages the command was given: one page, or the pages picked in the thumbnails.
    let pickedPageIndices: [Int]
    /// True to export every page instead of the picked ones.
    var includesAllPages = false
    var format: ImageFormat = .png
    /// Pixels per inch.
    var resolution = 150

    /// Screen, everyday and print resolutions.
    static let resolutions = [72, 150, 300]
}

/// The options of Export Page as Image: which pages, the format and the resolution.
struct ImageExportSheet: View {
    let model: ViewerModel
    @State private var options: ImageExportOptions

    init(model: ViewerModel, options: ImageExportOptions) {
        self.model = model
        _options = State(initialValue: options)
    }

    var body: some View {
        SheetFrame("Export as Images", confirm: "Export…", minimumSize: CGSize(width: 360, height: 260)) {
            model.exportImages(with: options)
        } content: {
            Form {
                Picker("Pages", selection: $options.includesAllPages) {
                    Text(pickedPagesTitle).tag(false)
                    Text("All Pages (\(model.pageCount))").tag(true)
                }
                Picker("Format", selection: $options.format) {
                    ForEach(ImageFormat.allCases) { format in
                        Text(format.rawValue).tag(format)
                    }
                }
                .pickerStyle(.segmented)
                Picker("Resolution", selection: $options.resolution) {
                    ForEach(ImageExportOptions.resolutions, id: \.self) { resolution in
                        Text("\(resolution) dpi").tag(resolution)
                    }
                }
            }
            .formStyle(.grouped)
        }
    }

    /// One page is named by its number; several picked pages by how many there are.
    private var pickedPagesTitle: LocalizedStringKey {
        let picked = options.pickedPageIndices
        if picked.count == 1, let index = picked.first {
            return "Page \(index + 1)"
        }
        return "Selected Pages (\(picked.count))"
    }
}

/// One page to be written as an image file. The page is drawn only when the file is written,
/// so exporting many pages at a high resolution does not hold every picture in memory.
/// Unchecked Sendable: the page is only read for drawing, while the modal save panel is up.
struct PageImageFile: FileDocument, @unchecked Sendable {
    static let readableContentTypes: [UTType] = [.png, .jpeg]

    let page: PDFPage
    let format: ImageFormat
    /// Pixels per inch.
    let resolution: Int
    /// Suggested file name, without the extension.
    let name: String

    init(page: PDFPage, format: ImageFormat, resolution: Int, name: String) {
        self.page = page
        self.format = format
        self.resolution = resolution
        self.name = name
    }

    init(configuration: ReadConfiguration) throws {
        // Only written, never opened; reading is required by FileDocument.
        throw CocoaError(.fileReadUnsupportedScheme)
    }

    func fileWrapper(configuration: WriteConfiguration) throws -> FileWrapper {
        let wrapper = FileWrapper(regularFileWithContents: try encodedData())
        // Saving several images at once has no name field, so each file is named here.
        wrapper.preferredFilename = "\(name).\(format.contentType.preferredFilenameExtension ?? "png")"
        return wrapper
    }

    /// The page drawn, with its comments and form entries, as it is shown, and encoded in the
    /// chosen format.
    func encodedData() throws -> Data {
        guard let image = page.picture(resolution: CGFloat(resolution), showingAnnotations: true),
              let data = image.encoded(as: format.contentType, quality: 0.9)
        else { throw CocoaError(.fileWriteUnknown) }
        return data
    }
}

extension ViewerModel {
    /// True when the document can be printed: unlocked, with pages, and not forbidden by its owner.
    var canPrint: Bool {
        !isLocked && document.allowsPrinting && pageCount > 0
    }

    /// Opens the system print dialog, where the printer, page range, copies and paper are chosen.
    /// Pages are scaled to fit the paper and turned to match its orientation.
    func printDocument() {
        guard canPrint else { return }
        #if os(macOS)
        guard let pdfView else { return }
        let printInfo = NSPrintInfo.shared.copy() as? NSPrintInfo ?? NSPrintInfo()
        pdfView.print(with: printInfo, autoRotate: true, pageScaling: .pageScaleToFit)
        #else
        guard let data = document.writtenInOwnColors() else {
            editFailure = String(localized: "The document could not be prepared for printing.")
            return
        }
        let controller = UIPrintInteractionController.shared
        let printInfo = UIPrintInfo.printInfo()
        printInfo.outputType = .general
        controller.printInfo = printInfo
        controller.printingItem = data
        controller.present(animated: true)
        #endif
    }

    /// Opens the options sheet of Export Page as Image for these pages.
    func requestImageExport(of indices: [Int]) {
        imageExportOptions = ImageExportOptions(pickedPageIndices: indices.sorted())
    }

    /// Prepares the pages the options ask for; the save panel opens once the options sheet has
    /// closed (one page is saved under a name, several into a chosen folder).
    func exportImages(with options: ImageExportOptions) {
        let indices = options.includesAllPages ? Array(0..<pageCount) : options.pickedPageIndices
        pendingPageImages = indices.compactMap { index in
            document.page(at: index).map {
                PageImageFile(page: $0, format: options.format, resolution: options.resolution,
                              name: imageName(forPageAt: index))
            }
        }
        imageExportOptions = nil
    }

    /// A page image's file name: the document's name and the page, such as "Contract Page 2",
    /// so images exported from different documents into one folder neither clash nor lose
    /// where they came from.
    func imageName(forPageAt index: Int) -> String {
        "\(documentName) \(String(localized: "Page \(index + 1)"))"
    }

    /// Hands the prepared images to the save panel, after the options sheet has gone.
    func showPendingImageExport() {
        exportedPageImages = pendingPageImages
        pendingPageImages = []
    }
}

// MARK: - Export Text

/// The text Export Text writes, and the pages it had to leave out.
struct DocumentText {
    /// Every page's text in page order, pages parted by a line holding only a form feed.
    let text: String
    /// One-based numbers of the pages with no text in the file (scans, photos, blank pages).
    let pageNumbersWithoutText: [Int]

    /// The text of every page of the document, in page order, taken only from what is written
    /// in the file. Shared by the window's Export Text and the Shortcuts action.
    @MainActor
    init(of document: PDFDocument) {
        var pageTexts: [String] = []
        var pageNumbersWithoutText: [Int] = []
        for index in 0..<document.pageCount {
            // A page with no text operators gives nothing: on iOS PDFKit would otherwise hand
            // back its own reading of a scan, which is not in the file (see needsRecognition).
            guard let page = document.page(at: index), !TextRecognition.needsRecognition(page) else {
                pageNumbersWithoutText.append(index + 1)
                pageTexts.append("")
                continue
            }
            // Trailing line breaks are dropped so the separator alone parts the pages.
            pageTexts.append((page.string ?? "").replacingOccurrences(of: "\\s+$", with: "", options: .regularExpression))
        }
        text = pageTexts.joined(separator: Self.pageSeparator)
        self.pageNumbersWithoutText = pageNumbersWithoutText
        hasText = pageNumbersWithoutText.count < document.pageCount
    }

    /// False when no page has text in the file, so there is no file worth saving.
    let hasText: Bool

    /// Said when no page has text: Recognize Text comes first.
    static let noTextMessage = String(localized: "No page has text to export. Recognize Text can read scanned pages first.")

    /// Pages are parted by a form feed on a line of its own: the plain-text sign for a new page,
    /// which a page's own text never holds (unlike a blank line) and which other text tools
    /// also write between pages. A page left out stays as an empty part, so the Nth part is
    /// always page N.
    static let pageSeparator = "\n\u{000C}\n"
}

extension ViewerModel {
    /// The text of every page, in page order, taken only from what is written in the file.
    var documentText: DocumentText { DocumentText(of: document) }

    /// True when there is text to look for: unlocked and with pages.
    var canExportText: Bool {
        !isLocked && pageCount > 0
    }

    /// Prepares the document's text as a UTF-8 .txt named after the document and opens the
    /// save panel. Pages without text are left out and told about once the file is saved.
    func exportText() {
        guard canExportText else { return }
        let documentText = documentText
        let leftOut = documentText.pageNumbersWithoutText
        // With no text on any page there is no file worth saving; Recognize Text comes first.
        guard documentText.hasText else {
            textExportNotice = DocumentText.noTextMessage
            return
        }
        // The notice waits for the save, as an alert and the save panel cannot share the screen.
        if leftOut.isEmpty {
            pendingTextExportNotice = nil
        } else {
            let pageList = leftOut.map(String.init).joined(separator: ", ")
            pendingTextExportNotice = String(localized: "These pages have no text and were left out: \(pageList). Recognize Text can read them, then export again.")
        }
        // Plain text rather than UTF-8 plain text: the latter has no filename extension, so the
        // macOS save panel wrote the file without ".txt". The bytes are UTF-8 either way.
        exportedFile = ExportedFile(data: Data(documentText.text.utf8), name: documentName,
                                    contentType: .plainText)
    }

    /// Called when the save panel of Extract Page or Export Text closes: a saved text file
    /// brings up the notice of the pages it left out, if any.
    func finishFileExport(saved: Bool) {
        if saved { textExportNotice = pendingTextExportNotice }
        pendingTextExportNotice = nil
    }

    /// The document's file name without its extension, for files made from it.
    var documentName: String {
        // A new document has no file yet, and on iOS PDFKit only knows the bytes.
        guard let url = fileURL ?? document.documentURL else { return String(localized: "Untitled") }
        return url.deletingPathExtension().lastPathComponent
    }
}

/// The Export Text command, shared by the File menu and the iOS page menu.
struct ExportTextButton: View {
    let model: ViewerModel

    var body: some View {
        Button("Export Text…", systemImage: "doc.plaintext") { model.exportText() }
            .disabled(!model.canExportText)
    }
}

/// Adds Export Text, Split File and Compress PDF to the import and export part of the File menu of the
/// focused window: they write files made from the document.
struct ExportCommands: Commands {
    @MenuViewerModel private var model

    var body: some Commands {
        CommandGroup(after: .importExport) {
            // Without a focused document there is nothing to export.
            if let model {
                ExportTextButton(model: model)
                SplitFileButton(model: model)
            } else {
                Button("Export Text…") {}.disabled(true)
                Button("Split File…") {}.disabled(true)
            }
            // On the Mac it also takes files, with no document open.
            CompressPDFButton(model: model)
        }
    }
}
