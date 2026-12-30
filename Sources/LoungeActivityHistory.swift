import SwiftUI

/// The day the activity history's weeks start on, by its number in `Calendar` (`firstWeekday`).
enum WeekStart: Int {
    case sunday = 1
    case monday = 2

    /// The person's calendar, but for the day its weeks start on.
    var calendar: Calendar {
        var calendar = Calendar.current
        calendar.firstWeekday = rawValue
        return calendar
    }
}

/// The days as small squares, a column for each week, each as dark as the number of times documents
/// were opened that day; and below them the documents of the day chosen. The last week is this one until
/// the person goes back to earlier ones, as far as the history goes. It is the first part of the
/// Lounge's list.
struct LoungeActivityHistory: View {
    /// The row with the squares, to scroll to.
    static let topID = "Activity History Top"

    private let history = OpenHistory.shared
    /// Kept for the app, so every window and the next start have the same weeks.
    @AppStorage("weekStart") private var weekStart = WeekStart.monday
    let now: Date
    let weekCount: Int
    /// How far back the person went. Use `shownWeeksBack`: a wider Lounge has more weeks and reaches the
    /// first ones sooner.
    @Binding var weeksBack: Int
    @Binding var chosenDay: Date?
    /// The row of a document opened on the day chosen, with the time it was opened.
    let row: (OpenedFile, Date?) -> LoungeRow

    private var calendar: Calendar { weekStart.calendar }

    var body: some View {
        let openings = history.openingsPerDay(calendar: calendar)
        // As far back as brings the first week with an opening to the left end.
        let mostWeeksBack = openings.keys.min().map {
            max(0, OpenHistory.weeksBack(to: $0, now: now, calendar: calendar) - weekCount + 1)
        } ?? 0
        let shownWeeksBack = min(weeksBack, mostWeeksBack)
        let weeks = weeks(endingWeeksBack: shownWeeksBack)
        VStack(alignment: .leading, spacing: 8) {
            // The first arrangement that fits, or the words would be broken on a phone. The buttons are
            // above what they change the length of, to stay under the finger that presses them again.
            let shownDays = shownDays(weeks.joined().compactMap { $0 }, weeksBack: shownWeeksBack, canGoBack: mostWeeksBack > 0)
            let weekButtons = weekButtons(weeksBack: shownWeeksBack, mostWeeksBack: mostWeeksBack)
            ViewThatFits(in: .horizontal) {
                HStack(alignment: .firstTextBaseline) {
                    name
                    shownDays
                    Spacer()
                    weekButtons.fixedSize()
                    weekStartPicker.fixedSize()
                }
                VStack(alignment: .leading, spacing: 4) {
                    HStack(alignment: .firstTextBaseline) {
                        name
                        Spacer()
                        weekButtons.fixedSize()
                    }
                    HStack(alignment: .firstTextBaseline) {
                        shownDays
                        Spacer()
                        weekStartPicker.fixedSize()
                    }
                }
                VStack(alignment: .leading, spacing: 4) {
                    HStack(alignment: .firstTextBaseline) {
                        name
                        Spacer()
                        weekButtons.fixedSize()
                    }
                    shownDays
                    weekStartPicker.fixedSize()
                }
                VStack(alignment: .leading, spacing: 4) {
                    name.fixedSize(horizontal: false, vertical: true)
                    weekButtons
                    shownDays.fixedSize(horizontal: false, vertical: true)
                    // On one line, as the row does not grow with a picker that wraps, and cuts off
                    // the legend.
                    weekStartPicker.fixedSize()
                        .dynamicTypeSize(...DynamicTypeSize.accessibility1)
                }
            }
            // The legend ends where the weeks do, not at the end of the row.
            VStack(alignment: .leading, spacing: 8) {
                squares(weeks, openings: openings)
                legend
            }
            .fixedSize()
            // The squares do not grow with the text, as fewer days would fit, so the letters stop
            // where they would cover them. The day chosen is named in full size below.
            .dynamicTypeSize(...DynamicTypeSize.xxLarge)
        }
        .padding(.vertical, 6)
        .id(Self.topID)
        .listRowSeparator(.hidden)
        if let chosenDay {
            documents(openedOn: chosenDay, openings: openings, weeksBack: shownWeeksBack)
        } else {
            Text("Choose a day to see the documents opened on it.")
                .font(.callout)
                .foregroundStyle(.secondary)
        }
    }

    private var name: some View {
        Text("Activity History")
            .font(.headline)
            .accessibilityAddTraits(.isHeader)
    }

    private func weeks(endingWeeksBack weeksBack: Int) -> [[Date?]] {
        OpenHistory.activityHistoryWeeks(weekCount, endingWeeksBack: weeksBack, now: now, calendar: calendar)
    }

