import SwiftUI

/// Albums the app stays connected to, and the schedule that keeps the TV in step with them.
struct ConnectedAlbumsView: View {
    @EnvironmentObject private var coordinator: UploadCoordinator
    @EnvironmentObject private var scheduler: RefreshScheduler
    @ObservedObject private var store = SourceStore.shared
    @ObservedObject private var tvStore = TVStore.shared
    @Environment(\.dismiss) private var dismiss

    @State private var showingApplePicker = false
    @State private var showingGoogleLink = false
    @State private var disconnecting: PhotoSource?
    @State private var previewing: PhotoSource?
    @State private var errorMessage: String?
    /// Albums picked to connect, waiting for the user to choose which of their photos go to the TV.
    @State private var connecting: PendingConnection?
    /// A connected album whose photos the user is choosing again.
    @State private var choosing: PhotoSource?

    private struct PendingConnection: Identifiable {
        let id = UUID()
        /// Not saved yet: they're connected only when the user confirms.
        let sources: [PhotoSource]
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            VStack(alignment: .leading, spacing: 4) {
                Text(tvStore.hasSeveralTVs ? "Connected Albums for \(tvStore.activeTV.name)" : "Connected Albums")
                    .font(.headline)
                Text("Connect shared albums from Apple Photos or Google Photos. A refresh sends photos that were added to an album and removes ones that were taken out. Other photos on the TV are left alone.")
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }

            albumList

            HStack {
                Button {
                    showingApplePicker = true
                } label: {
                    Label("Connect Apple Photos Album…", systemImage: "photo.on.rectangle.angled")
                }
                Button {
                    showingGoogleLink = true
                } label: {
                    Label("Connect Google Photos Link…", systemImage: "link")
                }
                Spacer()
                Button {
                    Task { await scheduler.refreshNow(showSummary: false, tvIDs: [tvStore.activeTVID]) }
                } label: {
                    Label("Refresh All Now", systemImage: "arrow.clockwise")
                }
                .disabled(store.autoRefreshSources.isEmpty || coordinator.isWorking)
                .help("Refresh every album that has Auto refresh turned on")
            }

            Divider()
            ScheduleSettings()

            Divider()
            DayScheduleSection()

            Divider()
            HStack(spacing: 10) {
                if coordinator.isWorking {
                    ProgressView(value: coordinator.progress)
                        .frame(width: 120)
                    Text(coordinator.statusText)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                    Button("Stop") { coordinator.cancelUpload() }
                        .controlSize(.small)
                } else if let errorMessage {
                    Label(errorMessage, systemImage: "exclamationmark.triangle.fill")
                        .font(.caption)
                        .foregroundStyle(.orange)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Spacer()
                Button("Done") { dismiss() }
                    .keyboardShortcut(.defaultAction)
            }
        }
        .padding(20)
        .frame(width: 640, height: 720)
        .sheet(isPresented: $showingApplePicker) {
            AlbumPickerView(title: String(localized: "Connect Apple Photos Albums"), actionTitle: String(localized: "Next"), sharedFirst: true) { albums in
                guard !albums.isEmpty else { return }
                connecting = PendingConnection(sources: albums.map { PhotoSource(kind: .appleAlbum(id: $0.id), title: $0.title) })
            }
        }
        // Waits until the picker or link sheet has closed, since one sheet can't open over another here.
        .sheet(item: Binding(
            get: { showingApplePicker || showingGoogleLink ? nil : connecting },
            set: { if $0 == nil { connecting = nil } }
        )) { pending in
            PhotoSelectionView(
                title: pending.sources.count == 1
                    ? String(localized: "Choose Photos from “\(pending.sources[0].title)”")
                    : String(localized: "Choose Photos from \(pending.sources.count) Albums"),
                mode: .connectAlbums,
                load: {
                    var found: [PhotoItem] = []
                    for source in pending.sources {
                        found += try await SourceStore.currentPhotos(of: source).items
                    }
                    return found
                },
                onConfirm: { finishConnecting(pending.sources, $0) }
            )
        }
        .sheet(item: $choosing) { source in
            PhotoSelectionView(
                title: String(localized: "Choose Photos from “\(source.title)”"),
                mode: .editAlbum,
                load: { try await SourceStore.currentPhotos(of: source).items },
                isInitiallyExcluded: { item in
                    guard let key = item.origin.stableKey else { return false }
                    return source.excludedKeys?.contains(key) ?? false
                },
                onConfirm: { saveChoice(for: source, $0) }
            )
        }
        .sheet(item: $previewing) { source in
            AlbumPreviewView(source: source)
        }
        .sheet(isPresented: $showingGoogleLink) {
            GoogleLinkSheet { source in
                connecting = PendingConnection(sources: [source])
            }
        }
        .confirmationDialog(
            "Disconnect “\(disconnecting?.title ?? "")”?",
            isPresented: Binding(get: { disconnecting != nil }, set: { if !$0 { disconnecting = nil } }),
            presenting: disconnecting
        ) { source in
            Button("Remove Its Photos from the TV", role: .destructive) {
                Task {
                    errorMessage = await coordinator.disconnect(source, removePhotos: true)
                    scheduler.scheduleChanged()
                }
            }
            Button("Keep Its Photos on the TV") {
                Task {
                    _ = await coordinator.disconnect(source, removePhotos: false)
                    scheduler.scheduleChanged()
                }
            }
            Button("Cancel", role: .cancel) {}
        } message: { _ in
            Text("Photos that are also in another connected album, or that you uploaded yourself, stay on the TV either way. Kept photos are treated like your own uploads from then on.")
        }
    }

