import AppKit
import SwiftUI
import UniformTypeIdentifiers

/// Home, Guest and Party modes: what the TVs and the frames following them show. Every location has its own
/// mode, party and guest messages; with more than one, the window opens on the selected TV's.
struct GuestModeView: View {
    var onDone: () -> Void

    @EnvironmentObject private var tvStore: TVStore
    @State private var chosen: UUID?

    private var locationID: UUID { tvStore.location(chosen)?.id ?? tvStore.activeTV.locationID }

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Text("Home, Guest & Party").font(.title2.bold())
                Text("PRO")
                    .font(.caption2.bold())
                    .padding(.horizontal, 6)
                    .padding(.vertical, 2)
                    .background(.tint.opacity(0.2), in: Capsule())
                Spacer()
                if tvStore.locations.count > 1 {
                    Picker("Location", selection: Binding(get: { locationID }, set: { chosen = $0 })) {
                        ForEach(tvStore.locations) { location in
                            Text(location.name).tag(location.id)
                        }
                    }
                    .fixedSize()
                    .help("Each location has its own mode, party photos and guest messages")
                }
                Button("Done", action: onDone).keyboardShortcut(.defaultAction)
            }
            .padding()
            LocationModeView(place: Guests.shared.at(locationID))
                .id(locationID)
        }
        .frame(width: 640, height: 700)
    }
}

/// One location's mode, party, showcase and guest messages.
private struct LocationModeView: View {
    let place: LocationGuests

    @EnvironmentObject private var scheduler: RefreshScheduler
    @EnvironmentObject private var coordinator: UploadCoordinator
    @EnvironmentObject private var tvStore: TVStore
    @ObservedObject private var guest: GuestMode
    @ObservedObject private var index = LibraryIndex.shared
    @ObservedObject private var party: PartyUploads
    @State private var emailProblem: String?
    @AppStorage(GuestMode.unsplashKeyDefaultsKey, store: .standard) private var unsplashKey = ""
    @State private var isSwitching = false
    @State private var problem: String?
    @State private var setUp: SetUpTab = .party

    /// The part of the window being set up.
    enum SetUpTab: Hashable {
        case party, guest, host

        var systemImage: String {
            switch self {
            case .party: return FrameMode.party.systemImage
            case .guest: return FrameMode.guest.systemImage
            case .host: return "key"
            }
        }
    }

    private let columns = [GridItem(.adaptive(minimum: 170), spacing: 8)]

    init(place: LocationGuests) {
        self.place = place
        guest = place.guest
        party = place.uploads
    }

