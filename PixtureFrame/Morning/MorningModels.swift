import Foundation

/// How much of the Kay2-Do list goes on the morning screen.
enum MorningTaskScope: String, Codable, CaseIterable, Identifiable, Sendable {
    /// Due today or late, starred, or booked for today.
    case today
    case allOpen

    var id: String { rawValue }

    var title: String {
        switch self {
        case .today: return String(localized: "Due today, late or starred")
        case .allOpen: return String(localized: "Everything open")
        }
    }
}

/// What the morning screen shows, when, and on which frames.
struct MorningSettings: Codable, Equatable, Sendable {
    var enabled = false
    /// Minutes after midnight.
    var startMinute = 6 * 60
    var endMinute = 9 * 60
    /// Weekdays, 1 = Sunday … 7 = Saturday, as Calendar counts them.
    var days = Set(1...7)
    var style = "light"

    var showCalendar = true
    /// The calendars to show. Nil: all of them.
    var calendarIDs: Set<String>?
    var showLocations = true

    var showTasks = false
    var taskScope: MorningTaskScope = .today
    /// Only tasks assigned to or shared with the signed-in person (or theirs and assigned to nobody).
    var onlyMyTasks = true

    /// The Frame TVs that show it. Nil: every TV where the Mac is.
    var tvIDs: Set<UUID>?
    /// Other frames that show it (Fraimic, Meural).
    var displayIDs: Set<UUID> = []

    init() {}

    // Missing keys fall back to the defaults, so fields added later don't lose a saved setup.
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let d = MorningSettings()
        enabled = try c.decodeIfPresent(Bool.self, forKey: .enabled) ?? d.enabled
        startMinute = try c.decodeIfPresent(Int.self, forKey: .startMinute) ?? d.startMinute
        endMinute = try c.decodeIfPresent(Int.self, forKey: .endMinute) ?? d.endMinute
        days = try c.decodeIfPresent(Set<Int>.self, forKey: .days) ?? d.days
        style = try c.decodeIfPresent(String.self, forKey: .style) ?? d.style
        showCalendar = try c.decodeIfPresent(Bool.self, forKey: .showCalendar) ?? d.showCalendar
        calendarIDs = try c.decodeIfPresent(Set<String>.self, forKey: .calendarIDs)
        showLocations = try c.decodeIfPresent(Bool.self, forKey: .showLocations) ?? d.showLocations
        showTasks = try c.decodeIfPresent(Bool.self, forKey: .showTasks) ?? d.showTasks
        taskScope = (try? c.decodeIfPresent(MorningTaskScope.self, forKey: .taskScope)) ?? d.taskScope
        onlyMyTasks = try c.decodeIfPresent(Bool.self, forKey: .onlyMyTasks) ?? d.onlyMyTasks
        tvIDs = try c.decodeIfPresent(Set<UUID>.self, forKey: .tvIDs)
        displayIDs = try c.decodeIfPresent(Set<UUID>.self, forKey: .displayIDs) ?? d.displayIDs
    }

    /// When the morning screen is up on `date`'s day, or nil on a day it's off. An end that isn't after
    /// the start means the end of the day.
    func window(on date: Date, calendar: Calendar = .current) -> DateInterval? {
        guard days.contains(calendar.component(.weekday, from: date)) else { return nil }
        let midnight = calendar.startOfDay(for: date)
        // By the clock, not by adding seconds, so it's right on the days the clocks change.
        func at(_ minute: Int) -> Date? {
            calendar.date(bySettingHour: minute / 60, minute: minute % 60, second: 0, of: midnight)
        }
        guard let start = at(min(max(startMinute, 0), 24 * 60 - 1)) else { return nil }
        let end = endMinute > startMinute && endMinute < 24 * 60
            ? at(endMinute)
            : calendar.date(byAdding: .day, value: 1, to: midnight)
        guard let end, end > start else { return nil }
        return DateInterval(start: start, end: end)
    }

    /// The window `date` is inside, if the morning screen should be up then.
    func activeWindow(at date: Date, calendar: Calendar = .current) -> DateInterval? {
        guard enabled, showCalendar || showTasks,
              let window = window(on: date, calendar: calendar),
              date >= window.start, date < window.end
        else {
            return nil
        }
        return window
    }

    /// Names a day, e.g. "2026-12-28", to remember which morning a frame was done with.
    static func dayKey(_ date: Date, calendar: Calendar = .current) -> String {
        let parts = calendar.dateComponents([.year, .month, .day], from: date)
        return String(format: "%04d-%02d-%02d", parts.year ?? 0, parts.month ?? 0, parts.day ?? 0)
    }
}

