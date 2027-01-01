import PDFKit
import XCTest
@testable import KaruwazaPDF

/// Pressing a kept stamp on the pages, once or again and again (StampInHand.swift).
@MainActor
final class StampInHandTests: XCTestCase {
    private func stamp(_ material: Seal.Material = .boxwood, _ shape: Seal.Shape = .square) -> Seal {
        var seal = Seal()
        (seal.shape, seal.material, seal.text, seal.initials) = (shape, material, "見本", "A")
        return seal
    }

    /// How much ink a placed stamp leaves on its page, by the darkness around it.
    private func ink(_ annotation: PDFAnnotation) throws -> Double {
        let bounds = annotation.bounds, scale: CGFloat = 3
        let context = try XCTUnwrap(CGContext(data: nil, width: Int(bounds.width * scale), height: Int(bounds.height * scale), bitsPerComponent: 8,
                                              bytesPerRow: 0, space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.none.rawValue))
        context.setFillColor(gray: 1, alpha: 1)
        context.fill(CGRect(x: 0, y: 0, width: context.width, height: context.height))
        context.scaleBy(x: scale, y: scale)
        context.translateBy(x: -bounds.minX, y: -bounds.minY)
        annotation.draw(with: .mediaBox, in: context)
        let pixels = try XCTUnwrap(context.data).assumingMemoryBound(to: UInt8.self)
        // Without the bytes that fill up each row.
        return (0..<context.width * context.height).reduce(0) {
            $0 + 255 - Double(pixels[$1 / context.width * context.bytesPerRow + $1 % context.width])
        }
    }

    private func press(_ model: ViewerModel, _ undoManager: UndoManager, at point: CGPoint) throws {
        let page = try XCTUnwrap(model.document.page(at: 0))
        Fixtures.asOneStep(undoManager) { model.fillIn(on: page, from: point, to: point) }
    }

    /// Once: it goes where the page is pressed, can be moved at once, and the stamp is put down.
    func testOncePressesWhereThePageIsPressed() throws {
        let (model, undoManager) = Fixtures.model(for: Fixtures.document(pages: [{ _ in }]), mode: .viewing)
        let page = try XCTUnwrap(model.document.page(at: 0))
        model.pickUp(StampInHand(stamp(), mode: .once))
        XCTAssertEqual(model.annotationTool, .seal)
        XCTAssertTrue(page.annotations.isEmpty, "it waits for its place")
        try press(model, undoManager, at: CGPoint(x: 100, y: 90))
        let placed = try XCTUnwrap(page.annotations.first)
        XCTAssertEqual(placed.bounds.midX, 100, accuracy: 0.5)
        XCTAssertEqual(placed.bounds.midY, 90, accuracy: 0.5)
        XCTAssertEqual(model.annotationTool, .selectAnnotation)
        XCTAssertTrue(model.selectedAnnotation?.annotation === placed)
        XCTAssertNil(model.stampInHand)
        XCTAssertEqual(undoManager.undoActionName, String(localized: "Add Stamp"))
    }

    /// Continuously: fainter each time down to the fourth, until it is inked. Undo takes back a print, not the ink.
    func testContinuousPressingsGetFainter() throws {
        let (model, undoManager) = Fixtures.model(for: Fixtures.document(pages: [{ _ in }]), mode: .viewing)
        let page = try XCTUnwrap(model.document.page(at: 0))
        model.pickUp(StampInHand(stamp(), mode: .continuous))
        for (count, next) in [2, 3, 4, 4, 4].enumerated() {
            try press(model, undoManager, at: CGPoint(x: 60 + CGFloat(count) * 5, y: 90))
            XCTAssertEqual(page.annotations.count, count + 1)
            XCTAssertEqual(model.stampInHand?.seal.nthPressing, next)
            XCTAssertEqual(model.annotationTool, .seal, "it stays in the hand")
        }
        let prints = try page.annotations.map(ink)
        XCTAssertTrue(zip(prints, prints.dropFirst()).prefix(3).allSatisfy { $0 > $1 * 1.5 }, "\(prints)")
        XCTAssertEqual(prints[4] / prints[3], 1, accuracy: 0.5, "as faint as the fourth")

        undoManager.undo()
        XCTAssertEqual(page.annotations.count, 4)
        XCTAssertEqual(model.stampInHand?.seal.nthPressing, 4)
        model.inkStamp()
        XCTAssertNil(model.pictureToPlace, "the faint one is not shown for the next")
        try press(model, undoManager, at: CGPoint(x: 100, y: 90))
        XCTAssertEqual(try ink(try XCTUnwrap(page.annotations.last)) / prints[0], 1, accuracy: 0.15, "as the first")

        model.annotationTool = .check
        XCTAssertNil(model.stampInHand, "another tool puts it down")
    }

