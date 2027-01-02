#if os(macOS)
import CoreGraphics
import CoreText
import Foundation

/// A font of a page's content, as far as it tells which words a text shows and how much room they take. The content
/// has only codes, which mean something in their font alone.
///
/// Words come from the font's table for them (ToUnicode), from an encoding that is known here, or from the numbers Adobe
/// gave the letters of Japanese fonts. Some fonts have none of these, and then there are no words: a code is never
/// guessed at.
final class PageContentFont {
    /// A code in a text, with what it stands for.
    struct Letter {
        /// Nil when the font does not tell.
        let text: String?
        /// How far it moves on, in parts of the text size: to the right, or down in vertical text.
        let advance: CGFloat
        /// Word spacing counts for the code 32 in one byte, whatever it shows.
        let isSpaceCode: Bool
    }

    /// How a font's codes are known besides ToUnicode.
    private enum Encoding {
        /// One byte for each letter.
        case bytes([UInt8: String])
        /// Two bytes that are the number of a letter in the font, or one to four that a table in the file gives one.
        case numbers(CharacterMap?)
        /// The codes of a character set, as Japanese fonts that are not embedded have them.
        case characters(String.Encoding, isHalfWidth: Bool)
    }

    let isVertical: Bool
    /// How far letters reach over and under the line, in parts of the text size.
    private(set) var ascent: CGFloat = 0.75
    private(set) var descent: CGFloat = -0.25
    private let words: CharacterMap?
    private let encoding: Encoding
    /// Whether the numbers of the letters are those of Adobe-Japan1.
    private var hasJapaneseNumbers = false
    /// Widths in parts of the text size, by code or by the number of the letter.
    private var widths: [Int: CGFloat] = [:]
    private var otherWidth: CGFloat = 0
    /// The font of the system for one of the standard fonts, whose widths a file may leave out.
    private var standard: CTFont?

    init(_ entries: CGPDFDictionaryRef) {
        words = Self.stream("ToUnicode", entries).map(CharacterMap.init)
        var descriptor: CGPDFDictionaryRef?
        if Self.name("Subtype", entries) == "Type0" {
            let encodingName = Self.name("Encoding", entries) ?? ""
            let map = Self.stream("Encoding", entries).map(CharacterMap.init)
            isVertical = encodingName.hasSuffix("V") || map?.isVertical == true
            encoding = Self.characterSet(encodingName).map { .characters($0, isHalfWidth: encodingName.contains("HW") || encodingName.hasPrefix("90ms-")) }
                ?? .numbers(map)
            otherWidth = 1
            var list: CGPDFArrayRef?, font: CGPDFDictionaryRef?
            if CGPDFDictionaryGetArray(entries, "DescendantFonts", &list), let list, CGPDFArrayGetDictionary(list, 0, &font), let font {
                var number: CGFloat = 0
                if CGPDFDictionaryGetNumber(font, "DW", &number) { otherWidth = number / 1000 }
                readWidthsByNumber(font)
                var collection: CGPDFDictionaryRef?, ordering: CGPDFStringRef?
                if CGPDFDictionaryGetDictionary(font, "CIDSystemInfo", &collection), let collection,
                   CGPDFDictionaryGetString(collection, "Ordering", &ordering), let ordering {
                    hasJapaneseNumbers = CGPDFStringCopyTextString(ordering) as String? == "Japan1"
                }
                CGPDFDictionaryGetDictionary(font, "FontDescriptor", &descriptor)
                // A TrueType font in the file often says so too, but numbers its letters as it likes.
                if let descriptor, Self.stream("FontFile2", descriptor) != nil { hasJapaneseNumbers = false }
            }
        } else {
            isVertical = false
            CGPDFDictionaryGetDictionary(entries, "FontDescriptor", &descriptor)
            encoding = .bytes(Self.letters(entries, descriptor))
            readWidthsByCode(entries, descriptor)
        }
        var number: CGFloat = 0
        // Some fonts say 0, or the height of the whole font.
        if let descriptor {
            if CGPDFDictionaryGetNumber(descriptor, "Ascent", &number), (300...1200).contains(number) { ascent = number / 1000 }
            if CGPDFDictionaryGetNumber(descriptor, "Descent", &number), (-600 ... -1).contains(number) { descent = number / 1000 }
        }
    }

    /// The letters of a text as it is in the content.
    func letters(of codes: [UInt8]) -> [Letter] {
        var letters: [Letter] = [], rest = codes[...]
        while !rest.isEmpty {
            let length = min(codeLength(at: rest), rest.count), code = rest.prefix(length)
            rest = rest.dropFirst(length)
            letters.append(Letter(text: text(of: code), advance: isVertical ? 1 : width(of: code), isSpaceCode: code.elementsEqual([32])))
        }
        return letters
    }

