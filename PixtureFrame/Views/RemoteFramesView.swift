import SwiftUI

/// Hub mode, both sides: making this Mac the hub for the house it's in, and changing the frames of
/// every hub on the account from here.
struct RemoteFramesView: View {
    var onDone: () -> Void

    @ObservedObject private var cloud = PartyCloud.shared
    @ObservedObject private var hub = HubService.shared
    @ObservedObject private var remote = RemoteFrames.shared
    @State private var hubToRemove: HubInfo?

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Label("Remote Frames & Hub", systemImage: "antenna.radiowaves.left.and.right").font(.title2.bold())
                Spacer()
                if let progress = remote.progress {
                    ProgressView().controlSize(.small)
                    Text(progress).foregroundStyle(.secondary)
                }
            }
            Text("Leave a Mac running at a house as its hub, and change that house's frames from any Mac signed in to the same account.")
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)

            Form {
                Section("Your PixtureFrame account") {
                    CloudSignInView(emailLabel: String(localized: "Your Email"))
                    if let problem = cloud.problem, !cloud.isSignedIn {
                        Label(problem, systemImage: "exclamationmark.triangle").foregroundStyle(.orange)
                    }
                }
                CloudPlanNotice()
                if cloud.isSignedIn || hub.isOn {
                    HubSection()
                }
                if cloud.isSignedIn {
                    if remote.hasLoaded, remote.hubs.isEmpty {
                        Section("Frames at other houses") {
                            Text("No hubs yet. Install PixtureFrame on the Mac that stays at the house, sign in there with this email, and turn on hub mode in this window.")
                                .foregroundStyle(.secondary)
                        }
                    }
                    ForEach(remote.hubs) { info in
                        RemoteHubSection(hub: info, isThisMac: info.id == hub.hubID) { hubToRemove = info }
                    }
                }
            }
            .formStyle(.grouped)

            if let problem = remote.problem {
                Label(problem, systemImage: "exclamationmark.triangle").foregroundStyle(.orange)
            } else if let note = remote.note {
                Label(note, systemImage: "checkmark.circle").foregroundStyle(.secondary)
            }
            HStack {
                Spacer()
                Button("Done", action: onDone).keyboardShortcut(.defaultAction)
            }
        }
        .padding(20)
        .frame(width: 640, height: 700)
        // Restarts when the account changes; stops when the window closes.
        .task(id: cloud.userID) {
            remote.useAccount(cloud.userID)
            while !Task.isCancelled {
                if !remote.isBusy { await remote.refresh() }
                try? await Task.sleep(for: .seconds(15))
            }
        }
        .confirmationDialog(
            "Remove “\(hubToRemove?.name ?? "")” from your account?",
            isPresented: Binding(get: { hubToRemove != nil }, set: { if !$0 { hubToRemove = nil } }),
            presenting: hubToRemove
        ) { info in
            Button("Remove Hub", role: .destructive) { Task { await remote.removeHub(info) } }
        } message: { _ in
            Text("Hub mode turns off on that Mac, and the copies of the photos you sent are deleted from the cloud. Photos already on its TVs stay there.")
        }
    }
}

/// This Mac as a hub.
private struct HubSection: View {
    @ObservedObject private var hub = HubService.shared
    @ObservedObject private var tvStore = TVStore.shared
    @State private var name = HubService.shared.name
    @State private var opensAtLogin = LoginItem.isEnabled
    @State private var loginProblem: String?

