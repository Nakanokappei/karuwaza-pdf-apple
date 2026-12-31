import XCTest
@testable import KaruwazaPDF

/// The greeting under the Lounge's name goes by the weekday and the time of day.
@MainActor
final class LoungeGreetingTests: XCTestCase {
    private var calendar: Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = .gmt
        return calendar
    }

    /// January 3, 2027 is a Sunday.
    private func words(day: Int, hour: Int, userName: String? = nil) throws -> String {
        let date = try XCTUnwrap(calendar.date(from: DateComponents(year: 2027, month: 1, day: day, hour: hour)))
        return LoungeGreeting.words(at: date, userName: userName, calendar: calendar)
    }

    func testTimesOfDayAndWeekdaysHaveTheirOwnWords() throws {
        // Tuesday, on both sides of each change of the greeting.
        let hours = [4, 5, 10, 11, 16, 17, 23]
        let tuesday = try hours.map { try words(day: 5, hour: $0) }
        XCTAssertEqual(tuesday[1], tuesday[2])
        XCTAssertEqual(tuesday[3], tuesday[4])
        XCTAssertEqual(tuesday[5], tuesday[6])
        XCTAssertEqual(Set(tuesday).count, 4)

        let mornings = try (3...9).map { try words(day: $0, hour: 9) }
        XCTAssertEqual(Set(mornings).count, 5, "Tuesday to Thursday are the same")
        let evenings = try (3...9).map { try words(day: $0, hour: 20) }
        XCTAssertEqual(Set(evenings).count, 3, "Sunday, Monday to Thursday, Friday and Saturday")
    }

    func testTheNameIsInTheGreetingWhenThereIsOne() throws {
        for hour in [9, 14, 20] {
            let named = try words(day: 5, hour: hour, userName: "Hanako")
            XCTAssertTrue(named.contains("Hanako"), named)
        }
    }
}
