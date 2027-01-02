import AppKit
import SwiftUI

/// Where "Add Photos" in Other Frames takes the user.
enum AddPhotosRoute {
    case folders, photosAlbums, art
}

/// "Other Frames": set up frames besides the Samsung TV (Fraimic, Meural, Google Photos album, email, folder).
struct DisplaysView: View {
    let onDone: () -> Void
    /// Points the main window at the frame and opens a photo chooser.
    var onAddPhotos: ((UUID, AddPhotosRoute) -> Void)?
    @ObservedObject private var store = DisplayStore.shared
    @State private var selection: UUID?
    @State private var showingWizard = false
    @State private var showingSetup = false
    @State private var confirmingFeedRemoval = false
    @State private var isRemovingFeed = false
    @State private var feedProblem: FeedProblem?

    /// Why a web feed couldn't be taken off the web.
    private struct FeedProblem {
        let id: UUID
        let reason: String
    }

    var body: some View {
        VStack(spacing: 0) {
            HSplitView {
                list
                    .frame(minWidth: 210, idealWidth: 230, maxWidth: 280)
                Group {
                    if let id = selection, let display = store.display(id) {
                        DisplayEditor(display: display)
                            .id(id)
                    } else {
                        emptyDetail
                    }
                }
                .frame(minWidth: 380, maxWidth: .infinity, maxHeight: .infinity)
            }
            Divider()
            HStack {
                Text("The Samsung Frame TV keeps its own settings, albums and schedules. These frames get the photos you tick in the main window when you click Send to Frames.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                Spacer()
                if let onAddPhotos, let id = selection, let display = store.display(id) {
                    Menu("Add Photos to \(display.name)…") {
                        Button("Choose Folders…") { onAddPhotos(id, .folders) }
                        Button("Choose Photos Albums…") { onAddPhotos(id, .photosAlbums) }
                        Button("Browse Public Domain Art…") { onAddPhotos(id, .art) }
                    }
                    .fixedSize()
                    .help("Switches the main window to this frame and opens a chooser. Tick the photos you want, then click Send.")
                }
                Button("Search for All Frames…") { showingSetup = true }
                    .help("Runs the setup wizard again: finds every Frame TV and other frame on this network and sets up the ones you pick")
                Button("Done", action: onDone)
                    .keyboardShortcut(.defaultAction)
            }
            .padding(14)
        }
        .onAppear {
            if selection == nil { selection = store.displays.first?.id }
        }
        .sheet(isPresented: $showingSetup) {
            FirstRunSetupView(isFirstRun: false) { showingSetup = false }
                .environmentObject(TVStore.shared)
        }
        .sheet(isPresented: $showingWizard) {
            AddFrameWizard { added in
                showingWizard = false
                if let added { selection = added }
            }
        }
    }

    private var list: some View {
        VStack(spacing: 0) {
            List(selection: $selection) {
                ForEach(store.displays) { display in
                    Label(display.destinationLabel, systemImage: display.kind.systemImage)
                        .tag(display.id)
                }
            }
            Divider()
            HStack(spacing: 4) {
                Menu {
                    Button("Find My Frames…") { showingWizard = true }
                    Divider()
                    ForEach(DisplayKind.otherFrames) { kind in
                        Button {
                            selection = store.add(kind).id
                        } label: {
                            Text("\(kind.title) – \(kind.reaches)")
                        }
                    }
                } label: {
                    Image(systemName: "plus")
                }
                .menuStyle(.borderlessButton)
                .fixedSize()
                .help("Add a frame")
                Button {
                    guard let id = selection else { return }
                    if store.mayHavePicturesOnline(id) {
                        confirmingFeedRemoval = true
                    } else {
                        remove(id)
                    }
                } label: {
                    Image(systemName: "minus")
                }
                .buttonStyle(.borderless)
                .disabled(selection == nil || isRemovingFeed)
                .help("Remove this frame (photos already on it stay there)")
                if isRemovingFeed { ProgressView().controlSize(.small) }
                Spacer()
            }
            .padding(8)
        }
        .confirmationDialog("Remove this web feed?", isPresented: $confirmingFeedRemoval, presenting: selection) { id in
            Button("Remove and Delete Its Pictures", role: .destructive) { removeFeed(id) }
        } message: { _ in
            Text("Its links stop working, and its pictures are deleted from the PixtureFrame cloud.")
        }
        .alert("The web feed's pictures are still online", isPresented: Binding(
            get: { feedProblem != nil },
            set: { if !$0 { feedProblem = nil } }
        ), presenting: feedProblem) { problem in
            Button("OK", role: .cancel) {}
            Button("Remove From This Mac Only", role: .destructive) { remove(problem.id) }
        } message: { problem in
            Text("\(problem.reason)\n\nThe web feed is still in the list, so you can try again. If you remove it from this Mac only, anyone with its link can still see the pictures.")
        }
    }

    private func remove(_ id: UUID) {
        store.remove(id)
        selection = store.displays.first?.id
    }

    private func removeFeed(_ id: UUID) {
        isRemovingFeed = true
        Task {
            defer { isRemovingFeed = false }
            do {
                try await store.removeWebFeed(id)
                if selection == id { selection = store.displays.first?.id }
            } catch {
                feedProblem = FeedProblem(id: id, reason: error.localizedDescription)
            }
        }
    }

    private var emptyDetail: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Add a frame with the + button, or let PixtureFrame look for it.")
                .font(.headline)
            Button("Find My Frames…") { showingWizard = true }
                .controlSize(.large)
            ForEach(DisplayKind.otherFrames) { kind in
                Label {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(kind.title).fontWeight(.medium)
                        Text(kind.reaches).font(.caption).foregroundStyle(.secondary)
                    }
                } icon: {
                    Image(systemName: kind.systemImage)
                }
            }
            Spacer()
        }
        .padding(20)
    }
}

