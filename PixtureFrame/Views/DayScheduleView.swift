import SwiftUI

/// The day schedule's switch and a line about what's on the TV today, shown under the refresh schedule.
struct DayScheduleSection: View {
    @EnvironmentObject private var scheduler: RefreshScheduler
    @ObservedObject private var store = SourceStore.shared
    @AppStorage(SettingsKey.autoRefreshEnabled, store: .standard) private var autoRefreshEnabled = AppSettings.defaultAutoRefreshEnabled
    @AppStorage(SettingsKey.dayScheduleEnabled) private var enabled = AppSettings.defaultDayScheduleEnabled
    @AppStorage(SettingsKey.dayChangeMinuteOfDay) private var changeMinute = AppSettings.defaultDayChangeMinuteOfDay
    @State private var showingDays = false

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Toggle("Show different albums on different days", isOn: $enabled)
                    .disabled(!autoRefreshEnabled)
                Spacer()
                Button("Choose Days…") { showingDays = true }
                    .disabled(!autoRefreshEnabled || store.autoRefreshSources.isEmpty)
            }
            Text(statusLine)
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
        .onChange(of: enabled) { _, _ in scheduler.dayPlanChanged() }
        .sheet(isPresented: $showingDays) {
            DayScheduleSheet { scheduler.dayPlanChanged() }
        }
    }

    private var statusLine: String {
        guard autoRefreshEnabled else {
            return String(localized: "Turn on automatic refresh to show different albums on different days.")
        }
        guard enabled, let today = scheduler.todaysAlbums else {
            return String(localized: "Every album with Auto refresh turned on stays on the TV every day.")
        }
        let day = DaySchedule.dayName(today.weekday)
        let change = RefreshSchedule.timeString(changeMinute)
        guard !today.sources.isEmpty else {
            return String(localized: "Today (\(day)) has no albums, so only your own uploads are on the TV. Albums change over at \(change).")
        }
        let names = today.sources.map { "“\($0.title)”" }.joined(separator: ", ")
        let order = today.shuffled ? String(localized: "shuffled together") : String(localized: "in order")
        return String(localized: "Today (\(day)): \(names), \(order). Albums change over each day at \(change).")
    }
}

/// Picks the days each album is on the TV, and whether each day's photos are shuffled.
struct DayScheduleSheet: View {
    /// Called when the sheet closes after something changed, so today's albums go on the TV.
    let onChange: () -> Void

    @Environment(\.dismiss) private var dismiss
    @ObservedObject private var store = SourceStore.shared
    @AppStorage(SettingsKey.dayChangeMinuteOfDay) private var changeMinute = AppSettings.defaultDayChangeMinuteOfDay
    @AppStorage(SettingsKey.slideshowMinutes) private var slideshowMinutes = AppSettings.defaultSlideshowMinutes
    @State private var shuffled = DaySchedule.current(TVStore.shared.activeDefaults).shuffledDays
    @State private var changed = false

    private let days = DaySchedule.orderedDays

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            VStack(alignment: .leading, spacing: 4) {
                Text("Albums by Day")
                    .font(.headline)
                Text("Tick the days each album is on the TV. Each day at the change time, that day's albums go up and the others come off. The day's photos then play as a slideshow, changing \(SlideshowInterval.label(for: slideshowMinutes)). With Shuffle ticked, photos from all of the day's albums are mixed together; otherwise they play in order.")
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }

            ScrollView {
                Grid(alignment: .leading, horizontalSpacing: 14, verticalSpacing: 8) {
                    GridRow {
                        Text("Album")
                            .foregroundStyle(.secondary)
                        ForEach(days, id: \.self) { day in
                            Text(DaySchedule.shortDayName(day))
                                .foregroundStyle(.secondary)
                                .gridColumnAlignment(.center)
                        }
                    }
                    .font(.caption.weight(.semibold))

                    Divider()

                    ForEach(store.autoRefreshSources) { source in
                        GridRow {
                            albumTitle(source)
                            ForEach(days, id: \.self) { day in
                                Toggle("", isOn: dayBinding(source, day))
                                    .labelsHidden()
                                    .toggleStyle(.checkbox)
                                    .help("Show “\(source.title)” every \(DaySchedule.dayName(day))")
                            }
                        }
                    }

                    Divider()

                    GridRow {
                        Label("Shuffle", systemImage: "shuffle")
                        ForEach(days, id: \.self) { day in
                            Toggle("", isOn: shuffleBinding(day))
                                .labelsHidden()
                                .toggleStyle(.checkbox)
                                .help("Mix the photos from all albums on the TV on \(DaySchedule.dayName(day))")
                        }
                    }
                }
                .padding(.vertical, 4)
            }
            .frame(maxHeight: 320)

            if !emptyDays.isEmpty {
                Label("No albums on \(emptyDays.map(DaySchedule.dayName).joined(separator: ", ")): only your own uploads are on the TV then.", systemImage: "info.circle")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }

            HStack {
                DatePicker("Change albums at", selection: changeTime, displayedComponents: .hourAndMinute)
                    .fixedSize()
                Spacer()
            }
            Text("Albums with Auto refresh turned off aren't listed and stay as they are. The TV must be on or in Art Mode at the change time; if it isn't, the change happens as soon as it can be reached.")
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)

            HStack {
                Spacer()
                Button("Done") { dismiss() }
                    .keyboardShortcut(.defaultAction)
            }
        }
        .padding(20)
        .frame(width: 600)
        .onDisappear {
            if changed { onChange() }
        }
    }

    private func albumTitle(_ source: PhotoSource) -> some View {
        Menu {
            Button("Every Day") { setDays(DaySchedule.allDays, for: source) }
            Button("Weekdays") { setDays([2, 3, 4, 5, 6], for: source) }
            Button("Weekends") { setDays([1, 7], for: source) }
            Button("No Days") { setDays([], for: source) }
        } label: {
            Label(source.title, systemImage: source.systemImage)
                .lineLimit(1)
                .truncationMode(.tail)
        }
        .menuStyle(.borderlessButton)
        .frame(maxWidth: 220, alignment: .leading)
        .help("Set “\(source.title)” to a common set of days")
    }

    private var emptyDays: [Int] {
        days.filter { day in !store.autoRefreshSources.contains { $0.isScheduled(on: day) } }
    }

    private func setDays(_ newDays: Set<Int>, for source: PhotoSource) {
        store.setDays(newDays, for: source.id)
        changed = true
    }

    private func dayBinding(_ source: PhotoSource, _ day: Int) -> Binding<Bool> {
        Binding(
            get: { store.source(source.id)?.isScheduled(on: day) ?? false },
            set: { isOn in
                var current = store.source(source.id)?.days ?? DaySchedule.allDays
                if isOn { current.insert(day) } else { current.remove(day) }
                setDays(current, for: source)
            }
        )
    }

    private func shuffleBinding(_ day: Int) -> Binding<Bool> {
        Binding(
            get: { shuffled.contains(day) },
            set: { isOn in
                let defaults = TVStore.shared.activeDefaults
                DaySchedule.setShuffle(isOn, on: day, defaults)
                shuffled = DaySchedule.current(defaults).shuffledDays
                changed = true
            }
        )
    }

    private var changeTime: Binding<Date> {
        Binding(
            get: {
                Calendar.current.date(bySettingHour: changeMinute / 60, minute: changeMinute % 60, second: 0, of: Date()) ?? Date()
            },
            set: { date in
                let parts = Calendar.current.dateComponents([.hour, .minute], from: date)
                changeMinute = (parts.hour ?? 0) * 60 + (parts.minute ?? 0)
                changed = true
            }
        )
    }
}