    private func codeLength(at bytes: ArraySlice<UInt8>) -> Int {
        switch encoding {
        case .bytes: 1
        case let .numbers(map): map?.codeLength(at: bytes) ?? 2
        case .characters(.utf16BigEndian, _): (0xD8...0xDB).contains(bytes.first!) ? 4 : 2
        case .characters(.shiftJIS, _): (0x81...0x9F).contains(bytes.first!) || (0xE0...0xFC).contains(bytes.first!) ? 2 : 1
        case .characters: bytes.first! < 0x80 ? 1 : 2
        }
    }

    private func text(of code: ArraySlice<UInt8>) -> String? {
        if let words, let text = words.text(of: code) { return text }
        return switch encoding {
        case let .bytes(letters): letters[code.first!]
        case let .numbers(map): hasJapaneseNumbers ? number(of: code, map).flatMap { Self.japaneseLetters[$0] } : nil
        case let .characters(set, _): String(bytes: code, encoding: set)
        }
    }

    /// The number of a letter in the font, which is the code itself when no table gives it another.
    private func number(of code: ArraySlice<UInt8>, _ map: CharacterMap?) -> Int? {
        map.map { $0.number(of: code) } ?? code.reduce(0) { $0 << 8 | Int($1) }
    }

    private func width(of code: ArraySlice<UInt8>) -> CGFloat {
        let value = code.reduce(0) { $0 << 8 | Int($1) }
        switch encoding {
        case let .bytes(letters):
            if let width = widths[value] { return width }
            guard let standard, let text = letters[code.first!] else { return otherWidth }
            return Self.width(of: text, in: standard)
        case let .numbers(map):
            return widths[number(of: code, map) ?? 0] ?? otherWidth
        case let .characters(set, isHalfWidth):
            // Where Adobe's Japanese fonts have the letters that are not as wide as they are high.
            guard let letter = String(bytes: code, encoding: set)?.unicodeScalars.first?.value else { return otherWidth }
            switch letter {
            case 0x20...0x7E:
                return widths[Int(letter) - 0x20 + (isHalfWidth ? 231 : 1)] ?? 0.5
            case 0xFF61...0xFF9F: return widths[Int(letter) - 0xFF61 + 327] ?? 0.5
            default: return otherWidth
            }
        }
    }

    // MARK: Widths

    private func readWidthsByCode(_ entries: CGPDFDictionaryRef, _ descriptor: CGPDFDictionaryRef?) {
        var list: CGPDFArrayRef?, first: CGPDFInteger = 0, number: CGFloat = 0, scale: CGFloat = 1 / 1000
        // A font made of drawings has measures of its own.
        if Self.name("Subtype", entries) == "Type3", CGPDFDictionaryGetArray(entries, "FontMatrix", &list), let list,
           CGPDFArrayGetNumber(list, 0, &number) { scale = abs(number) }
        if let descriptor, CGPDFDictionaryGetNumber(descriptor, "MissingWidth", &number) { otherWidth = number * scale }
        guard CGPDFDictionaryGetArray(entries, "Widths", &list), let list else {
            let name = (Self.name("BaseFont", entries) ?? "Helvetica").split(separator: "+").last.map(String.init) ?? "Helvetica"
            standard = CTFontCreateWithName(name as CFString, 1000, nil)
            return
        }
        CGPDFDictionaryGetInteger(entries, "FirstChar", &first)
        for index in 0..<min(CGPDFArrayGetCount(list), 256) where CGPDFArrayGetNumber(list, index, &number) {
            widths[Int(first) + index] = number * scale
        }
    }

    /// /W has a number and a list of widths from there on, or two numbers and the width of all between them.
    private func readWidthsByNumber(_ font: CGPDFDictionaryRef) {
        var list: CGPDFArrayRef?
        guard CGPDFDictionaryGetArray(font, "W", &list), let list else { return }
        let count = CGPDFArrayGetCount(list)
        var index = 0, first: CGFloat = 0, last: CGFloat = 0, width: CGFloat = 0, some: CGPDFArrayRef?
        while index + 1 < count, CGPDFArrayGetNumber(list, index, &first), (0...65_535).contains(first) {
            if CGPDFArrayGetArray(list, index + 1, &some), let some {
                for place in 0..<min(CGPDFArrayGetCount(some), 65_536) where CGPDFArrayGetNumber(some, place, &width) { widths[Int(first) + place] = width / 1000 }
                index += 2
            } else {
                guard CGPDFArrayGetNumber(list, index + 1, &last), index + 2 < count, CGPDFArrayGetNumber(list, index + 2, &width),
                      last >= first, last <= 65_535 else { return }
                for number in Int(first)...Int(last) { widths[number] = width / 1000 }
                index += 3
            }
        }
    }

