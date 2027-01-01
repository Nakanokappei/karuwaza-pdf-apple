import XCTest
@testable import KaruwazaPDF

/// What a stamp is cut from, and which pressing it is since it was inked (Seal.Material, SealInk.swift).
@MainActor
final class StampMaterialTests: XCTestCase {
    private static let day = Date(timeIntervalSince1970: 1_798_700_000)

    private func stamp(_ material: Seal.Material, _ nthPressing: Int = 1, shape: Seal.Shape = .square,
                       id: String = "11111111-2222-3333-4444-555555555555") -> Seal {
        var seal = Seal()
        (seal.id, seal.shape, seal.material, seal.nthPressing) = (UUID(uuidString: id)!, shape, material, nthPressing)
        (seal.text, seal.organization, seal.wording) = ("見本之印", "みほん商事", "受領")
        return seal
    }

    /// How dark each pixel is, 0 to 1, row after row.
    private func ink(_ seal: Seal, seed: UInt32 = 3, on date: Date = day) throws -> [Double] {
        let data = try XCTUnwrap(seal.picture(on: date, seed: seed)?.dataProvider?.data as Data?)
        return stride(from: 3, to: data.count, by: 4).map { Double(data[$0]) / 255 }
    }

    private func likeness(_ first: [Double], _ second: [Double]) -> Double {
        let count = Double(first.count), means = (first.reduce(0, +) / count, second.reduce(0, +) / count)
        var (both, one, other) = (0.0, 0.0, 0.0)
        for (a, b) in zip(first, second) {
            both += (a - means.0) * (b - means.1)
            one += (a - means.0) * (a - means.0)
            other += (b - means.1) * (b - means.1)
        }
        return both / (one * other).squareRoot()
    }

    /// Dabbed ink gets less with each pressing, boxwood's sooner than buffalo horn's; rubber stays as it is.
    func testInkRunsOutFromOnePressingToTheNext() throws {
        func shares(_ material: Seal.Material) throws -> [Double] {
            let totals = try Seal.nthPressings.map { try ink(stamp(material, $0)).reduce(0, +) }
            return totals.map { $0 / totals[0] }
        }
        for material in [Seal.Material.stone, .boxwood, .buffaloHorn] {
            let shares = try shares(material)
            XCTAssertTrue(zip(shares, shares.dropFirst()).allSatisfy { $0 > $1 * 1.3 }, "\(material): \(shares)")
            XCTAssertGreaterThan(shares[3], 0, "\(material)")
        }
        XCTAssertGreaterThan(try shares(.buffaloHorn)[1], try shares(.boxwood)[1])
        XCTAssertEqual(try ink(stamp(.rubber, 1)), try ink(stamp(.rubber, 4)))
    }

    /// The first pressing of a smooth material closes its lines; stone shows its grain, and rubber is pale and even.
    func testEachMaterialHasItsLook() throws {
        let face = try XCTUnwrap(stamp(.stone).face())
        func inLines(_ material: Seal.Material) throws -> [Double] {
            let ink = try ink(stamp(material))
            // Well inside the lines, where no edge plays a part.
            return ink.indices.filter { index in
                [0, -6, 6, -6 * face.side, 6 * face.side].allSatisfy { face.covered.indices.contains(index + $0) && face.covered[index + $0] == 255 }
            }.map { ink[$0] }
        }
        func share(_ values: [Double], _ isCounted: (Double) -> Bool) -> Double { Double(values.count(where: isCounted)) / Double(values.count) }
        XCTAssertGreaterThan(share(try inLines(.boxwood)) { $0 > 0.75 }, 0.99)
        XCTAssertGreaterThan(share(try inLines(.buffaloHorn)) { $0 > 0.75 }, 0.99)
        XCTAssertGreaterThan(share(try inLines(.stone)) { $0 < 0.15 }, 0.03)
        let rubber = try inLines(.rubber)
        XCTAssertGreaterThan(share(rubber) { (0.15...0.6).contains($0) }, 0.99)
    }

    /// What is thin because of the face is thin at every pressing of this stamp, and elsewhere on another.
    func testLowPlacesBelongToTheStamp() throws {
        let first = try ink(stamp(.buffaloHorn, 3), seed: 3), again = try ink(stamp(.buffaloHorn, 3), seed: 4)
        let other = try ink(stamp(.buffaloHorn, 3, id: "99999999-2222-3333-4444-555555555555"), seed: 3)
        XCTAssertNotEqual(first, again)
        XCTAssertGreaterThan(likeness(first, again), likeness(first, other) + 0.1)
    }

