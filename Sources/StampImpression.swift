import CoreGraphics
import Foundation

// One pressing of a stamp. A kept stamp (Seal.swift) says what is cut into it; here is what
// belongs to the one time it is pressed, and how the two become a picture:
//
//   Seal → its face on a day (SealFace) → ink or wax on paper → the picture placed on a page
//
// The face knows nothing of ink, and what turns it into ink knows nothing of the kinds of stamps.

/// The face of a stamp (印面): what is cut into it, without any ink. The same stamp has the same face
/// each time it is pressed, but for the date on a date stamp.
struct SealFace: Equatable, Sendable {
    /// The width and height of the square it is drawn in, in pixels.
    let side: Int
    /// How much of each pixel the face covers, 0 to 255, in rows from the top.
    let covered: [UInt8]
    /// Where the characters of the date are, for a date stamp: they are on parts of their own.
    var dateCharacters: [DateCharacter] = []

    struct DateCharacter: Equatable, Sendable {
        let character: Character
        /// In pixels from the top left.
        let area: CGRect
    }
}

/// A stamp pressed once: the stamp, the date it shows, and what is left to chance. The same values
/// always give the same picture.
struct StampImpression: Sendable {
    let seal: Seal
    /// What a date stamp says; the others show no date.
    let date: Date
    /// Picks where the ink is thin, or how the wax ran.
    let seed: UInt32

    /// The picture, with a transparent background. It takes a moment; the sheet draws it off the
    /// main thread. Nil without the memory for it.
    func picture() -> CGImage? {
        guard let face = seal.face(on: date) else { return nil }
        let side = face.side, shape = seal.shape
        var pixels = shape == .waxSeal
            ? face.covered.withUnsafeBufferPointer { Wax(color: seal.waxColor, pressing: seed).press($0, side: side) }
            : SealInk(ink: seal.ink, material: seal.usedMaterial, nthPressing: seal.nthPressing, press: seal.inkPress ?? .usual(pressing: seed),
                      faceSeed: seal.faceSeed, pressing: seed, isRound: shape == .round, width: seal.size).press(face)
        // A shape that is not square is in the middle of the square; what is empty around it is left out.
        let part = seal.extentInSquare
        let width = Int((CGFloat(side) * part.width).rounded()), height = Int((CGFloat(side) * part.height).rounded())
        let above = (side - height) / 2, left = (side - width) / 2
        pixels = width == side ? Array(pixels[above * side * 4..<(above + height) * side * 4])
            : (above..<above + height).flatMap { pixels[($0 * side + left) * 4..<($0 * side + left + width) * 4] }
        // The color is not multiplied by the alpha, which no bitmap context can hold but an image can:
        // it then stays the same over large areas and takes little room in the PDF.
        guard let provider = CGDataProvider(data: Data(pixels) as CFData) else { return nil }
        return CGImage(width: width, height: height, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: width * 4,
                       space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.last.rawValue),
                       provider: provider, decode: nil, shouldInterpolate: true, intent: .defaultIntent)
    }
}