    private static func width(of text: String, in font: CTFont) -> CGFloat {
        let characters = Array(text.utf16)
        var glyphs = [CGGlyph](repeating: 0, count: characters.count)
        CTFontGetGlyphsForCharacters(font, characters, &glyphs, characters.count)
        return CTFontGetAdvancesForGlyphs(font, .horizontal, glyphs, nil, glyphs.count) / 1000
    }

    // MARK: Encodings

    /// What the codes of a font with one byte for each letter stand for, as far as it is told.
    private static func letters(_ entries: CGPDFDictionaryRef, _ descriptor: CGPDFDictionaryRef?) -> [UInt8: String] {
        var own: CGPDFDictionaryRef?, flags: CGPDFInteger = 0
        CGPDFDictionaryGetDictionary(entries, "Encoding", &own)
        if let descriptor { CGPDFDictionaryGetInteger(descriptor, "Flags", &flags) }
        let base = name("Encoding", entries) ?? own.flatMap { name("BaseEncoding", $0) }
        var letters: [UInt8: String] = [:]
        func take(_ encoding: String.Encoding, _ codes: ClosedRange<UInt8>) {
            for code in codes { letters[code] = String(bytes: [code], encoding: encoding) }
        }
        switch base {
        case "WinAnsiEncoding": take(.windowsCP1252, 32...255)
        case "MacRomanEncoding": take(.macOSRoman, 32...255)
        default:
            // A font with signs of its own (flag 4) is not in the standard encoding, and one made of drawings in none.
            let baseFont = name("BaseFont", entries) ?? ""
            if name("Subtype", entries) != "Type3", flags & 4 == 0, baseFont != "Symbol", baseFont != "ZapfDingbats" {
                take(.ascii, 32...126)
                letters.merge([0x27: "’", 0x60: "‘", 0xAE: "ﬁ", 0xAF: "ﬂ", 0xB1: "–", 0xD0: "—", 0xAA: "“", 0xBA: "”", 0xB7: "•"]) { $1 }
            }
        }
        var list: CGPDFArrayRef?
        guard let own, CGPDFDictionaryGetArray(own, "Differences", &list), let list else { return letters }
        // A code, and then the names of the letters from there on.
        var code = 0, number: CGPDFInteger = 0, called: UnsafePointer<CChar>?
        for index in 0..<CGPDFArrayGetCount(list) {
            if CGPDFArrayGetInteger(list, index, &number) {
                code = Int(number)
            } else if CGPDFArrayGetName(list, index, &called), let called {
                if let code = UInt8(exactly: code) { letters[code] = letter(named: String(cString: called)) }
                code += 1
            }
        }
        return letters
    }

    private static func letter(named name: String) -> String? {
        if let letter = lettersByName[name] { return letter }
        // uni3042, u1F600
        for prefix in ["uni", "u"] where name.hasPrefix(prefix) && (4...6).contains(name.count - prefix.count) {
            if let scalar = UInt32(name.dropFirst(prefix.count), radix: 16).flatMap(Unicode.Scalar.init) { return String(scalar) }
        }
        return nil
    }

    /// The names fonts have for letters, taken from a font of the system rather than listed here.
    private static let lettersByName: [String: String] = {
        var names: [String: String] = ["space": " ", "fi": "ﬁ", "fl": "ﬂ"]
        let font = CTFontCreateWithName("Times New Roman" as CFString, 12, nil)
        for range: ClosedRange<UInt16> in [0x21...0x17F, 0x192...0x192, 0x2C6...0x2DD, 0x391...0x3CE, 0x401...0x45F, 0x2013...0x2044, 0x20AC...0x20AC, 0x2122...0x2122, 0x2202...0x2265] {
            for code in range {
                var character = code, glyph: CGGlyph = 0
                guard CTFontGetGlyphsForCharacters(font, &character, &glyph, 1), glyph != 0,
                      let name = CTFontCopyNameForGlyph(font, glyph) as String?, names[name] == nil else { continue }
                names[name] = String(utf16CodeUnits: [code], count: 1)
            }
        }
        return names
    }()

