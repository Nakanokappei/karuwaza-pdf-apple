import PDFKit
import SwiftUI

// Pressing a kept stamp on the pages. A stamp is picked up in the sheet or in the panel, and then goes
// wherever a page is pressed: once, or again and again with less ink each time, until it is inked anew.
// Undo takes back what is on the page; it does not put the ink back on the stamp.

/// How many times a stamp picked up is pressed.
enum StampPressingMode: String, CaseIterable, Identifiable {
    /// Once, freshly inked; then the stamp is put down.
    case once
    /// Until the person puts it down, fainter each time.
    case continuous

    static let key = "stampPressingMode"
    var id: Self { self }
    var title: LocalizedStringKey { self == .once ? "Once" : "Continuously" }
}

/// The stamp picked up in a window, ready for its next pressing.
struct StampInHand {
    /// With the ink it has left (`nthPressing`).
    private(set) var seal: Seal
    fileprivate(set) var mode: StampPressingMode
    /// The date chosen for a date stamp; nil is that of the moment it is pressed.
    let chosenDate: Date?
    /// Picks what is left to chance the next time.
    fileprivate(set) var seed: UInt32
    /// The next pressing, drawn ahead of time so that it is there at once, and the day it shows.
    fileprivate var prepared: (picture: FillInPicture, date: Date)?

    init(_ seal: Seal, mode: StampPressingMode, date: Date? = nil, seed: UInt32 = .random(in: 1 ... .max)) {
        (self.seal, self.mode, chosenDate, self.seed) = (seal, mode, date, seed)
        self.seal.nthPressing = 1
    }

    /// Whether it gets fainter and can be inked. Rubber holds its own ink, and wax is not ink.
    var runsOutOfInk: Bool { mode == .continuous && seal.shape != .waxSeal && seal.usedMaterial.runsOutOfInk }

    /// The next pressing, drawn now if it was not yet, or if the day has changed since.
    fileprivate func picture(on date: Date) -> FillInPicture? {
        if let prepared, Calendar.current.isDate(prepared.date, inSameDayAs: date) { return prepared.picture }
        return .seal(seal, on: date, seed: seed)
    }

    /// Makes it ready for the pressing after this one. With the last there is it stays as faint as that.
    fileprivate mutating func losesInk() {
        if runsOutOfInk { seal.nthPressing = min(seal.nthPressing + 1, Seal.nthPressings.upperBound) }
        (seed, prepared) = (.random(in: 1 ... .max), nil)
    }

    fileprivate mutating func getsInk() { (seal.nthPressing, prepared) = (1, nil) }
}

extension ViewerModel {
    /// Picks up a stamp, to be pressed where the person says.
    func pickUp(_ stamp: StampInHand) {
        guard fillInPlacement != nil else { return }
        annotationTool = .seal
        stampInHand = stamp
        prepareStamp()
    }

    /// Puts ink on the stamp in hand, which then prints as the first time.
    func inkStamp() {
        stampInHand?.getsInk()
        prepareStamp()
    }

    /// Changes how often the stamp in hand is pressed. One that is pressed once is always freshly inked.
    func setStampPressingMode(_ mode: StampPressingMode) {
        guard stampInHand != nil, stampInHand?.mode != mode else { return }
        stampInHand?.mode = mode
        inkStamp()
    }

    /// Draws the next pressing off the main thread, and shows it under the finger or pointer from then on.
    private func prepareStamp() {
        guard let stamp = stampInHand else { return }
        let date = stamp.chosenDate ?? .now, seal = stamp.seal, seed = stamp.seed
        // Until it is there, a drag shows only the outline, not the print before with its other ink.
        pictureToPlace = nil
        Task {
            let drawn = await Task.detached(priority: .userInitiated) { seal.picture(on: date, seed: seed) }.value
            // By now it may have been pressed, inked or put down.
            guard let drawn, stampInHand?.seed == seed, stampInHand?.seal == seal else { return }
            let picture = FillInPicture.seal(drawn, of: seal)
            stampInHand?.prepared = (picture, date)
            pictureToPlace = picture
        }
    }

