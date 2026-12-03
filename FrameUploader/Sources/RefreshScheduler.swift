import AppKit
import Foundation
import os
import ServiceManagement

/// Refreshes connected albums on the user's schedule while the app is running.
///
/// The check runs once a minute and again shortly after the Mac wakes, so a refresh that came due
/// while the Mac was asleep (or the app was closed) runs at the next opportunity, once.
/// If a refresh can't reach the TV, it's retried every 30 minutes, up to three times.
@MainActor
final class RefreshScheduler: ObservableObject {
    @Published private(set) var nextRun: Date?
    @Published private(set) var isRefreshing = false
    @Published private(set) var lastRunSummary: String?

    private weak var coordinator: UploadCoordinator?
    private let store = SourceStore.shared
    private let defaults = UserDefaults.standard
    private let log = Logger(subsystem: "com.kay2ventures.FrameUploader", category: "refresh")
    private var loop: Task<Void, Never>?
    private var wakeObserver: NSObjectProtocol?
    private var retryAt: Date?
    private var retriesLeft = RefreshScheduler.maxRetries

    private static let maxRetries = 3
    private static let retryDelay: TimeInterval = 30 * 60

    var isEnabled: Bool {
        defaults.bool(forKey: SettingsKey.autoRefreshEnabled) && !store.autoRefreshSources.isEmpty
    }

    func start(with coordinator: UploadCoordinator) {
        guard loop == nil else { return }
        self.coordinator = coordinator
        loop = Task { [weak self] in
            while !Task.isCancelled {
                await self?.tick()
                try? await Task.sleep(for: .seconds(60))
            }
        }
        wakeObserver = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didWakeNotification, object: nil, queue: .main
        ) { [weak self] _ in
            // Give Wi-Fi a moment to reconnect before talking to the TV.
            Task { @MainActor [weak self] in
                try? await Task.sleep(for: .seconds(45))
                await self?.tick()
            }
        }
    }

    /// Call when the schedule, the on/off switch or the list of albums changes.
    /// Counting restarts from now, so "every hour" means an hour from this change.
    func scheduleChanged() {
        setAnchor(Date())
        retryAt = nil
        retriesLeft = Self.maxRetries
        updateNextRun()
    }

    /// Refreshes every album marked for automatic refresh, right now.
    func refreshNow(showSummary: Bool = true) async {
        await run(showSummary: showSummary)
    }

    // MARK: - Internals

    private var anchor: Date? {
        let seconds = defaults.double(forKey: SettingsKey.lastScheduledRefresh)
        return seconds > 0 ? Date(timeIntervalSince1970: seconds) : nil
    }

    private func setAnchor(_ date: Date) {
        defaults.set(date.timeIntervalSince1970, forKey: SettingsKey.lastScheduledRefresh)
    }

    private func updateNextRun() {
        guard isEnabled else {
            nextRun = nil
            return
        }
        let start: Date
        if let saved = self.anchor {
            start = saved
        } else {
            start = Date()
            setAnchor(start)
        }
        let scheduled = RefreshSchedule.current(defaults).nextRun(after: start)
        if let retryAt, retryAt < scheduled {
            nextRun = retryAt
        } else {
            nextRun = scheduled
        }
    }

    private func tick() async {
        updateNextRun()
        guard let nextRun, Date() >= nextRun else { return }
        await run(showSummary: false)
    }

    private func run(showSummary: Bool) async {
        guard let coordinator, !isRefreshing else { return }
        // A manual upload is running: try again at the next check.
        guard !coordinator.isBusy else { return }
        guard !UploadOptions.current(defaults).host.isEmpty else {
            lastRunSummary = "No TV is set up yet."
            return
        }
        let ids = store.autoRefreshSources.map(\.id)
        guard !ids.isEmpty else { return }

        isRefreshing = true
        log.info("Refreshing \(ids.count) connected album(s)")
        let succeeded = await coordinator.refresh(ids, showSummary: showSummary)
        isRefreshing = false

        setAnchor(Date())
        if succeeded {
            retryAt = nil
            retriesLeft = Self.maxRetries
            lastRunSummary = "Last refresh: \(Date().formatted(date: .abbreviated, time: .shortened))"
        } else if retriesLeft > 0 {
            retriesLeft -= 1
            retryAt = Date().addingTimeInterval(Self.retryDelay)
            let schedule = RefreshSchedule.current(defaults)
            if schedule.nextRun(after: Date()) < retryAt! {
                lastRunSummary = "The last refresh had problems; trying again at the next refresh."
            } else {
                lastRunSummary = "The last refresh had problems; trying again in 30 minutes."
            }
        } else {
            retryAt = nil
            retriesLeft = Self.maxRetries
            lastRunSummary = "The last refresh had problems. See Connected Albums for details."
        }
        updateNextRun()
    }
}

/// Starting the app when the user logs in, so scheduled refreshes keep happening.
enum LoginItem {
    static var isEnabled: Bool {
        SMAppService.mainApp.status == .enabled
    }

    /// Returns an explanation if macOS refused.
    static func setEnabled(_ enabled: Bool) -> String? {
        do {
            if enabled {
                try SMAppService.mainApp.register()
            } else {
                try SMAppService.mainApp.unregister()
            }
            return nil
        } catch {
            return "macOS didn't allow this (\(error.localizedDescription)). Move Frame Uploader to your Applications folder and try again, or add it under System Settings › General › Login Items."
        }
    }
}