/// Settings for one frame.
private struct DisplayEditor: View {
    @State var display: SavedDisplay
    @ObservedObject private var store = DisplayStore.shared
    @ObservedObject private var google = GoogleAuth.shared
    @AppStorage(GoogleAuth.clientIDKey, store: .standard) private var googleClientID = ""
    @State private var checkResult: String?
    @State private var isChecking = false
    @State private var problem: String?
    @State private var isSearching = false
    @State private var foundFraimics: [DiscoveredFraimic]?
    @State private var searchNote: String?
    @State private var isSettingWakes = false
    @State private var wakeResult: String?

    var body: some View {
        Form {
            Section {
                TextField("Name", text: $display.name)
                LabeledContent("Kind", value: display.kind.title)
                LabeledContent("Pictures", value: display.renderSpec.summary)
            }
            switch display.kind {
            case .samsungFrame: EmptyView() // Kept in Manage TVs.
            case .fraimic: fraimicSection
            case .meural: meuralSection
            case .googlePhotosAlbum: googleSection
            case .email: emailSection
            case .folderExport: folderSection
            case .webFeed: webFeedSection
            }
            if display.canFollowSchedule {
                followSection
            }
            if let status = store.statusLines[display.id] {
                Section("Latest") {
                    Text(status).font(.callout).foregroundStyle(.secondary)
                }
            }
            if let problem {
                Section {
                    Label(problem, systemImage: "exclamationmark.triangle")
                        .foregroundStyle(.orange)
                }
            }
        }
        .formStyle(.grouped)
        .task {
            // A Fraimic that has never shown a picture: look for it straight away.
            if display.kind == .fraimic, display.currentItemID == nil, foundFraimics == nil {
                await findFraimics()
            }
        }
        .onChange(of: display) { _, changed in
            store.update(changed)
        }
        .onReceive(store.$displays) { all in
            // Pick up changes made elsewhere, e.g. the album ID after the first send.
            if let fresh = all.first(where: { $0.id == display.id }), fresh != display {
                display = fresh
            }
        }
    }

    // MARK: Following a TV's schedule

    private var followSection: some View {
        Section("Schedule") {
            Picker("Follow", selection: Binding(
                get: { display.followsTVID },
                set: { display.followsTVID = $0 }
            )) {
                Text("Only when I press Send to Frames").tag(UUID?.none)
                ForEach(TVStore.shared.tvs) { tv in
                    Text("\(tv.name)'s albums and day schedule").tag(UUID?.some(tv.id))
                }
            }
            Text("When this follows a TV, each scheduled refresh of that TV sends its albums for the day here too, or the Guest showcase in Guest mode. Photos from albums that are off for the day are taken off frames that can delete. It works even if the TV itself isn't set up.")
                .font(.caption)
                .foregroundStyle(.secondary)
        }
    }

