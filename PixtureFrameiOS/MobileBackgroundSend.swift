import BackgroundTasks
import UIKit
import os

/// Keeps a send going when the user leaves the app.
///
/// On iOS 26 and later the system lets a job the user started carry on in the background, and shows its
/// progress. Before that an app only gets a short while (about half a minute); then the send
/// pauses with the app, and `MobileSender` reconnects and carries on when the user comes back.
@MainActor
final class MobileBackgroundSend {
    private static let log = Logger(subsystem: "com.kay2ventures.FrameUploader", category: "background")
    private static let identifierPrefix = "com.kay2ventures.FrameUploader.send."

    private var graceTime = UIBackgroundTaskIdentifier.invalid
    /// The running `BGContinuedProcessingTask` (iOS 26 and later).
    private var continued: BGTask?
    private var identifier: String?
    private var done = 0
    private var total = 0
    private var isActive = false
    private var onStop: () -> Void = {}

    /// Call when the user starts a send, while the app is on screen. `onStop` is called if the user stops
    /// the send from the system's progress display, or the system ends it.
    func begin(total: Int, title: String, onStop: @escaping () -> Void) {
        isActive = true
        done = 0
        self.total = total
        self.onStop = onStop
        graceTime = UIApplication.shared.beginBackgroundTask(withName: "Send photos") { [weak self] in
            // Always called on the main thread.
            MainActor.assumeIsolated { self?.endGraceTime() }
        }
        if #available(iOS 26.0, *) { requestContinuedTask(title: title) }
    }

    func update(done: Int, title: String, subtitle: String) {
        self.done = done
        guard #available(iOS 26.0, *), let task = continued as? BGContinuedProcessingTask else { return }
        task.progress.completedUnitCount = Int64(done)
        task.updateTitle(title, subtitle: subtitle)
    }

    func end(success: Bool) {
        isActive = false
        onStop = {}
        continued?.setTaskCompleted(success: success)
        continued = nil
        if let identifier { BGTaskScheduler.shared.cancel(taskRequestWithIdentifier: identifier) }
        identifier = nil
        endGraceTime()
    }

    private func endGraceTime() {
        guard graceTime != .invalid else { return }
        UIApplication.shared.endBackgroundTask(graceTime)
        graceTime = .invalid
    }

    @available(iOS 26.0, *)
    private func requestContinuedTask(title: String) {
        // Each send gets a new identifier, because a handler can be registered only once per identifier.
        let identifier = Self.identifierPrefix + UUID().uuidString
        let registered = BGTaskScheduler.shared.register(forTaskWithIdentifier: identifier, using: .main) { [weak self] task in
            MainActor.assumeIsolated {
                guard let self, self.isActive, self.identifier == identifier, let task = task as? BGContinuedProcessingTask else {
                    task.setTaskCompleted(success: true)
                    return
                }
                task.progress.totalUnitCount = Int64(self.total)
                task.progress.completedUnitCount = Int64(self.done)
                task.expirationHandler = { [weak self] in
                    Task { @MainActor in self?.stopped() }
                }
                self.continued = task
                Self.log.info("The send can carry on in the background")
            }
        }
        guard registered else {
            Self.log.error("Couldn't register the background send")
            return
        }
        self.identifier = identifier
        do {
            let request = BGContinuedProcessingTaskRequest(
                identifier: identifier,
                title: title,
                subtitle: String(localized: "Preparing…")
            )
            try BGTaskScheduler.shared.submit(request)
        } catch {
            Self.log.error("No background time for this send: \(error.localizedDescription, privacy: .public)")
        }
    }

    private func stopped() {
        guard isActive, continued != nil else { return }
        Self.log.info("The background send was stopped")
        onStop()
    }
}
