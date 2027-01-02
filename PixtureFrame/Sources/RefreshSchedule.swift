import Foundation

/// How often connected albums are refreshed, as chosen in the Connected Albums window.
enum RefreshFrequency: String, CaseIterable, Identifiable {
    case minutes, hourly, every6Hours, daily, weekly

    var id: String { rawValue }

    var label: String {
        switch self {
        case .minutes: return String(localized: "Every … minutes")
        case .hourly: return String(localized: "Every hour")
        case .every6Hours: return String(localized: "Every 6 hours")
        case .daily: return String(localized: "Every day")
        case .weekly: return String(localized: "Every week")
        }
    }

    var usesTimeOfDay: Bool { self == .daily || self == .weekly }
}

struct RefreshSchedule: Equatable {
    var frequency: RefreshFrequency
    /// Minutes after midnight, for daily and weekly refreshes.
    var minuteOfDay: Int
    /// 1 = Sunday … 7 = Saturday, as Calendar counts them, for weekly refreshes.
    var weekday: Int
    /// For the "every few minutes" schedule.
    var intervalMinutes: Int = AppSettings.defaultRefreshIntervalMinutes

    static let intervalRange = 1...120
    /// Offered in the menu; any other whole number in `intervalRange` can be typed in.
    static let intervalPresets = [1, 2, 5, 10, 15, 20, 30, 45, 60, 90, 120]

    static func clampedInterval(_ minutes: Int) -> Int {
        min(max(minutes, intervalRange.lowerBound), intervalRange.upperBound)
    }

    /// A TV's refresh schedule, from its settings store.
    static func current(_ defaults: UserDefaults) -> RefreshSchedule {
        RefreshSchedule(
            frequency: RefreshFrequency(rawValue: defaults.string(forKey: SettingsKey.refreshFrequency) ?? "") ?? .daily,
            minuteOfDay: defaults.integer(forKey: SettingsKey.refreshMinuteOfDay),
            weekday: min(max(defaults.integer(forKey: SettingsKey.refreshWeekday), 1), 7),
            intervalMinutes: clampedInterval(defaults.integer(forKey: SettingsKey.refreshIntervalMinutes))
        )
    }

    /// The first scheduled time after `date`.
    func nextRun(after date: Date, calendar: Calendar = .current) -> Date {
        switch frequency {
        case .minutes:
            return date.addingTimeInterval(TimeInterval(intervalMinutes * 60))
        case .hourly:
            return date.addingTimeInterval(3600)
        case .every6Hours:
            return date.addingTimeInterval(6 * 3600)
        case .daily, .weekly:
            var components = DateComponents()
            components.hour = minuteOfDay / 60
            components.minute = minuteOfDay % 60
            if frequency == .weekly { components.weekday = weekday }
            return calendar.nextDate(after: date, matching: components, matchingPolicy: .nextTime) ?? date.addingTimeInterval(86400)
        }
    }

    var description: String {
        switch frequency {
        case .minutes:
            return IntervalUnit.describeEvery(intervalMinutes)
        case .hourly:
            return IntervalUnit.describeEvery(60)
        case .every6Hours:
            return IntervalUnit.describeEvery(360)
        case .daily:
            return String(localized: "every day at \(Self.timeString(minuteOfDay))")
        case .weekly:
            let day = Calendar.current.weekdaySymbols[weekday - 1]
            return String(localized: "every \(day) at \(Self.timeString(minuteOfDay))")
        }
    }

    static func timeString(_ minuteOfDay: Int) -> String {
        var components = DateComponents()
        components.hour = minuteOfDay / 60
        components.minute = minuteOfDay % 60
        let date = Calendar.current.date(from: components) ?? Date()
        return date.formatted(date: .omitted, time: .shortened)
    }
}
