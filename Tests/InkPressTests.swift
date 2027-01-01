import XCTest
@testable import KaruwazaPDF

/// How a stamp is pressed (InkPress and SealInk in SealInk.swift).
@MainActor
final class InkPressTests: XCTestCase {
    private static let side = 128
    /// A face that is covered all over.
    private static let full = [UInt8](repeating: 255, count: side * side)

    private func ink(_ press: InkPress, material: Seal.Material = .boxwood, nthPressing: Int = 2) -> [Double] {
        let ink = SealInk(ink: .black, material: material, nthPressing: nthPressing, press: press, faceSeed: 5, pressing: 3, width: 9)
        let pixels = ink.press(SealFace(side: Self.side, covered: Self.full))
        return stride(from: 3, to: pixels.count, by: 4).map { Double(pixels[$0]) / 255 }
    }

    private func total(_ ink: [Double], where isCounted: (_ x: Int, _ y: Int) -> Bool = { _, _ in true }) -> Double {
        ink.indices.reduce(0) { $0 + (isCounted($1 % Self.side, $1 / Self.side) ? ink[$1] : 0) }
    }

    /// Nothing without pressure, and never less with more of it.
    func testMorePressurePrintsMore() {
        for material in Seal.Material.allCases {
            let printed = stride(from: 0.0, through: 2, by: 0.25).map { total(ink(InkPress(pressure: $0), material: material)) }
            XCTAssertEqual(printed[0], 0, "\(material)")
            XCTAssertTrue(zip(printed, printed.dropFirst()).allSatisfy(<=), "\(material): \(printed)")
            XCTAssertGreaterThan(printed[8], printed[2] * 1.3, "\(material)")
        }
    }

    /// The side it leans to is darker, up being up.
    func testItIsDarkerWhereItIsPressedHarder() {
        let middle = Self.side / 2
        for material in Seal.Material.allCases {
            var press = InkPress(pressure: 0.8)
            press.setLean(strength: 0.5, direction: 0)
            let right = ink(press, material: material)
            XCTAssertGreaterThan(total(right) { x, _ in x >= middle }, total(right) { x, _ in x < middle } * 1.2, "\(material)")
            press.setLean(strength: 0.5, direction: 90)
            let up = ink(press, material: material)
            XCTAssertGreaterThan(total(up) { _, y in y < middle }, total(up) { _, y in y >= middle } * 1.2, "\(material)")
        }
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
        XCTAssertEqual(InkPress(pressure: -3, lean: SIMD2(9, 0)).limited, InkPress(pressure: 0, lean: SIMD2(1, 0)))
    }

    /// Left alone it is pressed close to the usual, a little differently each time; set by hand it stays.
    func testUsualPressIsLeftToChance() {
        let presses = (1...200).map { InkPress.usual(pressing: $0 &* 7_919) }
        XCTAssertTrue(presses.allSatisfy { (0.95...1.05).contains($0.pressure) && (0.03...0.15).contains($0.leanStrength) })
        XCTAssertNotEqual(presses[0], presses[1])
        XCTAssertEqual(InkPress.usual(pressing: 9), InkPress.usual(pressing: 9))
    }

    /// What was set by hand is kept with the stamp, in a form earlier versions read too.
    func testPressIsKept() throws {
        var seal = Seal()
        let before = try JSONEncoder().encode(seal)
        XCTAssertFalse(String(decoding: before, as: UTF8.self).contains("inkPress"))
        XCTAssertNil(try JSONDecoder().decode(Seal.self, from: before).inkPress)
        seal.inkPress = InkPress(pressure: 0.7, lean: SIMD2(0.1, -0.2))
        let kept = try JSONEncoder().encode(seal)
        XCTAssertEqual(try JSONDecoder().decode(Seal.self, from: kept), seal)
        XCTAssertTrue(String(decoding: kept, as: UTF8.self).contains(#""inkAmount":1"#))
        // One with more set by hand than there is now keeps how it was pressed.
        let earlier = Data(#"{"inkAmount":1.2,"pressure":0.9,"lean":[0.1,0],"edgeInk":1}"#.utf8)
        XCTAssertEqual(try JSONDecoder().decode(InkPress.self, from: earlier), InkPress(pressure: 0.9, lean: SIMD2(0.1, 0)))
    }
}
