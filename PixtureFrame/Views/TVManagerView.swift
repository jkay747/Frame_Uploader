import SwiftUI

/// Chooses which TV the window and Settings work with, grouped by location.
struct TVPicker: View {
    let title: String
    @ObservedObject private var tvStore = TVStore.shared

    var body: some View {
        Picker(title, selection: Binding(get: { tvStore.activeTVID }, set: { tvStore.select($0) })) {
            ForEach(tvStore.locations) { location in
                Section(location.name) {
                    ForEach(tvStore.tvs(in: location.id)) { tv in
                        Text(tv.name).tag(tv.id)
                    }
                }
            }
        }
    }
}

/// The toolbar menu: which TV the window is working with, and where the Mac is.
struct TVMenu: View {
    let onCheck: () -> Void
    let onManage: () -> Void
    var onManageFrames: () -> Void = {}
    @ObservedObject private var tvStore = TVStore.shared
    @ObservedObject private var displayStore = DisplayStore.shared

    var body: some View {
        Menu {
            ForEach(tvStore.locations) { location in
                Section(sectionTitle(location)) {
                    ForEach(tvStore.tvs(in: location.id)) { tv in
                        Button {
                            tvStore.select(tv.id)
                            displayStore.selectFrame(nil)
                        } label: {
                            if tv.id == tvStore.activeTVID && displayStore.activeFrame == nil {
                                Label(rowTitle(tv), systemImage: "checkmark")
                            } else {
                                Text(rowTitle(tv))
                            }
                        }
                    }
                }
            }
            if !displayStore.displays.isEmpty {
                Section("Other Frames") {
                    ForEach(displayStore.displays) { display in
                        Button {
                            displayStore.selectFrame(display.id)
                        } label: {
                            if display.id == displayStore.activeFrameID {
                                Label(display.destinationLabel, systemImage: "checkmark")
                            } else {
                                Text(display.destinationLabel)
                            }
                        }
                    }
                }
            }
            Divider()
            Button("Find All Frames (Setup Wizard)…") { FrameSetupAction.wizard.post() }
            Button("Check Which TVs Are Here…", action: onCheck)
            Button("Manage TVs & Locations…", action: onManage)
            Button("Set Up Other Frames…", action: onManageFrames)
            Button("Remote Frames & Hub…") { FrameSetupAction.remoteFrames.post() }
        } label: {
            if let frame = displayStore.activeFrame {
                Label(frame.destinationLabel, systemImage: frame.kind.systemImage)
                    .labelStyle(.titleAndIcon)
            } else {
                Label(tvStore.activeTV.name, systemImage: tvStore.reachable.contains(tvStore.activeTVID) ? "tv.fill" : "tv")
                    .labelStyle(.titleAndIcon)
            }
        }
        .help("Choose which TV or frame to work with. Each TV has its own albums, schedule and settings; other frames get the photos you send them.")
    }

    private func sectionTitle(_ location: TVLocation) -> String {
        location.id == tvStore.currentLocationID && tvStore.locations.count > 1 ? String(localized: "\(location.name) (here)") : location.name
    }

    private func rowTitle(_ tv: FrameTV) -> String {
        if tv.host.isEmpty { return String(localized: "\(tv.name) (not set up)") }
        return tvStore.reachable.contains(tv.id) ? "\(tv.name) ●" : tv.name
    }
}

/// "Check Which TVs Are Here": runs the network check and lists what answered.
struct TVCheckView: View {
    let onManage: () -> Void
    let onDone: () -> Void

    @ObservedObject private var tvStore = TVStore.shared
    @State private var hasChecked = false

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text(title)
                .font(.headline)

            if !hasChecked || tvStore.isCheckingNetwork {
                HStack(spacing: 10) {
                    ProgressView().controlSize(.small)
                    Text("Asking each TV whether it's on this network…")
                        .foregroundStyle(.secondary)
                }
                .frame(maxWidth: .infinity, minHeight: 120)
            } else {
                results
            }

