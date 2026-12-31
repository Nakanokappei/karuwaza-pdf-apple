import XCTest
@testable import KaruwazaPDF

/// How much ink a stamp has and how it is pressed (InkPress and SealInk in SealInk.swift).
@MainActor
final class InkPressTests: XCTestCase {
    private static let side = 128
    /// A face that is covered all over.
    private static let full = [UInt8](repeating: 255, count: side * side)
    /// Bars with gaps between them, for ink to run into.
    private static let bars: [UInt8] = (0..<side * side).map { ($0 % side) % 16 < 8 ? 255 : 0 }

    private func ink(_ press: InkPress?, on face: [UInt8] = full, texture: Seal.Texture = .natural, seed: UInt32 = 3) -> [Double] {
        let ink = SealInk(ink: .black, texture: texture, pressing: seed, isRound: false, press: press, width: 18)
        let pixels = face.withUnsafeBufferPointer { ink.press($0, side: Self.side) }
        return stride(from: 3, to: pixels.count, by: 4).map { Double(pixels[$0]) / 255 }
    }

    private func total(_ ink: [Double], where isCounted: (_ x: Int, _ y: Int) -> Bool = { _, _ in true }) -> Double {
        ink.indices.reduce(0) { $0 + (isCounted($1 % Self.side, $1 / Self.side) ? ink[$1] : 0) }
    }

    func testNothingIsPrintedWithoutInkOrPressure() {
        for texture in Seal.Texture.allCases {
            XCTAssertEqual(total(ink(InkPress(inkAmount: 0), texture: texture)), 0, "\(texture)")
            XCTAssertEqual(total(ink(InkPress(pressure: 0), texture: texture)), 0, "\(texture)")
        }
    }

    /// More ink and more pressure never print less, with the same spots.
    func testMoreInkAndPressurePrintMore() {
        for texture in Seal.Texture.allCases {
            let amounts = stride(from: 0.0, through: 2, by: 0.25)
            let byInk = amounts.map { total(ink(InkPress(inkAmount: $0), on: Self.bars, texture: texture)) }
            let byPressure = amounts.map { total(ink(InkPress(pressure: $0), on: Self.bars, texture: texture)) }
            for printed in [byInk, byPressure] {
                XCTAssertTrue(zip(printed, printed.dropFirst()).allSatisfy(<=), "\(texture): \(printed)")
                XCTAssertGreaterThan(printed[8], printed[1] * 1.5, "\(texture)")
            }
        }
    }

    /// Usual ink stays on the face; too much of it runs into the gaps.
    func testTooMuchInkRunsOutOfTheEdges() {
        func inGaps(_ press: InkPress) -> Double { total(ink(press, on: Self.bars, texture: .even)) { x, _ in x % 16 >= 8 } }
        XCTAssertEqual(inGaps(InkPress()), 0)
        XCTAssertGreaterThan(inGaps(InkPress(inkAmount: 2, pressure: 1.5)), 100)
    }

    /// Without a lean every side is as dark; with one, the side it points to is darker, up being up.
    func testItIsDarkerWhereItIsPressedHarder() {
        let middle = Self.side / 2
        func halves(_ press: InkPress) -> (right: Double, left: Double, top: Double, bottom: Double) {
            let ink = ink(press, texture: .even)
            return (total(ink) { x, _ in x >= middle }, total(ink) { x, _ in x < middle },
                    total(ink) { _, y in y < middle }, total(ink) { _, y in y >= middle })
        }
        let even = halves(InkPress())
        XCTAssertEqual(even.right, even.left, accuracy: 0.001)
        XCTAssertEqual(even.top, even.bottom, accuracy: 0.001)
        var press = InkPress(pressure: 0.6)
        press.setLean(strength: 0.5, direction: 0)
        XCTAssertGreaterThan(halves(press).right, halves(press).left * 1.2)
        press.setLean(strength: 0.5, direction: 90)
        XCTAssertGreaterThan(halves(press).top, halves(press).bottom * 1.2)
        press.setLean(strength: 0.5, direction: 180)
        XCTAssertGreaterThan(halves(press).left, halves(press).right * 1.2)
    }

    func testLeanAsStrengthAndDirection() {
        var press = InkPress()
        XCTAssertEqual(press.leanStrength, 0)
        for direction in stride(from: 0.0, to: 360, by: 45) {
            press.setLean(strength: 0.4, direction: direction)
            XCTAssertEqual(press.leanStrength, 0.4, accuracy: 0.0001)
            XCTAssertEqual(cos(press.leanDirection * .pi / 180), cos(direction * .pi / 180), accuracy: 0.0001)
            XCTAssertEqual(sin(press.leanDirection * .pi / 180), sin(direction * .pi / 180), accuracy: 0.0001)
        }
        press.setLean(strength: 7, direction: 10)
        XCTAssertEqual(press.leanStrength, 1, accuracy: 0.0001)
        // Never less than no pressure, however far it leans.
        XCTAssertEqual(InkPress(pressure: 0.2, lean: SIMD2(1, 0)).pressure(at: SIMD2(-1, 0)), 0)
        let limited = InkPress(inkAmount: 50, pressure: -3, lean: SIMD2(9, 0)).limited
        XCTAssertEqual(limited, InkPress(inkAmount: 2, pressure: 0, lean: SIMD2(1, 0)))
    }

    /// What was set by hand is kept with the stamp; one kept before has none and looks as its texture does.
    func testInkAndPressureAreKept() throws {
        var seal = Seal()
        let before = try JSONEncoder().encode(seal)
        XCTAssertFalse(String(decoding: before, as: UTF8.self).contains("inkPress"))
        XCTAssertNil(try JSONDecoder().decode(Seal.self, from: before).inkPress)
        XCTAssertEqual(seal.usedInkPress, .usual(for: .natural, pressing: 1))
        seal.inkPress = InkPress(inkAmount: 1.4, pressure: 0.7, lean: SIMD2(0.1, -0.2))
        XCTAssertEqual(try JSONDecoder().decode(Seal.self, from: JSONEncoder().encode(seal)), seal)
        // The usual settings set by hand print the same.
        let usual = InkPress.usual(for: .faint, pressing: 3)
        XCTAssertEqual(ink(usual, texture: .faint), ink(nil, texture: .faint))
    }
}