    /// Which days are shown: how many, or from which month to which once they do not end today.
    private func shownDays(_ days: [Date], weeksBack: Int, canGoBack: Bool) -> some View {
        let months = Date.IntervalFormatStyle.interval.year().month(.abbreviated)
        return ZStack(alignment: .leading) {
            // Room for the longest words, from one year to the next: the arrangement goes by the room they
            // take, and must not change, and move the buttons, as the person goes back.
            if canGoBack { Text(now.addingTimeInterval(-366 * 86_400)..<now, format: months).hidden() }
            if weeksBack > 0, let first = days.first, let last = days.last {
                Text(first..<last, format: months)
            } else {
                Text("Last \(days.count) Days")
            }
        }
        .font(.subheadline)
        .foregroundStyle(.secondary)
    }

    /// Go to the weeks before those shown and to those after them, as many as are shown. Not there while
    /// all of the history is on screen.
    @ViewBuilder
    private func weekButtons(weeksBack: Int, mostWeeksBack: Int) -> some View {
        if mostWeeksBack > 0 {
            HStack(spacing: Self.stepButtonsGapPt) {
                weekButton("Earlier Weeks", "chevron.backward", to: min(weeksBack + weekCount, mostWeeksBack))
                    .disabled(weeksBack == mostWeeksBack)
                weekButton("Later Weeks", "chevron.forward", to: max(0, weeksBack - weekCount))
                    .disabled(weeksBack == 0)
            }
        }
    }

    private func weekButton(_ title: LocalizedStringKey, _ symbol: String, to newWeeksBack: Int) -> some View {
        stepButton(title, symbol) {
            weeksBack = newWeeksBack
            // A day out of sight could not be let go of, and nothing would tell why its documents are there.
            if let chosenDay, !weeks(endingWeeksBack: newWeeksBack).joined().contains(chosenDay) { self.chosenDay = nil }
        }
    }

    /// Goes from the day chosen to the nearest one that way on which documents were opened, and brings
    /// its square into sight.
    private func dayButton(_ title: LocalizedStringKey, _ symbol: String, _ direction: DayDirection, from day: Date,
                           openings: [Date: Int], weeksBack shownWeeksBack: Int) -> some View {
        let reached = OpenHistory.dayOpened(direction, day, in: openings)
        return stepButton(title, symbol) {
            guard let reached else { return }
            weeksBack = OpenHistory.weeksBack(showing: reached, from: shownWeeksBack, weekCount: weekCount, now: now, calendar: calendar)
            chosenDay = reached
        }
        .disabled(reached == nil)
    }

