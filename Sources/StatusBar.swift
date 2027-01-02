import PDFKit
import SwiftUI

/// The status bar along the bottom of a document, as Word has one. On the Mac and on an iPad's wide window; an iPhone has no room for it and
/// keeps its page menu.
///
/// On the left, from the abstract to the concrete to the detail: what the document is (its
/// protection and permissions, its form or digital signature), the size of the page shown, and
/// then where the pages are: Previous Page, the page number field and Next Page. On the right,
/// how they are shown and what may be done to them: Focus, the mode (Viewing, Reviewing, Editing),
/// Page Display, then Zoom Out, the zoom slider, Zoom In and the zoom in percent, which takes a
/// typed zoom.
struct StatusBar<PageNumber: View>: View {
    let model: ViewerModel
    /// The page number field, whose typing the document's view holds.
    let pageNumberField: PageNumber

    /// The controls need pages: a locked document or one with none has nothing for them to act on.
    private var hasPages: Bool { !model.isLocked && model.pageCount > 0 }

    var body: some View {
        HStack(spacing: 4) {
            if !model.isLocked {
                DocumentProperties(model: model)
            }
            Group {
                Button("Previous Page", systemImage: "chevron.up") { model.goToPreviousPage() }
                    .disabled(!model.canGoToPreviousPage)
                    .help(Text("Previous Page"))
                pageNumberField
                Button("Next Page", systemImage: "chevron.down") { model.goToNextPage() }
                    .disabled(!model.canGoToNextPage)
                    .help(Text("Next Page"))
            }
            .disabled(!hasPages)
            Spacer(minLength: 8)
            FocusButton(model: model)
            DocumentModeMenu(model: model)
                .disabled(model.isLocked)
            Group {
                PageDisplayMenu(model: model)
                ZoomControls(model: model)
            }
            .disabled(!hasPages)
        }
        #if os(macOS)
        .labelStyle(.iconOnly)
        .buttonStyle(.borderless)
        .menuStyle(.borderlessButton)
        .controlSize(.small)
        .padding(.horizontal, 10)
        .frame(height: 28)
        .background(Color(nsColor: .windowBackgroundColor))
        #else
        .labelStyle(TouchTargetIconLabelStyle())
        // As the floating bar of page controls: one line, so the text stops growing at some size.
        .dynamicTypeSize(...DynamicTypeSize.xxxLarge)
        .padding(.horizontal, 8)
        .background(.bar)
        #endif
    }
}

/// The mode (Viewing, Reviewing, Editing) as a menu showing the mode's icon and name, as Word's.
private struct DocumentModeMenu: View {
    let model: ViewerModel

    var body: some View {
        Menu {
            DocumentModeOptions(model: model)
        } label: {
            #if os(macOS)
            ToolbarMenuLabel(title: String.LocalizationValue(model.documentMode.rawValue),
                             systemImage: model.documentMode.systemImage)
                .labelStyle(.titleAndIcon)
            #else
            Label(model.documentMode.title, systemImage: model.documentMode.systemImage)
                .labelStyle(.titleAndIcon)
                .touchTarget()
            #endif
        }
        #if os(macOS)
        .menuIndicator(.visible)
        .fixedSize()
        #endif
        .help(Text("Mode"))
        .accessibilityLabel(Text("Mode"))
        .accessibilityValue(Text(model.documentMode.title))
    }
}

/// Page Display (one page or two, continuous scrolling, the cover alone) as a menu whose icon
/// shows the layout chosen.
private struct PageDisplayMenu: View {
    let model: ViewerModel

    var body: some View {
        #if os(macOS)
        Menu {
            PageDisplayOptions(model: model)
        } label: {
            ToolbarMenuLabel(title: "Page Display", systemImage: model.pageLayout.systemImage)
        }
        .menuIndicator(.hidden)
        .fixedSize()
        .help(Text("Page Display"))
        // The icon's own name ("book") would replace the menu's name for VoiceOver.
        .accessibilityLabel(Text("Page Display"))
        .accessibilityValue(Text(model.pageLayout.title))
        #else
        Menu("Page Display", systemImage: model.pageLayout.systemImage) {
            PageDisplayOptions(model: model)
        }
        .accessibilityValue(Text(model.pageLayout.title))
        #endif
    }
}

/// Zoom Out, the zoom slider, Zoom In and the zoom in percent. The percent is a button: it opens
/// a field to type a zoom into, with Actual Size and Zoom to Fit beside it.
private struct ZoomControls: View {
    let model: ViewerModel
    @State private var isTypingZoom = false