    var body: some View {
        Section {
            Toggle("Use this Mac as a hub", isOn: Binding(
                get: { hub.isOn || hub.isStarting },
                set: { on in
                    if on { Task { await hub.turnOn(named: name) } } else { hub.turnOff() }
                }
            ))
            .disabled(hub.isStarting)
            TextField("Name of this house", text: $name)
                .onSubmit { hub.rename(to: name) }
            if hub.isOn {
                Toggle("Open PixtureFrame at login", isOn: Binding(
                    get: { opensAtLogin },
                    set: { on in
                        loginProblem = LoginItem.setEnabled(on)
                        opensAtLogin = LoginItem.isEnabled
                    }
                ))
                if let loginProblem {
                    Text(loginProblem).font(.caption).foregroundStyle(.orange)
                }
                let frames = tvStore.tvsHere.filter { !$0.host.isEmpty }
                LabeledContent("Frames here", value: frames.isEmpty ? String(localized: "None set up yet") : frames.map(\.name).joined(separator: ", "))
                if let contact = hub.lastContact {
                    LabeledContent("Last checked in", value: contact.formatted(date: .omitted, time: .shortened))
                }
            }
            if let problem = hub.problem {
                Label(problem, systemImage: "exclamationmark.triangle").foregroundStyle(.orange)
            }
        } header: {
            Text("This Mac")
        } footer: {
            Text("For a Mac that stays at the house, on the same network as its frames. It stays awake while hub mode is on, and PixtureFrame keeps running in the menu bar. Set up and pair each TV on it first.")
        }
    }
}

/// One hub on the account, with its frames.
private struct RemoteHubSection: View {
    let hub: HubInfo
    let isThisMac: Bool
    var onRemove: () -> Void

    @ObservedObject private var remote = RemoteFrames.shared

    var body: some View {
        Section {
            LabeledContent("Hub") {
                HStack(spacing: 6) {
                    Circle().fill(hub.isOnline ? .green : .secondary).frame(width: 8, height: 8)
                    Text(status)
                }
            }
            Picker("Showing", selection: Binding(
                get: { hub.frameMode },
                set: { mode in Task { await remote.setMode(mode, on: hub) } }
            )) {
                ForEach(FrameMode.allCases) { Text($0.title).tag($0) }
            }
            .pickerStyle(.segmented)
            .disabled(remote.isBusy)
            if hub.isPending {
                PendingLabel(isOnline: hub.isOnline)
            }
            if let problem = hub.problem {
                Label(problem, systemImage: "exclamationmark.triangle").foregroundStyle(.orange)
            }
            let frames = remote.frames(of: hub)
            if frames.isEmpty {
                Text("This hub hasn't reported any frames yet. Set up a TV on it.").foregroundStyle(.secondary)
            }
            ForEach(frames) { frame in
                RemoteFrameRow(frame: frame, hubIsOnline: hub.isOnline)
            }
            Button("Remove This Hub…", role: .destructive, action: onRemove)
                .disabled(remote.isBusy)
        } header: {
            Text(isThisMac ? String(localized: "\(hub.name) (this Mac)") : hub.name)
        }
    }

    private var status: String {
        if hub.isOnline { return String(localized: "Running") }
        guard let seen = hub.lastSeen else { return String(localized: "Not seen yet") }
        return String(localized: "Last seen \(seen.formatted(.relative(presentation: .named)))")
    }
}

private struct PendingLabel: View {
    let isOnline: Bool

    var body: some View {
        Label(
            isOnline ? "Waiting for the hub to make your change." : "The hub is off or offline. It makes your change when it's back.",
            systemImage: "clock"
        )
        .font(.callout)
        .foregroundStyle(.secondary)
    }
}

private struct RemoteFrameRow: View {
    let frame: HubFrame
    let hubIsOnline: Bool

