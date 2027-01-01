import SwiftUI

// Add Stamp (スタンプを押す), whose stamps are called seals in the code (docs/glossary.md): the seals
// kept from before to choose one from, and the form a seal is made in while its picture shows how it will look. The seal itself is in Seal.swift.

/// Keeps the seals between launches, each as a file of its own with what it is made from.
///
/// They live in the app's Application Support folder, as the signature does (SignatureStore) and
/// for the same reasons. Not as pictures, so that a seal can be edited; and not in one file, so
/// that one that cannot be read, such as a newer version's, neither hides nor loses the others.
struct SealStore {
    /// The folder the files are in.
    let folder: URL

    /// The store the app uses; tests make their own in a temporary folder.
    static var standard: SealStore {
        SealStore(folder: URL.applicationSupportDirectory.appending(path: "Seals", directoryHint: .isDirectory))
    }

    private func fileURL(of seal: Seal) -> URL { folder.appending(path: "\(seal.id.uuidString).json") }

    /// The kept seals, the first made first.
    func load() -> [Seal] {
        let files = (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)) ?? []
        return files.filter { $0.pathExtension == "json" }
            .compactMap { file in (try? Data(contentsOf: file)).flatMap { try? JSONDecoder().decode(Seal.self, from: $0) } }
            .sorted { $0.madeAt < $1.madeAt }
    }

    /// Writes a seal, replacing the same one as it was before.
    func save(_ seal: Seal) throws {
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try JSONEncoder().encode(seal).write(to: fileURL(of: seal), options: .atomic)
    }

    /// Forgets a kept seal; where it was already placed on pages, it stays.
    func delete(_ seal: Seal) {
        try? FileManager.default.removeItem(at: fileURL(of: seal))
    }
}

// MARK: - Names in the sheet

private extension Seal.Shape {
    var title: LocalizedStringKey {
        switch self {
        case .square: "Square Seal"
        case .round: "Round Seal"
        case .roundDateStamp: "Date Stamp (Round)"
        case .rectangularDateStamp: "Date Stamp (Rectangular)"
        case .waxSeal: "Wax Seal"
        case .custom: "Custom"
        }
    }
}

private extension Seal.WaxDesign {
    var title: LocalizedStringResource {
        switch self {
        case .initials: "Initials"
        case .star: "Star"
        case .heart: "Heart"
        case .flower: "Flower"
        case .leaf: "Leaf"
        case .crown: "Crown"
        case .shield: "Shield"
        case .fleurDeLis: "Fleur-de-lis"
        case .key: "Key"
        case .anchor: "Anchor"
        case .crossedSwords: "Crossed Swords"
        case .sun: "Sun"
        case .moonAndStar: "Moon and Star"
        case .laurelWreath: "Laurel Wreath"
        case .rose: "Rose"
        case .tree: "Tree"
        case .fourLeafClover: "Four-Leaf Clover"
        case .bee: "Bee"
        case .feather: "Feather"
        case .horseshoe: "Horseshoe"
        case .snowflake: "Snowflake"
        case .compassRose: "Compass Rose"
        case .cherryBlossom: "Cherry Blossom"
        case .dove: "Dove"
        case .pawPrint: "Paw Print"
        }
    }
}

private extension Seal.WaxTypeface {
    var title: LocalizedStringKey {
        switch self {
        case .roman: "Roman"
        case .script: "Script"
        case .copperplate: "Copperplate"
        case .blackletter: "Blackletter"
        }
    }
}

private extension Seal.WaxColor {
    var title: LocalizedStringKey {
        switch self {
        case .red: "Red"
        case .burgundy: "Burgundy"
        case .green: "Green"
        case .navy: "Navy"
        case .gold: "Gold"
        }
    }
}

extension Seal {
    /// What a kept seal is called when it is read out: its words, or for wax and a picture what it is.
    var spokenName: String {
        if shape == .custom { return String(localized: "Custom") }
        guard shape == .waxSeal else { return name }
        return [String(localized: "Wax Seal"), waxDesign == .initials ? name : String(localized: waxDesign.title)].joined(separator: " ")
    }
}