    /// The letters of Adobe-Japan1 by their numbers. The Hiragino fonts of the system number their letters the same way
    /// (seen on macOS 26), so this is read from them rather than brought along. Forms for vertical text are left out.
    private static let japaneseLetters: [Int: String] = {
        var letters: [Int: String] = [:]
        // The older forms of some characters have their code in the first font, the newer ones in the second.
        for name in ["HiraMinPro-W3", "HiraMinProN-W3"] {
            let font = CTFontCreateWithName(name as CFString, 12, nil)
            // Another font would come in place of a missing one, and its numbers mean something else.
            guard CTFontCopyPostScriptName(font) as String == name else { continue }
            // Radicals and compatibility forms look like the usual characters and come after them.
            for range: ClosedRange<UInt16> in [0x20...0x2E7F, 0x3000...0xD7FF, 0xFB00...0xFFEF, 0x2E80...0x2FDF, 0xF900...0xFAFF] {
                let characters = Array(range)
                var glyphs = [CGGlyph](repeating: 0, count: characters.count)
                CTFontGetGlyphsForCharacters(font, characters, &glyphs, characters.count)
                for (character, glyph) in zip(characters, glyphs) where glyph != 0 && letters[Int(glyph)] == nil {
                    letters[Int(glyph)] = String(utf16CodeUnits: [character], count: 1)
                }
            }
        }
        // The same letters at half the width of a character.
        for code in 0x20...0x7E where letters[code - 0x20 + 231] == nil { letters[code - 0x20 + 231] = String(Unicode.Scalar(UInt8(code))) }
        return letters
    }()

    /// The character set of the encodings for Japanese that the PDF standard has by name.
    private static func characterSet(_ name: String) -> String.Encoding? {
        if name.contains("UTF16") || name.contains("UCS2") { return .utf16BigEndian }
        if name.contains("RKSJ") { return .shiftJIS }
        return name == "EUC-H" || name == "EUC-V" ? .japaneseEUC : nil
    }

    // MARK: Reading the entries

    private static func name(_ key: String, _ entries: CGPDFDictionaryRef) -> String? {
        var name: UnsafePointer<CChar>?
        return CGPDFDictionaryGetName(entries, key, &name) ? name.map { String(cString: $0) } : nil
    }

    private static func stream(_ key: String, _ entries: CGPDFDictionaryRef) -> Data? {
        var stream: CGPDFStreamRef?, format = CGPDFDataFormat.raw
        guard CGPDFDictionaryGetStream(entries, key, &stream), let stream else { return nil }
        return CGPDFStreamCopyData(stream, &format) as Data?
    }
}

/// A table in the file (CMap) that gives codes their words, or the numbers of their letters.
struct CharacterMap {
    /// A code with its length, as <20> and <0020> are two.
    private struct Code: Hashable {
        let length: Int, value: UInt32
        init(_ bytes: some Collection<UInt8>) { (length, value) = (bytes.count, bytes.reduce(0) { $0 << 8 | UInt32($1) }) }
        init(length: Int, value: UInt32) { (self.length, self.value) = (length, value) }
    }

    private enum Token { case code([UInt8]), number(Int), word(String), listStart, listEnd }

    private var texts: [Code: String] = [:]
    private var numbers: [Code: Int] = [:]
    /// The codes there are, from one to another in every byte.
    private var spaces: [(low: [UInt8], high: [UInt8])] = []
    private(set) var isVertical = false
    /// A crafted table could ask for more than there are characters.
    private static let mostCodes = 200_000