    @EnvironmentObject private var coordinator: UploadCoordinator
    @ObservedObject private var remote = RemoteFrames.shared
    @State private var slideshowOn = false
    @State private var minutes = 15
    @State private var shuffle = false

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Label(frame.name, systemImage: "photo.artframe").font(.headline)
            Text(details).font(.callout).foregroundStyle(.secondary)
        }
        .onAppear(perform: load)
        .onChange(of: saved) { _, _ in load() }

        if frame.isPending { PendingLabel(isOnline: hubIsOnline) }
        if let problem = frame.problem {
            Label(problem, systemImage: "exclamationmark.triangle").foregroundStyle(.orange)
        }

        Toggle("Slideshow", isOn: $slideshowOn)
        if slideshowOn {
            IntervalPicker(
                title: String(localized: "Change photo"),
                minutes: $minutes,
                presets: SlideshowInterval.options.map { IntervalPreset($0.minutes, $0.label) }
            )
            Toggle("Shuffle", isOn: $shuffle)
        }
        if draft != saved {
            Button("Apply Slideshow Settings") {
                Task {
                    await remote.change(frame, HubWanted(slideshowEnabled: slideshowOn, slideshowMinutes: minutes, slideshowShuffle: shuffle))
                }
            }
            .disabled(remote.isBusy)
        }

        let ticked = coordinator.items.filter(\.isIncluded)
        HStack {
            Button(ticked.isEmpty ? "Send Ticked Photos" : "Send \(ticked.count) Ticked Photos") {
                Task { await remote.send(ticked, to: frame) }
            }
            .disabled(ticked.isEmpty || remote.isBusy)
            .help(ticked.isEmpty ? "Add photos to the main window's list and tick them first." : "Sends the photos ticked in the main window's list.")
            Button("Refresh Albums Now") {
                Task { await remote.change(frame, HubWanted(refreshAlbums: true)) }
            }
            .disabled(remote.isBusy)
        }

        let photos = remote.photos(on: frame)
        if !photos.isEmpty {
            LabeledContent("Sent from here", value: String(localized: "\(photos.count) photos"))
            ScrollView(.horizontal) {
                LazyHStack(spacing: 8) {
                    ForEach(photos) { photo in
                        RemotePhotoCell(photo: photo)
                    }
                }
            }
            .frame(height: 96)
            Button("Take All of These Off") { Task { await remote.remove(photos) } }
                .disabled(remote.isBusy)
        }
    }

    private struct Slideshow: Equatable {
        var on: Bool
        var minutes: Int
        var shuffle: Bool
    }

    private var draft: Slideshow { Slideshow(on: slideshowOn, minutes: minutes, shuffle: shuffle) }

    /// What the hub has, or will have once it makes the change that's waiting.
    private var saved: Slideshow {
        let wanted = frame.isPending ? frame.wanted : HubWanted()
        return Slideshow(
            on: wanted.slideshowEnabled ?? frame.status.slideshowEnabled ?? false,
            minutes: wanted.slideshowMinutes ?? frame.status.slideshowMinutes ?? 15,
            shuffle: wanted.slideshowShuffle ?? frame.status.slideshowShuffle ?? false
        )
    }

    private func load() {
        slideshowOn = saved.on
        minutes = saved.minutes
        shuffle = saved.shuffle
    }

    private var details: String {
        var parts: [String] = []
        if !frame.place.isEmpty { parts.append(frame.place) }
        if hubIsOnline, let online = frame.status.online { parts.append(online ? String(localized: "answering") : String(localized: "not answering (asleep or off Wi-Fi)")) }
        if let pictures = frame.status.pictures { parts.append(String(localized: "\(pictures) photos on it")) }
        if let albums = frame.status.albums, !albums.isEmpty { parts.append(String(localized: "albums: \(albums.joined(separator: ", "))")) }
        if let followers = frame.status.followers, !followers.isEmpty { parts.append(String(localized: "also feeds \(followers.joined(separator: ", "))")) }
        return parts.joined(separator: " · ")
    }
}

private struct RemotePhotoCell: View {
    let photo: HubPhoto
    @ObservedObject private var remote = RemoteFrames.shared

    var body: some View {
        ZStack(alignment: .topTrailing) {
            Group {
                if let image = remote.thumbnails[photo.id] {
                    Image(nsImage: image).resizable().scaledToFill()
                } else {
                    Rectangle().fill(.quaternary)
                }
            }
            .frame(width: 144, height: 81)
            .clipShape(RoundedRectangle(cornerRadius: 6))
            Button {
                Task { await remote.remove([photo]) }
            } label: {
                Image(systemName: "xmark.circle.fill").symbolRenderingMode(.palette).foregroundStyle(.white, .black.opacity(0.6))
            }
            .buttonStyle(.plain)
            .padding(4)
            .disabled(remote.isBusy)
            .help("Take this photo off the frame")
            .accessibilityLabel("Take \(photo.name) off the frame")
        }
        .help(photo.name)
        .task { await remote.loadThumbnail(photo) }
    }
}
