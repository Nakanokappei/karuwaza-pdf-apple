import CoreGraphics
import Foundation

// The date stamp (日付印): the stamp an office marks received papers with, in three bands: an
// organization's name, the date and a word such as 受領. Only a general frame and general words; no
// real office's stamp is imitated. The rest of what it
// shares with other seals is in Seal.swift.

extension Seal {
    /// How the date is written. The names are written into the kept files.
    enum DateStyle: String, Codable, CaseIterable, Identifiable, Sendable {
        /// 2026.12.28
        case yearMonthDay
        /// 28 DEC 2026
        case dayMonthYear
        /// 令和8.12.28
        case japaneseEra
        var id: Self { self }

        /// The date as it is on the calendar where the person is, whatever calendar and language
        /// the device is set to: a stamp says the same to everyone who reads it.
        func text(for date: Date, in timeZone: TimeZone = .current) -> String {
            var calendar = Calendar(identifier: self == .japaneseEra ? .japanese : .gregorian)
            calendar.timeZone = timeZone
            let parts = calendar.dateComponents([.era, .year, .month, .day], from: date)
            guard let year = parts.year, let month = parts.month, let day = parts.day else { return "" }
            switch self {
            case .yearMonthDay: return "\(year).\(month).\(day)"
            case .dayMonthYear:
                let months = ["JAN", "FEB", "MAR", "APR", "MAY", "JUN", "JUL", "AUG", "SEP", "OCT", "NOV", "DEC"]
                return "\(day) \(months[month - 1]) \(year)"
            case .japaneseEra:
                calendar.locale = Locale(identifier: "ja_JP")
                // The first year of an era is written 元, not 1.
                return "\(calendar.eraSymbols[parts.era ?? 0])\(year == 1 ? "元" : String(year)).\(month).\(day)"
            }
        }
    }

    /// The words offered for the lower band, general ones only; any other can be typed.
    static let usualWordings = ["受領", "受付", "承認", "確認", "済", "RECEIVED", "APPROVED", "CHECKED", "PAID"]

    /// The lines of a text that is written across: a line ends where the text's does or at one of
    /// the marks that end a column. A space does not, as it stands between a name's words.
    static func lines(of text: String) -> [[Character]] {
        text.split { $0.isNewline || "/／|｜".contains($0) }
            .map { Array($0.trimmingCharacters(in: .whitespaces)) }.filter { !$0.isEmpty }
    }

    /// The Gothic of rubber stamps, legible at the size of a long name in a narrow band.
    private static let gothic = "HiraginoSans-W6"
    private static let dateStampFrameWidth: CGFloat = 0.022

    /// Half the height of the middle band.
    private var middleBand: CGFloat { shape == .roundDateStamp ? 0.135 : 0.105 }

    /// Half the width there is inside the frame, this far above or below the middle.
    private func halfWidth(at height: CGFloat) -> CGFloat {
        let reach = Self.extent / 2 - Self.dateStampFrameWidth
        return shape == .roundDateStamp ? max(0, reach * reach - height * height).squareRoot() : reach
    }

    /// The name above, the date in the middle, the word below, each line as large as its band allows.
    func dateStampPlaces(on date: Date) -> [Place] {
        let gap: CGFloat = 0.02
        func band(_ text: String, isUpper: Bool) -> [Place] {
            let lines = Self.lines(of: text)
            guard !lines.isEmpty else { return [] }
            // A circle narrows away from the middle, so there a single line keeps close to it.
            let far = shape == .roundDateStamp ? (lines.count == 1 ? 0.335 : 0.395)
                : shape.aspect / 2 - Self.dateStampFrameWidth - (1 - Self.extent) / 2 - gap
            let near = middleBand + gap
            let height = (far - near) / CGFloat(lines.count)
            return lines.enumerated().flatMap { index, line -> [Place] in
                let fromTop = CGFloat(index) * height
                let top = isUpper ? far - fromTop : -near - fromTop
                let half = halfWidth(at: max(abs(top), abs(top - height))) * 0.92
                return Self.places(ofLine: line, in: CGRect(x: 0.5 - half, y: 0.5 + top - height * 0.95, width: half * 2,
                                                            height: height * 0.9), font: Self.gothic)
            }
        }
        return band(organization, isUpper: true) + datePlaces(on: date) + band(wording, isUpper: false)
    }

    /// The characters of the date in the middle band.
    func datePlaces(on date: Date) -> [Place] {
        let half = halfWidth(at: middleBand * 0.6) * 0.93, height = middleBand * 1.75
        return Self.places(ofLine: Array(dateStyle.text(for: date)),
                           in: CGRect(x: 0.5 - half, y: 0.5 - height / 2, width: half * 2, height: height), font: Self.gothic)
    }

    /// Characters side by side in the middle of an area, as large as fits: narrowed a little before
    /// they get smaller, and two or three characters of a Japanese word set apart, as on stamps.
    static func places(ofLine characters: [Character], in area: CGRect, font: String) -> [Place] {
        let widths = characters.map { SealGlyph(of: $0, isVertical: false, font: font).widthForHeight }
        let width = widths.reduce(0, +)
        guard width > 0 else { return [] }
        let narrowest: CGFloat = 0.7
        let height = min(area.height, area.width / (width * narrowest))
        let stretch = min(1, area.width / (width * height))
        let isWide = characters.count <= 4 && widths.allSatisfy { $0 > 1 }
        let gap = isWide && characters.count > 1
            ? min(height * 0.7, (area.width - width * height * stretch) / CGFloat(characters.count - 1)) : 0
        var x = area.midX - (width * height * stretch + gap * CGFloat(characters.count - 1)) / 2
        return zip(characters, widths).map { character, width in
            let size = CGSize(width: width * height * stretch, height: height)
            defer { x += size.width + gap }
            return Place(character: character, center: CGPoint(x: x + size.width / 2, y: area.midY), size: size,
                         isStretched: true, font: font)
        }
    }

    /// The frame and the two lines between the bands, in the middle of a square of side 1.
    func drawDateStampFrame(in context: CGContext) {
        let width = Self.dateStampFrameWidth
        let paper = (1 - Self.extent) / 2
        let frame = CGRect(x: 0, y: (1 - shape.aspect) / 2, width: 1, height: shape.aspect)
            .insetBy(dx: paper + width / 2, dy: paper + width / 2)
        context.setLineWidth(width)
        if shape == .roundDateStamp {
            context.strokeEllipse(in: frame)
        } else {
            context.addPath(CGPath(roundedRect: frame, cornerWidth: 0.03, cornerHeight: 0.03, transform: nil))
            context.strokePath()
        }
        context.setLineWidth(width * 0.7)
        // Into the frame, so that no gap shows between them.
        let half = halfWidth(at: middleBand) + width / 2
        for y in [0.5 - middleBand, 0.5 + middleBand] {
            context.strokeLineSegments(between: [CGPoint(x: 0.5 - half, y: y), CGPoint(x: 0.5 + half, y: y)])
        }
    }
}