    @ViewBuilder
    private var albumList: some View {
        if store.activeSources.isEmpty {
            VStack(spacing: 8) {
                Image(systemName: "rectangle.stack.badge.person.crop")
                    .font(.system(size: 34, weight: .light))
                    .foregroundStyle(.secondary)
                Text("No albums connected yet.")
                    .foregroundStyle(.secondary)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(Color.secondary.opacity(0.06), in: RoundedRectangle(cornerRadius: 8))
        } else {
            List {
                ForEach(store.activeSources) { source in
                    SourceRow(
                        source: source,
                        isBusy: coordinator.isWorking,
                        onRefresh: { refresh([source.id]) },
                        onPreview: { previewing = source },
                        onChoose: { choosing = source },
                        onShow: {
                            coordinator.addSource(source)
                            dismiss()
                        },
                        onDisconnect: { disconnecting = source }
                    )
                }
            }
            .listStyle(.bordered)
        }
    }

    /// Connects the albums the user confirmed, leaving out the photos they unticked, then uploads.
    private func finishConnecting(_ pending: [PhotoSource], _ result: PhotoSelectionResult) {
        let connected = pending.map { source -> PhotoSource in
            let unticked = result.deselected.filter { $0.sourceID == source.id }
            return store.connect(source.kind, title: source.title, excludedKeys: Set(unticked.compactMap(\.origin.stableKey)))
        }
        albumsConnected(connected)
    }

    /// Saves which of a connected album's photos go to the TV, and brings the TV in line.
    private func saveChoice(for source: PhotoSource, _ result: PhotoSelectionResult) {
        let inAlbum = Set((result.selected + result.deselected).compactMap(\.origin.stableKey))
        let unticked = Set(result.deselected.compactMap(\.origin.stableKey))
        // Keep earlier choices for photos that didn't show up this time, in case it was a hiccup.
        let earlier = (store.source(source.id)?.excludedKeys ?? []).subtracting(inAlbum)
        let keys = unticked.union(earlier)
        guard keys != (store.source(source.id)?.excludedKeys ?? []) else { return }
        store.setExcludedKeys(keys, for: source.id)
        refresh([source.id])
    }

    private func albumsConnected(_ sources: [PhotoSource]) {
        guard !sources.isEmpty else { return }
        scheduler.scheduleChanged()
        // Put the chosen photos on the TV right away rather than waiting for the schedule.
        refresh(sources.map(\.id))
    }

    private func refresh(_ ids: [UUID]) {
        errorMessage = nil
        Task {
            if !(await coordinator.refresh(ids, showSummary: false)), coordinator.isBusy {
                errorMessage = String(localized: "Another upload is running. Try again when it finishes.")
            }
        }
    }
}

private struct SourceRow: View {
    let source: PhotoSource
    let isBusy: Bool
    let onRefresh: () -> Void
    let onPreview: () -> Void
    let onChoose: () -> Void
    let onShow: () -> Void
    let onDisconnect: () -> Void

