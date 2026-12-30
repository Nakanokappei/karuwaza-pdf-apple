import PDFKit
import SwiftUI

/// What is known of a file of the Lounge without opening it: where and how large it is, and when it was
/// opened. What the document says about itself is in Document Info, once it is open.
struct LoungeFileInfo: View {
    let file: OpenedFile
    /// Read from the file; nil until then, and for one that is not found.
    @State private var sizeBytes: Int64?
    @State private var pageCount: Int?
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        SheetFrame("File Info", confirm: "Done", minimumSize: CGSize(width: 420, height: 360), hasCancel: false) {
            dismiss()
        } content: {
            Form {
                Section {
                    row("Name", Text(verbatim: file.name))
                    row("Location", Text(verbatim: place))
                    row("File Size", sizeBytes.map { Text($0, format: .byteCount(style: .file)) })
                    row("Pages", pageCount.map { Text($0, format: .number) })
                }
                if file.isInHistory {
                    Section {
                        row("Times Opened", Text(file.openedTimes.count, format: .number))
                        row("Opened First", file.openedTimes.first.map(time))
                        row("Opened Last", time(file.lastOpened))
                    }
                }
            }
            .formStyle(.grouped)
        }
        .task {
            let file = file
            (sizeBytes, pageCount) = await Task.detached { Self.read(file) }.value
        }
    }

    /// The whole way to the folder. On iOS it is the system's own and tells a person nothing, so there it is
    /// the folder's name.
    private var place: String {
        #if os(macOS)
        file.folder.path
        #else
        file.folder.name
        #endif
    }

    private static let timeFormat = Date.FormatStyle.dateTime.year().month().day().hour().minute()

    private func time(_ time: Date) -> Text { Text(time, format: Self.timeFormat) }

    /// A dash stands for what is not known.
    private func row(_ title: LocalizedStringKey, _ value: Text?) -> some View {
        LabeledContent(title) {
            (value ?? Text(verbatim: "—"))
                .textSelection(.enabled)
        }
    }

    /// Not on the main thread, as a file can be large or on a slow disk. The pages of one that needs a
    /// password are not known until it is opened; then the history may have them.
    private nonisolated static func read(_ file: OpenedFile) -> (Int64?, Int?) {
        guard let url = OpenHistory.location(of: file) else { return (nil, file.pageCount) }
        let pageCount = url.withSecurityScopedAccess { PDFDocument(url: url).flatMap { $0.isLocked ? nil : $0.pageCount } }
        return (url.fileSizeBytes, pageCount ?? file.pageCount)
    }
}