    var body: some View {
        Button("Zoom Out", systemImage: "minus") { model.zoomOut() }
            .help(Text("Zoom Out"))
        Slider(value: sliderPosition, in: 0...1) {
            Text("Zoom")
        }
        // The label is for VoiceOver; macOS would draw it beside the slider.
        .labelsHidden()
        #if os(macOS)
        .frame(width: 100)
        #else
        .frame(width: 140)
        #endif
        .accessibilityValue(Text(verbatim: "\(model.zoomPercent)%"))
        Button("Zoom In", systemImage: "plus") { model.zoomIn() }
            .help(Text("Zoom In"))
        Button {
            isTypingZoom = true
        } label: {
            // Wide enough for "500%", so the controls on its left do not move as the zoom changes.
            Text(verbatim: "\(model.zoomPercent)%")
                .monospacedDigit()
                .frame(minWidth: 40, alignment: .trailing)
        }
        // A word, not an icon: the label style of the bar must not hide it.
        .labelStyle(.titleOnly)
        .touchTarget()
        .help(Text("Zoom"))
        .accessibilityLabel(Text("Zoom"))
        .accessibilityValue(Text(verbatim: "\(model.zoomPercent)%"))
        .popover(isPresented: $isTypingZoom) {
            ZoomEntry(model: model) { isTypingZoom = false }
        }
    }

    /// The slider stands where the page view's zoom is, and moving it zooms the pages. Close to
    /// the middle it rests on 100%, as the printed size is the one most wanted.
    private var sliderPosition: Binding<Double> {
        Binding {
            ZoomSliderScale.position(of: Double(model.zoomPercent))
        } set: { position in
            let percent = ZoomSliderScale.percent(at: position)
            model.setZoom(percent: abs(percent - 100) < 4 ? 100 : percent.rounded())
        }
    }
}

/// The field a zoom is typed into, in percent, with Actual Size and Zoom to Fit.
private struct ZoomEntry: View {
    let model: ViewerModel
    let close: () -> Void
    @State private var typedPercent = ""
    @FocusState private var isFieldFocused: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 4) {
                TextField("Zoom", text: $typedPercent)
                    .focused($isFieldFocused)
                    .multilineTextAlignment(.trailing)
                    .textFieldStyle(.roundedBorder)
                    .monospacedDigit()
                    .frame(width: 70)
                    #if os(iOS)
                    .keyboardType(.numberPad)
                    #endif
                    .onSubmit(applyTypedZoom)
                Text(verbatim: "%")
                Button("Set", action: applyTypedZoom)
                    .keyboardShortcut(.defaultAction)
            }
            Text("From \(Int(ViewerModel.zoomPercentRange.lowerBound))% to \(Int(ViewerModel.zoomPercentRange.upperBound))%")
                .font(.caption)
                .foregroundStyle(.secondary)
            Divider()
            Button("Actual Size", systemImage: "1.magnifyingglass") {
                model.zoomToActualSize()
                close()
            }
            Button("Zoom to Fit", systemImage: "arrow.left.and.right") {
                model.zoomToFit()
                close()
            }
        }
        .labelStyle(.titleAndIcon)
        .buttonStyle(.borderless)
        .padding()
        .onAppear {
            typedPercent = String(model.zoomPercent)
            isFieldFocused = true
        }
        #if os(iOS)
        // A popover on an iPad, not a sheet over the whole window.
        .presentationCompactAdaptation(.popover)
        #endif
    }

    /// Zooms to the number typed; anything that is no number leaves the zoom as it is.
    private func applyTypedZoom() {
        let digits = typedPercent.trimmingCharacters(in: CharacterSet(charactersIn: "% ").union(.whitespaces))
        guard let percent = Double(digits) else {
            typedPercent = String(model.zoomPercent)
            return
        }
        model.setZoom(percent: percent)
        close()
    }
}

/// What the document is, in the status bar: whether it is protected and what its permissions
/// allow (pressed: Password Protection), whether it has a form to fill or a digital signature
/// (pressed: the first field, or what the signature means here), and the size of the page shown.
/// A line at its end sets it apart from the page controls.
private struct DocumentProperties: View {
    let model: ViewerModel
    @AppStorage(LengthUnit.key) private var lengthUnit = LengthUnit.usual

    var body: some View {
        permissionsButton
        if model.hasFormFields {
            Button("Form", systemImage: "list.bullet.rectangle") { model.goToFirstFormField() }
                .help(Text("Go to the first form field"))
        }
        if model.isDigitallySigned {
            Button("Digital Signature", systemImage: "checkmark.seal") { model.showDigitalSignatureNoticeIfNeeded() }
                .help(Text("Digital Signature"))
        }
        if let page = model.document.page(at: model.currentPageIndex) {
            // As wide on every page, so the page controls on its right do not move while the person
            // goes through pages of different sizes. A longer size is written smaller to fit.
            Text(verbatim: PageSize.longUsualDescription(in: lengthUnit))
                .hidden()
                .overlay(alignment: .leading) {
                    Text(verbatim: PageSize.description(of: page, in: lengthUnit))
                        .minimumScaleFactor(0.6)
                        .foregroundStyle(.secondary)
                        .accessibilityLabel(Text("Page Size: \(PageSize.description(of: page, in: lengthUnit))"))
                }
                .monospacedDigit()
                .lineLimit(1)
        }
        Divider().frame(height: 16)
    }