            HStack {
                Button("Manage TVs & Locations…", action: onManage)
                Spacer()
                Button("Check Again") { Task { await tvStore.checkNetwork() } }
                    .disabled(tvStore.isCheckingNetwork)
                Button("Done", action: onDone)
                    .keyboardShortcut(.defaultAction)
            }
        }
        .padding(20)
        .frame(width: 440)
        .task {
            await tvStore.checkNetwork()
            hasChecked = true
        }
    }

    private var hereLocation: TVLocation? { tvStore.location(tvStore.currentLocationID) }

    private var title: String {
        guard hasChecked, !tvStore.isCheckingNetwork else { return String(localized: "Checking Which TVs Are Here") }
        if let hereLocation, tvStore.locations.count > 1 { return String(localized: "TVs at \(hereLocation.name)") }
        return String(localized: "TVs Here")
    }

    /// TVs at other locations that answered too (rare: two locations sharing a network).
    private var alsoAnswered: [FrameTV] {
        tvStore.tvs.filter { tvStore.reachable.contains($0.id) && !tvStore.isHere($0) }
    }

    @ViewBuilder
    private var results: some View {
        let here = tvStore.tvsHere
        let found = here.filter { tvStore.reachable.contains($0.id) }.count + alsoAnswered.count

        Text(summary(found: found, of: here.count))
            .font(.callout)
            .foregroundStyle(.secondary)
            .fixedSize(horizontal: false, vertical: true)

        VStack(alignment: .leading, spacing: 8) {
            ForEach(here) { tv in row(tv) }
            if !alsoAnswered.isEmpty {
                Divider()
                Text("Also answered")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.secondary)
                ForEach(alsoAnswered) { tv in row(tv, showLocation: true) }
            }
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color.secondary.opacity(0.08), in: RoundedRectangle(cornerRadius: 8))

        if found == 0 {
            Text("If a TV should be here, make sure it's on (not unplugged or in deep sleep) and on the same Wi-Fi network as this Mac. If macOS asked whether PixtureFrame may find devices on your local network, allow it in System Settings › Privacy & Security › Local Network.")
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private func summary(found: Int, of count: Int) -> String {
        let time = tvStore.lastNetworkCheck.map { " " + String(localized: "Checked at \($0.formatted(date: .omitted, time: .shortened)).") } ?? ""
        if count == 0 && found == 0 { return String(localized: "No TVs are saved for this location.") + time }
        if found == 0 { return String(localized: "None of the TVs answered on this network.") + time }
        return String(localized: "\(found) TVs answered on this network.") + time
    }

    private func row(_ tv: FrameTV, showLocation: Bool = false) -> some View {
        let answered = tvStore.reachable.contains(tv.id)
        let status: String
        if tv.host.isEmpty {
            status = String(localized: "Not set up yet")
        } else if answered {
            status = String(localized: "Found at \(tv.host)")
        } else {
            status = String(localized: "Didn't answer at \(tv.host)")
        }
        let location = showLocation ? tvStore.location(tv.locationID)?.name : nil
        return HStack(spacing: 10) {
            Image(systemName: answered ? "checkmark.circle.fill" : (tv.host.isEmpty ? "circle.dashed" : "xmark.circle"))
                .foregroundStyle(answered ? Color.green : Color.secondary)
            VStack(alignment: .leading, spacing: 1) {
                Text(location.map { "\(tv.name) (\($0))" } ?? tv.name)
                Text(status)
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            Spacer()
            if tv.id == tvStore.activeTVID {
                Text("Selected")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
    }
}

/// Adding, naming, moving and removing TVs and locations, and saying where the Mac is.
struct TVManagerView: View {
    /// Shown as a sheet from the main window; in Settings it's a tab and needs no Done button.
    var onDone: (() -> Void)?

    @ObservedObject private var tvStore = TVStore.shared
    @ObservedObject private var sources = SourceStore.shared
    @State private var settingUp: FrameTV?
    @State private var removingTV: FrameTV?
    @State private var removingLocation: TVLocation?
    @State private var unlocking: TVLocation?
    /// Watched so the locks follow the test unlock on the Pro tab.
    @AppStorage(Premium.testUnlockKey, store: .standard) private var testUnlocked = false

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            VStack(alignment: .leading, spacing: 4) {
                Text("TVs & Locations")
                    .font(.headline)
                Text("Each TV has its own connected albums, schedule, mat and slideshow settings, pairing and upload history, kept on this Mac. Scheduled refreshes run for the TVs at the location this Mac is at; the others wait until you're back on their network.")
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }

            HStack {
                Picker("This Mac is at", selection: Binding(
                    get: { tvStore.currentLocationID ?? tvStore.activeTV.locationID },
                    set: { tvStore.setCurrentLocation($0) }
                )) {
                    ForEach(tvStore.locations) { location in
                        Text(location.name).tag(location.id)
                    }
                }
                .fixedSize()
                Button("Check Now") { Task { await tvStore.checkNetwork() } }
                    .disabled(tvStore.isCheckingNetwork)
                if tvStore.isCheckingNetwork {
                    ProgressView().controlSize(.small)
                }
                Spacer()
            }
            Text(checkSummary)
                .font(.caption)
                .foregroundStyle(.secondary)

            List {
                ForEach(tvStore.locations) { location in
                    Section {
                        ForEach(tvStore.tvs(in: location.id)) { tv in
                            row(tv)
                        }
                        Button {
                            let tv = tvStore.addTV(in: location.id)
                            settingUp = tv
                        } label: {
                            Label("Add a TV Here…", systemImage: "plus")
                        }
                        .buttonStyle(.borderless)
                    } header: {
                        locationHeader(location)
                    }
                }
            }
            .listStyle(.bordered)
            .frame(minHeight: 260)

            HStack {
                Button {
                    let location = tvStore.addLocation(named: String(localized: "New Location"))
                    settingUp = tvStore.addTV(in: location.id)
                } label: {
                    Label("Add Location…", systemImage: "house.badge.plus" )
                }
                .help("Add a place with its own Frame TVs, such as another house")
                if !testUnlocked {
                    Text("One location is free. Extra ones are a one-time purchase each.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                Spacer()
                if let onDone {
                    Button("Done", action: onDone)
                        .keyboardShortcut(.defaultAction)
                }
            }
        }
        .padding(20)
        .sheet(item: $settingUp) { tv in
            VStack(alignment: .leading, spacing: 16) {
                Text(tvStore.setupTitle(for: tv))
                    .font(.title2.weight(.semibold))
                Text("Find the TV on the network this Mac is on now. To set up a TV somewhere else, type its IP address, or come back when you're there.")
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                TVFinderView(forTV: tv.id) { host in
                    tvStore.setHost(host, for: tv.id)
                    settingUp = nil
                }
                HStack {
                    Spacer()
                    Button("Later") { settingUp = nil }
                        .keyboardShortcut(.cancelAction)
                }
            }
            .padding(24)
            .frame(width: 500)
        }
        .sheet(item: $unlocking) { location in
            LocationUnlockView(location: location) { unlocking = nil }
        }
        .confirmationDialog(
            "Remove “\(removingTV?.name ?? "")”?",
            isPresented: Binding(get: { removingTV != nil }, set: { if !$0 { removingTV = nil } }),
            presenting: removingTV
        ) { tv in
            Button("Remove TV", role: .destructive) { tvStore.removeTV(tv.id) }
            Button("Cancel", role: .cancel) {}
        } message: { _ in
            Text("Its connected albums, schedule, settings and upload history are forgotten. Photos already on the TV stay there.")
        }
        .confirmationDialog(
            "Remove “\(removingLocation?.name ?? "")”?",
            isPresented: Binding(get: { removingLocation != nil }, set: { if !$0 { removingLocation = nil } }),
            presenting: removingLocation
        ) { location in
            Button("Remove Location and Its TVs", role: .destructive) { tvStore.removeLocation(location.id) }
            Button("Cancel", role: .cancel) {}
        } message: { location in
            let count = tvStore.tvs(in: location.id).count
            Text(count == 0 ? "It has no TVs." : "Its \(count) TVs and their albums, schedules, settings and upload history are forgotten. Photos already on the TVs stay there.")
        }
    }

    private var checkSummary: String {
        guard let last = tvStore.lastNetworkCheck else { return String(localized: "Not checked yet.") }
        let count = tvStore.reachable.count
        let answered = count == 0 ? String(localized: "no TV answered") : String(localized: "\(count) TVs answered")
        return String(localized: "Checked \(last.formatted(date: .omitted, time: .shortened)): \(answered). The app checks again when this Mac changes networks or wakes.")
    }

    private func locationHeader(_ location: TVLocation) -> some View {
        HStack {
            NameField(name: location.name) { tvStore.renameLocation(location.id, to: $0) }
                .font(.headline)
            if location.id == tvStore.currentLocationID {
                Text("Here")
                    .font(.caption.weight(.semibold))
                    .padding(.horizontal, 6)
                    .padding(.vertical, 2)
                    .background(Color.green.opacity(0.2), in: Capsule())
            }
            if tvStore.isLocked(location.id) {
                Button { unlocking = location } label: { Label("Unlock…", systemImage: "lock.fill") }
                    .help("An extra location: its TVs get no photos until it's unlocked")
            }
            Spacer()
            Button(role: .destructive) {
                removingLocation = location
            } label: {
                Image(systemName: "trash")
            }
            .buttonStyle(.borderless)
            .disabled(tvStore.locations.count == 1 || tvStore.tvs(in: location.id).count == tvStore.tvs.count)
            .help("Remove this location and its TVs")
        }
    }

    private func row(_ tv: FrameTV) -> some View {
        HStack(spacing: 10) {
            Circle()
                .fill(tvStore.reachable.contains(tv.id) ? Color.green : Color.secondary.opacity(0.4))
                .frame(width: 8, height: 8)
                .help(tvStore.reachable.contains(tv.id) ? "Answered at the last check" : "Didn't answer at the last check")
            VStack(alignment: .leading, spacing: 2) {
                NameField(name: tv.name) { tvStore.renameTV(tv.id, to: $0) }
                Text(details(tv))
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            Spacer()
            if tvStore.locations.count > 1 {
                Picker("Location", selection: Binding(
                    get: { tv.locationID },
                    set: { tvStore.moveTV(tv.id, to: $0) }
                )) {
                    ForEach(tvStore.locations) { location in
                        Text(location.name).tag(location.id)
                    }
                }
                .labelsHidden()
                .fixedSize()
            }
            Button(tv.host.isEmpty ? "Set Up…" : "Find Again…") { settingUp = tv }
            if tv.id == tvStore.activeTVID {
                Text("In use")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            } else {
                Button("Use") { tvStore.select(tv.id) }
                    .help("Work with this TV in the main window and Settings")
            }
            Button(role: .destructive) {
                removingTV = tv
            } label: {
                Image(systemName: "trash")
            }
            .buttonStyle(.borderless)
            .disabled(tvStore.tvs.count == 1)
            .help("Remove this TV")
        }
        .padding(.vertical, 2)
    }

    private func details(_ tv: FrameTV) -> String {
        var parts: [String] = []
        parts.append(tv.host.isEmpty ? String(localized: "Not set up yet") : tv.host)
        let albums = sources.sources(for: tv.id).count
        parts.append(albums == 0 ? String(localized: "no connected albums") : String(localized: "\(albums) connected albums"))
        if let saved = TVPhotoIndex.shared.snapshot(for: tv.id) {
            parts.append(String(localized: "\(saved.photos.count) photos on it \(saved.updatedAt.formatted(.relative(presentation: .named)))"))
        }
        return parts.joined(separator: " · ")
    }
}

/// A name that's edited in place and saved when the user presses Return or leaves the field.
private struct NameField: View {
    let name: String
    let onCommit: (String) -> Void
    @State private var text = ""
    @FocusState private var focused: Bool

    var body: some View {
        TextField("Name", text: $text)
            .textFieldStyle(.plain)
            .focused($focused)
            .onAppear { text = name }
            .onChange(of: name) { _, newValue in if !focused { text = newValue } }
            .onSubmit { onCommit(text) }
            .onChange(of: focused) { _, isFocused in
                if !isFocused, text != name { onCommit(text) }
            }
    }
}
