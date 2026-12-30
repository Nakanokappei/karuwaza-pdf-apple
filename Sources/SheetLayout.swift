import SwiftUI

extension View {
    /// Gives a sheet the smallest size its content needs on the Mac, where a sheet is as large as
    /// what is in it. iOS and iPadOS size a sheet themselves, to the screen and to the room the
    /// keyboard leaves. A minimum larger than that room was not scrolled but centred, so on an
    /// iPhone the title and its buttons went off the top, and the sides off the screen.
    func minimumSheetSize(width: CGFloat, height: CGFloat) -> some View {
        #if os(macOS)
        frame(minWidth: width, minHeight: height)
        #else
        self
        #endif
    }
}

/// The buttons at the top of a sheet. iOS shows them as icons, as its own sheets do: on an iPhone
/// their words left the title half its room, and at the largest text size none. VoiceOver still
/// reads the words. The Mac, with its buttons along the bottom, keeps them.
struct SheetButtonLabelStyle: LabelStyle {
    func makeBody(configuration: Configuration) -> some View {
        #if os(iOS)
        Label(configuration).labelStyle(.iconOnly)
        #else
        Label(configuration).labelStyle(.titleOnly)
        #endif
    }
}

/// The frame every sheet of a document window shares: its title, Cancel on the leading side and
/// the sheet's own button on the trailing side, and the smallest size the sheet needs on the Mac.
/// Each sheet supplies only what is inside. Cancel closes the sheet; the sheet's button runs
/// `onConfirm`, which closes the sheet itself when it is done (some keep it open, as Page Numbers
/// & Watermark does while it adds). A sheet that only shows something has no Cancel.
struct SheetFrame<Content: View>: View {
    private let title: LocalizedStringKey
    private let confirmTitle: LocalizedStringKey
    private let minimumSize: CGSize
    private let isConfirmDisabled: Bool
    private let isCancelDisabled: Bool
    private let hasCancel: Bool
    private let onConfirm: () -> Void
    private let content: Content
    @Environment(\.dismiss) private var dismiss

    init(_ title: LocalizedStringKey, confirm confirmTitle: LocalizedStringKey, minimumSize: CGSize,
         isConfirmDisabled: Bool = false, isCancelDisabled: Bool = false, hasCancel: Bool = true,
         onConfirm: @escaping () -> Void, @ViewBuilder content: () -> Content) {
        self.title = title
        self.confirmTitle = confirmTitle
        self.minimumSize = minimumSize
        self.isConfirmDisabled = isConfirmDisabled
        self.isCancelDisabled = isCancelDisabled
        self.hasCancel = hasCancel
        self.onConfirm = onConfirm
        self.content = content()
    }

    var body: some View {
        NavigationStack {
            content
                .navigationTitle(title)
                #if os(iOS)
                .navigationBarTitleDisplayMode(.inline)
                // The document window's back button leaks into the sheet and does nothing there.
                .navigationBarBackButtonHidden()
                #endif
                .toolbar {
                    if hasCancel {
                        ToolbarItem(placement: .cancellationAction) {
                            Button("Cancel", systemImage: "xmark") { dismiss() }
                                .labelStyle(SheetButtonLabelStyle())
                                .disabled(isCancelDisabled)
                        }
                    }
                    ToolbarItem(placement: .confirmationAction) {
                        Button(confirmTitle, systemImage: "checkmark", action: onConfirm)
                            .labelStyle(SheetButtonLabelStyle())
                            .disabled(isConfirmDisabled)
                    }
                }
        }
        .minimumSheetSize(width: minimumSize.width, height: minimumSize.height)
    }
}

extension Binding where Value == Bool {
    /// Whether an alert or a sheet is up, for one that is shown while `item` holds something:
    /// true while it does, and closing it clears the item. Used where SwiftUI asks for a Bool
    /// though the state is an optional, such as an alert whose title names the item.
    /// The item is Sendable because SwiftUI may call a binding's closures from any thread.
    init<Item: Sendable>(presenting item: Binding<Item?>) {
        self.init(get: { item.wrappedValue != nil }, set: { if !$0 { item.wrappedValue = nil } })
    }
}

#if os(iOS)
extension View {
    /// Has the name in a rename alert's text field selected when the alert opens, so that typing
    /// replaces it. macOS's alert field selects it by itself.
    func selectsWholeName(whileRenaming isRenaming: Bool) -> some View {
        modifier(WholeNameSelection(isRenaming: isRenaming))
    }
}

/// SwiftUI's TextSelection is not enough here: the alert's field puts its caret after the name when it
/// starts editing, without reporting it, and opened from a menu it starts only after the menu has gone, so
/// a selection given before is lost. UIKit's own select-all after the field starts editing works for every
/// way in, and needs no iOS 18 API.
private struct WholeNameSelection: ViewModifier {
    let isRenaming: Bool
    /// True from opening the alert until its field starts editing: only then is the name selected.
    @State private var isWaiting = false

    func body(content: Content) -> some View {
        content
            .onChange(of: isRenaming) { isWaiting = isRenaming }
            .onReceive(NotificationCenter.default.publisher(for: UITextField.textDidBeginEditingNotification)) { notification in
                guard isWaiting, let field = notification.object as? UITextField else { return }
                isWaiting = false
                // On the next turn, after the field has placed its caret.
                DispatchQueue.main.async { field.selectAll(nil) }
            }
    }
}
#endif
