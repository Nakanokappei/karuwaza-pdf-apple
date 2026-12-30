import XCTest
@testable import KaruwazaPDF

/// Which touches on the pages are a drag of the picked tool, and which are scrolling.
final class PageDragTests: XCTestCase {
    func testOneFingerDraws() {
        var drag = OneFingerDrag()
        XCTAssertEqual(drag.fingerLanded(fingersDown: 1, arePagesMoving: false), .begin)
        XCTAssertTrue(drag.isUnderway)
    }

    func testSecondFingerDiscardsWhatTheFirstBegan() {
        var drag = OneFingerDrag()
        _ = drag.fingerLanded(fingersDown: 1, arePagesMoving: false)
        XCTAssertEqual(drag.fingerLanded(fingersDown: 2, arePagesMoving: false), .discard)
        XCTAssertFalse(drag.isUnderway, "lifting the fingers places nothing")
    }

    func testTwoFingersAtOnceDrawNothing() {
        var drag = OneFingerDrag()
        XCTAssertEqual(drag.fingerLanded(fingersDown: 2, arePagesMoving: false), .ignore)
        XCTAssertFalse(drag.isUnderway)
    }

    func testFingerPutBackBesideTheOtherDrawsNothing() {
        // After a drag was discarded the gesture starts afresh, with the first finger still down.
        var drag = OneFingerDrag()
        XCTAssertEqual(drag.fingerLanded(fingersDown: 2, arePagesMoving: false), .ignore)
        // Once all are lifted, one finger draws again.
        XCTAssertEqual(drag.fingerLanded(fingersDown: 1, arePagesMoving: false), .begin)
    }

    func testTouchThatStopsMovingPagesPlacesNothing() {
        var drag = OneFingerDrag()
        XCTAssertEqual(drag.fingerLanded(fingersDown: 1, arePagesMoving: true), .ignore)
        XCTAssertFalse(drag.isUnderway)
    }
}
