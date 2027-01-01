import CryptoKit
import XCTest
@testable import KaruwazaPDF

/// How stamps look and are kept: a change that is not meant to touch them must leave these values alone.
@MainActor
final class StampBaselineTests: XCTestCase {
    /// A frame with a cross in it, made without a font, as fonts may change with the system.
    private static let side = 128
    private static let covered: [UInt8] = (0..<side * side).map { index in
        let x = index % side, y = index / side
        guard (9..<119).contains(x), (9..<119).contains(y) else { return 0 }
        return x < 20 || y < 20 || x > 107 || y > 107 || abs(x - 64) < 8 || abs(y - 64) < 8 ? 255 : 0
    }

    private func digest(_ pixels: [UInt8]) -> String {
        SHA256.hash(data: pixels).prefix(6).map { String(format: "%02x", $0) }.joined()
    }

    /// Every material gives the same pixels as before for the same face and pressing.
    func testInkIsTheSameAsBefore() {
        let before: [(Seal.Material, Int, String)] = [
            (.stone, 1, "d95bfbf0625c"), (.boxwood, 1, "530e9af387e6"), (.boxwood, 3, "e37f9a3d4525"),
            (.buffaloHorn, 2, "ebf7ae9dfff5"), (.rubber, 1, "5df67a973a85"),
        ]
        for (material, nthPressing, expected) in before {
            let ink = SealInk(ink: .vermilion, material: material, nthPressing: nthPressing, press: InkPress(), faceSeed: 1, pressing: 1)
            XCTAssertEqual(digest(ink.press(SealFace(side: Self.side, covered: Self.covered))), expected, "\(material), \(nthPressing)")
        }
    }

    /// The face is what is cut into the stamp: neither the ink nor the pressing changes it, the date does.
    func testFaceDoesNotDependOnThePressing() throws {
        let day = Date(timeIntervalSince1970: 1_798_700_000)
        var seal = Seal()
        (seal.shape, seal.organization, seal.wording) = (.roundDateStamp, "みほん商事", "受領")
        let face = try XCTUnwrap(seal.face(on: day))
        XCTAssertEqual(face.covered.count, face.side * face.side)
        XCTAssertTrue(face.covered.contains(255))
        var other = seal
        (other.ink, other.material, other.nthPressing, other.pressing, other.size) = (.indigo, .stone, 3, 77, 40)
        XCTAssertEqual(other.face(on: day), face)
        XCTAssertNotEqual(seal.face(on: day.addingTimeInterval(86400 * 40)), face)
    }

    /// What is left to chance comes from the impression, and the stamp stays as it was kept.
    func testChanceBelongsToTheImpression() throws {
        var seal = Seal()
        seal.text = "見本"
        func pixels(_ impression: StampImpression) throws -> Data { try XCTUnwrap(impression.picture()?.dataProvider?.data as Data?) }
        let day = Date(timeIntervalSince1970: 1_798_700_000)
        let first = StampImpression(seal: seal, date: day, seed: 5)
        XCTAssertEqual(try pixels(first), try pixels(first))
        XCTAssertNotEqual(try pixels(first), try pixels(StampImpression(seal: seal, date: day, seed: 6)))
        XCTAssertEqual(seal.pressed(on: day).seed, seal.pressing)
        seal.pressing = 5
        XCTAssertEqual(try pixels(seal.pressed(on: day)), try pixels(first))
    }

    /// Wax is not ink, and stays as it is.
    func testWaxIsTheSameAsBefore() {
        let pixels = Self.covered.withUnsafeBufferPointer { Wax(color: .red, pressing: 1).press($0, side: Self.side) }
        XCTAssertEqual(digest(pixels), "7d3fe9fcd077")
    }

    /// The names in the kept files, which an earlier version has to find.
    func testKeptNamesAreTheSameAsBefore() throws {
        let kept = try XCTUnwrap(JSONSerialization.jsonObject(with: JSONEncoder().encode(Seal())) as? [String: Any])
        let names: Set = ["id", "madeAt", "shape", "text", "ringText", "ink", "texture", "material", "nthPressing", "organization", "wording", "dateStyle",
                          "initials", "waxDesign", "waxColor", "pressing", "size"]
        XCTAssertTrue(names.isSubset(of: Set(kept.keys)), "missing: \(names.subtracting(kept.keys))")
        XCTAssertEqual(Seal.Shape.allCases.map(\.rawValue), ["square", "round", "roundDateStamp", "rectangularDateStamp", "waxSeal", "custom"])
        XCTAssertEqual(Seal.Material.allCases.map(\.rawValue), ["stone", "resin", "boxwood", "rubber"])
        XCTAssertEqual(Seal.Ink.allCases.map(\.rawValue), ["vermilion", "blue", "black"])
        XCTAssertEqual(FillInPicture.Kind.seal.markerKey.rawValue, "/KaruwazaSeal")
    }
}