    @ObservedObject private var store = SourceStore.shared
    @AppStorage(SettingsKey.dayScheduleEnabled) private var dayScheduleEnabled = AppSettings.defaultDayScheduleEnabled

    var body: some View {
        HStack(alignment: .top, spacing: 10) {
            Image(systemName: source.systemImage)
                .foregroundStyle(.secondary)
                .frame(width: 18)
                .padding(.top, 2)
            VStack(alignment: .leading, spacing: 2) {
                Text(source.title)
                    .lineLimit(1)
                Text(detailLine)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                if let result = source.lastResult {
                    Text(result)
                        .font(.caption)
                        .foregroundStyle(source.lastRefreshFailed ? .orange : .secondary)
                        .lineLimit(2)
                        .fixedSize(horizontal: false, vertical: true)
                        .textSelection(.enabled)
                }
            }
            .contentShape(Rectangle())
            .onTapGesture(count: 2, perform: onPreview)
            .help("Double-click to preview this album's photos")
            Spacer(minLength: 8)
            Toggle("Auto refresh", isOn: Binding(
                get: { source.autoRefresh },
                set: { store.setAutoRefresh($0, for: source.id) }
            ))
            .toggleStyle(.checkbox)
            .help("Include this album in scheduled refreshes")
            Button(action: onRefresh) {
                Image(systemName: "arrow.clockwise")
            }
            .buttonStyle(.borderless)
            .disabled(isBusy)
            .help("Refresh this album on the TV now")
            Button(action: onPreview) {
                Image(systemName: "square.grid.2x2")
            }
            .buttonStyle(.borderless)
            .help("Preview this album's photos")
            Menu {
                Button("Preview Photos…", action: onPreview)
                Button("Choose Which Photos Go to the TV…", action: onChoose)
                Button("Show Photos in Window", action: onShow)
                if case .googleAlbum(let link) = source.kind, let url = URL(string: link) {
                    Link("Open in Browser", destination: url)
                }
                Divider()
                Button("Disconnect…", role: .destructive, action: onDisconnect)
            } label: {
                Image(systemName: "ellipsis.circle")
            }
            .menuStyle(.borderlessButton)
            .fixedSize()
            .disabled(isBusy)
        }
        .padding(.vertical, 3)
    }

    private var detailLine: String {
        var parts = [source.serviceName]
        if dayScheduleEnabled, source.autoRefresh {
            parts.append(DaySchedule.describe(source.days ?? DaySchedule.allDays))
        }
        if let count = source.photoCount { parts.append(String(localized: "\(count) photos")) }
        if let left = source.excludedKeys?.count, left > 0 { parts.append(String(localized: "\(left) left out")) }
        if let date = source.lastRefreshed {
            parts.append(String(localized: "refreshed \(date.formatted(.relative(presentation: .named)))"))
        } else {
            parts.append(String(localized: "not refreshed yet"))
        }
        return parts.joined(separator: " · ")
    }
}

/// The on/off switch and schedule for automatic refreshes.
private struct ScheduleSettings: View {
    @EnvironmentObject private var scheduler: RefreshScheduler
    @ObservedObject private var store = SourceStore.shared
    @AppStorage(SettingsKey.autoRefreshEnabled, store: .standard) private var enabled = AppSettings.defaultAutoRefreshEnabled
    @AppStorage(SettingsKey.refreshFrequency) private var frequency = AppSettings.defaultRefreshFrequency
    @AppStorage(SettingsKey.refreshMinuteOfDay) private var minuteOfDay = AppSettings.defaultRefreshMinuteOfDay
    @AppStorage(SettingsKey.refreshWeekday) private var weekday = AppSettings.defaultRefreshWeekday
    @AppStorage(SettingsKey.refreshIntervalMinutes) private var intervalMinutes = AppSettings.defaultRefreshIntervalMinutes
    @State private var openAtLogin = LoginItem.isEnabled
    @State private var loginError: String?