    /// Rubber holds its own ink and wax is not ink: both stay as they are, and there is nothing to ink.
    func testRubberAndWaxDoNotGetFainter() throws {
        for seal in [stamp(.rubber), stamp(.boxwood, .waxSeal), stamp(.boxwood, .roundDateStamp)] {
            let (model, undoManager) = Fixtures.model(for: Fixtures.document(pages: [{ _ in }]), mode: .viewing)
            model.pickUp(StampInHand(seal, mode: .continuous))
            let seed = try XCTUnwrap(model.stampInHand?.seed)
            try press(model, undoManager, at: CGPoint(x: 100, y: 90))
            XCTAssertEqual(model.stampInHand?.seal.nthPressing, 1)
            XCTAssertEqual(model.stampInHand?.runsOutOfInk, false)
            XCTAssertNotEqual(model.stampInHand?.seed, seed, "no two are alike")
        }
    }

    /// Where annotations are forbidden, each pressing becomes part of the page, and the stamp stays as well.
    func testContinuousPressingsIntoThePage() throws {
        let (model, undoManager, file) = try Fixtures.open(RestrictedFixture.allowingContentChanges)
        XCTAssertEqual(model.fillInPlacement, .page)
        model.pickUp(StampInHand(stamp(), mode: .continuous))
        for next in [2, 3] {
            let before = try XCTUnwrap(file.pdf.page(at: 0))
            try press(model, undoManager, at: CGPoint(x: 100, y: 90))
            XCTAssertFalse(file.pdf.page(at: 0) === before, "the page was drawn again")
            XCTAssertEqual(file.pdf.page(at: 0)?.annotations.count, 0)
            XCTAssertEqual(model.stampInHand?.seal.nthPressing, next)
            XCTAssertEqual(model.annotationTool, .seal)
        }
        XCTAssertNil(model.editFailure)
    }

    /// Once is always freshly inked, and nothing is picked up where nothing can be filled in.
    func testModeAndPermission() throws {
        let (model, undoManager) = Fixtures.model(for: Fixtures.document(pages: [{ _ in }]), mode: .viewing)
        model.pickUp(StampInHand(stamp(), mode: .continuous))
        try press(model, undoManager, at: CGPoint(x: 100, y: 90))
        model.setStampPressingMode(.once)
        XCTAssertEqual(model.stampInHand?.seal.nthPressing, 1)
        try press(model, undoManager, at: CGPoint(x: 100, y: 90))
        XCTAssertNil(model.stampInHand)

        let (editing, _) = Fixtures.model(for: Fixtures.document(pages: [{ _ in }]), mode: .editing)
        editing.pickUp(StampInHand(stamp(), mode: .once))
        XCTAssertNil(editing.stampInHand)
        XCTAssertEqual(editing.annotationTool, .selectText)
    }

    /// For those who cannot point at a place.
    func testPressingInTheMiddle() throws {
        let (model, undoManager) = Fixtures.model(for: Fixtures.document(pages: [{ _ in }]), mode: .viewing)
        let page = try XCTUnwrap(model.document.page(at: 0))
        model.pickUp(StampInHand(stamp(), mode: .once))
        Fixtures.asOneStep(undoManager) { model.pressStampInTheMiddle() }
        XCTAssertEqual(try XCTUnwrap(page.annotations.first).bounds.midX, page.shownArea.midX, accuracy: 0.5)
    }
}