private extension Seal.MiddleCircle {
    var title: LocalizedStringKey {
        switch self {
        case .small: "Small"
        case .medium: "Medium"
        case .large: "Large"
        }
    }
}

private extension Seal.Typeface {
    var title: LocalizedStringKey {
        switch self {
        case .mincho: "Mincho"
        case .gothic: "Gothic"
        case .roundGothic: "Round Gothic"
        case .clerical: "Clerical"
        }
    }
}

private extension Seal.Ink {
    var title: LocalizedStringKey {
        switch self {
        case .vermilion: "Vermilion"
        case .indigo: "Indigo"
        case .black: "Black"
        }
    }
}

private extension Seal.Material {
    var title: LocalizedStringKey {
        switch self {
        case .stone: "Stone"
        case .buffaloHorn: "Buffalo Horn"
        case .boxwood: "Boxwood"
        case .rubber: "Rubber"
        }
    }
}

// MARK: - The sheet

/// The picture of a seal on white paper, drawn anew when the seal or the date on it changes.
struct SealPicture: View {
    let seal: Seal
    let date: Date
    /// Picks what is left to chance; nil shows it as it was when it was made.
    var seed: UInt32?
    /// Around it, in points.
    var margin: CGFloat = 8
    @State private var image: CGImage?

    var body: some View {
        ZStack {
            Color.white
            if let image {
                Image(decorative: image, scale: 1)
                    .resizable()
                    .scaledToFit()
                    .padding(margin)
            }
        }
        .task(id: Shown(seal: seal, date: seal.shape.isDateStamp ? seal.dateStyle.text(for: date) : "", seed: seed)) {
            // While someone types, only the last of the changes is worth drawing.
            if image != nil { try? await Task.sleep(for: .milliseconds(100)) }
            guard !Task.isCancelled else { return }
            let seal = seal, date = date, seed = seed
            let drawn = await Task.detached(priority: .userInitiated) { seal.picture(on: date, seed: seed) }.value
            if !Task.isCancelled { image = drawn }
        }
    }

    /// All the picture depends on.
    private struct Shown: Equatable {
        let seal: Seal
        let date: String
        let seed: UInt32?
    }
}

/// The designs of a wax seal to choose one from, as pictures, with the name of the chosen one above.
private struct WaxDesignPicker: View {
    @Binding var selection: Seal.WaxDesign

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack {
                Text("Design")
                Spacer()
                Text(selection.title).foregroundStyle(.secondary)
            }
            .accessibilityHidden(true)
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 44), spacing: 4)], spacing: 4) {
                ForEach(Seal.WaxDesign.allCases) { design in
                    Button { selection = design } label: { cell(for: design) }
                        .buttonStyle(.plain)
                        .help(Text(design.title))
                        .accessibilityLabel(Text(design.title))
                        .accessibilityAddTraits(design == selection ? .isSelected : [])
                }
            }
            .accessibilityElement(children: .contain)
            .accessibilityLabel(Text("Design"))
        }
    }

    private func cell(for design: Seal.WaxDesign) -> some View {
        let isChosen = design == selection
        return Group {
            if design == .initials {
                Text(verbatim: "A").font(.custom(Seal.WaxTypeface.roman.fontName, fixedSize: 24))
            } else {
                Rectangle().mask { silhouette(of: design) }
            }
        }
        .foregroundStyle(isChosen ? Color.accentColor : .primary)
        .frame(width: 44, height: 44)
        .background(isChosen ? Color.accentColor.opacity(0.15) : .clear, in: RoundedRectangle(cornerRadius: 6))
        .overlay(RoundedRectangle(cornerRadius: 6).stroke(isChosen ? AnyShapeStyle(Color.accentColor) : AnyShapeStyle(.secondary.opacity(0.3))))
        .contentShape(Rectangle())
    }

    /// The design as it is drawn for the wax, white and with what is cut in it black, made into a mask.
    private func silhouette(of design: Seal.WaxDesign) -> some View {
        Canvas { canvas, size in
            canvas.withCGContext { context in
                // Only the middle of the seal has the design, 0.46 of it wide at most.
                let side = size.width / 0.5
                context.translateBy(x: size.width / 2 - side / 2, y: size.height / 2 + side / 2)
                context.scaleBy(x: side, y: -side)
                context.setFillColor(gray: 1, alpha: 1)
                context.setStrokeColor(gray: 1, alpha: 1)
                design.draw(in: context)
            }
        }
        .luminanceToAlpha()
    }
}