    private var selectedFrequency: RefreshFrequency { RefreshFrequency(rawValue: frequency) ?? .daily }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Toggle("Refresh connected albums automatically", isOn: $enabled)
                .font(.body.weight(.medium))

            HStack(spacing: 12) {
                Picker("Refresh", selection: $frequency) {
                    ForEach(RefreshFrequency.allCases) { option in
                        Text(option.label).tag(option.rawValue)
                    }
                }
                .fixedSize()

                if selectedFrequency == .minutes {
                    IntervalField(minutes: $intervalMinutes)
                }

                if selectedFrequency == .weekly {
                    Picker("on", selection: $weekday) {
                        ForEach(1...7, id: \.self) { day in
                            Text(Calendar.current.weekdaySymbols[day - 1]).tag(day)
                        }
                    }
                    .fixedSize()
                }

                if selectedFrequency.usesTimeOfDay {
                    DatePicker("at", selection: timeBinding, displayedComponents: .hourAndMinute)
                        .fixedSize()
                }
            }
            .disabled(!enabled)

            Group {
                if !enabled {
                    Text("Automatic refresh is off. Albums only refresh when you click Refresh.")
                } else if store.autoRefreshSources.isEmpty {
                    Text("No album has Auto refresh turned on.")
                } else if scheduler.isRefreshing {
                    Text("Refreshing now…")
                } else if !TVStore.shared.isHere(TVStore.shared.activeTV) {
                    Text("This TV is at \(TVStore.shared.location(TVStore.shared.activeTV.locationID)?.name ?? String(localized: "another location")). Its albums refresh when this Mac is on that network.")
                } else if let next = scheduler.nextRuns[TVStore.shared.activeTVID] {
                    Text("Next refresh: \(next.formatted(date: .abbreviated, time: .shortened)) (\(RefreshSchedule.current(TVStore.shared.activeDefaults).description)).")
                }
                if enabled, let last = scheduler.lastRunSummaries[TVStore.shared.activeTVID] {
                    Text(last)
                }
            }
            .font(.caption)
            .foregroundStyle(.secondary)

            Toggle("Open PixtureFrame at login", isOn: $openAtLogin)
                .onChange(of: openAtLogin) { _, newValue in
                    guard newValue != LoginItem.isEnabled else { return }
                    loginError = LoginItem.setEnabled(newValue)
                    openAtLogin = LoginItem.isEnabled
                }
            if let loginError {
                Text(loginError)
                    .font(.caption)
                    .foregroundStyle(.orange)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Text("Refreshes happen while PixtureFrame is running. With automatic refresh on, closing the window leaves the app running in the menu bar. If the Mac was asleep at refresh time, the refresh runs soon after it wakes. The TV must be on or in Art Mode.")
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
        .onChange(of: enabled) { _, _ in scheduler.scheduleChanged() }
        .onChange(of: frequency) { _, _ in scheduler.scheduleChanged() }
        .onChange(of: minuteOfDay) { _, _ in scheduler.scheduleChanged() }
        .onChange(of: weekday) { _, _ in scheduler.scheduleChanged() }
        .onChange(of: intervalMinutes) { _, _ in scheduler.scheduleChanged() }
        .onChange(of: store.autoRefreshSources.map(\.id)) { _, _ in scheduler.scheduleChanged() }
        .onAppear { openAtLogin = LoginItem.isEnabled }
    }

    private var timeBinding: Binding<Date> {
        Binding(
            get: {
                Calendar.current.date(bySettingHour: minuteOfDay / 60, minute: minuteOfDay % 60, second: 0, of: Date()) ?? Date()
            },
            set: { date in
                let parts = Calendar.current.dateComponents([.hour, .minute], from: date)
                minuteOfDay = (parts.hour ?? 0) * 60 + (parts.minute ?? 0)
            }
        )
    }
}

/// Minutes between refreshes: pick a common value from the menu, or type any whole number from 1 to 120.
private struct IntervalField: View {
    @Binding var minutes: Int
    @State private var text = ""
    @FocusState private var focused: Bool

