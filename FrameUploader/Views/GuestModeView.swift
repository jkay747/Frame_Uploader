import AppKit
import SwiftUI
import UniformTypeIdentifiers

/// Home, Guest and Party modes: what the TVs and the frames following them show.
struct GuestModeView: View {
    var onDone: () -> Void

    @EnvironmentObject private var scheduler: RefreshScheduler
    @EnvironmentObject private var coordinator: UploadCoordinator
    @ObservedObject private var guest = GuestMode.shared
    @ObservedObject private var index = LibraryIndex.shared
    @AppStorage(Premium.guestModeKey, store: .standard) private var unlocked = false
    @AppStorage(GuestMode.unsplashKeyDefaultsKey, store: .standard) private var unsplashKey = ""
    @State private var isSwitching = false
    @State private var problem: String?
    @State private var setUp: FrameMode = .party

    private let columns = [GridItem(.adaptive(minimum: 170), spacing: 8)]

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Text("Home, Guest & Party").font(.title2.bold())
                Text("PLUS")
                    .font(.caption2.bold())
                    .padding(.horizontal, 6)
                    .padding(.vertical, 2)
                    .background(.tint.opacity(0.2), in: Capsule())
                Spacer()
                Button("Done", action: onDone).keyboardShortcut(.defaultAction)
            }
            .padding()
            modeBar
                .padding(.horizontal)
                .padding(.bottom, 12)
            Divider()
            Picker("Set up", selection: $setUp) {
                Label("Party", systemImage: FrameMode.party.systemImage).tag(FrameMode.party)
                Label("Guest", systemImage: FrameMode.guest.systemImage).tag(FrameMode.guest)
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .frame(width: 280)
            .padding(.top, 10)
            if !unlocked {
                locked
            } else if setUp == .party {
                partyForm
            } else {
                guestForm
            }
        }
        .frame(width: 640, height: 680)
        .task {
            setUp = guest.mode == .guest ? .guest : .party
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
            return "The TVs show your connected albums as usual."
        case .guest:
            return "The TVs here and the frames that follow them show the Guest showcase, shuffled. Your albums are off the TVs until you switch back to Home. Photos you uploaded by hand aren't touched."
        case .party:
            return "The TVs here and the frames that follow them show only your party photos, shuffled. Switch back to Home and your albums return. Photos you uploaded by hand aren't touched."
        }
    }

    private func switchMode(_ mode: FrameMode) {
        guard mode != guest.mode else { return }
        isSwitching = true
        problem = nil
        Task {
            if let reason = await guest.setMode(mode) {
                problem = reason
                if mode != .home { setUp = mode }
            } else {
                scheduler.guestModeChanged()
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
                                scheduler.guestModeChanged()
                            }
                        }
                    }
                }
            }
        }
        .formStyle(.grouped)
    }

    private func addParty(_ items: [PhotoItem]) async {
        let failed = await guest.addPartyPhotos(items)
        problem = failed > 0 ? "\(failed) photo\(failed == 1 ? "" : "s") couldn't be read and weren't added." : nil
        partyChanged()
    }

    /// In Party mode, changes go to the TVs right away.
    private func partyChanged() {
        if guest.mode == .party { scheduler.guestModeChanged() }
    }

    private func chooseFiles() {
        let panel = NSOpenPanel()
        panel.allowsMultipleSelection = true
        panel.canChooseDirectories = false
        panel.allowedContentTypes = [.image]
        panel.message = "Choose photos for the party"
        guard panel.runModal() == .OK else { return }
        let items = panel.urls.map {
            PhotoItem(origin: .file($0), name: $0.deletingPathExtension().lastPathComponent, group: "Party", sourceID: nil)
        }
        Task { await addParty(items) }
    }

    // MARK: Not bought yet

    private var locked: some View {
        VStack(spacing: 14) {
            Image(systemName: setUp.systemImage).font(.system(size: 44)).foregroundStyle(.secondary)
            Text(setUp == .party ? "Put up just the party photos in one tap" : "Show guests scenery, not the family")
                .font(.title3.bold())
            Text(setUp == .party
                ? "Party mode swaps your albums for only the photos you pick for a party or event, on the TV and the frames that follow it. Switch back to Home mode and your albums return."
                : "Guest mode swaps your albums for a showcase of photos with no faces in them, from your own library and Unsplash, around themes you pick: mountains, beach, city and more. Switch back to Home mode and your albums return.")
                .multilineTextAlignment(.center)
                .foregroundStyle(.secondary)
                .frame(maxWidth: 460)
            Text("Guest and Party modes will be part of Frame Uploader Plus. Purchasing isn't built yet.")
                .font(.callout)
            Button("Unlock for Testing") { unlocked = true }
                .buttonStyle(.borderedProminent)
        }
        .padding(30)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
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
                            if guest.mode == .guest { scheduler.guestModeChanged() }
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