    /// Presses the stamp in hand in the middle of an area of the page (`fillInArea`), as one undo step.
    func pressStamp(on page: PDFPage, in area: CGRect) {
        guard let stamp = stampInHand, let placement = fillInPlacement else { return }
        guard let picture = stamp.picture(on: stamp.chosenDate ?? .now) else {
            editFailure = String(localized: "The stamp could not be placed on the page.")
            return
        }
        let isLast = stamp.mode == .once
        switch placement {
        case .annotation:
            placePicture(picture, on: page, centeredAt: CGPoint(x: area.midX, y: area.midY), keepsTool: !isLast)
        case .page:
            drawPicture(picture, on: page, in: area)
            if isLast { annotationTool = .selectText }
        }
        guard !isLast else { return }
        stampInHand?.losesInk()
        prepareStamp()
    }

    /// Presses it in the middle of what is in sight of the current page, for those who cannot point at a place.
    func pressStampInTheMiddle() {
        guard let page = document.page(at: currentPageIndex), let stamp = stampInHand else { return }
        pressStamp(on: page, in: area(ofShownSize: stamp.seal.sizeInPoints, on: page, around: middleInSight(of: page)))
    }
}

/// The kept stamps, for the panels of all windows; the sheet reads them again after it changed them.
@MainActor
@Observable
final class KeptStamps {
    static let shared = KeptStamps()
    private(set) var seals: [Seal]
    private let store: SealStore

    init(store: SealStore = .standard) {
        self.store = store
        seals = store.load()
    }

    func read() { seals = store.load() }
}

/// Inks the stamp in hand, while it is one that runs out of ink.
struct InkStampButton: View {
    let model: ViewerModel
    var afterPress: () -> Void = {}

    var body: some View {
        if let stamp = model.stampInHand, stamp.runsOutOfInk {
            Button("Ink the Stamp", systemImage: "drop.fill") {
                model.inkStamp()
                afterPress()
            }
            .disabled(stamp.seal.nthPressing == 1)
        }
    }
}

/// Once or Continuously, which the sheet and the panel share.
struct StampPressingModePicker: View {
    let model: ViewerModel
    var afterChange: () -> Void = {}
    @AppStorage(StampPressingMode.key) private var mode = StampPressingMode.once

    var body: some View {
        Picker("How to Press", selection: Binding(get: { mode }, set: {
            mode = $0
            model.setStampPressingMode($0)
            afterChange()
        })) {
            ForEach(StampPressingMode.allCases) { Text($0.title).tag($0) }
        }
        .pickerStyle(.segmented)
        .labelsHidden()
    }
}

#if os(macOS)
/// The kept stamps in the panel Signature & Stamp: a click picks one up, and another click puts it down.
struct KeptStampList: View {
    let model: ViewerModel
    let afterPress: () -> Void
    @AppStorage(StampPressingMode.key) private var mode = StampPressingMode.once
    /// Renewed when a day ends, for what the date stamps show.
    @State private var today = Date.now
    private let kept = KeptStamps.shared

    var body: some View {
        if !kept.seals.isEmpty {
            VStack(alignment: .leading, spacing: 6) {
                StampPressingModePicker(model: model, afterChange: afterPress)
                LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 4), count: 3), spacing: 4) {
                    ForEach(kept.seals) { seal in
                        let isInHand = model.stampInHand?.seal.id == seal.id
                        Button {
                            if isInHand { model.endAnnotationTool() } else { model.pickUp(StampInHand(seal, mode: mode)) }
                            afterPress()
                        } label: {
                            SealPicture(seal: seal, date: today, margin: 3)
                                .aspectRatio(1, contentMode: .fit)
                                .clipShape(RoundedRectangle(cornerRadius: 5))
                                .overlay {
                                    RoundedRectangle(cornerRadius: 5)
                                        .stroke(isInHand ? AnyShapeStyle(Color.accentColor) : AnyShapeStyle(.secondary.opacity(0.4)),
                                                lineWidth: isInHand ? 3 : 1)
                                }
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .help(Text(verbatim: seal.spokenName))
                        .accessibilityLabel(Text(verbatim: seal.spokenName))
                        .accessibilityAddTraits(isInHand ? .isSelected : [])
                    }
                }
                // Under the stamps, so that they stay where they are when one is picked up.
                InkStampButton(model: model, afterPress: afterPress)
                    // The rows of the panel have this margin themselves.
                    .padding(.horizontal, -6)
                if let stamp = model.stampInHand, stamp.runsOutOfInk {
                    Text("Next pressing since it was inked: \(stamp.seal.nthPressing)")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
            .padding(.horizontal, 6)
            .padding(.top, 4)
            .onReceive(NotificationCenter.default.publisher(for: .NSCalendarDayChanged).receive(on: RunLoop.main)) { _ in today = .now }
        }
    }
}
#endif
