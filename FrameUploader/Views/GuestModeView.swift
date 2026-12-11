import SwiftUI

/// Home mode and Guest mode: what the TVs and following frames show when guests are staying.
struct GuestModeView: View {
    var onDone: () -> Void

    @EnvironmentObject private var scheduler: RefreshScheduler
    @ObservedObject private var guest = GuestMode.shared
    @ObservedObject private var index = LibraryIndex.shared
    @AppStorage(Premium.guestModeKey, store: .standard) private var unlocked = false
    @AppStorage(GuestMode.unsplashKeyDefaultsKey, store: .standard) private var unsplashKey = ""
    @State private var isSwitching = false

    private let columns = [GridItem(.adaptive(minimum: 170), spacing: 8)]

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Text("Guest Mode").font(.title2.bold())
                Text("PLUS")
                    .font(.caption2.bold())
                    .padding(.horizontal, 6)
                    .padding(.vertical, 2)
                    .background(.tint.opacity(0.2), in: Capsule())
                Spacer()
                Button("Done", action: onDone).keyboardShortcut(.defaultAction)
            }
            .padding()
            Divider()
            if unlocked {
                settingsForm
            } else {
                locked
            }
        }
        .frame(width: 640, height: 640)
        .task { await index.load() }
    }

    // MARK: Not bought yet

    private var locked: some View {
        VStack(spacing: 14) {
            Image(systemName: "person.2.slash").font(.system(size: 44)).foregroundStyle(.secondary)
            Text("Show guests scenery, not the family")
                .font(.title3.bold())
            Text("Guest mode swaps your albums for a showcase of photos with no faces in them, from your own library and Unsplash, around themes you pick: mountains, beach, city and more. Switch back to Home mode and your albums return.")
                .multilineTextAlignment(.center)
                .foregroundStyle(.secondary)
                .frame(maxWidth: 460)
            Text("Guest mode will be part of Frame Uploader Plus. Purchasing isn't built yet.")
                .font(.callout)
            Button("Unlock for Testing") { unlocked = true }
                .buttonStyle(.borderedProminent)
        }
        .padding(30)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    // MARK: Settings

    private var settingsForm: some View {
        Form {
            Section {
                Picker("Mode", selection: Binding(
                    get: { guest.isOn },
                    set: { on in switchMode(on) }
                )) {
                    Label("Home", systemImage: "house").tag(false)
                    Label("Guest", systemImage: "person.2.slash").tag(true)
                }
                .pickerStyle(.segmented)
                .disabled(isSwitching || guest.isBuilding)
                Text(guest.isOn
                    ? "The TVs here and the frames that follow them show the Guest showcase, shuffled. Your connected albums are off the TVs until you switch back."
                    : "The TVs show your connected albums as usual.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                Text("Photos you uploaded by hand aren't touched, so check the TV for any you'd rather guests didn't see.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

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
                            if guest.isOn { scheduler.guestModeChanged() }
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

    private func unsplashWork(_ pick: GuestPick) -> ArtWork? {
        if case .unsplash(let work) = pick.source { return work }
        return nil
    }

    private func switchMode(_ on: Bool) {
        guard on != guest.isOn else { return }
        isSwitching = true
        Task {
            await guest.setOn(on)
            scheduler.guestModeChanged()
            isSwitching = false
        }
    }
}
