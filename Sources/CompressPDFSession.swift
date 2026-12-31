import PDFKit
import SwiftUI

/// The state of Compress PDF: the files to compress and how, and what came of it.
@MainActor
@Observable
final class CompressPDFSession: FilesSession {
    /// Changing it leaves what was made before without use.
    var settings = CompressionSettings() {
        didSet { if settings != oldValue { outcomes = [:] } }
    }

    /// What became of a file.
    struct Outcome {
        let sizeBefore: Int
        /// The file made; nil when it is not smaller, unless images were to be taken out: they are gone from it all the same.
        let compressed: (data: Data, document: PDFDocument)?
    }
    private(set) var outcomes: [SourceFile.ID: Outcome] = [:]

    /// The files as PDFKit writes them, with a document of its own for each to be looked at.
    private var originals: [SourceFile.ID: (data: Data, document: PDFDocument)] = [:]
    /// The files whose digital signature becomes invalid.
    private var signedIDs: Set<SourceFile.ID> = []

    /// How much is done, in hundredths.
    private(set) var progress: PageProgress?
    /// The file being compressed.
    private(set) var compressedName = ""
    @ObservationIgnored private(set) var compressing: Task<Void, Never>?
    private(set) var isSaving = false

    // MARK: The files

    /// A protected file is refused: what is made here would no longer be protected.
    override func add(_ source: SourceFile) {
        guard !source.document.isEncrypted else {
            let problem = String(localized: "\(source.name) is protected with a password or permissions, so it cannot be compressed. Remove the protection in Password Protection and save the file first.")
            notice = [notice, problem].compactMap { $0 }.joined(separator: "\n")
            return
        }
        super.add(source)
        if DigitalSignature.isSigned(source.document) { signedIDs.insert(source.id) }
    }

    override func remove(_ id: SourceFile.ID) {
        super.remove(id)
        (outcomes[id], originals[id]) = (nil, nil)
        signedIDs.remove(id)
        if sources.isEmpty { settings.discardedImages = [] }
    }

    var hasSignedFiles: Bool { !signedIDs.isEmpty }

    /// The size of a file before and after, for the list.
    func sizes(of id: SourceFile.ID) -> String? {
        guard let outcome = outcomes[id] else { return nil }
        guard let compressed = outcome.compressed else { return String(localized: "Could not be made smaller") }
        let before = Int64(outcome.sizeBefore).formatted(.byteCount(style: .file))
        let after = Int64(compressed.data.count).formatted(.byteCount(style: .file))
        let change = (Double(compressed.data.count) / Double(outcome.sizeBefore) - 1)
            .formatted(.percent.precision(.fractionLength(0)).sign(strategy: .always(includingZero: false)))
        return "\(before) → \(after) (\(change))"
    }

    /// The chosen file as it was, to be looked at. Made when it is first asked for.
    func original(of source: SourceFile) async -> (data: Data, document: PDFDocument)? {
        if let known = originals[source.id] { return known }
        guard let data = await PageRedraw.bytes(of: source.document), let document = PDFDocument(data: data) else { return nil }
        if sources.contains(where: { $0.id == source.id }) { originals[source.id] = (data, document) }
        return (data, document)
    }

    // MARK: Compressing

    var canCompress: Bool { compressing == nil && !isSaving && sources.contains { outcomes[$0.id] == nil } }

    /// Compresses the files one after another. Cancel keeps those that are done.
    func compress() {
        guard canCompress else { return }
        let waiting = sources.filter { outcomes[$0.id] == nil }, settings = settings
        progress = PageProgress(finishedPages: 0, totalPages: 100)
        compressing = Task {
            defer { (compressing, progress) = (nil, nil) }
            var failed: [String] = []
            for (index, source) in waiting.enumerated() {
                compressedName = source.name
                let original = await original(of: source)
                guard !Task.isCancelled else { return }
                let show: @Sendable (Double) -> Void = { part in
                    let done = Int((Double(index) + part) / Double(waiting.count) * 100)
                    Task { @MainActor in
                        // They may come late, and after the end.
                        if let progress = self.progress, done > progress.finishedPages { self.progress?.finishedPages = done }
                    }
                }
                guard let data = original?.data else { failed.append(source.name); continue }
                let work = Task.detached(priority: .userInitiated) {
                    (data: PageObjectFile.drawnIntoPages(try PDFCompression.compress(data, settings, onProgress: show)),
                     hasLostImages: DiscardableImage.has(settings.discardedImages, data))
                }
                do {
                    let (made, hasLostImages) = try await withTaskCancellationHandler { try await work.value } onCancel: { work.cancel() }
                    // Read again before it is offered: a file that cannot be opened, or has lost a page, helps nobody.
                    guard let document = PDFDocument(data: made), document.pageCount == source.pageCount else { failed.append(source.name); continue }
                    let sizeBefore = source.fileSizeBytes ?? data.count
                    outcomes[source.id] = Outcome(sizeBefore: sizeBefore, compressed: made.count < sizeBefore || hasLostImages ? (made, document) : nil)
                } catch is CancellationError {
                    return
                } catch {
                    failed.append(source.name)
                }
            }
            if !failed.isEmpty {
                notice = String(localized: "These files could not be compressed: \(failed.joined(separator: ", "))")
            }
        }
    }

    func cancelCompressing() { compressing?.cancel() }

    // MARK: Saving

    /// The smaller files, in the order of the list.
    var compressedFiles: [ExportedFile] {
        sources.compactMap { source in
            outcomes[source.id]?.compressed.map {
                // Not the name of the file itself, which it would then be saved over.
                ExportedFile(data: $0.data, name: String(localized: "\(source.name) Compressed"), contentType: .pdf)
            }
        }
    }

    /// The files that can be replaced by the smaller ones: PDFs of which the place is known.
    var replaceableFiles: [(url: URL, data: Data)] {
        sources.compactMap { source in
            guard source.isPDF, let url = source.fileURL, let data = outcomes[source.id]?.compressed?.data else { return nil }
            return (url, data)
        }
    }

    /// Writes PDFs over files, or to new ones.
    /// - Returns: Whether all was done; otherwise the person is told why not.
    func save(_ files: [(url: URL, data: Data)]) async -> Bool {
        isSaving = true
        defer { isSaving = false }
        do {
            for file in files { try await file.url.writePDF(file.data) }
            return true
        } catch {
            notice = error.localizedDescription
            return false
        }
    }
}