    // MARK: Fraimic and Meural

    private var orientationPicker: some View {
        Picker("Hangs", selection: Binding(
            get: { display.resolvedOrientation },
            set: { display.orientation = $0 }
        )) {
            ForEach(FrameOrientation.allCases) { Text($0.label).tag($0) }
        }
    }

    @ViewBuilder
    private var fraimicSection: some View {
        Section("Fraimic Canvas") {
            TextField("Address", text: Binding(get: { display.host ?? "" }, set: { display.host = $0 }), prompt: Text("fraimic.local or 192.168.1.50"))
            Picker("Model", selection: Binding(
                get: { display.fraimicModel ?? .standard },
                set: { display.fraimicModel = $0 }
            )) {
                ForEach(FraimicModel.allCases) { Text($0.label).tag($0) }
            }
            orientationPicker
            HStack {
                Button(isSearching ? "Searching…" : "Find on Network") { Task { await findFraimics() } }
                    .disabled(isSearching)
                checkButton
            }
            if let foundFraimics {
                if foundFraimics.isEmpty {
                    Text(searchNote ?? String(localized: "No Fraimic answered. Tap the frame to wake it (its Wi-Fi is off while it sleeps), make sure it's on the same Wi-Fi as this Mac, then search again."))
                        .font(.caption)
                        .foregroundStyle(.orange)
                } else {
                    ForEach(foundFraimics) { frame in
                        HStack {
                            VStack(alignment: .leading, spacing: 2) {
                                Text(frame.serviceName.map { String(localized: "\($0) at \(frame.host)") } ?? String(localized: "Fraimic at \(frame.host)"))
                                if let summary = frame.summary {
                                    Text(summary).font(.caption).foregroundStyle(.secondary)
                                }
                            }
                            Spacer()
                            if display.resolvedHost == frame.host {
                                Label("In use", systemImage: "checkmark.circle.fill")
                                    .foregroundStyle(.green)
                            } else {
                                Button("Use") {
                                    display.host = frame.host
                                    checkResult = frame.summary.map { String(localized: "Connected: \($0).") } ?? String(localized: "Connected.")
                                    Task { await readModel() }
                                }
                            }
                        }
                    }
                }
            }
            HStack {
                Button(isSettingWakes ? "Setting…" : "Wake It for Each Change") { Task { await setWakeSchedule() } }
                    .disabled(isSettingWakes)
                    .help("Sets the frame's own wake schedule to the rotation below, so it's awake when the next picture is due.")
                if let wakeResult {
                    Text(wakeResult).font(.caption).foregroundStyle(.secondary)
                }
            }
            Text("A sleeping Fraimic has its Wi-Fi off, so nothing on the network can wake it. Tap it to wake it, or press Wake It for Each Change (while it's awake) so it wakes itself on the rotation below. A picture that misses it waits and goes the moment it wakes. Waking often uses more battery.")
                .font(.caption)
                .foregroundStyle(.secondary)
        }
        rotationSection
    }

    @ViewBuilder
    private var meuralSection: some View {
        Section("Meural Canvas") {
            TextField("IP address", text: Binding(get: { display.host ?? "" }, set: { display.host = $0 }), prompt: Text("192.168.1.60"))
            orientationPicker
            HStack {
                checkButton
            }
            Text("Find the Canvas's IP address in the Meural app (Canvas settings) or your router's device list. Photos are shown as a Meural \"postcard\": after its preview time the Canvas goes back to its own playlist until the next change below, so pick a rotation at least as often as that preview time.")
                .font(.caption)
                .foregroundStyle(.secondary)
        }
        rotationSection
    }

    @ViewBuilder
    private var checkButton: some View {
        Button(isChecking ? "Checking…" : "Check Connection") { Task { await checkConnection() } }
            .disabled(isChecking)
        if let checkResult {
            Text(checkResult).font(.caption).foregroundStyle(.secondary)
        }
    }