/// One calendar event, from any of the user's calendars.
struct MorningEvent: Hashable, Sendable {
    var title: String
    var start: Date
    var end: Date
    var isAllDay: Bool
    var location: String?
    /// The calendar's own colour, 0xRRGGBB.
    var color: UInt32

    /// The day's events as they go on the screen: all-day ones first, then by time. An event that is in
    /// two calendars (an invitation in both Google and Outlook, say) is shown once, and one that was over
    /// before the morning screen went up is left out.
    static func forDay(_ events: [MorningEvent], window: DateInterval, calendar: Calendar = .current) -> [MorningEvent] {
        let midnight = calendar.startOfDay(for: window.start)
        let tomorrow = calendar.date(byAdding: .day, value: 1, to: midnight) ?? midnight.addingTimeInterval(86_400)
        var seen: Set<String> = []
        return events
            .filter { $0.start < tomorrow && $0.end > ($0.isAllDay ? midnight : window.start) }
            .sorted {
                if $0.isAllDay != $1.isAllDay { return $0.isAllDay }
                if $0.start != $1.start { return $0.start < $1.start }
                return $0.title < $1.title
            }
            .filter { event in
                let when = event.isAllDay ? "all-day" : "\(event.start.timeIntervalSince1970)-\(event.end.timeIntervalSince1970)"
                return seen.insert(event.title.lowercased() + "|" + when).inserted
            }
    }
}

/// A task as Kay2-Do stores it. Only what the morning screen needs.
struct Kay2DoTask: Decodable, Hashable, Sendable {
    /// Someone on a task: a Kay2-Do account, or just a typed name.
    struct Person: Decodable, Hashable, Sendable {
        var id: String?
        var name: String?
    }

    var id: String
    var title: String
    var priority: Bool
    /// "yyyy-MM-dd"
    var due: String?
    var owner: Person?
    var shared: [Person]
    var createdBy: String?
    var createdAt: String?
    var snoozedUntil: String?
    var scheduledStart: String?

    enum CodingKeys: String, CodingKey {
        case id, title, priority, due, owner, shared
        case createdBy = "created_by"
        case createdAt = "created_at"
        case snoozedUntil = "snoozed_until"
        case scheduledStart = "scheduled_start"
    }

