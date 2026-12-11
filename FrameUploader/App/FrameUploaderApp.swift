import AppKit
import SwiftUI

@main
struct FrameUploaderApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate
    @StateObject private var coordinator = UploadCoordinator()
    @StateObject private var scheduler = RefreshScheduler()
    @StateObject private var tvStore = TVStore.shared
    @AppStorage(SettingsKey.autoRefreshEnabled, store: .standard) private var autoRefreshEnabled = AppSettings.defaultAutoRefreshEnabled

    init() {
        AppSettings.registerDefaults()
    }

    var body: some Scene {
        Window("Frame Uploader", id: "main") {
            ContentView()
                .environmentObject(coordinator)
                .environmentObject(scheduler)
                .environmentObject(tvStore)
                // Per-TV settings (@AppStorage with SettingsKey) read and write the selected TV's store.
                .defaultAppStorage(tvStore.activeDefaults)
                .id(tvStore.activeTVID)
                .frame(minWidth: 820, minHeight: 540)
        }
        .defaultSize(width: 1040, height: 700)

        Settings {
            SettingsView()
                .environmentObject(tvStore)
                .defaultAppStorage(tvStore.activeDefaults)
                .id(tvStore.activeTVID)
        }

        // While automatic refresh is on, the app stays here after its window is closed.
        MenuBarExtra("Frame Uploader", systemImage: "photo.artframe", isInserted: $autoRefreshEnabled) {
            MenuBarContent()
                .environmentObject(coordinator)
                .environmentObject(scheduler)
                .environmentObject(tvStore)
        }
    }
}

private struct MenuBarContent: View {
    @EnvironmentObject private var coordinator: UploadCoordinator
    @EnvironmentObject private var scheduler: RefreshScheduler
    @EnvironmentObject private var tvStore: TVStore
    @ObservedObject private var guestMode = GuestMode.shared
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
        if tvStore.locations.count > 1, let here = tvStore.location(tvStore.currentLocationID) {
            Text("At \(here.name)")
        }
        Button(tvStore.tvsHere.count > 1 ? "Refresh Connected Albums on All TVs Here" : "Refresh Connected Albums Now") {
            Task { await scheduler.refreshNow(showSummary: false) }
        }
        .disabled(coordinator.isWorking)
        Divider()
        Picker("Showing", selection: Binding(
            get: { guestMode.mode },
            set: { mode in
                Task {
                    if await guestMode.setMode(mode) == nil {
                        scheduler.guestModeChanged()
                    } else {
                        // Not ready (no party photos yet, or Guest not unlocked): set it up in the window.
                        openWindow(id: "main")
                        NSApp.activate(ignoringOtherApps: true)
                    }
                }
            }
        )) {
            ForEach(FrameMode.allCases) { mode in
                Text(mode.title + " Mode").tag(mode)
            }
        }
        .pickerStyle(.inline)
        .disabled(guestMode.isBuilding || coordinator.isWorking)
        Divider()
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
