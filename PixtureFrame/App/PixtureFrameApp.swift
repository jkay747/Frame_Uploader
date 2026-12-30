import AppKit
import SwiftUI

@main
struct PixtureFrameApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate
    @StateObject private var coordinator = UploadCoordinator()
    @StateObject private var scheduler = RefreshScheduler()
    @StateObject private var tvStore = TVStore.shared
    @AppStorage(SettingsKey.autoRefreshEnabled, store: .standard) private var autoRefreshEnabled = AppSettings.defaultAutoRefreshEnabled
    @AppStorage(HubService.onKey, store: .standard) private var hubModeOn = false
    @AppStorage(AgentAssistant.onKey, store: .standard) private var agentListening = false
    @AppStorage(MorningScreen.onKey, store: .standard) private var morningScreenOn = false

    init() {
        AppSettings.registerDefaults()
        Premium.migrateOldUnlocks()
        ProStore.shared.start()
    }

    var body: some Scene {
        Window("PixtureFrame", id: "main") {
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
        .commands { FrameSetupCommands() }

        Settings {
            SettingsView()
                .environmentObject(tvStore)
                .defaultAppStorage(tvStore.activeDefaults)
                .id(tvStore.activeTVID)
        }

        // While automatic refresh, hub mode, the wake phrase or the morning screen is on, the app stays here after
        // its window is closed. The icon has a microphone while the wake phrase is on.
        MenuBarExtra("PixtureFrame", systemImage: agentListening ? "mic.fill" : "photo.artframe", isInserted: Binding(
            get: { autoRefreshEnabled || hubModeOn || agentListening || morningScreenOn },
            set: { if !$0 { autoRefreshEnabled = false } }
        )) {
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
    @ObservedObject private var guests = Guests.shared
    @ObservedObject private var hub = HubService.shared
    @ObservedObject private var agent = AgentAssistant.shared
    @ObservedObject private var agentListener = AgentAssistant.shared.listener
    @ObservedObject private var agentDisplay = AgentDisplay.shared
    @Environment(\.openWindow) private var openWindow
    @AppStorage(MainTab.key, store: .standard) private var mainTab = MainTab.photos

    var body: some View {
        if coordinator.isWorking {
            Text(coordinator.statusText.isEmpty ? String(localized: "Working…") : coordinator.statusText)
        } else if let next = scheduler.nextRun {
            Text("Next refresh: \(next.formatted(date: .abbreviated, time: .shortened))")
        } else {
            Text("No albums set to refresh automatically")
        }
        if let last = scheduler.lastRunSummary {
            Text(last)
        }
        if hub.isOn {
            Text(hub.problem == nil ? "Hub: \(hub.name)" : "Hub: \(hub.name) has a problem")
        }
        if agent.settings.listening, Premium.isUnlocked {
            Text(agentListener.state == .off ? "Wake phrase is paused" : "Listening for “\(agent.settings.wakePhrase)”")
            Button("Stop Listening") { agent.settings.listening = false }
        }
        if agentDisplay.hasCardUp {
            Button("Take the Answer Down") { Task { await agentDisplay.takeDownAll() } }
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
            get: { guests.here.guest.mode },
            set: { mode in
                Task {
                    let here = guests.here
                    if await here.guest.setMode(mode) == nil {
                        scheduler.guestModeChanged(at: here.id)
                    } else {
                        // Not ready (no party photos yet, or Pro not unlocked): set it up on the Pro tab.
                        mainTab = .pro
                        openWindow(id: "main")
                        NSApp.activate(ignoringOtherApps: true)
                    }
                }
            }
        )) {
            ForEach(FrameMode.allCases) { mode in
                Text("\(mode.title) Mode").tag(mode)
            }
        }
        .pickerStyle(.inline)
        .disabled(guests.here.guest.isBuilding || coordinator.isWorking)
        Divider()
        Button("Open PixtureFrame") {
            openWindow(id: "main")
            NSApp.activate(ignoringOtherApps: true)
        }
        Divider()
        Button("Quit PixtureFrame") {
            NSApp.terminate(nil)
        }
        .keyboardShortcut("q")
    }
}

final class AppDelegate: NSObject, NSApplicationDelegate {
    /// Closing the window quits the app, unless it has scheduled refreshes or a morning screen to run, is a hub,
    /// or listens for the wake phrase.
    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        ![SettingsKey.autoRefreshEnabled, HubService.onKey, AgentAssistant.onKey, MorningScreen.onKey]
            .contains { UserDefaults.standard.bool(forKey: $0) }
    }
}

/// The "Frame Setup" menu: the setup wizard, Other Frames and the TV manager, for any installation.
/// The main window opens the sheets when it hears these notifications.
enum FrameSetupAction: String {
    case wizard
    case otherFrames
    case manageTVs
    case remoteFrames
    case agent
    case morningScreen

    static let notification = Notification.Name("PixtureFrame.frameSetup")

    func post() {
        NotificationCenter.default.post(name: Self.notification, object: rawValue)
    }
}

private struct FrameSetupCommands: Commands {
    var body: some Commands {
        CommandMenu("Frame Setup") {
            Button("Find All Frames (Setup Wizard)…") { FrameSetupAction.wizard.post() }
                .keyboardShortcut("f", modifiers: [.command, .shift])
            Divider()
            Button("Other Frames…") { FrameSetupAction.otherFrames.post() }
            Button("Manage TVs & Locations…") { FrameSetupAction.manageTVs.post() }
            Divider()
            Button("Morning Calendar & Kay2-dos…") { FrameSetupAction.morningScreen.post() }
                .keyboardShortcut("m", modifiers: [.command, .shift])
            Button("Remote Frames & Hub…") { FrameSetupAction.remoteFrames.post() }
                .keyboardShortcut("r", modifiers: [.command, .shift])
            Button("AI Agent & Wake Phrase…") { FrameSetupAction.agent.post() }
        }
    }
}