    /// The columns to ask the server for.
    static let columns = "id,title,priority,due,owner,shared,created_by,created_at,snoozed_until,scheduled_start"

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(String.self, forKey: .id)
        title = try c.decodeIfPresent(String.self, forKey: .title) ?? ""
        priority = try c.decodeIfPresent(Bool.self, forKey: .priority) ?? false
        due = try c.decodeIfPresent(String.self, forKey: .due)
        owner = try? c.decodeIfPresent(Person.self, forKey: .owner)
        shared = (try? c.decodeIfPresent([Person].self, forKey: .shared)) ?? []
        createdBy = try c.decodeIfPresent(String.self, forKey: .createdBy)
        createdAt = try c.decodeIfPresent(String.self, forKey: .createdAt)
        snoozedUntil = try c.decodeIfPresent(String.self, forKey: .snoozedUntil)
        scheduledStart = try c.decodeIfPresent(String.self, forKey: .scheduledStart)
    }

    /// The open tasks for the morning screen, in Kay2-Do's own order: starred first, then soonest due,
    /// then oldest.
    static func forMorning(
        _ tasks: [Kay2DoTask], scope: MorningTaskScope, onlyMine: Bool, userID: String,
        now: Date, calendar: Calendar = .current
    ) -> [Kay2DoTask] {
        let today = MorningSettings.dayKey(now, calendar: calendar)
        let me = userID.lowercased()
        return tasks
            .filter { task in
                if let until = PostgresTime.parse(task.snoozedUntil), until > now { return false }
                if onlyMine {
                    let people = (task.owner.map { [$0] } ?? []) + task.shared
                    let mine = people.isEmpty
                        ? task.createdBy?.lowercased() == me
                        : people.contains { $0.id?.lowercased() == me }
                    guard mine else { return false }
                }
                switch scope {
                case .allOpen: return true
                case .today:
                    if task.priority { return true }
                    // Days written as yyyy-MM-dd sort as text.
                    if let due = task.due, due.prefix(10) <= today { return true }
                    if let booked = PostgresTime.parse(task.scheduledStart) {
                        return calendar.isDate(booked, inSameDayAs: now)
                    }
                    return false
                }
            }
            .sorted { a, b in
                if a.priority != b.priority { return a.priority }
                if a.due != b.due {
                    guard let x = a.due else { return false }
                    guard let y = b.due else { return true }
                    return x < y
                }
                return (a.createdAt ?? "") < (b.createdAt ?? "")
            }
    }

    func isLate(now: Date, calendar: Calendar = .current) -> Bool {
        guard let day = due?.prefix(10) else { return false }
        return day < MorningSettings.dayKey(now, calendar: calendar)
    }

    /// "Late" or "Today" for a task that's due, nil otherwise.
    func dueLabel(now: Date, calendar: Calendar = .current) -> String? {
        guard let day = due?.prefix(10) else { return nil }
        let today = MorningSettings.dayKey(now, calendar: calendar)
        if day < today { return String(localized: "Late") }
        return day == today ? String(localized: "Today") : nil
    }
}

/// Postgres timestamps, like 2026-11-17T17:38:23.022027+00:00.
enum PostgresTime {
    static func parse(_ text: String?) -> Date? {
        guard var text, !text.isEmpty else { return nil }
        text = text.replacingOccurrences(of: " ", with: "T")
        if let dot = text.firstIndex(of: ".") {
            let end = text[text.index(after: dot)...].firstIndex { !$0.isNumber } ?? text.endIndex
            text.removeSubrange(dot..<end)
        }
        return ISO8601DateFormatter().date(from: text)
    }
}

/// Reads what the user pasted from the sign-in email: a 6-digit code, or the whole sign-in link.
/// (Kay2-Do's emails always have the link, and the code only if its email template includes one.)
enum Kay2DoSignIn: Equatable {
    case code(String)
    /// The one-time token inside the link, and the kind of email it came from.
    case link(token: String, type: String)

    static func parse(_ pasted: String) -> Kay2DoSignIn? {
        let text = pasted.trimmingCharacters(in: .whitespacesAndNewlines)
        if text.contains("://") {
            guard let items = URLComponents(string: text)?.queryItems,
                  let token = items.first(where: { $0.name == "token_hash" || $0.name == "token" })?.value, !token.isEmpty
            else {
                return nil
            }
            return .link(token: token, type: items.first { $0.name == "type" }?.value ?? "magiclink")
        }
        let digits = text.filter { !$0.isWhitespace && $0 != "-" }
        guard digits.count >= 6, digits.count <= 10, digits.allSatisfy(\.isNumber) else { return nil }
        return .code(digits)
    }

