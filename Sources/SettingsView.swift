import SwiftUI

/// Settings: what holds for the whole app and every document. On the Mac the app menu's Settings
/// window, on iOS a sheet from the page menu. A choice applies at once, to every open window.
struct SettingsView: View {
    @AppStorage(LengthUnit.key) private var lengthUnit = LengthUnit.usual
    @AppStorage(TextSizeUnit.key) private var textSizeUnit = TextSizeUnit.points

    var body: some View {
        Form {
            Section("Units") {
                Picker("Length", selection: $lengthUnit) {
                    ForEach(LengthUnit.allCases) { Text($0.title).tag($0) }
                }
                Picker("Text Size", selection: $textSizeUnit) {
                    ForEach(TextSizeUnit.allCases) { Text($0.title).tag($0) }
                }
            }
        }
        .formStyle(.grouped)
        #if os(macOS)
        .frame(width: 380)
        // The window is as high as the form, so its scroll bar would have nothing to do.
        .scrollDisabled(true)
        .scrollIndicators(.never)
        .fixedSize(horizontal: false, vertical: true)
        #endif
    }
}

#if os(iOS)
/// Settings as a sheet over the document.
struct SettingsSheet: View {
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        SheetFrame("Settings", confirm: "Done", minimumSize: .zero, hasCancel: false, onConfirm: { dismiss() }) {
            SettingsView()
        }
        .presentationDetents([.medium, .large])
    }
}
#endif
