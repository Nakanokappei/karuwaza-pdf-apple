import XCTest
@testable import KaruwazaPDF

/// Ink that gathers at the edges of the lines, and the presets of the textures (SealInk.swift).
@MainActor
final class EdgeInkTests: XCTestCase {
    private static let side = 128
    /// Wide and narrow bars, a half covered column beside each, as at the edge of a drawn line.
    private static let face: [Float] = (0..<side * side).map { index in
        let x = index % side, y = index / side
        guard (8..<120).contains(y) else { return 0 }
        if (16..<56).contains(x) || (80..<88).contains(x) { return 1 }
        return x == 56 || x == 88 ? 0.5 : 0
    }

    private func gathered(_ edgeInk: Float, amounts: [Float]) -> [Float] {
        SealInk.gatheredAtEdges(amounts, face: Self.face, edgeInk: edgeInk, pixelsPerMm: 12, side: Self.side)
    }

    /// The ink only moves: there is as much on the face as before, also where it lay unevenly.
    func testThereIsNotMoreInk() {
        let amounts = (0..<Self.side * Self.side).map { 0.4 + Float($0 % Self.side) / Float(Self.side) }
        func sum(_ amounts: [Float]) -> Double { amounts.indices.reduce(0) { $0 + Double(amounts[$1] * Self.face[$1]) } }
        for edgeInk: Float in [0, 0.5, 1, 2] {
            let gathered = gathered(edgeInk, amounts: amounts)
            XCTAssertEqual(sum(gathered), sum(amounts), accuracy: sum(amounts) * 0.001, "\(edgeInk)")
            XCTAssertTrue(gathered.allSatisfy { $0 >= 0 })
        }
    }

    /// The rim gets darker and the middle of the line lighter, the more so the more gathers.
    func testItGathersAtTheEdges() {
        let even = [Float](repeating: 1, count: Self.side * Self.side), row = 64 * Self.side
        let some = gathered(1, amounts: even), much = gathered(2, amounts: even)
        XCTAssertEqual(gathered(0, amounts: even), even)
        XCTAssertGreaterThan(some[row + 16], 1.1)
        XCTAssertLessThan(some[row + 36], 1)
        XCTAssertGreaterThan(much[row + 16], some[row + 16])
        XCTAssertLessThan(much[row + 36], some[row + 36])
        // Both edges of a line alike.
        XCTAssertEqual(some[row + 16], some[row + 55], accuracy: 0.1)
    }

    /// Where no edge is near there is nothing to gather at.
    func testAFaceWithoutEdgesStaysEven() {
        let full = [Float](repeating: 1, count: Self.side * Self.side)
        XCTAssertEqual(SealInk.gatheredAtEdges(full, face: full, edgeInk: 2, pixelsPerMm: 12, side: Self.side), full)
    }

    /// Stamps kept before ink gathered at the edges, with ink and pressure set by hand, are still read.
    func testEdgeInkIsKeptAndLimited() throws {
        let before = Data(#"{"inkAmount":1.2,"pressure":0.9,"lean":[0.1,0]}"#.utf8)
        XCTAssertEqual(try JSONDecoder().decode(InkPress.self, from: before), InkPress(inkAmount: 1.2, pressure: 0.9, lean: SIMD2(0.1, 0)))
        let press = InkPress(edgeInk: 1.3)
        XCTAssertEqual(try JSONDecoder().decode(InkPress.self, from: JSONEncoder().encode(press)), press)
        XCTAssertEqual(InkPress(edgeInk: 9).limited.edgeInk, 2)
    }

    /// The sheet's sliders start where the preset is, and the lean keeps its strength whichever way it goes.
    func testTexturesArePresets() {
        for texture in Seal.Texture.allCases {
            let preset = InkPreset.preset(for: texture), used = InkPress.usual(for: texture, pressing: 9)
            XCTAssertEqual(used.leanStrength, preset.press.leanStrength, accuracy: 0.0001)
            XCTAssertEqual([used.inkAmount, used.pressure, used.edgeInk], [preset.press.inkAmount, preset.press.pressure, preset.press.edgeInk])
            XCTAssertEqual(StampPaper.usual(for: texture), preset.paper)
            XCTAssertEqual(preset.isEven, texture == .even)
        }
    }
}
