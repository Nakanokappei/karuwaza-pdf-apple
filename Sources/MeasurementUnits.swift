import SwiftUI

// The units measurements are shown in, chosen in Settings (SettingsView.swift). The app itself works
// in points of 1/72 inch, as PDF does, or keeps the millimeters a thing is made in; a unit only
// decides how that is written for the person and in which steps they change it.

/// The unit lengths are shown in: the ruler, the size of a page, a seal or a paper sticky note.
enum LengthUnit: String, CaseIterable, Identifiable, Sendable {
    case millimeters = "Millimeters"
    case centimeters = "Centimeters"
    case inches = "Inches"

    /// Where the choice is kept, for the whole app.
    static let key = "lengthUnit"
    /// The unit until the person chooses one: inches where paper is measured in them.
    static var usual: LengthUnit { usual(in: .current) }

    static func usual(in locale: Locale) -> LengthUnit {
        locale.measurementSystem == .us ? .inches : .millimeters
    }

    var id: Self { self }
    var title: LocalizedStringKey { LocalizedStringKey(rawValue) }

    /// Written after a number, the same in every language.
    var symbol: String {
        switch self {
        case .millimeters: "mm"
        case .centimeters: "cm"
        case .inches: "in"
        }
    }

    /// How many points of 1/72 inch one of it is.
    var points: CGFloat {
        switch self {
        case .millimeters: 72 / 25.4
        case .centimeters: 72 / 2.54
        case .inches: 72
        }
    }

    /// How closely a length is written.
    enum Precision {
        /// To the millimeter or a tenth of the others, as for a page.
        case rough
        /// To a tenth of a millimeter or a hundredth of the others, as for a small thing on a page.
        case fine
    }

    /// Lengths in points written in this unit, such as "76 × 127 mm".
    func description(ofPoints lengths: CGFloat..., precision: Precision, locale: Locale = .current) -> String {
        let digits = (self == .millimeters ? 0 : 1) + (precision == .fine ? 1 : 0)
        let format = FloatingPointFormatStyle<Double>.number.precision(.fractionLength(0...digits)).locale(locale)
        return lengths.map { (Double($0) / Double(points)).formatted(format) }.joined(separator: " × ") + " " + symbol
    }

    /// The length of a small thing kept in millimeters, as a seal's size is.
    func description(ofMillimeters length: Double, locale: Locale = .current) -> String {
        description(ofPoints: length * Self.millimeters.points, precision: .fine, locale: locale)
    }
}

/// The unit the size of text is shown in.
enum TextSizeUnit: String, CaseIterable, Identifiable, Sendable {
    case points = "Points"
    /// The unit of Japanese phototypesetting (級): a quarter of a millimeter.
    case q = "Q"

    /// Where the choice is kept, for the whole app.
    static let key = "textSizeUnit"

    var id: Self { self }
    var title: LocalizedStringKey { LocalizedStringKey(rawValue) }

    /// How many points of 1/72 inch one of it is.
    var points: CGFloat {
        switch self {
        case .points: 1
        case .q: 72 / 25.4 / 4
        }
    }

    /// A text size in points written in this unit, such as "12 pt" or "16.9級".
    func description(ofPoints size: CGFloat, locale: Locale = .current) -> String {
        let format = FloatingPointFormatStyle<Double>.number.precision(.fractionLength(0...1)).locale(locale)
        let number = (Double(size) / Double(points)).formatted(format)
        return switch self {
        case .points: "\(number) pt"
        case .q: String(localized: "\(number) Q")
        }
    }
}

/// Steps through sizes that are round in the unit shown, whatever unit the size is kept in.
enum UnitStepping {
    /// The next multiple of `step` above or below a value, kept in the range. A value between two
    /// multiples, as one chosen in another unit is, goes to the nearest one on that side.
    static func next(from value: Double, up isUp: Bool, step: Double, in range: ClosedRange<Double>) -> Double {
        // A value that is a multiple but for rounding must not stop at itself.
        let steps = value / step
        let next = isUp ? (steps + 0.001).rounded(.down) + 1 : (steps - 0.001).rounded(.up) - 1
        return min(max(next * step, range.lowerBound), range.upperBound)
    }
}

/// A stepper for a size kept in one unit and stepped in another.
struct UnitStepper: View {
    let title: LocalizedStringKey
    @Binding var value: Double
    /// The step and the range, in the unit of `value`.
    let step: Double
    let range: ClosedRange<Double>

    private func change(up isUp: Bool) {
        value = UnitStepping.next(from: value, up: isUp, step: step, in: range)
    }

    var body: some View {
        // Without an action a button is dimmed, as at the ends of the range.
        Stepper(title, onIncrement: value < range.upperBound ? { change(up: true) } : nil,
                onDecrement: value > range.lowerBound ? { change(up: false) } : nil)
    }
}