    @ViewBuilder
    private var rotationSection: some View {
        Section("Rotation") {
            IntervalPicker(
                title: String(localized: "Change picture"),
                minutes: Binding(get: { display.rotationMinutes ?? 0 }, set: { display.rotationMinutes = $0 }),
                presets: [
                    IntervalPreset(0, String(localized: "Only when I send photos")),
                    IntervalPreset(5, String(localized: "Every 5 minutes")),
                    IntervalPreset(15, String(localized: "Every 15 minutes")),
                    IntervalPreset(30, String(localized: "Every 30 minutes")),
                    IntervalPreset(60, String(localized: "Every hour")),
                    IntervalPreset(180, String(localized: "Every 3 hours")),
                    IntervalPreset(360, String(localized: "Every 6 hours")),
                    IntervalPreset(720, String(localized: "Every 12 hours")),
                    IntervalPreset(1440, String(localized: "Once a day")),
                ]
            )
            Toggle("Shuffle", isOn: Binding(get: { display.shuffle ?? false }, set: { display.shuffle = $0 }))
            let count = FraimicLibrary.itemIDs(for: display.id, records: store.records(for: display.id)).count
            LabeledContent("Pictures in rotation", value: "\(count)")
            HStack {
                Button("Show Next Picture Now") { Task { await store.showNext(on: display.id) } }
                    .disabled(count == 0)
                Button("Clear Rotation", role: .destructive) { clearRotation() }
                    .disabled(count == 0)
            }
            Text("This Mac keeps the pictures and sends the next one when it's due, so it needs to be awake and on the same network.")
                .font(.caption)
                .foregroundStyle(.secondary)
        }
    }

    private func checkConnection() async {
        isChecking = true
        defer { isChecking = false }
        let reachable: Bool
        var info: String?
        if display.kind == .meural {
            let target = MeuralTarget(display: display)
            reachable = await target.isReachable() == true
            if reachable { info = await target.info() }
        } else {
            let target = FraimicTarget(display: display)
            reachable = await target.isReachable() == true
            if reachable {
                info = await target.info()
                await readModel()
                info = [info, display.fraimicModel?.label].compactMap { $0 }.joined(separator: ", ")
            }
        }
        if reachable {
            checkResult = info.map { String(localized: "Connected: \($0).") } ?? String(localized: "Connected.")
        } else {
            checkResult = String(localized: "No answer. Check the address, and that the frame is awake.")
        }
    }

    private func findFraimics() async {
        isSearching = true
        defer { isSearching = false }
        let result = await FraimicDiscovery.find()
        searchNote = result.localNetworkDenied && result.frames.isEmpty
            ? String(localized: "macOS is blocking PixtureFrame from the local network. Turn it on in System Settings > Privacy & Security > Local Network, then search again.")
            : nil
        foundFraimics = result.frames
        // One frame and nothing that works yet: just use it.
        if result.frames.count == 1, let frame = result.frames.first,
           display.resolvedHost.isEmpty || display.resolvedHost == "fraimic.local" {
            display.host = frame.host
            checkResult = frame.summary.map { String(localized: "Found and connected: \($0).") } ?? String(localized: "Found and connected.")
            await readModel()
        }
    }

    /// Picks the 13.3" or 31.5" layout from what the frame says it is.
    private func readModel() async {
        if let model = await FraimicTarget.detectModel(host: display.resolvedHost) {
            display.fraimicModel = model
        }
    }

    private func setWakeSchedule() async {
        isSettingWakes = true
        defer { isSettingWakes = false }
        let minutes = display.rotationMinutes ?? 0
        do {
            try await FraimicTarget(display: display).setWakeSchedule(everyMinutes: minutes > 0 ? max(minutes, 15) : nil)
            wakeResult = minutes > 0
                ? String(localized: "The frame now wakes every \(max(minutes, 15)) minutes, and this Mac sends the next picture while it's awake.")
                : String(localized: "Scheduled wakes are off. The frame wakes only when tapped.")
        } catch {
            wakeResult = error.localizedDescription
        }
    }

    private func clearRotation() {
        let ids = store.records(for: display.id).map(\.remoteID)
        let target = store.makeTarget(for: display)
        Task {
            do {
                try await target.remove(ids)
                problem = nil
                store.removeRecords(remoteIDs: Set(ids), for: display.id)
            } catch {
                problem = error.localizedDescription
            }
        }
    }

    // MARK: Google Photos