    var body: some View {
        VStack(spacing: 0) {
            modeBar
                .padding(.horizontal)
                .padding(.bottom, 12)
            Divider()
            Picker("Set up", selection: $setUp) {
                Label("Party", systemImage: SetUpTab.party.systemImage).tag(SetUpTab.party)
                Label("Guest", systemImage: SetUpTab.guest.systemImage).tag(SetUpTab.guest)
                Label("Host", systemImage: SetUpTab.host.systemImage).tag(SetUpTab.host)
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .frame(width: 380)
            .padding(.top, 10)
            switch setUp {
            case .party: partyForm
            case .guest: guestForm
            case .host: HostWelcomeForm(place: place)
            }
        }
        .task {
            if place.host.messages.contains(where: { $0.info.enabled || $0.info.titleCardEnabled }) {
                setUp = .host
            } else {
                setUp = guest.mode == .guest ? .guest : .party
            }
            await index.load()
        }
    }

    // MARK: Switching

    private var modeBar: some View {
        VStack(alignment: .leading, spacing: 6) {
            Picker("Showing", selection: Binding(
                get: { guest.mode },
                set: { switchMode($0) }
            )) {
                ForEach(FrameMode.allCases) { mode in
                    Label(mode.title, systemImage: mode.systemImage).tag(mode)
                }
            }
            .pickerStyle(.segmented)
            .disabled(isSwitching || guest.isBuilding || guest.isAddingPartyPhotos)
            Text(modeDescription)
                .font(.caption)
                .foregroundStyle(.secondary)
            if let problem {
                Label(problem, systemImage: "exclamationmark.triangle")
                    .font(.caption)
                    .foregroundStyle(.orange)
            }
        }
    }

    private var modeDescription: String {
        switch guest.mode {
        case .home:
            return named(String(localized: "The TVs show your connected albums as usual."))
        case .guest:
            return named(String(localized: "The TVs here and the frames that follow them show the Guest showcase, shuffled. Your albums are off the TVs until you switch back to Home. Photos you uploaded by hand aren't touched."))
        case .party:
            return named(String(localized: "The TVs here and the frames that follow them show only your party photos, shuffled. Switch back to Home and your albums return. Photos you uploaded by hand aren't touched."))
        }
    }

    /// Says which location it's about when there are several, and that nothing changes until the Mac is there.
    private func named(_ text: String) -> String {
        guard tvStore.locations.count > 1, let location = tvStore.location(place.id) else { return text }
        let isHere = tvStore.tvsHere.contains { $0.locationID == place.id }
        return isHere
            ? "\(location.name): \(text)"
            : "\(location.name): \(text) " + String(localized: "This Mac isn't there now, so changes reach the TVs when it is.")
    }

    private func switchMode(_ mode: FrameMode) {
        guard mode != guest.mode else { return }
        isSwitching = true
        problem = nil
        Task {
            if let reason = await guest.setMode(mode) {
                problem = reason
                if mode == .party { setUp = .party } else if mode == .guest { setUp = .guest }
            } else {
                scheduler.guestModeChanged(at: place.id)
            }
            isSwitching = false
        }
    }

    // MARK: Party

    private var partyForm: some View {
        Form {
            Section {
                HStack {
                    Button("Use Ticked Photos From the List") {
                        Task { await addParty(coordinator.items.filter(\.isIncluded)) }
                    }
                    .disabled(coordinator.items.filter(\.isIncluded).isEmpty || guest.isAddingPartyPhotos)
                    Button("Add Photo Files…") { chooseFiles() }
                        .disabled(guest.isAddingPartyPhotos)
                    if guest.isAddingPartyPhotos { ProgressView().controlSize(.small) }
                    Spacer()
                }
                Text("Add an album, folder or Smart Folder to the main list as usual, tick the photos for the event, then use them here. Files are copied, so the party set keeps working after you clear the list.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            } header: {
                Text("Party photos: \(guest.partyPhotos.count)")
            }

            PartyCloudSection(place: place)
            guestUploadsSection
            afterPartySection

            if !guest.partyPhotos.isEmpty {
                Section {
                    ForEach(guest.partyPhotos) { photo in
                        HStack {
                            Image(systemName: Self.symbol(for: photo))
                                .foregroundStyle(.secondary)
                            Text(photo.name).lineLimit(1)
                            Spacer()
                            Button {
                                guest.removePartyPhoto(photo.id)
                                partyChanged()
                            } label: {
                                Image(systemName: "minus.circle")
                            }
                            .buttonStyle(.borderless)
                            .help("Take this photo out of the party set")
                        }
                    }
                    Button("Remove All", role: .destructive) {
                        guest.clearPartyPhotos()
                        if guest.mode == .party {
                            Task {
                                await guest.setMode(.home)
                                scheduler.guestModeChanged(at: place.id)
                            }
                        }
                    }
                }
            }
        }
        .formStyle(.grouped)
    }

    // MARK: Guest uploads

    @ViewBuilder
    private var guestUploadsSection: some View {
        Section("Guest Photo Options") {
            // One switch: the guest upload page and its QR code in the TV slideshow go together.
            Toggle("Show a QR Code onscreen so Guests can add their Party Pix", isOn: Binding(
                get: { party.enabled && party.showQROnTV },
                set: { on in
                    party.showQROnTV = on
                    Task { await party.setEnabled(on) }
                }
            ))
            if party.enabled {
                TextField("Party Name", text: $party.partyName, prompt: Text("Sam's 40th"))
                if let url = party.uploadURL {
                    HStack(alignment: .top, spacing: 16) {
                        if let qr = party.qrImage {
                            Image(nsImage: qr)
                                .interpolation(.none)
                                .resizable()
                                .frame(width: 140, height: 140)
                        }
                        VStack(alignment: .leading, spacing: 6) {
                            Text(url.absoluteString).font(.callout.monospaced()).textSelection(.enabled)
                            HStack {
                                Button("Open Page") { NSWorkspace.shared.open(url) }
                                Button("Copy Link") {
                                    NSPasteboard.general.clearContents()
                                    NSPasteboard.general.setString(url.absoluteString, forType: .string)
                                }
                                Button("New Link") { Task { await party.makeNewLink() } }
                                    .help("Makes a new QR code; the old one stops working")
                            }
                            Text("\(party.guests.count) guests sent photos: \(party.guests.reduce(0, { $0 + $1.photos })).")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                    }
                } else if guest.mode != .party {
                    Text("The upload page opens when you switch to Party mode.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                } else if !party.isHere {
                    Text("The upload page opens when this Mac is at \(tvStore.location(place.id)?.name ?? "").")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                if let problem = party.problem {
                    Label(problem, systemImage: "exclamationmark.triangle").foregroundStyle(.orange)
                }
                Text("The page is served by this Mac, so guests need to be on the same Wi-Fi and the Mac needs to stay awake. Guest Wi-Fi networks that keep devices apart won't work. Guests' photos go up on the TV about a minute after they send them; remove any you don't want from the list below.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
    }

    @ViewBuilder
    private var afterPartySection: some View {
        if party.enabled || !party.guests.isEmpty {
            Section("After the party") {
                Text("\(party.guestEmails.count) guests asked for a link to the photos.")
                HStack {
                    Button(party.isSavingAlbum ? "Saving…" : "Save Party Photos to an Apple Photos Album") {
                        Task { await party.saveAlbumToPhotos() }
                    }
                    .disabled(party.isSavingAlbum || guest.partyPhotos.isEmpty)
                    if party.isSavingAlbum { ProgressView().controlSize(.small) }
                }
                if let note = party.albumNote {
                    Text(note).font(.caption).foregroundStyle(.secondary).textSelection(.enabled)
                }
                TextField("Link to the shared photos", text: $party.shareLink, prompt: Text("https://www.icloud.com/sharedalbum/…"))
                HStack {
                    Button("Email Guests the Link") { emailProblem = party.emailGuests() }
                        .disabled(party.guestEmails.isEmpty)
                    Spacer()
                    Button("Clear Guest List", role: .destructive) { party.clearGuests() }
                        .disabled(party.guests.isEmpty)
                }
                if let emailProblem {
                    Text(emailProblem).font(.caption).foregroundStyle(.orange)
                }
                Text("Opens a new email in your mail app with every guest in Bcc, so guests don't see each other's addresses. Any link works: an iCloud shared album with Public Website on, a Google Photos shared album, or a Dropbox folder.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
    }

    private func addParty(_ items: [PhotoItem]) async {
        let failed = await guest.addPartyPhotos(items)
        problem = failed > 0 ? String(localized: "\(failed) photos couldn't be read and weren't added.") : nil
        partyChanged()
    }

    /// In Party mode, changes go to the TVs right away.
    private func partyChanged() {
        if guest.mode == .party { scheduler.guestModeChanged(at: place.id) }
    }

    private func chooseFiles() {
        let panel = NSOpenPanel()
        panel.allowsMultipleSelection = true
        panel.canChooseDirectories = false
        panel.allowedContentTypes = [.image]
        panel.message = String(localized: "Choose photos for the party")
        guard panel.runModal() == .OK else { return }
        let items = panel.urls.map {
            PhotoItem(origin: .file($0), name: $0.deletingPathExtension().lastPathComponent, group: String(localized: "Party"), sourceID: nil)
        }
        Task { await addParty(items) }
    }

    // MARK: Guest settings

    private var guestForm: some View {
        Form {
            Section("Themes") {
                LazyVGrid(columns: columns, alignment: .leading, spacing: 8) {
                    ForEach(GuestTheme.allCases) { theme in
                        Toggle(isOn: Binding(
                            get: { guest.settings.themes.contains(theme) },
                            set: { on in
                                if on { guest.settings.themes.insert(theme) } else { guest.settings.themes.remove(theme) }
                            }
                        )) {
                            Label(theme.title, systemImage: theme.systemImage)
                        }
                        .toggleStyle(.checkbox)
                    }
                }
            }

            Section("Where the photos come from") {
                Toggle("My photos with no faces in them", isOn: $guest.settings.includeMyPhotos)
                if guest.settings.includeMyPhotos {
                    HStack {
                        Text(index.statusLine).font(.caption).foregroundStyle(.secondary)
                        Spacer()
                        if !index.isIndexing, !index.isComplete {
                            Button("Index My Library") { index.start() }
                        }
                    }
                    Text("Uses the Smart Folders index of your Apple Photos library, made on this Mac. Photos with a face, a person or a document in them are never picked.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                Toggle("Unsplash photos", isOn: $guest.settings.includeUnsplash)
                if guest.settings.includeUnsplash {
                    TextField("Unsplash access key", text: $unsplashKey, prompt: Text("Paste your access key"))
                    HStack {
                        Link("Get a free Unsplash access key", destination: URL(string: "https://unsplash.com/oauth/applications")!)
                        Spacer()
                    }
                    Text("Each Unsplash photo is checked for faces and people before it's used, and its photographer is credited below.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                Stepper("About \(guest.settings.photoCount) pictures", value: $guest.settings.photoCount, in: 10...200, step: 10)
            }

            Section {
                HStack {
                    Button(guest.isBuilding ? "Picking…" : (guest.showcase.isEmpty ? "Pick Photos" : "Pick New Photos")) {
                        Task {
                            await guest.rebuild()
                            if guest.mode == .guest { scheduler.guestModeChanged(at: place.id) }
                        }
                    }
                    .disabled(guest.isBuilding || guest.settings.themes.isEmpty)
                    if guest.isBuilding { ProgressView().controlSize(.small) }
                    Spacer()
                }
                if let note = guest.lastBuildNote {
                    Text(note).font(.caption).foregroundStyle(.secondary)
                }
            } header: {
                Text("Showcase: \(guest.showcase.count) pictures")
            }

            if !guest.showcase.isEmpty {
                Section("In the showcase") {
                    ForEach(GuestTheme.allCases.filter { theme in guest.showcase.contains { $0.theme == theme } }) { theme in
                        let picks = guest.showcase.filter { $0.theme == theme }
                        let mine = picks.filter { if case .library = $0.source { return true } else { return false } }.count
                        LabeledContent {
                            Text("\(mine) yours, \(picks.count - mine) Unsplash")
                        } label: {
                            Label(theme.title, systemImage: theme.systemImage)
                        }
                    }
                    DisclosureGroup("Unsplash credits") {
                        ForEach(guest.showcase.compactMap(unsplashWork), id: \.id) { work in
                            if let page = work.pageURL.flatMap(URL.init(string:)) {
                                Link(work.creditLine ?? work.title, destination: page)
                            } else {
                                Text(work.creditLine ?? work.title)
                            }
                        }
                    }
                }
            }
        }
        .formStyle(.grouped)
    }

    private static func symbol(for photo: PartyPhoto) -> String {
        if case .library = photo.source { return "photo" }
        return "doc.richtext"
    }

    private func unsplashWork(_ pick: GuestPick) -> ArtWork? {
        if case .unsplash(let work) = pick.source { return work }
        return nil
    }
}
