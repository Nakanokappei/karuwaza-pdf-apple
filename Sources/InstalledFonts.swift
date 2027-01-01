#if os(macOS)
import AppKit
import SwiftUI

// The fonts on this Mac, to choose the typeface of a stamp from besides those every device has: many who make seals
// have one of seal script (篆書). Only the font's name is kept with a stamp, and on a page a stamp is a picture,
// so no font ever leaves the Mac.

/// A family of fonts on this Mac.
struct InstalledFontFamily: Identifiable, Sendable {
    struct Style: Identifiable, Sendable {
        /// The font's PostScript name.
        let id: String
        let name: String
    }

    /// Its name as the system shows it.
    let id: String
    let styles: [Style]
    /// Whether it has kanji, which most stamps need.
    let hasKanji: Bool

    @MainActor private static var known: [InstalledFontFamily]?

    /// Those there were when they were first asked for, in the order of their names. To see which have kanji each has
    /// to be opened, which takes a moment and is not done on the main thread.
    @MainActor static func all() async -> [InstalledFontFamily] {
        if let known { return known }
        let manager = NSFontManager.shared
        let families = manager.availableFontFamilies.compactMap { family -> (name: String, styles: [Style])? in
            let styles = (manager.availableMembers(ofFontFamily: family) ?? []).compactMap { member -> Style? in
                guard member.count > 1, let font = member[0] as? String, let style = member[1] as? String else { return nil }
                return Style(id: font, name: style)
            }
            return styles.isEmpty ? nil : (name: manager.localizedName(forFamily: family, face: nil), styles: styles)
        }
        .sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
        let all = await Task.detached(priority: .userInitiated) {
            families.map { InstalledFontFamily(id: $0.name, styles: $0.styles, hasKanji: !SealGlyph.isMissing("印", in: $0.styles[0].id)) }
        }.value
        known = all
        return all
    }
}

/// The fonts on this Mac as a menu, those with kanji first.
struct InstalledFontMenu: View {
    /// The PostScript name of the chosen font; nil if it is none of them.
    @Binding var font: String?
    @State private var all: [InstalledFontFamily] = []

    var body: some View {
        // Below its title, which a long name would squeeze beside it.
        VStack(alignment: .leading, spacing: 4) {
            Text("Font on This Mac").font(.subheadline).accessibilityHidden(true)
            Menu {
                Section("Fonts with Kanji") { families(all.filter(\.hasKanji)) }
                Menu("Other Fonts") { families(all.filter { !$0.hasKanji }) }
            } label: {
                if let font { Text(verbatim: NSFont(name: font, size: 12)?.displayName ?? font) } else { Text("None") }
            }
            .accessibilityLabel(Text("Font on This Mac"))
        }
        .task { all = await InstalledFontFamily.all() }
    }

    private func families(_ families: [InstalledFontFamily]) -> some View {
        ForEach(families) { family in
            if family.styles.count == 1 {
                style(family.styles[0], name: family.id)
            } else {
                Menu { ForEach(family.styles) { style($0, name: $0.name) } } label: { Text(verbatim: family.id) }
            }
        }
    }

    private func style(_ style: InstalledFontFamily.Style, name: String) -> some View {
        Toggle(isOn: Binding(get: { font == style.id }, set: { _ in font = style.id })) { Text(verbatim: name) }
    }
}
#endif