    @ViewBuilder
    private var googleSection: some View {
        Section("Google Photos") {
            TextField("OAuth client ID", text: $googleClientID, prompt: Text("…apps.googleusercontent.com"))
            HStack {
                if google.isSignedIn {
                    Label("Signed in", systemImage: "checkmark.circle.fill").foregroundStyle(.green)
                    Spacer()
                    Button("Sign Out") { google.signOut() }
                } else {
                    Button(google.isSigningIn ? "Signing In…" : "Sign In to Google") {
                        Task {
                            do {
                                problem = nil
                                try await google.signIn()
                            } catch {
                                problem = error.localizedDescription
                            }
                        }
                    }
                    .disabled(google.isSigningIn || googleClientID.isEmpty)
                }
            }
            Text("Needs a Google Cloud project with the Photos Library API turned on and an OAuth client of type iOS (bundle ID com.kay2ventures.FrameUploader). Paste its client ID above. Google only lets this app see the album it creates, not the rest of your library.")
                .font(.caption)
                .foregroundStyle(.secondary)
        }
        Section("Album") {
            if let link = display.albumURL.flatMap(URL.init(string:)) {
                Link("Open “\(display.name)” in Google Photos", destination: link)
            } else {
                Text("The album “\(display.name)” is created the first time you send photos.")
                    .foregroundStyle(.secondary)
            }
            Text("Then follow it from your frames: in the Aura app, add the album and turn on Auto-Add; on a Google TV or Nest Hub, choose it in Ambient mode / Photo Frame settings.")
                .font(.caption)
                .foregroundStyle(.secondary)
        }
    }

    // MARK: Email

    private var presetPicker: some View {
        Picker("Screen", selection: Binding(
            get: { display.resolvedPreset },
            set: { display.sizePreset = $0 }
        )) {
            ForEach(FrameSizePreset.allCases) { Text($0.label).tag($0) }
        }
    }

    @ViewBuilder
    private var emailSection: some View {
        Section("Email") {
            TextField("Frame's email address", text: Binding(get: { display.emailAddress ?? "" }, set: { display.emailAddress = $0 }), prompt: Text("yourframe@ourskylight.com"))
            presetPicker
            orientationPicker
            Text("Sending opens new messages in your mail app with the photos attached, up to about 17 MB each (Skylight takes 25 MB). Press Send in each one. The frame adds them; this app can't remove them later.")
                .font(.caption)
                .foregroundStyle(.secondary)
        }
    }

    // MARK: Web feed

    @ObservedObject private var cloud = PartyCloud.shared

    @ViewBuilder
    private var webFeedSection: some View {
        Section("PixtureFrame Account") {
            CloudPlanNotice()
            CloudSignInView()
        }
        Section("Links") {
            if let userID = cloud.userID, cloud.isSignedIn, let feedID = display.feedID {
                feedLink(String(localized: "Image (TRMNL, DAKboard, Home Assistant)"), WebFeedTarget.imageLink(userID: userID, feedID: feedID))
                feedLink(String(localized: "Slideshow page (Echo Show, Fire TV, iPad, Raspberry Pi)"), WebFeedTarget.pageLink(userID: userID, feedID: feedID))
                feedLink(String(localized: "Feed (JSON)"), WebFeedTarget.feedLink(userID: userID, feedID: feedID))
            } else {
                Text("Sign in above to get this frame's links.")
                    .foregroundStyle(.secondary)
            }
            Text("Anyone with a link can see the pictures on it, so share it only with your own frames. The links work once you've sent photos here.")
                .font(.caption)
                .foregroundStyle(.secondary)
        }
        Section("Picture") {
            presetPicker
            orientationPicker
            Text("TRMNL: add the Image Display plugin and paste the image link. DAKboard and Home Assistant: use the image link as a photo or picture URL. Echo Show or Fire TV: open the slideshow page in the Silk browser.")
                .font(.caption)
                .foregroundStyle(.secondary)
        }
        rotationSection
    }

    private func feedLink(_ title: String, _ url: URL?) -> some View {
        LabeledContent(title) {
            if let url {
                HStack {
                    Text(url.absoluteString)
                        .font(.caption.monospaced())
                        .lineLimit(1)
                        .truncationMode(.middle)
                        .textSelection(.enabled)
                    Button("Copy") {
                        NSPasteboard.general.clearContents()
                        NSPasteboard.general.setString(url.absoluteString, forType: .string)
                    }
                }
            }
        }
    }

    // MARK: Folder