    /// A closed lock while the document is protected by a password, an open one otherwise; its
    /// help and VoiceOver say what the permissions allow. Restrictions show in their own word.
    private var permissionsButton: some View {
        let permissions = model.permissionsNow
        let isProtected = model.document.isEncrypted
        return Button {
            model.isShowingPasswordProtection = true
        } label: {
            Label {
                Text(permissions.restrictsAnything ? "Restricted" : isProtected ? "Protected" : "Not Protected")
            } icon: {
                Image(systemName: isProtected ? "lock.fill" : "lock.open")
            }
        }
        // The word only where something is restricted, which matters more than the lock.
        .labelStyle(PermissionsLabelStyle(showsTitle: permissions.restrictsAnything))
        .help(Text(permissionsDescription(permissions, isProtected: isProtected)))
        .accessibilityLabel(Text("Password Protection"))
        .accessibilityValue(Text(permissionsDescription(permissions, isProtected: isProtected)))
    }

    /// "Protected. Printing allowed, copying not allowed, editing not allowed." and the like.
    private func permissionsDescription(_ permissions: PasswordSettings, isProtected: Bool) -> LocalizedStringKey {
        let protection = isProtected ? String(localized: "Protected by a password.") : String(localized: "Not protected by a password.")
        let printing = permissions.allowsPrinting ? String(localized: "Printing allowed") : String(localized: "Printing not allowed")
        let copying = permissions.allowsCopying ? String(localized: "copying allowed") : String(localized: "copying not allowed")
        let editing = permissions.allowsEditing ? String(localized: "editing allowed") : String(localized: "editing not allowed")
        return "\(protection) \(printing), \(copying), \(editing)."
    }
}

/// The permissions button's label: the lock, and its word only when asked for.
private struct PermissionsLabelStyle: LabelStyle {
    let showsTitle: Bool

    func makeBody(configuration: Configuration) -> some View {
        Group {
            if showsTitle {
                Label(configuration).labelStyle(.titleAndIcon)
            } else {
                Label(configuration).labelStyle(.iconOnly)
            }
        }
        .touchTarget()
    }
}

/// The paper sizes the status bar names, as a page's width and height in points when it stands
/// upright. A page of any other size is shown by its measurements.
enum PageSize: String, CaseIterable {
    case a3 = "A3"
    case a4 = "A4"
    case a5 = "A5"
    case b4 = "B4 (JIS)"
    case b5 = "B5 (JIS)"
    case letter = "Letter"
    case legal = "Legal"
    case tabloid = "Tabloid"

    /// Width and height upright, in points (1/72 inch), rounded as PDF makers write them.
    var size: CGSize {
        switch self {
        case .a3: CGSize(width: 842, height: 1191)
        case .a4: CGSize(width: 595, height: 842)
        case .a5: CGSize(width: 420, height: 595)
        case .b4: CGSize(width: 729, height: 1032)
        case .b5: CGSize(width: 516, height: 729)
        case .letter: CGSize(width: 612, height: 792)
        case .legal: CGSize(width: 612, height: 1008)
        case .tabloid: CGSize(width: 792, height: 1224)
        }
    }

    /// The name shown, in the person's language.
    var name: String { String(localized: String.LocalizationValue(rawValue)) }

    /// The paper size of a page this big, upright or on its side, if it is one of these. Makers
    /// round millimetres to points differently, so a couple of points either way still count.
    static func matching(_ pageSize: CGSize) -> PageSize? {
        let short = min(pageSize.width, pageSize.height)
        let long = max(pageSize.width, pageSize.height)
        return allCases.first { abs($0.size.width - short) <= 2 && abs($0.size.height - long) <= 2 }
    }

    /// The size of a page as it is shown (its crop box, turned with the page): a paper size's
    /// name, or its measurements in the unit given.
    static func description(of page: PDFPage, in unit: LengthUnit) -> String {
        let box = page.bounds(for: .cropBox).size
        let isSideways = page.rotation % 180 != 0
        let shown = isSideways ? CGSize(width: box.height, height: box.width) : box
        return description(ofSize: shown, in: unit)
    }

    /// As long a description as pages usually have, which the status bar keeps room for: two sides
    /// of 999 mm, with all the digits a side below a meter has in any of the units.
    static func longUsualDescription(in unit: LengthUnit) -> String {
        let side = 999 * LengthUnit.millimeters.points
        return description(ofSize: CGSize(width: side, height: side), in: unit)
    }

    /// The description of a size in points: see `description(of:in:)`.
    static func description(ofSize shown: CGSize, in unit: LengthUnit, locale: Locale = .current) -> String {
        if let paper = matching(shown) { return paper.name }
        return unit.description(ofPoints: shown.width, shown.height, precision: .rough, locale: locale)
    }
}
