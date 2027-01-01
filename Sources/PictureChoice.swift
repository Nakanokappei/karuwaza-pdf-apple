import PhotosUI
import SwiftUI

/// The buttons that bring in one picture, from a file or from the photo library. What is dropped is taken by
/// the view around them, which is easier to hit (takesDroppedFiles).
struct PictureChoice: View {
    /// Gets what was chosen; no data if it could not be read.
    let use: @MainActor (Data) -> Void
    @State private var isChoosingFile = false
    @State private var isChoosingPhoto = false
    @State private var photo: PhotosPickerItem?

    var body: some View {
        HStack {
            Button("Choose File…", systemImage: "folder") { isChoosingFile = true }
                .fileImporter(isPresented: $isChoosingFile, allowedContentTypes: [.image]) { result in
                    if case let .success(url) = result { use(AddedFile(at: url).data) }
                }
            Button("Choose Photo…", systemImage: "photo") { isChoosingPhoto = true }
                .photosPicker(isPresented: $isChoosingPhoto, selection: $photo, matching: .images)
        }
        .buttonStyle(.bordered)
        .onChange(of: photo) { _, chosen in
            guard let chosen else { return }
            // Emptied, so that the same photo can be chosen again.
            photo = nil
            Task { use((try? await chosen.loadTransferable(type: Data.self)) ?? Data()) }
        }
    }
}