/// Add Stamp: the kept seals to place one from, or the form to make one.
struct SealSheet: View {
    let model: ViewerModel
    @AppStorage(LengthUnit.key) private var lengthUnit = LengthUnit.usual
    let store: SealStore
    @State private var seals: [Seal]
    @State private var selectedID: Seal.ID?
    /// The seal being made or edited; nil while the kept ones are shown.
    @State private var draft: Seal?
    /// The date chosen for a date stamp, for this time the sheet is open only; nil is today's. It is
    /// never kept with the stamp, which would then be pressed with an old date later.
    @State private var chosenDate: Date?
    /// Now, renewed when a day ends while the sheet is open.
    @State private var today = Date.now
    /// Picks what is left to chance the next time a kept seal is pressed. Another one each time the sheet
    /// opens, so no two are alike; the pictures show it, so what is seen is what is placed.
    @State private var nextPressing = UInt32.random(in: 1 ... .max)
    @State private var saveFailure: String?
    @AppStorage(StampPressingMode.key) private var mode = StampPressingMode.once
    /// Whether something is dragged over the form, where a picture for a custom stamp can be dropped.
    @State private var isDropTarget = false
    /// Why a picture did not become the face of a custom stamp.
    @State private var pictureFailure: DarkParts.Failure?
    @Environment(\.dismiss) private var dismiss
    #if os(iOS)
    @Environment(\.verticalSizeClass) private var verticalSizeClass
    #endif

    /// Opens with the kept seals, or with the form if there are none or a seal to edit is given.
    init(model: ViewerModel, store: SealStore = .standard, editing seal: Seal? = nil) {
        self.model = model
        self.store = store
        let kept = store.load()
        _seals = State(initialValue: kept)
        _selectedID = State(initialValue: kept.last?.id)
        _draft = State(initialValue: seal ?? (kept.isEmpty ? Seal() : nil))
    }

    private var selected: Seal? { seals.first { $0.id == selectedID } }

    /// The date a date stamp shows.
    private var date: Date { chosenDate ?? today }

    var body: some View {
        SheetFrame("Stamp", confirm: draft == nil ? "Press Stamp" : "Keep Stamp", minimumSize: CGSize(width: 600, height: 460),
                   isConfirmDisabled: draft?.isBlank ?? (selected == nil), onConfirm: draft == nil ? pickUp : keep) {
            if let draft {
                // Not Binding($draft), which crashes when the form reads it once more on its way
                // out, after the seal was kept.
                form(for: Binding(get: { self.draft ?? draft }, set: { if self.draft != nil { self.draft = $0 } }))
            } else {
                keptSeals
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: .NSCalendarDayChanged).receive(on: RunLoop.main)) { _ in today = .now }
        .alertOfUnusablePicture($pictureFailure)
        .alert("The stamp could not be kept.", isPresented: Binding(presenting: $saveFailure)) {} message: { Text(verbatim: saveFailure ?? "") }
    }

    // MARK: The kept seals

