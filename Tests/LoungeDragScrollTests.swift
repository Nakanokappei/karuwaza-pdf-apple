import XCTest
@testable import KaruwazaPDF

final class LoungeDragScrollTests: XCTestCase {
    private func speed(at y: CGFloat, to bottom: CGFloat = 500) -> CGFloat {
        EdgeScroll.speedPtPerSecond(at: y, from: 100, to: bottom)
    }

    func testNothingMovesAwayFromTheEnds() {
        XCTAssertEqual(speed(at: 300), 0)
        XCTAssertEqual(speed(at: 100 + EdgeScroll.edgePt), 0)
        XCTAssertEqual(speed(at: 500 - EdgeScroll.edgePt), 0)
    }

    func testGoesTowardTheEndItIsHeldAtFasterNearerToIt() {
        XCTAssertLessThan(speed(at: 110), speed(at: 130))
        XCTAssertLessThan(speed(at: 130), 0)
        XCTAssertGreaterThan(speed(at: 490), speed(at: 470))
        XCTAssertGreaterThan(speed(at: 470), 0)
    }

    func testIsFastestAtTheEndAndBeyondIt() {
        for y in [100, 40] as [CGFloat] { XCTAssertEqual(speed(at: y), -EdgeScroll.fastestPtPerSecond) }
        for y in [500, 560] as [CGFloat] { XCTAssertEqual(speed(at: y), EdgeScroll.fastestPtPerSecond) }
    }

    func testAVeryLowListStillHasAPlaceWhereNothingMoves() {
        XCTAssertEqual(speed(at: 120, to: 140), 0)
        XCTAssertEqual(speed(at: 100, to: 100), 0)
    }

    @MainActor func testScrollingStopsAtTheEnds() {
        final class Flipped: NSView { override var isFlipped: Bool { true } }
        let list = NSScrollView(frame: NSRect(x: 0, y: 0, width: 100, height: 100))
        list.documentView = Flipped(frame: NSRect(x: 0, y: 0, width: 100, height: 250))
        list.scrollDown(by: 60)
        XCTAssertEqual(list.contentView.bounds.minY, 60)
        list.scrollDown(by: 500)
        XCTAssertEqual(list.contentView.bounds.maxY, 250)
        list.scrollDown(by: -500)
        XCTAssertEqual(list.contentView.bounds.minY, 0)
    }
}
