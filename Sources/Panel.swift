#if os(macOS)
import SwiftUI

/// The panels of the Mac. Each can be anywhere (Panels.swift): in a column at either side of the pages, above or
/// below others there, as a tab beside any other, or floating.
///
/// The raw values are kept with where the panels are, so they must not change. Those of the sidebar's panels and of
/// the categories are the same as there, which is how a panel finds what it shows.
enum Panel: String, CaseIterable, Identifiable, Codable {
    case thumbnails = "Thumbnails"
    case bookmarks = "Bookmarks"
    case comments = "Comments"
    case markers = "Markers"
    case stickyNotes = "Sticky Notes"
    case proofreading = "Proofreading"
    case shapes = "Shapes"
    case fillIn = "Fill In"
    case signatureAndSeal = "Signature & Seal"
    case color = "Color"
    /// What is on the page, by kind (ElementsPanel.swift).
    case elements = "Elements"
    /// What is on the page, by what lies over what (LayersPanel.swift).
    case layers = "Layers"

    var id: Self { self }

    /// The list of the document it shows, which iOS has in its sidebar.
    var sidebarPanel: SidebarPanel? { SidebarPanel(rawValue: rawValue) }
    /// The category whose tools it shows.
    var category: AnnotationCategory? { AnnotationCategory(rawValue: rawValue) }

    var title: LocalizedStringKey { sidebarPanel?.title ?? category?.title ?? LocalizedStringKey(rawValue) }

    /// The same name as `title`, for a window's title and for VoiceOver.
    var localizedName: String { category?.localizedName ?? String(localized: String.LocalizationValue(rawValue)) }

    var systemImage: String {
        switch self {
        case .thumbnails: "square.grid.2x2"
        case .bookmarks: "bookmark"
        case .comments: "text.bubble"
        case .elements: "list.bullet.rectangle"
        case .layers: "square.3.layers.3d"
        default: category?.systemImage ?? ""
        }
    }

    /// How high it floats at first: a list has room for its rows, and tools need no more than they fill.
    var floatingHeight: CGFloat {
        switch self {
        case .thumbnails, .bookmarks, .comments, .elements, .layers: 420
        case .stickyNotes, .shapes, .fillIn, .signatureAndSeal: 300
        case .markers, .proofreading: 140
        case .color: 110
        }
    }
}
#endif