    /// An arrow that goes one step back or on.
    private func stepButton(_ title: LocalizedStringKey, _ symbol: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Label(title, systemImage: symbol)
                .labelStyle(.iconOnly)
                .frame(minWidth: Self.stepButtonSidePt, minHeight: Self.stepButtonSidePt)
                .contentShape(Rectangle())
        }
        .buttonStyle(.borderless)
        .help(title)
    }

    /// Named with its year when that is not this one.
    private func dayFormat(_ day: Date) -> Date.FormatStyle {
        let monthAndDay = Date.FormatStyle.dateTime.month().day()
        return calendar.isDate(day, equalTo: now, toGranularity: .year) ? monthAndDay : monthAndDay.year()
    }

    private var weekStartPicker: some View {
        Picker("Start of Week", selection: $weekStart) {
            Text("Week Starts Monday").tag(WeekStart.monday)
            Text("Week Starts Sunday").tag(WeekStart.sunday)
        }
        .pickerStyle(.menu)
        .labelsHidden()
    }

    private func documents(openedOn day: Date, openings: [Date: Int], weeksBack: Int) -> some View {
        let files = history.files(openedOn: day, calendar: calendar)
        return Section {
            if files.isEmpty {
                Text("No documents were opened on this day.")
                    .foregroundStyle(.secondary)
            } else {
                ForEach(files, id: \.[rowIn: "Activity History"]) { file in
                    row(file, file.openedTimes.last { calendar.isDate($0, inSameDayAs: day) })
                }
            }
        } header: {
            HStack(spacing: Self.stepButtonsGapPt) {
                // One text, so that it wraps as one.
                Text("Opened on \(day.formatted(dayFormat(day)))") + Text(verbatim: " · ") + Text("\(openings[day] ?? 0) openings")
                Spacer()
                dayButton("Earlier Day with Documents", "chevron.backward", .earlier, from: day, openings: openings, weeksBack: weeksBack)
                dayButton("Later Day with Documents", "chevron.forward", .later, from: day, openings: openings, weeksBack: weeksBack)
            }
        }
    }

    /// The weekdays' letters, then a column for each week, oldest first, under the months' names.
    private func squares(_ weeks: [[Date?]], openings: [Date: Int]) -> some View {
        let monthNames = monthNames(of: weeks)
        return HStack(alignment: .top, spacing: Self.gapPt) {
            VStack(spacing: Self.gapPt) {
                columnTop(nil)
                ForEach(weekdayInitials.indices, id: \.self) { index in
                    // Monday, Wednesday and Friday are enough to find the row, and leave them room.
                    square.overlay {
                        if [2, 4, 6].contains((weekStart.rawValue - 1 + index) % 7 + 1) {
                            Text(verbatim: weekdayInitials[index])
                                .font(.caption2)
                                .foregroundStyle(.secondary)
                                .fixedSize()
                        }
                    }
                }
            }
            // Each day is read out with its date.
            .accessibilityHidden(true)
            ForEach(weeks.indices, id: \.self) { week in
                VStack(spacing: Self.gapPt) {
                    columnTop(monthNames[week])
                    ForEach(0..<7, id: \.self) { weekday in
                        // The places after today stay empty.
                        if let day = weeks[week][weekday] {
                            dayCell(day, openings: openings[day] ?? 0)
                        } else {
                            square
                        }
                    }
                }
                // Read week by week, and not the same weekday of every week in turn.
                .accessibilityElement(children: .contain)
            }
        }
    }

    // The sizes are fixed, and the width decides only how many weeks there are: squares that shared
    // the width made the row's height follow it, and on macOS the window's layout never settled and
    // the app quit.
    private nonisolated static let gapPt: CGFloat = 3
    #if os(macOS)
    private nonisolated static let squareSidePt: CGFloat = 15
    /// What the list keeps free on both sides of a row, with its scroll bar always shown.
    private nonisolated static let rowMarginsPt: CGFloat = 48
    private static let stepButtonSidePt: CGFloat = 20
    private static let stepButtonsGapPt: CGFloat = 4
    #else
    private nonisolated static let squareSidePt: CGFloat = 17
    private nonisolated static let rowMarginsPt: CGFloat = 80
    /// Large enough for a finger.
    private static let stepButtonSidePt: CGFloat = 36
    private static let stepButtonsGapPt: CGFloat = 8
    #endif

    /// How many weeks fit a Lounge of this width, beside the weekdays' letters.
    nonisolated static func weekCount(fitting width: CGFloat) -> Int {
        max(1, Int((width - rowMarginsPt - squareSidePt) / (squareSidePt + gapPt)))
    }

    /// The empty place of a day, or of a weekday's letter.
    private var square: some View {
        Color.clear.frame(width: Self.squareSidePt, height: Self.squareSidePt)
    }

    /// The place above a column, with the month's name where one starts. The name is wider than the
    /// column and reaches over the next one, so it must not widen it.
    private func columnTop(_ monthName: String?) -> some View {
        Color.clear
            .frame(width: Self.squareSidePt, height: 14)
            .overlay(alignment: .leading) {
                if let monthName {
                    Text(verbatim: monthName)
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                        .fixedSize()
                }
            }
            .accessibilityHidden(true)
    }

    /// The name above each week: the first week's month, and each month over the week it starts in.
    /// The first one gives way to a month that starts too close to it to leave it room.
    private func monthNames(of weeks: [[Date?]]) -> [String?] {
        var names = weeks.enumerated().map { index, week -> String? in
            let days = week.compactMap { $0 }
            let named = days.first { calendar.component(.day, from: $0) == 1 } ?? (index == 0 ? days.first : nil)
            return named?.formatted(.dateTime.month(.abbreviated))
        }
        if names.dropFirst().prefix(2).contains(where: { $0 != nil }) { names[0] = nil }
        return names
    }

    /// A day's square. Choosing the chosen day again lets go of it.
    private func dayCell(_ day: Date, openings: Int) -> some View {
        let isChosen = day == chosenDay
        let words = Text(day, format: dayFormat(day)) + Text(verbatim: ", ") + Text("\(openings) openings")
        return Button { chosenDay = isChosen ? nil : day } label: {
            square
                .background(Self.shade(OpenHistory.usageLevel(openings: openings)), in: RoundedRectangle(cornerRadius: 3))
                .overlay {
                    if isChosen { RoundedRectangle(cornerRadius: 3).strokeBorder(Color.accentColor, lineWidth: 2) }
                }
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        // The date and the number, which the square shows only as its place and its shade.
        .help(words)
        .accessibilityLabel(words)
        .accessibilityAddTraits(isChosen ? .isSelected : [])
        // The empty days say something only to the eye: read out, they would be a hundred stops or
        // more on the way to the list, each with nothing to show.
        .accessibilityHidden(openings == 0 && !isChosen)
    }

    /// The five shades from none to many, between two words.
    private var legend: some View {
        HStack(spacing: 3) {
            Text("Fewer")
            ForEach(0...4, id: \.self) { level in
                RoundedRectangle(cornerRadius: 2).fill(Self.shade(level)).frame(width: 10, height: 10)
            }
            Text("More")
        }
        .font(.caption)
        .foregroundStyle(.secondary)
        .frame(maxWidth: .infinity, alignment: .trailing)
        // Each day is read out with its number.
        .accessibilityHidden(true)
    }

    /// One shade of green per level; a day with none is a pale gray.
    private static func shade(_ level: Int) -> Color {
        level == 0 ? Color.secondary.opacity(0.12) : Color.green.opacity([0, 0.3, 0.5, 0.75, 1][level])
    }

    /// The first letters of the weekdays, from the day the weeks start on.
    private var weekdayInitials: [String] {
        let symbols = calendar.veryShortStandaloneWeekdaySymbols
        let first = calendar.firstWeekday - 1
        return Array(symbols[first...] + symbols[..<first])
    }
}