    /// What Supabase's /auth/v1/verify wants.
    func verifyBody(email: String) -> [String: String] {
        switch self {
        case .code(let code): return ["type": "email", "email": email, "token": code]
        case .link(let token, let type): return ["type": type, "token_hash": token]
        }
    }
}

/// Everything on one morning's screen, already chosen and worded.
struct MorningAgenda: Hashable, Sendable {
    struct Row: Hashable, Sendable {
        /// "9:30 AM", "All day"; empty for tasks.
        var lead: String
        var title: String
        var detail: String?
        /// The calendar's colour; nil for tasks, which get a tick box.
        var color: UInt32?
        var isStarred = false
        var isLate = false
    }

    struct Section: Hashable, Sendable {
        var title: String
        var rows: [Row]
        /// Shown instead of rows, or under them ("+3 more").
        var note: String?
    }

    var heading: String
    var date: String
    var sections: [Section]

    /// Rows past this many become "+N more".
    static let rowLimit = 8

    static func section(_ title: String, rows: [Row], empty: String) -> Section {
        guard !rows.isEmpty else { return Section(title: title, rows: [], note: empty) }
        guard rows.count > rowLimit else { return Section(title: title, rows: rows, note: nil) }
        // The "+N more" line takes a row's place.
        let shown = Array(rows.prefix(rowLimit - 1))
        return Section(title: title, rows: shown, note: String(localized: "+\(rows.count - shown.count) more"))
    }

    /// `events` nil: the calendar isn't on the screen. `tasks` nil: the Kay2-dos aren't.
    static func make(
        window: DateInterval, events: [MorningEvent]?, tasks: [Kay2DoTask]?, showLocations: Bool,
        now: Date, calendar: Calendar = .current, locale: Locale = .current
    ) -> MorningAgenda {
        let midnight = calendar.startOfDay(for: window.start)
        let tomorrow = calendar.date(byAdding: .day, value: 1, to: midnight) ?? midnight.addingTimeInterval(86_400)
        let time = DateFormatter()
        time.locale = locale
        time.calendar = calendar
        time.timeZone = calendar.timeZone
        time.setLocalizedDateFormatFromTemplate("jmm")
        let day = DateFormatter()
        day.locale = locale
        day.calendar = calendar
        day.timeZone = calendar.timeZone
        day.setLocalizedDateFormatFromTemplate("EEEEMMMMd")

        var sections: [Section] = []
        if let events {
            let rows = events.map { event -> Row in
                let lead: String
                if event.isAllDay || (event.start <= midnight && event.end >= tomorrow) {
                    lead = String(localized: "All day")
                } else if event.start < midnight {
                    lead = String(localized: "Until \(time.string(from: event.end))")
                } else {
                    lead = time.string(from: event.start)
                }
                // Only a location's first line: the rest is usually a street address or a meeting link.
                let place = event.location?
                    .split(whereSeparator: \.isNewline).first
                    .map { $0.trimmingCharacters(in: .whitespaces) }
                    .flatMap { $0.isEmpty || $0.contains("://") ? nil : $0 }
                return Row(lead: lead, title: event.title, detail: showLocations ? place : nil, color: event.color)
            }
            sections.append(section(String(localized: "Today"), rows: rows, empty: String(localized: "Nothing on the calendar today.")))
        }
        if let tasks {
            let rows = tasks.map { task in
                let label = task.dueLabel(now: now, calendar: calendar)
                return Row(lead: "", title: task.title, detail: label, color: nil, isStarred: task.priority, isLate: label != nil && task.isLate(now: now, calendar: calendar))
            }
            sections.append(section("Kay2-dos", rows: rows, empty: String(localized: "Nothing to do. Nice.")))
        }
        let hour = calendar.component(.hour, from: window.start)
        let heading = hour < 12 ? String(localized: "Good morning") : hour < 17 ? String(localized: "Good afternoon") : String(localized: "Good evening")
        return MorningAgenda(heading: heading, date: day.string(from: window.start), sections: sections)
    }
}
