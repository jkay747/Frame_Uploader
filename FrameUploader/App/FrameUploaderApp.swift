import AppKit
import SwiftUI

@main
struct FrameUploaderApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate
    @StateObject private var coordinator = UploadCoordinator()
    @StateObject private var scheduler = RefreshScheduler()
    @AppStorage(SettingsKey.autoRefreshEnabled) private var autoRefreshEnabled = AppSettings.defaultAutoRefreshEnabled

    init() {
        AppSettings.registerDefaults()
    }

    var body: some Scene {
        Window("Frame Uploader", id: "main") {
            ContentView()
                .environmentObject(coordinator)
                .environmentObject(scheduler)
                .frame(minWidth: 820, minHeight: 540)
        }
        .defaultSize(width: 1040, height: 700)

        Settings {
            SettingsView()
        }

        // While automatic refresh is on, the app stays here after its window is closed.
        MenuBarExtra("Frame Uploader", systemImage: "photo.artframe", isInserted: $autoRefreshEnabled) {
            MenuBarContent()
                .environmentObject(coordinator)
                .environmentObject(scheduler)
        }
    }
}

private struct MenuBarContent: View {
    @EnvironmentObject private var coordinator: UploadCoordinator
    @EnvironmentObject private var scheduler: RefreshScheduler
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        if coordinator.isWorking {
            Text(coordinator.statusText.isEmpty ? "Working…" : coordinator.statusText)
        } else if let next = scheduler.nextRun {
            Text("Next refresh: \(next.formatted(date: .abbreviated, time: .shortened))")
        } else {
            Text("No albums set to refresh automatically")
        }
        if let last = scheduler.lastRunSummary {
            Text(last)
        }
        Divider()
        Button("Refresh Connected Albums Now") {
            Task { await scheduler.refreshNow(showSummary: false) }
        }
        .disabled(coordinator.isWorking)
        Button("Open Frame Uploader") {
            openWindow(id: "main")
            NSApp.activate(ignoringOtherApps: true)
        }
        Divider()
        Button("Quit Frame Uploader") {
            NSApp.terminate(nil)
        }
        .keyboardShortcut("q")
    }
}

final class AppDelegate: NSObject, NSApplicationDelegate {
    /// Closing the window quits the app, unless it has scheduled refreshes to run.
    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        !UserDefaults.standard.bool(forKey: SettingsKey.autoRefreshEnabled)
    }
}
