import XCTest
@testable import KaruwazaPDF

/// The zoom slider and the size of the page in the status bar (StatusBar.swift).
@MainActor
final class StatusBarTests: XCTestCase {
    func testZoomSliderHasTheActualSizeInTheMiddle() {
        XCTAssertEqual(ZoomSliderScale.position(of: 100), 0.5)
        XCTAssertEqual(ZoomSliderScale.percent(at: 0), 10)
        XCTAssertEqual(ZoomSliderScale.percent(at: 1), 500)
        for percent in [10.0, 55, 100, 260, 500] {
            XCTAssertEqual(ZoomSliderScale.percent(at: ZoomSliderScale.position(of: percent)), percent, accuracy: 0.001)
        }
        XCTAssertEqual(ZoomSliderScale.position(of: 900), 1, "past the end sits at the end")
    }

    func testPageSizeIsNamedOrMeasured() {
        let japan = Locale(identifier: "ja_JP")
        let us = Locale(identifier: "en_US")
        XCTAssertEqual(PageSize.matching(CGSize(width: 595.28, height: 841.89)), .a4)
        XCTAssertEqual(PageSize.matching(CGSize(width: 842, height: 595)), .a4, "on its side too")
        XCTAssertEqual(PageSize.matching(CGSize(width: 612, height: 792)), .letter)
        XCTAssertEqual(PageSize.description(ofSize: CGSize(width: 300, height: 200), in: .usual(in: japan), locale: japan), "106 × 71 mm")
        XCTAssertEqual(PageSize.description(ofSize: CGSize(width: 360, height: 216), in: .usual(in: us), locale: us), "5 × 3 in")
    }
}
