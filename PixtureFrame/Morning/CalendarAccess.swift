import AppKit
import EventKit
import Foundation

/// The user's calendars, read through the Mac's own Calendar. Google, Outlook (Microsoft 365, Exchange,
/// Outlook.com) and iCloud calendars all arrive there once the account is added in System Settings ›
/// Internet Accounts, so one macOS permission covers all of them and PixtureFrame never sees a password
/// or holds a Google or Microsoft sign-in. PixtureFrame only reads events; it never changes them.
@MainActor
final class CalendarAccess: ObservableObject {
    static let shared = CalendarAccess()

    enum State: Equatable {
        case notAsked
        case allowed
        /// The user said no, or macOS allows only adding events.
        case denied
    }

    struct Entry: Identifiable, Hashable {
        var id: String
        var title: String
        var color: UInt32
    }

    /// One account's calendars, e.g. "iCloud" or "jason@example.com".
    struct Account: Identifiable, Hashable {
        var id: String
        var title: String
        /// "Google", "Outlook / Exchange", "iCloud"…, when it isn't clear from the title.
        var kind: String?
        var calendars: [Entry]
    }

    @Published private(set) var state: State = .notAsked
    @Published private(set) var accounts: [Account] = []

    private let store = EKEventStore()
    private var observer: NSObjectProtocol?
    private var lastSync = Date.distantPast

    init() {
        reload()
        // Accounts added in System Settings, and calendars added or renamed, show up by themselves.
        observer = NotificationCenter.default.addObserver(
            forName: .EKEventStoreChanged, object: store, queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in self?.reload() }
        }
    }

    func requestAccess() async {
        _ = try? await store.requestFullAccessToEvents()
        // Calendars that were invisible before the permission need a fresh look.
        store.reset()
        reload()
    }

    func reload() {
        switch EKEventStore.authorizationStatus(for: .event) {
        case .fullAccess: state = .allowed
        case .notDetermined: state = .notAsked
        default: state = .denied
        }
        guard state == .allowed else {
            accounts = []
            return
        }
        let groups = Dictionary(grouping: store.calendars(for: .event)) { $0.source?.sourceIdentifier ?? "" }
        accounts = groups.map { id, calendars in
            let source = calendars.first?.source
            return Account(
                id: id,
                title: source?.title ?? String(localized: "Other"),
                kind: source.flatMap(Self.kind),
                calendars: calendars
                    .map { Entry(id: $0.calendarIdentifier, title: $0.title, color: Self.rgb($0.color)) }
                    .sorted { $0.title.localizedStandardCompare($1.title) == .orderedAscending }
            )
        }
        .sorted { $0.title.localizedStandardCompare($1.title) == .orderedAscending }
    }

    /// Events that touch `day`'s date, from the chosen calendars (nil: all of them). Events the user
    /// declined, and cancelled ones, are left out. Nil if the calendars can't be read.
    func events(on day: Date, calendarIDs: Set<String>?) -> [MorningEvent]? {
        // Asked directly, so access taken away in System Settings counts at once.
        guard EKEventStore.authorizationStatus(for: .event) == .fullAccess else { return nil }
        // Ask macOS to fetch news from Google, Microsoft and iCloud now and then. It arrives a little later.
        if Date().timeIntervalSince(lastSync) > 5 * 60 {
            lastSync = Date()
            store.refreshSourcesIfNecessary()
        }
        let calendars = store.calendars(for: .event).filter { calendarIDs?.contains($0.calendarIdentifier) ?? true }
        // With no calendars, EventKit would search every one.
        guard !calendars.isEmpty else { return [] }
        let start = Calendar.current.startOfDay(for: day)
        let end = Calendar.current.date(byAdding: .day, value: 1, to: start) ?? start.addingTimeInterval(86_400)
        return store.events(matching: store.predicateForEvents(withStart: start, end: end, calendars: calendars))
            .filter { event in
                event.status != .canceled
                    && !(event.attendees ?? []).contains { $0.isCurrentUser && $0.participantStatus == .declined }
            }
            .map { event in
                MorningEvent(
                    title: event.title ?? String(localized: "Busy"),
                    start: event.startDate,
                    end: event.endDate,
                    isAllDay: event.isAllDay,
                    location: event.location,
                    color: event.calendar.map { Self.rgb($0.color) } ?? 0x808080
                )
            }
    }

    // MARK: - System Settings

    /// Where a Google, Outlook or iCloud account is added to the Mac.
    static func openInternetAccounts() {
        open("x-apple.systempreferences:com.apple.Internet-Accounts-Settings.extension")
    }

    static func openPrivacySettings() {
        open("x-apple.systempreferences:com.apple.preference.security?Privacy_Calendars")
    }

    private static func open(_ link: String) {
        if let url = URL(string: link) { NSWorkspace.shared.open(url) }
    }

    // MARK: - Reading

    private static func kind(_ source: EKSource) -> String? {
        let title = source.title.lowercased()
        switch source.sourceType {
        case .exchange: return title.contains("exchange") || title.contains("outlook") ? nil : "Outlook / Exchange"
        case .calDAV where title.contains("gmail"): return "Google"
        case .subscribed: return title.contains("subscri") ? nil : String(localized: "Subscribed")
        case .birthdays: return nil
        default: return nil
        }
    }

    private static func rgb(_ color: NSColor?) -> UInt32 {
        guard let color = color?.usingColorSpace(.sRGB) else { return 0x808080 }
        func byte(_ value: CGFloat) -> UInt32 { UInt32((min(max(value, 0), 1) * 255).rounded()) }
        return byte(color.redComponent) << 16 | byte(color.greenComponent) << 8 | byte(color.blueComponent)
    }
}