    /// Date stamps are rubber whatever was chosen, and the same characters of a date stand out each time.
    func testCharactersOfTheDateDiffer() throws {
        for shape in [Seal.Shape.roundDateStamp, .rectangularDateStamp] {
            let seal = stamp(.stone, 3, shape: shape), side = Seal.pictureSide
            XCTAssertEqual(seal.usedMaterial, .rubber)
            let characters = try XCTUnwrap(seal.face(on: Self.day)).dateCharacters
            XCTAssertEqual(String(characters.map(\.character)), seal.dateStyle.text(for: Self.day))
            let above = (side - Int((CGFloat(side) * shape.aspect).rounded())) / 2
            func darkness(seed: UInt32) throws -> [Double] {
                let ink = try ink(seal, seed: seed)
                return characters.map { part in
                    var inked: [Double] = []
                    for y in Int(part.area.minY)..<Int(part.area.maxY) {
                        for x in Int(part.area.minX)..<Int(part.area.maxX) where ink[(y - above) * side + x] > 0.1 { inked.append(ink[(y - above) * side + x]) }
                    }
                    return inked.reduce(0, +) / Double(max(1, inked.count))
                }
            }
            let first = try darkness(seed: 3), again = try darkness(seed: 4)
            XCTAssertTrue(first.allSatisfy { $0 > 0.15 }, "\(first)")
            XCTAssertGreaterThan(first.max()!, first.min()! * 1.1, "\(first)")
            XCTAssertLessThan(first.max()!, first.min()! * 1.8, "no character stands out too much: \(first)")
            XCTAssertGreaterThan(likeness(first, again), 0.8)
        }
    }

    // MARK: - Kept before there were materials

    /// Those with a texture become boxwood, a date stamp is rubber, and what else was set is read as it was. The
    /// texture, or the pressing kept later, is no longer part of a stamp: it is freshly inked.
    func testStampsWithATextureAreRead() throws {
        func kept(_ texture: String, shape: String = "square", more: String = "") throws -> Seal {
            try JSONDecoder().decode(Seal.self, from: Data(#"{"id":"11111111-2222-3333-4444-555555555555","ink":"blue","madeAt":100,"pressing":77,"ringText":"","shape":"\#(shape)","size":19,"text":"見本","texture":"\#(texture)"\#(more)}"#.utf8))
        }
        for texture in ["even", "natural", "faint"] {
            let seal = try kept(texture)
            XCTAssertEqual([seal.material == .boxwood, seal.usedMaterial == .boxwood], [true, true])
            XCTAssertEqual(seal.nthPressing, 1, texture)
            XCTAssertEqual(seal.pressing, 77)
            XCTAssertEqual(try kept(texture, shape: "roundDateStamp").usedMaterial, .rubber)
        }
        let byHand = try kept("natural", more: #","inkPress":{"inkAmount":1.4,"pressure":0.7,"lean":[0.1,0.2],"edgeInk":1},"paper":{"roughness":2,"bleeding":0}"#)
        XCTAssertEqual(byHand.inkPress, InkPress(pressure: 0.7, lean: SIMD2(0.1, 0.2)))
        XCTAssertEqual(try kept("even", more: #","material":"stone","nthPressing":3"#).nthPressing, 1)
    }

    /// The reds there were at first become vermilion, blue is indigo, and a color of a later version is not taken for another.
    func testEarlierInkColorsAreRead() throws {
        func ink(_ name: String) throws -> Seal.Ink { try JSONDecoder().decode([Seal.Ink].self, from: Data("[\"\(name)\"]".utf8))[0] }
        for name in ["vermilion", "darkVermilion", "brightVermilion", "orange"] { XCTAssertEqual(try ink(name), .vermilion, name) }
        XCTAssertEqual(try ink("blue"), .indigo)
        XCTAssertEqual(try ink("black"), .black)
        XCTAssertThrowsError(try ink("violet"))
    }

    /// An earlier version still finds the texture it cannot do without, and a stamp that is freshly inked.
    func testEarlierVersionsCanReadWhatIsKept() throws {
        func texture(_ seal: Seal) throws -> String? {
            (try JSONSerialization.jsonObject(with: JSONEncoder().encode(seal)) as? [String: Any])?["texture"] as? String
        }
        XCTAssertEqual(try (1...4).map { try texture(stamp(.stone, $0)) }, ["even", "even", "even", "even"])
        XCTAssertEqual(try texture(stamp(.rubber, 3)), "even")
        for material in Seal.Material.allCases {
            let seal = stamp(material)
            XCTAssertEqual(try JSONDecoder().decode(Seal.self, from: JSONEncoder().encode(seal)), seal)
        }
    }
}
