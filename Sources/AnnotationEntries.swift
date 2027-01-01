import Foundation
import PDFKit

/// The entries of an annotation as they are written in a file, made from what PDFKit tells of it
/// (`annotationKeyValues`). They are those PDFKit itself writes, but for its slips: it gives the dashes of a border in
/// the place of its corners, and makes the rectangle of a line larger than its look.
///
/// How it looks (`/AP`) is not among them, nor what leads to the page and to other annotations.
struct AnnotationEntries {
    private(set) var values: [(key: String, value: Data)] = []

    /// Entries that are a text whatever is in them. Others that start with a slash are a name.
    private static let texts: Set<String> = ["Contents", "T", "NM", "Subj", "DA", "RC", "DS", "M", "CreationDate"]
    /// Entries that belong to the document an annotation was made in, or hold what is not seen on the page: its page, its
    /// scripts, its layer, its place in the structure, attached files, sounds, films and models.
    static let ofItsDocument: Set<String> = ["P", "AA", "PA", "OC", "StructParent", "AF", "FS", "Sound", "Movie", "3DD", "3DV", "3DA", "3DI", "3DU", "3DB",
                                             "RichMediaContent", "RichMediaSettings", "PieceInfo", "Metadata"]
    private static let leftOut = ofItsDocument.union(["AP", "AS", "Popup", "Parent", "IRT"])

    subscript(key: String) -> Data? { values.first { $0.key == key }?.value }

    /// `leading` tells how a place in the document is written. A link that leads nowhere any more goes without.
    init(of annotation: PDFAnnotation, leading: (PDFDestination) -> Data? = { _ in nil }) {
        set("Type", "/Annot")
        set("Rect", Self.numbers([annotation.bounds.minX, annotation.bounds.minY, annotation.bounds.maxX, annotation.bounds.maxY]))
        for (key, value) in annotation.annotationKeyValues {
            // The names of the keys come with their slash.
            let key = (key as? String ?? "").drop { $0 == "/" }
            guard !key.isEmpty, !Self.leftOut.contains(String(key)) else { continue }
            switch key {
            case "Rect", "Border", "BS": continue
            case "Contents":
                // PDFKit changes the text of a pop-up along with its note's, and tells of it only here.
                if let text = annotation.contents { values.append(("Contents", AppendedSave.text(text))) }
            case "Name":
                // Of an icon or a stamp, which may have been set without the slash.
                if let name = value as? String { values.append(("Name", Self.name(name.drop { $0 == "/" }))) }
            case "InkList":
                let corner = annotation.bounds.origin
                let strokes = (annotation.paths ?? []).map { path in
                    Self.numbers(path.cgPath.corners.flatMap { [$0.x + corner.x, $0.y + corner.y] })
                }
                set("InkList", "[\(strokes.joined(separator: " "))]")
            case "Dest":
                if let destination = value as? PDFDestination, let written = leading(destination) { values.append(("Dest", written)) }
            case "A":
                // One that leads to a place in the document is in /Dest already.
                if let action = Self.written(value as? PDFAction) { values.append(("A", action)) }
            default:
                if let written = Self.written(value, isText: Self.texts.contains(String(key)) || key.hasPrefix("Karuwaza")) { values.append((String(key), written)) }
            }
        }
        // A text box has to say what its text looks like.
        if annotation.type == "FreeText", self["DA"] == nil { values.append(("DA", PDFScanner.literal(Data("/Helvetica 12 Tf 0 g".utf8)))) }
        // Without an entry a border is one point wide, around a link too.
        let border = annotation.border, width = Self.number(border?.lineWidth ?? 0)
        let dashes = border?.style == .dashed ? Self.numbers((border?.dashPattern ?? []).compactMap { ($0 as? NSNumber).map { CGFloat($0.doubleValue) } }) : nil
        set("Border", "[0 0 \(width)\(dashes.map { " \($0)" } ?? "")]")
        if let border {
            let style = switch border.style { case .dashed: "D"; case .beveled: "B"; case .inset: "I"; case .underline: "U"; default: "S" }
            set("BS", "<< /W \(width) /S /\(style)\(dashes.map { " /D \($0)" } ?? "") >>")
        }
    }

