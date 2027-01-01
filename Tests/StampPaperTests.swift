import XCTest
@testable import KaruwazaPDF

/// The paper a stamp is pressed on (StampPaper and SealInk in SealInk.swift).
@MainActor
final class StampPaperTests: XCTestCase {
    private static let side = 128
    private static let full = [UInt8](repeating: 255, count: side * side)
    /// A square in the middle, with room around it for ink to creep into.
    private static let square: [UInt8] = (0..<side * side).map {
        (44..<84).contains($0 % side) && (44..<84).contains($0 / side) ? 255 : 0
    }

    private func ink(_ paper: StampPaper, on face: [UInt8] = full, texture: Seal.Texture = .even, pressure: Double = 1,
                     fibers: Double? = nil, width: Double = 9) -> [Double] {
        let ink = SealInk(ink: .black, texture: texture, pressing: 3, isRound: false, press: InkPress(pressure: pressure),
                          paper: paper, fiberDirection: fibers, width: width)
        let pixels = face.withUnsafeBufferPointer { ink.press($0, side: Self.side) }
        return stride(from: 3, to: pixels.count, by: 4).map { Double(pixels[$0]) / 255 }
    }

    private func sum(_ ink: [Double], where isCounted: (_ x: Int, _ y: Int) -> Bool = { _, _ in true }) -> Double {
        ink.indices.reduce(0) { $0 + (isCounted($1 % Self.side, $1 / Self.side) ? ink[$1] : 0) }
    }

    /// The share of the face that took hardly any ink.
    private func bare(_ roughness: Double, pressure: Double) -> Double {
        let ink = ink(StampPaper(roughness: roughness, bleeding: 0), pressure: pressure)
        return Double(ink.count { $0 < 0.1 }) / Double(ink.count)
    }

    func testRoughPaperIsTouchedLessAndPressureHelps() {
        XCTAssertEqual(bare(0, pressure: 0.5), 0, "smooth paper is touched all over")
        let byRoughness = [0, 0.5, 1, 1.5, 2].map { bare($0, pressure: 0.7) }
        XCTAssertTrue(zip(byRoughness, byRoughness.dropFirst()).allSatisfy(<=), "\(byRoughness)")
        XCTAssertGreaterThan(byRoughness[4], 0.05)
        let byPressure = [0.4, 0.7, 1, 1.5, 2].map { bare(1.5, pressure: $0) }
        XCTAssertTrue(zip(byPressure, byPressure.dropFirst()).allSatisfy(>=), "\(byPressure)")
        XCTAssertGreaterThan(byPressure[0], byPressure[4])
    }

    /// The hollows belong to the paper: on a seal twice as wide there are more of them, not larger ones.
    func testHollowsHaveTheirSizeOnPaper() {
        func changes(_ width: Double) -> Int {
            let ink = ink(StampPaper(roughness: 2, bleeding: 0), pressure: 0.7, width: width)
            return ink.indices.dropFirst().count { $0 % Self.side != 0 && (ink[$0] < 0.1) != (ink[$0 - 1] < 0.1) }
        }
        XCTAssertGreaterThan(changes(24), changes(6) * 2)
    }

    /// Ink creeps beyond the edges, further with more bleeding, and further along the fibers than across.
    func testInkCreepsAlongTheFibers() {
        func outside(_ bleeding: Double, fibers: Double) -> (beside: Double, above: Double) {
            let ink = ink(StampPaper(roughness: 0, bleeding: bleeding), on: Self.square, fibers: fibers)
            return (sum(ink) { x, y in !(44..<84).contains(x) && (44..<84).contains(y) },
                    sum(ink) { x, y in (44..<84).contains(x) && !(44..<84).contains(y) })
        }
        XCTAssertEqual(outside(0, fibers: 0).beside, 0)
        let some = outside(1, fibers: 0), much = outside(2, fibers: 0), turned = outside(2, fibers: 90)
        XCTAssertGreaterThan(some.beside, 0)
        XCTAssertGreaterThan(much.beside, some.beside * 1.5)
        XCTAssertGreaterThan(much.beside, much.above * 1.5)
        XCTAssertGreaterThan(turned.above, turned.beside * 1.5)
        // No ink without a stamp near it.
        XCTAssertEqual(sum(ink(StampPaper(roughness: 0, bleeding: 2), on: Self.square)) { x, y in x < 24 || y < 24 }, 0)
    }

    func testPaperIsKeptAndLimited() throws {
        var seal = Seal()
        XCTAssertNil(try JSONDecoder().decode(Seal.self, from: JSONEncoder().encode(seal)).paper)
        XCTAssertEqual(seal.usedPaper, StampPaper())
        seal.paper = StampPaper(roughness: 0.4, bleeding: 1.7)
        XCTAssertEqual(try JSONDecoder().decode(Seal.self, from: JSONEncoder().encode(seal)), seal)
        XCTAssertEqual(StampPaper(roughness: -1, bleeding: 90).limited, StampPaper(roughness: 0, bleeding: 2))
    }

    /// Each pressing of a kept stamp can be another one; what has nothing left to chance stays the same.
    func testEachPressingDiffersWhereChanceHasAPart() throws {
        var seal = Seal()
        seal.text = "見本"
        func pixels(_ seed: UInt32) throws -> Data { try XCTUnwrap(FillInPicture.seal(seal, seed: seed)?.image.dataProvider?.data as Data?) }
        XCTAssertTrue(seal.isLeftToChance)
        XCTAssertNotEqual(try pixels(8), try pixels(9))
        XCTAssertEqual(try pixels(8), try pixels(8))
        seal.texture = .even
        XCTAssertFalse(seal.isLeftToChance)
        XCTAssertEqual(try pixels(8), try pixels(9))
        seal.paper = StampPaper(roughness: 0, bleeding: 1)
        XCTAssertTrue(seal.isLeftToChance)
        XCTAssertNotEqual(try pixels(8), try pixels(9))
    }
}
