import SwiftUI

/// The smallest area a finger can reliably hit, as Apple's Human Interface Guidelines ask for
/// every control on a touch screen (44 by 44 points). The accessibility audit flags anything less.
private let minimumTouchTarget: CGFloat = 44

extension View {
    /// Grows a small control to the minimum touch target on iOS, keeping it centred, so the
    /// space around a short word or a lone icon also takes the tap. The Mac is left as it is:
    /// pointers are precise and its controls have their own sizes.
    func touchTarget() -> some View {
        #if os(iOS)
        frame(minWidth: minimumTouchTarget, minHeight: minimumTouchTarget)
            .contentShape(Rectangle())
        #else
        self
        #endif
    }
}

/// Shows a control's icon alone in a minimum touch target, for bars of icon buttons and menus
/// where `.iconOnly` would leave each one as small as its symbol. The Mac keeps the symbol's size.
struct TouchTargetIconLabelStyle: LabelStyle {
    func makeBody(configuration: Configuration) -> some View {
        // The whole label, not its icon alone: the title stays as the name VoiceOver reads,
        // where the icon on its own would be read by its symbol's name ("Go Up", "Copy").
        Label(configuration)
            .labelStyle(.iconOnly)
            .touchTarget()
    }
}