    init(_ contents: Data) {
        let tokens = Self.tokens([UInt8](contents))
        var index = 0
        func code(_ place: Int) -> [UInt8]? {
            guard place < tokens.count, case let .code(bytes) = tokens[place], (1...4).contains(bytes.count) else { return nil }
            return bytes
        }
        func number(_ place: Int) -> Int? { if place < tokens.count, case let .number(value) = tokens[place] { value } else { nil } }
        /// The bytes of words, which may be more than four.
        func words(_ place: Int) -> [UInt8]? { if place < tokens.count, case let .code(bytes) = tokens[place] { bytes } else { nil } }

        while index < tokens.count {
            defer { index += 1 }
            guard case let .word(word) = tokens[index] else { continue }
            var place = index + 1
            switch word {
            case "begincodespacerange":
                while let low = code(place), let high = code(place + 1), low.count == high.count { spaces.append((low, high)); place += 2 }
            case "beginbfchar":
                while let from = code(place), let to = words(place + 1), texts.count < Self.mostCodes { texts[Code(from)] = Self.text(to); place += 2 }
            case "beginbfrange":
                while let low = code(place).map(Code.init), let high = code(place + 1).map(Code.init) {
                    if let first = words(place + 2) {
                        for value in Self.values(low, high) where texts.count < Self.mostCodes {
                            texts[Code(length: low.length, value: value)] = Self.text(Self.adding(value - low.value, to: first))
                        }
                        place += 3
                    } else {
                        // Each code has words of its own.
                        guard place + 2 < tokens.count, case .listStart = tokens[place + 2] else { break }
                        place += 3
                        var value = low.value
                        while let to = words(place) {
                            if value <= high.value, texts.count < Self.mostCodes { texts[Code(length: low.length, value: value)] = Self.text(to) }
                            value &+= 1
                            place += 1
                        }
                        place += 1
                    }
                }
            case "begincidchar":
                while let from = code(place), let to = number(place + 1), numbers.count < Self.mostCodes { numbers[Code(from)] = to; place += 2 }
            case "begincidrange":
                while let low = code(place).map(Code.init), let high = code(place + 1).map(Code.init), let first = number(place + 2) {
                    for value in Self.values(low, high) where numbers.count < Self.mostCodes {
                        numbers[Code(length: low.length, value: value)] = first &+ Int(value - low.value)
                    }
                    place += 3
                }
            case "def":
                // /WMode 1 def
                if index >= 2, case .word("/WMode") = tokens[index - 2] { isVertical = number(index - 1) == 1 }
            default: break
            }
        }
    }

    func text(of code: ArraySlice<UInt8>) -> String? { texts[Code(code)] }

    func number(of code: ArraySlice<UInt8>) -> Int? { numbers[Code(code)] }

    /// How many bytes the next code has, or nil when the table does not say.
    func codeLength(at bytes: ArraySlice<UInt8>) -> Int? {
        spaces.first { space in
            bytes.count >= space.low.count && zip(bytes, zip(space.low, space.high)).allSatisfy { $0 >= $1.0 && $0 <= $1.1 }
        }?.low.count ?? spaces.map(\.low.count).min()
    }

    private static func values(_ low: Code, _ high: Code) -> ClosedRange<UInt32> {
        guard low.length == high.length, low.value <= high.value else { return low.value...low.value }
        return low.value...min(high.value, low.value.addingReportingOverflow(65_535).overflow ? .max : low.value + 65_535)
    }

    /// The words of the code that many after the first: only their end counts on.
    private static func adding(_ steps: UInt32, to words: [UInt8]) -> [UInt8] {
        var words = words, rest = steps, index = words.count - 1
        while rest > 0, index >= 0 {
            let sum = UInt32(words[index]) + rest & 0xFF
            rest = rest >> 8 + sum >> 8
            words[index] = UInt8(sum & 0xFF)
            index -= 1
        }
        return words
    }

    private static func text(_ words: [UInt8]) -> String? {
        // One byte is not as it should be, but is there.
        guard words.count > 1 else { return words.first.map { String(Unicode.Scalar($0)) } }
        return String(bytes: words, encoding: .utf16BigEndian)
    }

    private static func tokens(_ bytes: [UInt8]) -> [Token] {
        var tokens: [Token] = [], index = 0
        func isEnd(_ byte: UInt8) -> Bool { byte <= 32 || "<>[]()/%{}".utf8.contains(byte) }
        while index < bytes.count {
            let byte = bytes[index]
            index += 1
            switch byte {
            case UInt8(ascii: "%"): while index < bytes.count, bytes[index] != 10, bytes[index] != 13 { index += 1 }
            case UInt8(ascii: "["): tokens.append(.listStart)
            case UInt8(ascii: "]"): tokens.append(.listEnd)
            case UInt8(ascii: "<"):
                if index < bytes.count, bytes[index] == UInt8(ascii: "<") { index += 1; continue }
                var digits: [UInt8] = []
                while index < bytes.count, bytes[index] != UInt8(ascii: ">") {
                    if let digit = Character(Unicode.Scalar(bytes[index])).hexDigitValue { digits.append(UInt8(digit)) }
                    index += 1
                }
                index += 1
                if digits.count % 2 == 1 { digits.append(0) }
                tokens.append(.code(stride(from: 0, to: digits.count, by: 2).map { digits[$0] << 4 | digits[$0 + 1] }))
            case let byte where isEnd(byte) && byte != UInt8(ascii: "/"): break
            default:
                let start = index - 1
                while index < bytes.count, !isEnd(bytes[index]) { index += 1 }
                let word = String(decoding: bytes[start..<index], as: UTF8.self)
                tokens.append(Int(word).map(Token.number) ?? .word(word))
            }
        }
        return tokens
    }
}
#endif