    var body: some View {
        HStack(spacing: 4) {
            TextField("Minutes", text: $text)
                .frame(width: 44)
                .multilineTextAlignment(.trailing)
                .focused($focused)
                .onSubmit(commit)
                .onChange(of: focused) { _, isFocused in
                    if !isFocused { commit() }
                }
            Stepper("", value: clampedBinding, in: RefreshSchedule.intervalRange)
                .labelsHidden()
            Menu {
                ForEach(RefreshSchedule.intervalPresets, id: \.self) { preset in
                    Button(Self.label(preset)) { minutes = preset }
                }
            } label: {
                Text(minutes == 1 ? "minute" : "minutes")
            }
            .menuStyle(.borderlessButton)
            .fixedSize()
            .help("Choose a common interval, or type any number of minutes from 1 to 120")
        }
        .onAppear { text = "\(RefreshSchedule.clampedInterval(minutes))" }
        .onChange(of: minutes) { _, newValue in text = "\(newValue)" }
    }

    private var clampedBinding: Binding<Int> {
        Binding(get: { RefreshSchedule.clampedInterval(minutes) }, set: { minutes = $0 })
    }

    /// Accepts what was typed if it's a whole number, kept within 1–120; otherwise puts back the old value.
    private func commit() {
        let digits = text.trimmingCharacters(in: .whitespaces)
        if let value = Int(digits) {
            minutes = RefreshSchedule.clampedInterval(value)
        }
        text = "\(minutes)"
    }

    private static func label(_ minutes: Int) -> String {
        switch minutes {
        case 1: return String(localized: "1 minute")
        case 60: return String(localized: "60 minutes (1 hour)")
        case 90: return String(localized: "90 minutes (1½ hours)")
        case 120: return String(localized: "120 minutes (2 hours)")
        default: return String(localized: "\(minutes) minutes")
        }
    }
}

/// Asks for a Google Photos shared-album link and checks it before connecting.
private struct GoogleLinkSheet: View {
    let onConnect: (PhotoSource) -> Void

    @Environment(\.dismiss) private var dismiss
    @ObservedObject private var store = SourceStore.shared
    @State private var link = ""
    @State private var checking = false
    @State private var errorMessage: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Connect a Google Photos Album")
                .font(.headline)
            Text("In Google Photos, open the album and click Share › Create link (or Copy link). Paste the link here. Anyone with the link can see the album, and PixtureFrame reads it the same way, without signing in to Google.")
                .font(.callout)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)

            TextField("Album link", text: $link, prompt: Text("https://photos.app.goo.gl/…"))
                .textFieldStyle(.roundedBorder)
                .onSubmit { Task { await connect() } }
                .disabled(checking)

            if checking {
                HStack(spacing: 8) {
                    ProgressView().controlSize(.small)
                    Text("Reading the album…")
                }
            } else if let errorMessage {
                Label(errorMessage, systemImage: "exclamationmark.triangle.fill")
                    .foregroundStyle(.orange)
                    .fixedSize(horizontal: false, vertical: true)
            }

            HStack {
                Spacer()
                Button("Cancel", role: .cancel) { dismiss() }
                    .keyboardShortcut(.cancelAction)
                Button("Connect") { Task { await connect() } }
                    .keyboardShortcut(.defaultAction)
                    .disabled(link.trimmingCharacters(in: .whitespaces).isEmpty || checking)
            }
        }
        .padding(20)
        .frame(width: 480)
    }

    private func connect() async {
        guard let url = GooglePhotosAlbum.normalizedLink(link) else {
            errorMessage = GooglePhotosError.notAGoogleLink.localizedDescription
            return
        }
        checking = true
        errorMessage = nil
        defer { checking = false }
        do {
            let contents = try await GooglePhotosAlbum.fetch(link: url)
            // Connected only once the user has chosen its photos.
            let source = PhotoSource(kind: .googleAlbum(link: url.absoluteString), title: contents.title)
            dismiss()
            onConnect(source)
        } catch {
            errorMessage = error.localizedDescription
        }
    }
}
