import PDFKit
import SwiftUI
import UniformTypeIdentifiers

/// A document open in a window, taken up in OCR or in Organize & Combine Pages.
@MainActor
struct OpenDocument {
    let model: ViewerModel
    let name: String
    /// Whether that model is still the one its window shows. A document can be closed or read
    /// again from its file while a window of the Mac works on it.
    var isStillOpen: () -> Bool = { true }
}

/// An open document that can be chosen in OCR and in Organize & Combine Pages.
@MainActor
struct OpenDocumentChoice: Identifiable {
    let id: ObjectIdentifier
    let name: String
    /// Hands over the document, which may first have to be shown in its window.
    let choose: (@escaping (OpenDocument) -> Void) -> Void

    #if os(macOS)
    /// The documents in the tabs of all windows, apart from those waiting for their password.
    static func all() -> [OpenDocumentChoice] {
        TabbedWindowController.openControllers.flatMap(\.tabs.fileTabs).filter { !$0.file.pdf.isLocked }.map { tab in
            OpenDocumentChoice(id: ObjectIdentifier(tab.model?.document ?? tab.file.pdf), name: tab.title) { use in
                @MainActor func hand(_ model: ViewerModel) {
                    use(OpenDocument(model: model, name: (tab.title as NSString).deletingPathExtension) {
                        tab.document != nil && tab.model === model
                    })
                }
                if let model = tab.model { return hand(model) }
                // A tab brought back at launch has no model until it is chosen for the first time.
                tab.windowController?.select(tab)
                Task {
                    for _ in 0..<20 where tab.model == nil { try? await Task.sleep(for: .milliseconds(100)) }
                    if let model = tab.model { hand(model) }
                }
            }
        }
    }

    /// The document of this model among them.
    static func of(_ model: ViewerModel) -> OpenDocumentChoice? {
        all().first { $0.id == ObjectIdentifier(model.document) }
    }
    #else
    /// The document of the screen, the only one open there.
    static func of(_ model: ViewerModel) -> OpenDocumentChoice {
        OpenDocumentChoice(id: ObjectIdentifier(model.document), name: model.documentName) { use in
            use(OpenDocument(model: model, name: model.documentName))
        }
    }
    #endif
}

extension View {
    /// Takes PDFs and images dropped on the view, in their order, each with its name.
    func takesDroppedFiles(isTargeted: Binding<Bool>, isEnabled: Bool = true,
                           use: @escaping @MainActor ([(name: String, data: Data)]) -> Void) -> some View {
        onDrop(of: DroppedFiles.types, isTargeted: isTargeted) { providers in
            isEnabled && DroppedFiles.take(providers, use: use)
        }
        .overlay {
            if isTargeted.wrappedValue {
                Rectangle().strokeBorder(Color.accentColor, lineWidth: 3).allowsHitTesting(false)
            }
        }
    }
}

/// PDFs and images dropped on the app, read with their names.
@MainActor
enum DroppedFiles {
    static let types: [UTType] = [.fileURL, .pdf, .image]

    /// Reads what was dropped and hands it to `use`. False when there is nothing to take.
    static func take(_ providers: [NSItemProvider], use: @escaping @MainActor ([(name: String, data: Data)]) -> Void) -> Bool {
        #if os(macOS)
        // From the pasteboard itself, which gives files with the access to them the sandbox needs.
        let dropped = ClipboardPages(pasteboard: NSPasteboard(name: .drag)).contents()
        guard !dropped.isEmpty else { return false }
        use(dropped)
        #else
        // Asked for now, as the items are gone once this returns; the order is kept.
        let loading = providers.enumerated().compactMap { index, provider -> Task<(name: String, data: Data), Never>? in
            guard let type = provider.registeredContentTypes.first(where: { $0.conforms(to: .pdf) || $0.conforms(to: .image) })
            else { return nil }
            let name = provider.suggestedName ?? String(localized: "Photo \(index + 1)")
            let (stream, continuation) = AsyncStream.makeStream(of: Data.self)
            _ = provider.loadDataRepresentation(for: type) { data, _ in
                continuation.yield(data ?? Data())
                continuation.finish()
            }
            return Task {
                // One piece of data comes, or an empty one that is told of as unreadable.
                for await data in stream { return (name, data) }
                return (name, Data())
            }
        }
        guard !loading.isEmpty else { return false }
        Task {
            var files: [(name: String, data: Data)] = []
            for file in loading { files.append(await file.value) }
            use(files)
        }
        #endif
        return true
    }
}