    private mutating func set(_ key: String, _ value: String) { values.append((key, Data(value.utf8))) }

    /// A value of any kind PDFKit gives for an entry, or nil for one that is not written.
    private static func written(_ value: Any, isText: Bool) -> Data? {
        switch value {
        case let text as String:
            return !isText && text.hasPrefix("/") && text.count > 1 ? name(text.dropFirst()) : AppendedSave.text(text)
        case let number as NSNumber:
            if CFGetTypeID(number) == CFBooleanGetTypeID() { return Data((number.boolValue ? "true" : "false").utf8) }
            return Data(Self.number(CGFloat(number.doubleValue)).utf8)
        case let time as Date:
            return PDFScanner.literal(Data(AppendedSave.date(time).utf8))
        case let color as PlatformColor:
            // The opacity has no place here, and what is clear has no color.
            guard let paint = AnnotationLook.Paint(color), paint.opacity > 0 else { return nil }
            return Data(numbers(paint.components).utf8)
        case let array as [Any]:
            // Places on the page are written as their numbers, one after another.
            if let points = array as? [NSValue], !(array is [NSNumber]) { return Data(numbers(points.map(\.quadPoint).flatMap { [$0.x, $0.y] }).utf8) }
            let elements = array.compactMap { written($0, isText: false) }
            return elements.count == array.count ? Data("[".utf8) + Data(elements.joined(separator: Data(" ".utf8))) + Data("]".utf8) : nil
        case let dictionary as [AnyHashable: Any]:
            var result = PDFRawDictionary()
            for (key, value) in dictionary {
                guard let key = key as? String, let value = written(value, isText: false) else { return nil }
                let name = key.drop { $0 == "/" }
                result.append(key: String(name), writtenKey: Self.name(name), value: value)
            }
            return result.written
        default: return nil
        }
    }

    /// The actions PDFKit writes for a link, besides one that leads to a place in the document. A script, or a program
    /// to start, is not written.
    private static func written(_ action: PDFAction?) -> Data? {
        switch action {
        case let action as PDFActionURL:
            return action.url.map { Data("<< /S /URI /URI ".utf8) + AppendedSave.text($0.absoluteString) + Data(" >>".utf8) }
        case let action as PDFActionNamed:
            let name: String? = switch action.name {
            case .nextPage: "NextPage"
            case .previousPage: "PrevPage"
            case .firstPage: "FirstPage"
            case .lastPage: "LastPage"
            default: nil
            }
            return name.map { Data("<< /S /Named /N /\($0) >>".utf8) }
        default: return nil
        }
    }

    /// A name, with what may not be in one written as its number.
    static func name(_ text: some StringProtocol) -> Data {
        text.utf8.reduce(into: Data("/".utf8)) { result, byte in
            let isPlain = (0x21...0x7E).contains(byte) && !"#()<>[]{}/%".utf8.contains(byte)
            result += isPlain ? Data([byte]) : Data("#\(PDFScanner.hexadecimal(byte))".utf8)
        }
    }

    private static func numbers(_ values: [CGFloat]) -> String { "[\(values.map(number).joined(separator: " "))]" }

    /// A number as short as it can be, never with an exponent, which PDF does not have.
    private static func number(_ value: CGFloat) -> String {
        guard value.isFinite else { return "0" }
        if value == value.rounded(), abs(value) < 1e9 { return String(Int(value)) }
        var text = String(format: "%.6f", locale: Locale(identifier: "en_US_POSIX"), value)
        while text.hasSuffix("0") { text.removeLast() }
        if text.hasSuffix(".") { text.removeLast() }
        return text == "-0" ? "0" : text
    }
}

extension CGPath {
    /// The points the path goes through, without those that only bend it.
    fileprivate var corners: [CGPoint] {
        var points: [CGPoint] = []
        applyWithBlock { element in
            let element = element.pointee
            switch element.type {
            case .moveToPoint, .addLineToPoint: points.append(element.points[0])
            case .addQuadCurveToPoint: points.append(element.points[1])
            case .addCurveToPoint: points.append(element.points[2])
            default: break
            }
        }
        return points
    }
}