    private var keptSeals: some View {
        VStack(alignment: .leading, spacing: 12) {
            ScrollView {
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 128, maximum: 180), spacing: 12)], spacing: 12) {
                    ForEach(seals) { seal in
                        Button { selectedID = seal.id } label: { cell(for: seal) }
                            .buttonStyle(.plain)
                            .accessibilityLabel(Text(verbatim: seal.spokenName))
                            .accessibilityAddTraits(seal.id == selectedID ? .isSelected : [])
                    }
                }
                .padding(2)
            }
            .scrollBounceBehavior(.basedOnSize)
            if selected?.shape.isDateStamp == true { dateRow }
            HStack {
                Button("New Stamp", systemImage: "plus") { draft = Seal() }
                Spacer()
                Button("Press Again", systemImage: "arrow.clockwise") { nextPressing = .random(in: 1 ... .max) }
                    .disabled(selected == nil)
                Button("Edit Stamp", systemImage: "pencil") { draft = selected }
                    .disabled(selected == nil)
                Button("Delete Stamp", systemImage: "trash", role: .destructive, action: deleteSelected)
                    .disabled(selected == nil)
            }
            #if os(iOS)
            // Three buttons with their words do not fit an iPhone's width.
            .labelStyle(.iconOnly)
            .buttonStyle(.bordered)
            #endif
            VStack(alignment: .leading, spacing: 4) {
                StampPressingModePicker(model: model)
                // On an iPhone the tool strip has both buttons this speaks of.
                Text(mode == .once ? "After this window closes, press the page where the stamp goes."
                     : "After this window closes, press the pages as often as you like. The print gets fainter each time, until you choose Ink the Stamp.")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            notice
        }
        .padding()
    }

    /// The date the stamp is pressed with: today's unless another is chosen.
    private var dateRow: some View {
        HStack {
            DatePicker("Date on the Stamp", selection: Binding(get: { date }, set: { chosenDate = $0 }), displayedComponents: .date)
                .fixedSize()
            if !Calendar.current.isDate(date, inSameDayAs: today) {
                Button("Today") { chosenDate = nil }
            }
            Spacer(minLength: 0)
        }
    }

    private func cell(for seal: Seal) -> some View {
        VStack(spacing: 4) {
            SealPicture(seal: seal, date: date, seed: nextPressing)
                .aspectRatio(1, contentMode: .fit)
                .clipShape(RoundedRectangle(cornerRadius: 8))
                .overlay {
                    RoundedRectangle(cornerRadius: 8)
                        .stroke(seal.id == selectedID ? AnyShapeStyle(Color.accentColor) : AnyShapeStyle(.secondary.opacity(0.5)),
                                lineWidth: seal.id == selectedID ? 3 : 1)
                }
            Text(verbatim: lengthUnit.description(ofMillimeters: seal.size))
                .font(.caption)
                .foregroundStyle(.secondary)
        }
        .contentShape(Rectangle())
    }

    /// Said for good rather than asked once: what a picture of a seal is not, and whose to make.
    private var notice: some View {
        Label("This places a picture of a stamp on the page. It is neither a digital signature nor an official certification: it does not prove who pressed it or when, or that the file has not been changed. Make only stamps you may use.",
              systemImage: "info.circle")
            .font(.footnote)
            .foregroundStyle(.secondary)
            .fixedSize(horizontal: false, vertical: true)
    }

    // MARK: Making a seal

    /// Whether there is more width than height: on the Mac, and on an iPhone on its side.
    private var isWide: Bool {
        #if os(macOS)
        true
        #else
        verticalSizeClass == .compact
        #endif
    }

    /// The picture beside the form where there is the width, above it on an upright iPhone or iPad.
    private func form(for seal: Binding<Seal>) -> some View {
        let layout = isWide ? AnyLayout(HStackLayout(alignment: .top, spacing: 16)) : AnyLayout(VStackLayout(spacing: 12))
        return layout {
            VStack(spacing: 8) {
                SealPicture(seal: seal.wrappedValue, date: date)
                    .aspectRatio(1, contentMode: .fit)
                    .overlay {
                        if seal.wrappedValue.shape == .custom, seal.wrappedValue.facePicture == nil {
                            ZStack {
                                // Covers the stamp shown before, which stays until the next is drawn. The
                                // paper is white whatever the appearance is, and so the text is gray.
                                Color.white
                                Text("Choose a picture, or drop it here.")
                                    .font(.callout)
                                    .foregroundStyle(.gray)
                                    .multilineTextAlignment(.center)
                                    .padding()
                            }
                        }
                    }
                    .clipShape(RoundedRectangle(cornerRadius: 8))
                    .overlay(RoundedRectangle(cornerRadius: 8).stroke(.secondary.opacity(0.5)))
                    .frame(maxWidth: 240, maxHeight: isWide ? 240 : 200)
                    .accessibilityElement()
                    .accessibilityLabel(Text("Preview"))
                    .accessibilityValue(Text(verbatim: seal.wrappedValue.spokenName))
                Button("Press Again", systemImage: "arrow.clockwise") {
                    seal.wrappedValue.pressing = .random(in: 1 ... .max)
                }
                .help(seal.wrappedValue.shape == .waxSeal ? Text("Changes how the wax ran.") : Text("Changes where the ink is thin."))
            }
            ScrollView {
                VStack(alignment: .leading, spacing: 12) {
                    settings(of: seal)
                    notice
                    if !seals.isEmpty {
                        Button("Use Kept Stamp") { draft = nil }
                    }
                }
                .padding(2)
            }
            .scrollBounceBehavior(.basedOnSize)
        }
        .padding()
        .takesDroppedFiles(isTargeted: Binding(get: { isDropTarget && seal.wrappedValue.shape == .custom }, set: { isDropTarget = $0 }),
                           isEnabled: seal.wrappedValue.shape == .custom) { files in
            if let file = files.first { useAsFace(file.data) }
        }
    }

    @ViewBuilder
    private func settings(of seal: Binding<Seal>) -> some View {
        let shape = seal.wrappedValue.shape
        choice("Shape", selection: seal.shape) {
            ForEach(Seal.Shape.allCases) { Text($0.title).tag($0) }
        }
        .onChange(of: shape) { old, new in
            // Each shape has its usual size; one chosen by hand stays, where the new shape can have it.
            if seal.wrappedValue.size == old.usualSize || !new.sizes.contains(seal.wrappedValue.size) {
                seal.wrappedValue.size = new.usualSize
            }
            if new.isDateStamp, seal.wrappedValue.wording.isEmpty { seal.wrappedValue.wording = String(localized: "RECEIVED") }
        }
        switch shape {
        case .square:
            columnsField(of: seal)
            fittingToggles(of: seal)
        case .round:
            Toggle("Outer Ring", isOn: seal.hasOuterRing)
            if seal.wrappedValue.hasOuterRing {
                field("Text Around", text: seal.ringText, prompt: "Company name")
                segments("Circle in the Middle", selection: seal.middleCircle) {
                    ForEach(Seal.MiddleCircle.allCases) { Text($0.title).tag($0) }
                }
            }
            columnsField(of: seal)
            fittingToggles(of: seal)
        case .roundDateStamp, .rectangularDateStamp:
            dateStampSettings(of: seal)
        case .waxSeal:
            waxSettings(of: seal)
        case .custom:
            VStack(alignment: .leading, spacing: 4) {
                PictureChoice(use: useAsFace)
                Text("The dark parts of the picture are pressed in the ink color. The light ground and the margins are left out. Its text cannot be changed here. The stamp keeps neither the colors of the picture nor where it was taken.")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        let missing = seal.wrappedValue.charactersWithoutOutline
        if !missing.isEmpty {
            Label("Characters a stamp cannot have: \(String(missing))", systemImage: "exclamationmark.triangle.fill")
                .font(.footnote)
                .foregroundStyle(.red)
        }
        if shape != .waxSeal {
            if shape != .custom {
                // The usual one of the shape until another is chosen.
                segments("Typeface", selection: Binding(get: { seal.wrappedValue.usedFontName == seal.wrappedValue.fontOnThisMac ? nil : seal.wrappedValue.usedTypeface },
                                                        set: { typeface in
                    // Written at once: a second change would start from the seal as it was before the first.
                    var changed = seal.wrappedValue
                    changed.typeface = typeface
                    changed.fontOnThisMac = nil
                    seal.wrappedValue = changed
                })) {
                    ForEach(Seal.Typeface.choices(for: shape)) { Text($0.title).tag(Optional($0)) }
                }
                #if os(macOS)
                InstalledFontMenu(font: seal.fontOnThisMac)
                #endif
                if let font = seal.wrappedValue.fontOnThisMac, seal.wrappedValue.isFontMissing {
                    Label("The font of this stamp is not here, so it has the typeface above: \(font)", systemImage: "exclamationmark.triangle.fill")
                        .font(.footnote)
                        .foregroundStyle(.orange)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            let replaced = seal.wrappedValue.charactersInMinchoInstead
            if !replaced.isEmpty {
                Label("Not in this typeface, so in Mincho: \(String(replaced))", systemImage: "exclamationmark.triangle.fill")
                    .font(.footnote)
                    .foregroundStyle(.orange)
                    .fixedSize(horizontal: false, vertical: true)
            }
            choice("Ink Color", selection: seal.ink) {
                ForEach(Seal.Ink.allCases) { Text($0.title).tag($0) }
            }
            // Date stamps are always rubber, so there is nothing to choose.
            if !shape.isDateStamp {
                segments("Material", selection: seal.material) {
                    ForEach(Seal.Material.allCases) { Text($0.title).tag($0) }
                }
            }
            InkPressSettings(seal: seal)
        }
        // In steps of a millimeter, or a twentieth of an inch.
        UnitStepper(title: "Size: \(lengthUnit.description(ofMillimeters: seal.wrappedValue.size))", value: seal.size,
                    step: lengthUnit == .inches ? 25.4 / 20 : 1, range: shape.sizes)
    }

    @ViewBuilder
    private func dateStampSettings(of seal: Binding<Seal>) -> some View {
        field("Organization", text: seal.organization, prompt: "Company or department name")
        VStack(alignment: .leading, spacing: 4) {
            HStack(alignment: .lastTextBaseline) {
                field("Wording", text: seal.wording, prompt: "RECEIVED")
                Menu("Choose") {
                    ForEach(Seal.usualWordings, id: \.self) { wording in
                        Button { seal.wrappedValue.wording = wording } label: { Text(verbatim: wording) }
                    }
                }
                .fixedSize()
                .accessibilityLabel(Text("Choose Wording"))
            }
            Text("A “/” starts a new line.").font(.footnote).foregroundStyle(.secondary)
        }
        VStack(alignment: .leading, spacing: 4) {
            choice("Date Style", selection: seal.dateStyle) {
                ForEach(Seal.DateStyle.allCases) { Text(verbatim: $0.text(for: date)).tag($0) }
            }
            Text("The date is not kept with the stamp. Each time you open this sheet it is today’s, and you can change it before placing.")
                .font(.footnote)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    @ViewBuilder
    private func waxSettings(of seal: Binding<Seal>) -> some View {
        WaxDesignPicker(selection: seal.waxDesign)
        if seal.wrappedValue.waxDesign == .initials {
            field("Initials", text: seal.initials, prompt: "One to three letters")
            if seal.wrappedValue.hasLatinInitials {
                choice("Typeface", selection: seal.waxTypeface) {
                    ForEach(Seal.WaxTypeface.allCases) { Text($0.title).tag($0) }
                }
            }
        }
        choice("Wax Color", selection: seal.waxColor) {
            ForEach(Seal.WaxColor.allCases) { Text($0.title).tag($0) }
        }
    }

    /// One of several values, its name at the left and the menu at the right.
    private func choice<Value: Hashable>(_ title: LocalizedStringKey, selection: Binding<Value>,
                                         @ViewBuilder options: () -> some View) -> some View {
        HStack {
            Text(title).accessibilityHidden(true)
            Spacer()
            Picker(title, selection: selection, content: options)
                .pickerStyle(.menu)
                .labelsHidden()
                .fixedSize()
        }
    }

    /// One of a few values, all of them in sight, under its name.
    private func segments<Value: Hashable>(_ title: LocalizedStringKey, selection: Binding<Value>,
                                           @ViewBuilder options: () -> some View) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(title).font(.subheadline).accessibilityHidden(true)
            Picker(title, selection: selection, content: options)
                .pickerStyle(.segmented)
                .labelsHidden()
        }
    }

    private func field(_ title: LocalizedStringKey, text: Binding<String>, prompt: LocalizedStringKey) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(title).font(.subheadline)
            TextField(title, text: text, prompt: Text(prompt))
                .labelsHidden()
                .textFieldStyle(.roundedBorder)
        }
    }

    private func columnsField(of seal: Binding<Seal>) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(textTitle(for: seal.wrappedValue)).font(.subheadline)
            // An editor rather than a field: on the Mac, Return in a field would keep the seal.
            TextEditor(text: seal.text)
                .font(.body)
                .frame(height: 76)
                .padding(4)
                .overlay(RoundedRectangle(cornerRadius: 6).stroke(.secondary.opacity(0.4)))
                .accessibilityLabel(Text(textTitle(for: seal.wrappedValue)))
            Text("Each line is a column, the first at the right. Text on one line is divided evenly.")
                .font(.footnote)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    @ViewBuilder
    private func fittingToggles(of seal: Binding<Seal>) -> some View {
        Toggle("Fit Text to the Seal", isOn: seal.fitsTextToSeal)
        if seal.wrappedValue.fitsTextToSeal {
            Toggle("Join Ends of Strokes", isOn: seal.joinsStrokes)
        }
    }

    private func textTitle(for seal: Seal) -> LocalizedStringKey {
        seal.shape == .round && seal.hasOuterRing ? "Text in the Middle" : "Seal Text"
    }

    // MARK: Actions

    /// Makes the dark parts of a picture the face of the stamp being made; one that cannot be used changes nothing.
    private func useAsFace(_ picture: Data) {
        guard let id = draft?.id else { return }
        Task {
            let made = await Task.detached(priority: .userInitiated) { Result { try FacePicture(ofDarkPartsIn: picture) } }.value
            // The form may be about another stamp by now, or closed.
            guard draft?.id == id else { return }
            switch made {
            case .success(let face): draft?.facePicture = face
            case .failure(let error): pictureFailure = error as? DarkParts.Failure ?? .isUnreadable
            }
        }
    }

    /// Keeps the seal being made and goes back to the kept ones, with it chosen.
    private func keep() {
        guard let seal = draft, !seal.isBlank else { return }
        do { try store.save(seal) } catch {
            // The form stays, so that nothing typed is lost.
            saveFailure = error.localizedDescription
            return
        }
        rereadSeals(after: seal)
        selectedID = seal.id
        // It is pressed next as it was seen while it was made.
        nextPressing = seal.pressing
        draft = nil
    }

    private func deleteSelected() {
        guard let selected else { return }
        store.delete(selected)
        rereadSeals(after: selected)
        selectedID = seals.last?.id
        if seals.isEmpty { draft = Seal() }
    }

    /// Shows the kept stamps as they are now, here and in the panels. The one that was changed or deleted is not
    /// pressed as it was before.
    private func rereadSeals(after changed: Seal) {
        seals = store.load()
        KeptStamps.shared.read()
        if model.stampInHand?.seal.id == changed.id { model.endAnnotationTool() }
    }

    private func pickUp() {
        guard let selected else { return }
        // With no date chosen it is the day of the very moment it is pressed, whatever the sheet still shows.
        model.pickUp(StampInHand(selected, mode: mode, date: chosenDate, seed: nextPressing))
        dismiss()
    }
}

/// The Add Stamp command, shared by the Annotate menus.
struct SealButton: View {
    let model: ViewerModel
    var afterPress: () -> Void = {}

    var body: some View {
        Button("Add Stamp…", systemImage: "seal") {
            model.isShowingSeals = true
            afterPress()
        }
            .disabled(model.fillInPlacement == nil)
    }
}
