@testable import KaruwazaPDF
import PDFKit
import XCTest

/// The units of Settings, and the ruler that counts in them.
@MainActor
final class MeasurementUnitsTests: XCTestCase {
    private let us = Locale(identifier: "en_US")

    func testLengthsAreWrittenInTheUnitChosen() {
        // A seal of 21 mm, and a page of 100 × 50 mm.
        XCTAssertEqual(LengthUnit.millimeters.description(ofMillimeters: 21, locale: us), "21 mm")
        XCTAssertEqual(LengthUnit.centimeters.description(ofMillimeters: 21, locale: us), "2.1 cm")
        XCTAssertEqual(LengthUnit.inches.description(ofMillimeters: 21, locale: us), "0.83 in")
        let page = CGSize(width: 100 * 72 / 25.4, height: 50 * 72 / 25.4)
        XCTAssertEqual(PageSize.description(ofSize: page, in: .millimeters, locale: us), "100 × 50 mm")
        XCTAssertEqual(PageSize.description(ofSize: page, in: .centimeters, locale: us), "10 × 5 cm")
        XCTAssertEqual(PageSize.description(ofSize: page, in: .inches, locale: us), "3.9 × 2 in")
    }

    func testInchesAreUsualOnlyWherePaperIsMeasuredInThem() {
        XCTAssertEqual(LengthUnit.usual(in: us), .inches)
        XCTAssertEqual(LengthUnit.usual(in: Locale(identifier: "ja_JP")), .millimeters)
    }

    func testTextSizesInPointsAndQ() {
        XCTAssertEqual(TextSizeUnit.points.description(ofPoints: 12, locale: us), "12 pt")
        // 12 pt is 4.23 mm, and a Q is a quarter of a millimeter. The word after it is translated.
        XCTAssertTrue(TextSizeUnit.q.description(ofPoints: 12, locale: us).hasPrefix("16.9"))
        XCTAssertEqual(20 * TextSizeUnit.q.points, 5 * LengthUnit.millimeters.points, accuracy: 0.0001)
    }

    func testStepsLandOnRoundSizesOfTheUnit() {
        let q = Double(TextSizeUnit.q.points)
        // 12 pt lies between 16 and 18 Q.
        let up = UnitStepping.next(from: 12, up: true, step: 2 * q, in: 6...200)
        XCTAssertEqual(up / q, 18, accuracy: 0.001)
        XCTAssertEqual(UnitStepping.next(from: up, up: true, step: 2 * q, in: 6...200) / q, 20, accuracy: 0.001)
        XCTAssertEqual(UnitStepping.next(from: up, up: false, step: 2 * q, in: 6...200) / q, 16, accuracy: 0.001)
        XCTAssertEqual(UnitStepping.next(from: 12, up: true, step: 2, in: 6...200), 14, "as before in points")
        XCTAssertEqual(UnitStepping.next(from: 199, up: true, step: 2, in: 6...200), 200)
        XCTAssertEqual(UnitStepping.next(from: 6, up: false, step: 2, in: 6...200), 6)
    }

    func testRulerNumbersFollowTheZoom() {
        func scale(_ unit: LengthUnit, zoom: CGFloat) -> RulerScale { RulerScale(unit: unit, unitLength: unit.points * zoom) }
        XCTAssertEqual(scale(.millimeters, zoom: 1).numberStep, 10)
        XCTAssertEqual(scale(.millimeters, zoom: 1).divisions, 10, "a mark for each millimeter")
        XCTAssertEqual(scale(.centimeters, zoom: 1).numberStep, 1)
        XCTAssertEqual(scale(.inches, zoom: 1).numberStep, 1)
        XCTAssertEqual(scale(.inches, zoom: 1).divisions, 16)
        XCTAssertEqual(scale(.millimeters, zoom: 0.1).numberStep, 100)
        XCTAssertEqual(scale(.millimeters, zoom: 5).numberStep, 5)
        // At every zoom the status bar offers, numbers and marks keep their distance.
        for unit in LengthUnit.allCases {
            for percent in stride(from: 10.0, through: 500, by: 5) {
                let length = unit.points * percent / 100
                let scale = RulerScale(unit: unit, unitLength: length)
                let distance = CGFloat(scale.numberStep) * length
                XCTAssertGreaterThanOrEqual(distance, 26, "\(unit) at \(percent)%")
                XCTAssertGreaterThanOrEqual(distance / CGFloat(scale.divisions), 2.5, "\(unit) at \(percent)%")
            }
        }
    }

    func testRulerMarks() {
        let scale = RulerScale(unit: .millimeters, unitLength: LengthUnit.millimeters.points)
        XCTAssertEqual((0...10).map(scale.mark(at:)), [.number, .small, .small, .small, .small, .half,
                                                       .small, .small, .small, .small, .number])
    }

    /// The ruler counts from the paper's corner at the zoom shown, also on a turned page and while
    /// the margins are hidden, and on the vertical strip each page in view has its own.
    func testRulerLiesAlongThePagesInView() throws {
        let document = PDFDocument()
        for index in 0..<3 {
            let page = PDFPage()
            page.setBounds(CGRect(x: 0, y: 0, width: 200, height: 100), for: .mediaBox)
            page.setBounds(CGRect(x: 20, y: 10, width: 160, height: 80), for: .cropBox)
            document.insert(page, at: index)
        }
        document.page(at: 0)?.rotation = 90
        let model = ViewerModel(document: document)
        let view = PDFView(frame: CGRect(x: 0, y: 0, width: 400, height: 700))
        view.displayMode = .singlePageContinuous
        view.document = document
        view.autoScales = false
        view.scaleFactor = 2
        view.layoutDocumentView()
        model.attach(view)

        let across = model.rulerSpans(along: .horizontal)
        XCTAssertEqual(across.count, 1, "pages under each other share the strip")
        let first = try XCTUnwrap(across.first)
        XCTAssertEqual(first.zoom, 2, accuracy: 0.05)
        XCTAssertEqual(first.end - first.start, 160, accuracy: 2, "the turned page is 80 points wide")

        let down = model.rulerSpans(along: .vertical)
        XCTAssertEqual(down.count, model.pageIndicesInView.count)
        XCTAssertGreaterThan(down.count, 1)
        let top = try XCTUnwrap(down.first)
        XCTAssertEqual(top.end - top.start, 320, accuracy: 2)
    }
}
