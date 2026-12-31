import SwiftUI

/// The words the Lounge greets the person with under its name: a greeting for the time of day, with
/// the person's name where the system tells it, and after it a few words for the weekday.
struct LoungeGreeting: View {
    var body: some View {
        // The Lounge can stay open from the morning to the evening, and past midnight.
        TimelineView(.periodic(from: .now, by: 5 * 60)) { timeline in
            Text(verbatim: Self.words(at: timeline.date, userName: Self.userName))
        }
    }

    /// The full name of the person's account on the Mac. iOS does not tell apps whose device it is, so
    /// there the greeting goes without a name. It is only shown, never kept or sent.
    private static var userName: String? {
        #if os(macOS)
        let name = NSFullUserName().trimmingCharacters(in: .whitespacesAndNewlines)
        return name.isEmpty ? nil : name
        #else
        return nil
        #endif
    }

    static func words(at now: Date, userName: String?, calendar: Calendar = .current) -> String {
        let hour = calendar.component(.hour, from: now)
        let greeting = switch hour {
        case 5..<11: userName.map { String(localized: "Good morning, \($0).") } ?? String(localized: "Good morning.")
        case 11..<17: userName.map { String(localized: "Hello, \($0).") } ?? String(localized: "Hello.")
        default: userName.map { String(localized: "Good evening, \($0).") } ?? String(localized: "Good evening.")
        }
        guard let weekdayWords = weekdayWords(hour: hour, weekday: calendar.component(.weekday, from: now)) else { return greeting }
        // A format of its own, as Japanese has no space between sentences.
        return String(localized: "\(greeting) \(weekdayWords)", comment: "A greeting, then a sentence for the weekday")
    }

    /// Weekdays are numbered as in `Calendar`: 1 is Sunday.
    private static func weekdayWords(hour: Int, weekday: Int) -> String? {
        // After midnight the weekday has changed, but for the person it is still the evening before.
        if hour < 5 { return String(localized: "You are up late.") }
        let isEvening = hour >= 17
        return switch weekday {
        case 1: isEvening ? String(localized: "A new week starts tomorrow.") : String(localized: "Have a nice Sunday.")
        case 2 where !isEvening: String(localized: "Have a good week.")
        case 6: isEvening ? String(localized: "Have a nice weekend.") : String(localized: "It’s Friday.")
        case 7: String(localized: "Have a nice weekend.")
        default: isEvening ? String(localized: "That was a good day’s work.") : nil
        }
    }
}
