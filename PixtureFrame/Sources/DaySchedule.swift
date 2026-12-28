import Foundation

/// Showing different connected albums on different days of the week.
///
/// Each album picks the weekdays it's shown on (see `PhotoSource.days`). At the change time each
/// day, the albums for the new day go up on the TV and the others come off, then the Art Mode
/// slideshow plays the day's photos, shuffled together or in order.
/// Albums with Auto refresh turned off are never touched, and neither are your own uploads.
struct DaySchedule: Equatable {
    var enabled: Bool
    /// When one day's albums give way to the next day's, in minutes after midnight.
    var changeMinuteOfDay: Int
    /// Weekdays (1 = Sunday … 7 = Saturday, as Calendar counts them) whose photos play shuffled.
    var shuffledDays: Set<Int>

    static let allDays = Set(1...7)

    static func current(_ defaults: UserDefaults) -> DaySchedule {
        let stored = defaults.array(forKey: SettingsKey.shuffledDays) as? [Int] ?? Array(allDays)
        return DaySchedule(
            enabled: defaults.bool(forKey: SettingsKey.dayScheduleEnabled),
            changeMinuteOfDay: min(max(defaults.integer(forKey: SettingsKey.dayChangeMinuteOfDay), 0), 24 * 60 - 1),
            shuffledDays: Set(stored).intersection(allDays)
        )
    }

    static func setShuffle(_ shuffle: Bool, on weekday: Int, _ defaults: UserDefaults) {
        var days = current(defaults).shuffledDays
        if shuffle { days.insert(weekday) } else { days.remove(weekday) }
        defaults.set(days.sorted(), forKey: SettingsKey.shuffledDays)
    }

    func shuffles(on weekday: Int) -> Bool {
        shuffledDays.contains(weekday)
    }

    /// The weekday whose albums belong on the TV at `date`. Before the change time it's still the day before.
    func activeWeekday(at date: Date, calendar: Calendar = .current) -> Int {
        calendar.component(.weekday, from: shifted(date))
    }

    /// Names the stretch of time one day's albums are up, e.g. "2026-12-03", so a change runs once a day.
    func dayKey(at date: Date, calendar: Calendar = .current) -> String {
        let parts = calendar.dateComponents([.year, .month, .day], from: shifted(date))
        return String(format: "%04d-%02d-%02d", parts.year ?? 0, parts.month ?? 0, parts.day ?? 0)
    }

    /// The next time the albums change over.
    func nextChange(after date: Date, calendar: Calendar = .current) -> Date {
        var components = DateComponents()
        components.hour = changeMinuteOfDay / 60
        components.minute = changeMinuteOfDay % 60
        return calendar.nextDate(after: date, matching: components, matchingPolicy: .nextTime)
            ?? date.addingTimeInterval(86400)
    }

    private func shifted(_ date: Date) -> Date {
        date.addingTimeInterval(-TimeInterval(changeMinuteOfDay * 60))
    }

    // MARK: - Names

    static func dayName(_ weekday: Int) -> String {
        Calendar.current.weekdaySymbols[weekday - 1]
    }

    static func shortDayName(_ weekday: Int) -> String {
        Calendar.current.shortWeekdaySymbols[weekday - 1]
    }

    /// Weekdays in the order the user's calendar shows them (Sunday or Monday first).
    static var orderedDays: [Int] {
        let first = Calendar.current.firstWeekday
        return (0..<7).map { (first - 1 + $0) % 7 + 1 }
    }

    /// "Every day", "Weekdays", "Weekends", "Mon, Wed, Fri" or "No days".
    static func describe(_ days: Set<Int>) -> String {
        if days == allDays { return String(localized: "Every day") }
        if days.isEmpty { return String(localized: "No days") }
        if days == [2, 3, 4, 5, 6] { return String(localized: "Weekdays") }
        if days == [1, 7] { return String(localized: "Weekends") }
        return orderedDays.filter { days.contains($0) }.map { shortDayName($0) }.joined(separator: ", ")
    }
}

/// What a day change asks of the TV's slideshow, overriding the usual slideshow settings.
struct DaySlideshow {
    var shuffle: Bool
    /// The day just changed (or the plan was edited), so set the slideshow even if no photo changed.
    var isNewDay: Bool
}
