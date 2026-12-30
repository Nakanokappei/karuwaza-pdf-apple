#if os(iOS)
import SwiftUI

// Several files of the Lounge combined into one PDF: on iOS a sheet of the Lounge has Organize &
// Combine Pages, which on the Mac is a window of its own.

/// The files about to be combined.
struct FilesToCombine: Identifiable {
    let id = UUID()
    let files: [OpenedFile]
}

extension LoungeView {
    /// Opens the PDF that files were combined into, once its sheet is gone: no document opens under one.
    func openOnePDF() {
        guard let url = savedOnePDF else { return }
        savedOnePDF = nil
        endSelecting()
        if #available(iOS 18.0, *) {
            openDocument(url)
        } else {
            documentListFileName = url.deletingPathExtension().lastPathComponent
        }
    }
}
#endif
