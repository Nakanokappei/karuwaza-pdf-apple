import SwiftUI

/// Offers to go on from the page last read, for a while after a document was opened at its first page.
///
/// Only the Lounge opens a document at the page last read. From the Finder or the document list it
/// starts at its beginning, as in any other app, and the person may want either: nothing moves
/// unless they press the button. It also goes away once they turn or scroll away from the beginning.
struct ContinueReadingOffer: ViewModifier {
    let model: ViewerModel
    /// The page last read, counted from zero, while it is offered.
    @Binding var pageIndex: Int?
    /// What the button has to stay clear of at the bottom of the pages.
    let bottomInsetPt: CGFloat

    func body(content: Content) -> some View {
        content
            .overlay(alignment: .bottom) {
                if let pageIndex, !model.isInFocus {
                    Button {
                        withAnimation { self.pageIndex = nil }
                        model.goToPage(index: pageIndex)
                    } label: {
                        Label("Continue from Page \(pageIndex + 1)", systemImage: "book")
                            .foregroundStyle(.white)
                            .padding(.horizontal, 16)
                            .padding(.vertical, 10)
                            // Filled, and not a material: over a page the words on that could hardly be read.
                            .background(Color.accentColor, in: Capsule())
                            .contentShape(Capsule())
                    }
                    .buttonStyle(.plain)
                    .padding(.horizontal)
                    .padding(.bottom, bottomInsetPt + 12)
                    .transition(.move(edge: .bottom).combined(with: .opacity))
                    .task { await waitUntilPassedOver(pageIndex) }
                }
            }
            .onChange(of: model.currentPageIndex) { withAnimation { pageIndex = nil } }
    }

    /// Says that the button is there, and takes it away when it was not wanted.
    private func waitUntilPassedOver(_ pageIndex: Int) async {
        // It comes up away from where VoiceOver is.
        AccessibilityNotification.Announcement(String(localized: "Continue from Page \(pageIndex + 1)")).post()
        #if os(macOS)
        let staysUp = NSWorkspace.shared.isVoiceOverEnabled || NSWorkspace.shared.isSwitchControlEnabled
        #else
        let staysUp = UIAccessibility.isVoiceOverRunning || UIAccessibility.isSwitchControlRunning
        #endif
        // Finding the button takes longer without seeing or touching it.
        guard !staysUp else { return }
        var secondsInSight = 0
        while secondsInSight < 8 {
            do { try await Task.sleep(for: .seconds(1)) } catch { return }
            // Several files opened at once are tabs of which one shows: the others still have to be seen.
            if isInSight { secondsInSight += 1 }
        }
        withAnimation { self.pageIndex = nil }
    }

    private var isInSight: Bool {
        // What is said of the document as it opens stands over the pages until it is read.
        guard model.protectionNotice == nil, model.digitalSignatureNotice == nil, model.saveLossNotice == nil else { return false }
        #if os(macOS)
        return model.pdfView?.isHiddenOrHasHiddenAncestor == false
        #else
        return true
        #endif
    }
}