    @ViewBuilder
    private var folderSection: some View {
        Section("Folder") {
            LabeledContent("Folder", value: display.folderPath ?? String(localized: "None chosen"))
            Button("Choose Folder…", action: chooseFolder)
            presetPicker
            orientationPicker
            Text("Use a folder on the frame's SD card or USB drive, or any folder you copy from. With Replace my previous send on, photos this app wrote earlier are deleted; nothing else in the folder is touched.")
                .font(.caption)
                .foregroundStyle(.secondary)
        }
    }

    private func chooseFolder() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.canCreateDirectories = true
        panel.allowsMultipleSelection = false
        panel.prompt = String(localized: "Use Folder")
        panel.message = String(localized: "Choose where PixtureFrame puts photos for \(display.name).")
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do {
            display.folderBookmark = try url.bookmarkData(options: .withSecurityScope, includingResourceValuesForKeys: nil, relativeTo: nil)
            display.folderPath = url.path
            problem = nil
        } catch {
            problem = String(localized: "Couldn't keep access to that folder: \(error.localizedDescription)")
        }
    }
}

/// "Send to Frames": pick which frames get the ticked photos.
struct SendToDisplaysView: View {
    let onManage: () -> Void
    let onDone: () -> Void
    @EnvironmentObject private var coordinator: UploadCoordinator
    @ObservedObject private var store = DisplayStore.shared
    @AppStorage("displaySendChosen", store: .standard) private var chosenRaw = ""
    @AppStorage("displaySendSkipDuplicates", store: .standard) private var skipDuplicates = true
    @AppStorage("displaySendReplacePrevious", store: .standard) private var replacePrevious = false
    @State private var showingInkPreview = false

    private var chosenInkFrames: [SavedDisplay] { store.displays.filter { $0.isEInk && chosen.contains($0.id) } }

    private var chosen: Set<UUID> {
        Set(chosenRaw.split(separator: ",").compactMap { UUID(uuidString: String($0)) })
    }

    private func setChosen(_ id: UUID, _ isOn: Bool) {
        var ids = chosen
        if isOn { ids.insert(id) } else { ids.remove(id) }
        chosenRaw = ids.map(\.uuidString).joined(separator: ",")
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("Send \(coordinator.includedCount) Photos to Frames")
                .font(.headline)
            if store.displays.isEmpty {
                Text("No other frames set up yet.")
                    .foregroundStyle(.secondary)
            } else {
                VStack(alignment: .leading, spacing: 8) {
                    ForEach(store.displays) { display in
                        Toggle(isOn: Binding(get: { chosen.contains(display.id) }, set: { setChosen(display.id, $0) })) {
                            VStack(alignment: .leading, spacing: 1) {
                                Text(display.destinationLabel)
                                Text("\(display.kind.title) · \(display.renderSpec.summary)")
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }
                        }
                    }
                }
                Divider()
                Toggle("Skip photos a frame already has", isOn: $skipDuplicates)
                Toggle("Replace my previous send", isOn: $replacePrevious)
                    .help("Removes photos this app sent to a frame earlier that aren't in this batch. Works for Fraimic, Meural, Google Photos albums and folders; email can't take photos back.")
            }
            HStack {
                Button("Set Up Frames…", action: onManage)
                if !chosenInkFrames.isEmpty {
                    Button("Preview on E Ink…") { showingInkPreview = true }
                        .disabled(coordinator.includedCount == 0)
                        .help("See each photo the way the frame will show it, in its six ink colors, before sending")
                }
                Spacer()
                Button("Cancel", action: onDone)
                    .keyboardShortcut(.cancelAction)
                Button("Send") {
                    let ids = store.displays.map(\.id).filter { chosen.contains($0) }
                    coordinator.sendToDisplays(DisplaySendOptions(displayIDs: ids, skipDuplicates: skipDuplicates, replacePrevious: replacePrevious))
                    onDone()
                }
                .keyboardShortcut(.defaultAction)
                .disabled(store.displays.allSatisfy { !chosen.contains($0.id) } || coordinator.includedCount == 0)
            }
            .toggleStyle(.checkbox)
        }
        .toggleStyle(.checkbox)
        .padding(20)
        .frame(width: 520)
        .sheet(isPresented: $showingInkPreview) {
            EInkPreviewView(items: coordinator.items.filter(\.isIncluded), displays: chosenInkFrames) { showingInkPreview = false }
        }
    }
}
