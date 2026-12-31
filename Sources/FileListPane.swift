import SwiftUI

/// The list of files at the left of Organize & Combine Pages, OCR and Compress PDF: files are added with its
/// menu or dropped on it, put in order, chosen and taken off.
struct FileListPane: View {
    struct Row: Identifiable, Equatable {
        let id: UUID
        let name: String
        let pageCount: Int
        /// Shown in the place of the number of pages.
        var detail: String?
    }

    let rows: [Row]
    @Binding var chosen: UUID?
    /// The open documents offered in the menu: those the list does not have.
    let openFiles: () -> [OpenDocumentChoice]
    let addOpenFile: (OpenDocument) -> Void
    /// Shows the panel to choose files in.
    let chooseFiles: () -> Void
    let addDropped: @MainActor @Sendable ([AddedFile]) -> Void
    let move: (IndexSet, Int) -> Void
    let remove: (UUID) -> Void
    @State private var isDropTarget = false

    var body: some View {
        VStack(spacing: 0) {
            List(selection: $chosen) {
                ForEach(rows) { row($0) }
                    .onMove(perform: move)
            }
            #if os(iOS)
            // Shows the handles to drag by.
            .environment(\.editMode, .constant(.active))
            #endif
            .overlay {
                if rows.isEmpty {
                    Text("Drop files here, or choose them with Add.")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.center)
                        .padding()
                        .allowsHitTesting(false)
                }
            }
            Divider()
            addMenu
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(10)
        }
        .takesDroppedFiles(isTargeted: $isDropTarget, use: addDropped)
    }

    private func row(_ file: Row) -> some View {
        HStack(spacing: 8) {
            Image(systemName: "doc")
                .foregroundStyle(.secondary)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                Text(verbatim: file.name)
                    .lineLimit(2)
                    .truncationMode(.middle)
                (file.detail.map { Text(verbatim: $0) } ?? Text("\(file.pageCount) Pages"))
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            Spacer(minLength: 0)
            Button("Remove from List", systemImage: "minus.circle") { remove(file.id) }
                .labelStyle(.iconOnly)
                .buttonStyle(.borderless)
                .help(Text("Remove from List"))
        }
        .help(Text(verbatim: file.name))
        // Also without dragging: for the keyboard and VoiceOver.
        .contextMenu { moveButtons(file) }
        .accessibilityActions { moveButtons(file) }
    }

    @ViewBuilder
    private func moveButtons(_ file: Row) -> some View {
        let index = rows.firstIndex(of: file) ?? 0
        Button("Move Up") { move([index], index - 1) }.disabled(index == 0)
        Button("Move Down") { move([index], index + 2) }.disabled(index + 1 >= rows.count)
    }

    private var addMenu: some View {
        Menu("Add", systemImage: "plus") {
            Button("Choose File…", action: chooseFiles)
            let choices = openFiles()
            if !choices.isEmpty {
                Section("Open Files") {
                    ForEach(choices) { choice in
                        Button(choice.name) { choice.choose(addOpenFile) }
                    }
                }
            }
        }
        .fixedSize()
    }
}
