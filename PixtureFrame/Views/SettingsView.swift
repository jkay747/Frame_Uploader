import SwiftUI

struct SettingsView: View {
    @EnvironmentObject private var tvStore: TVStore

    var body: some View {
        VStack(spacing: 0) {
            if tvStore.hasSeveralTVs {
                TVPicker(title: String(localized: "Settings for"))
                    .padding(.horizontal, 20)
                    .padding(.top, 12)
            }
            tabs
        }
    }

    private var tabs: some View {
        TabView {
            TVSettingsView()
                .tabItem { Label("TV", systemImage: "tv") }
            DisplaySettingsView()
                .tabItem { Label("Art Mode", systemImage: "photo.artframe") }
            UploadSettingsView()
                .tabItem { Label("Uploads", systemImage: "arrow.up.circle") }
            ArtSettingsView()
                .tabItem { Label("Art", systemImage: "building.columns") }
            TVManagerView()
                .tabItem { Label("TVs & Locations", systemImage: "house") }
            AccountSettingsView()
                .tabItem { Label("Account", systemImage: "person.crop.circle") }
        }
        .frame(width: 560)
        .padding(.vertical, 8)
    }
}

private struct TVSettingsView: View {
    @EnvironmentObject private var tvStore: TVStore
    @AppStorage(SettingsKey.tvHost) private var tvHost = ""
    @State private var name = ""
    @State private var testState: TestState = .idle
    @State private var showingFinder = false

    private enum TestState {
        case idle
        case testing(String)
        case success(String)
        case failure(String)
    }

    var body: some View {
        Form {
            Section {
                TextField("Name", text: $name, prompt: Text("e.g. Living Room"))
                    .onSubmit { tvStore.renameTV(tvStore.activeTVID, to: name) }
                    .onAppear { name = tvStore.activeTV.name }
                    .onDisappear { tvStore.renameTV(tvStore.activeTVID, to: name) }
                Picker("Location", selection: Binding(
                    get: { tvStore.activeTV.locationID },
                    set: { tvStore.moveTV(tvStore.activeTVID, to: $0) }
                )) {
                    ForEach(tvStore.locations) { location in
                        Text(location.name).tag(location.id)
                    }
                }
            }

            Section {
                HStack {
                    TextField("TV IP address", text: $tvHost, prompt: Text("e.g. 192.168.1.50"))
                        .onSubmit { tvHost = AppSettings.normalizedHost(tvHost) }
                    Button("Find Automatically…") { showingFinder = true }
                }
                Text(String(localized: "To find the IP address yourself:") + "\n\n" + TVHelp.findIPAddress)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }

            Section {
                HStack {
                    Button("Connect & Pair") {
                        Task { await testConnection() }
                    }
                    .disabled(tvHost.isEmpty || isTesting)
                    Button("Forget Pairing") {
                        TokenStore.remove(forTV: tvStore.activeTVID)
                        testState = .idle
                    }
                    .disabled(tvHost.isEmpty || isTesting)
                }
                statusView
                Text("The first time you connect, the TV asks whether to allow “PixtureFrame”. Choose Allow with your TV remote. The TV must be on or in Art Mode.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .formStyle(.grouped)
        .sheet(isPresented: $showingFinder) {
            VStack(alignment: .leading, spacing: 16) {
                TVFinderView(forTV: tvStore.activeTVID) { host in
                    tvStore.setHost(host, for: tvStore.activeTVID)
                    testState = .idle
                    showingFinder = false
                }
                HStack {
                    Spacer()
                    Button("Cancel") { showingFinder = false }
                        .keyboardShortcut(.cancelAction)
                }
            }
            .padding(24)
            .frame(width: 500)
        }
    }

    private var isTesting: Bool {
        if case .testing = testState { return true }
        return false
    }

    @ViewBuilder
    private var statusView: some View {
        switch testState {
        case .idle:
            EmptyView()
        case .testing(let message):
            HStack(spacing: 8) {
                ProgressView().controlSize(.small)
                Text(message)
            }
        case .success(let message):
            Label(message, systemImage: "checkmark.circle.fill")
                .foregroundStyle(.green)
        case .failure(let message):
            Label(message, systemImage: "exclamationmark.triangle.fill")
                .foregroundStyle(.orange)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private func testConnection() async {
        let host = AppSettings.normalizedHost(tvHost)
        tvHost = host
        do {
            testState = .testing(String(localized: "Connecting… Check your TV and choose Allow if asked."))
            // Finds the TV again if its address changed, and saves the new one.
            let (client, foundHost) = try await TVLocator.connect(tvID: tvStore.activeTVID) { text in
                testState = .testing(text)
            }
            tvHost = foundHost
            let info = try? await TVDeviceInfo.fetch(host: foundHost)
            let version = (try? await client.apiVersion()) ?? "unknown"
            if let mattes = try? await client.matteOptions(), !mattes.types.isEmpty {
                // Only offer mats that suit a full-screen 16:9 photo.
                let suitable = mattes.types.filter { !["panoramic", "triptych", "mix", "squares"].contains($0) }
                tvStore.activeDefaults.set(suitable, forKey: SettingsKey.tvMatteTypes)
                if !mattes.colors.isEmpty {
                    tvStore.activeDefaults.set(mattes.colors, forKey: SettingsKey.tvMatteColors)
                }
            }
            await client.disconnect()

            var model = ""
            if let modelName = info?.device?.modelName {
                model = " (\(modelName))"
            }
            let tvName = info?.displayName ?? String(localized: "your TV")
            name = tvStore.activeTV.name
            testState = .success(String(localized: "Connected to \(tvName)\(model) at \(foundHost). Art Mode API \(version)."))
        } catch {
            testState = .failure(error.localizedDescription)
        }
    }
}

private struct DisplaySettingsView: View {
    @AppStorage(SettingsKey.matteType) private var matteType = AppSettings.defaultMatteType
    @AppStorage(SettingsKey.matteColor) private var matteColor = AppSettings.defaultMatteColor
    @AppStorage(SettingsKey.slideshowEnabled) private var slideshowEnabled = AppSettings.defaultSlideshowEnabled
    @AppStorage(SettingsKey.slideshowMinutes) private var slideshowMinutes = AppSettings.defaultSlideshowMinutes
    @AppStorage(SettingsKey.slideshowShuffle) private var slideshowShuffle = AppSettings.defaultSlideshowShuffle

    var body: some View {
        Form {
            Section("Mat") {
                Picker("Style", selection: $matteType) {
                    ForEach(withCurrent(Matte.availableTypes(in: TVStore.shared.activeDefaults), matteType), id: \.self) { type in
                        Text(Matte.displayName(type)).tag(type)
                    }
                }
                Picker("Color", selection: $matteColor) {
                    ForEach(withCurrent(Matte.availableColors(in: TVStore.shared.activeDefaults), matteColor), id: \.self) { color in
                        Text(Matte.displayName(color)).tag(color)
                    }
                }
                .disabled(matteType == "none")
                Text("“None” shows each photo edge to edge. With a mat, the TV shrinks the photo to sit inside a border. Changing this also updates photos already on the TV the next time you upload them.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }

            Section("Slideshow") {
                Toggle("Start a slideshow after uploading", isOn: $slideshowEnabled)
                IntervalPicker(
                    title: String(localized: "Change photo"),
                    minutes: $slideshowMinutes,
                    presets: SlideshowInterval.options.map { IntervalPreset($0.minutes, $0.label) },
                    customNote: String(localized: "The TV's own menu only offers the times above. A custom time is sent to the TV as is; if the TV refuses it, the upload summary says so.")
                )
                .disabled(!slideshowEnabled)
                Toggle("Shuffle", isOn: $slideshowShuffle)
                    .disabled(!slideshowEnabled)
                Text("The slideshow cycles through everything in the TV's My Photos. Turn on “Replace my previous upload” to keep it to your latest batch. When the slideshow is off, the TV shows the first uploaded photo.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .formStyle(.grouped)
    }

    /// Keeps a saved choice selectable even if the TV's list doesn't include it.
    private func withCurrent(_ options: [String], _ current: String) -> [String] {
        options.contains(current) ? options : options + [current]
    }
}

private struct UploadSettingsView: View {
    @AppStorage(SettingsKey.skipDuplicates) private var skipDuplicates = AppSettings.defaultSkipDuplicates
    @AppStorage(SettingsKey.replacePrevious) private var replacePrevious = AppSettings.defaultReplacePrevious
    @AppStorage(SettingsKey.skipSimilar, store: .standard) private var skipSimilar = AppSettings.defaultSkipSimilar
    @AppStorage(SettingsKey.similarityLevel, store: .standard) private var similarityLevel = AppSettings.defaultSimilarityLevel
    @AppStorage(SettingsKey.skipBoring, store: .standard) private var skipBoring = AppSettings.defaultSkipBoring
    @AppStorage(SettingsKey.boringLeniency, store: .standard) private var boringLeniency = 0.0
    @ObservedObject private var registry = UploadRegistry.shared
    @ObservedObject private var adjustments = AdjustmentStore.shared
    @State private var confirmingForget = false

    /// Upload history is filed under the TV, not its address.
    private var host: String { TVStore.shared.activeTVID.uuidString }

    var body: some View {
        Form {
            Section {
                Toggle("Skip photos already on the TV", isOn: $skipDuplicates)
                Text("Photos are recognized by their contents, so renamed or moved files are still skipped.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                Toggle("Replace my previous upload", isOn: $replacePrevious)
                Text("After uploading, removes photos you uploaded earlier with this app that aren't part of the new batch. Photos from connected albums, and photos you added any other way, are never removed.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }

            Section("Similar photos") {
                Toggle("Skip similar photos", isOn: $skipSimilar)
                Picker("Count photos as similar when they are", selection: $similarityLevel) {
                    ForEach(SimilarityLevel.allCases) { level in
                        Text(level.label).tag(level.rawValue)
                    }
                }
                .disabled(!skipSimilar)
                Text("Photos are compared by what's in them, using the Mac's built-in image analysis, so resized copies, bursts and shots taken seconds apart are caught even with different file names. In each set the first photo in the list is uploaded and the rest are skipped. Click a skipped photo to upload it anyway, or right-click it to upload it instead of the first.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }

            Section("Boring photos") {
                Toggle("Suggest skipping boring photos", isOn: $skipBoring)
                Text("When you choose photos, each one is checked on this Mac for no clear subject, blur, bad exposure, and receipts or screenshots. A photo is suggested for skipping only when it fails two checks or is clearly a screenshot or receipt, and photos with people or pets never are. Suggested photos start unticked with the reason; click one to include it. Nothing is deleted.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                if boringLeniency > 0 {
                    HStack {
                        Text("You've ticked back a lot of suggestions, so the check is now more forgiving.")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                        Spacer()
                        Button("Reset") { BoringPhotoCheck.resetLearning() }
                    }
                }
            }

            Section("Upload history") {
                LabeledContent("Photos uploaded by this app", value: "\(registry.records(for: host).count)")
                Button("Forget Upload History…") { confirmingForget = true }
                    .disabled(registry.records(for: host).isEmpty)
                Text("Forgetting the history leaves the photos on the TV, but this app will no longer recognize or remove them.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }

            Section("Crop choices") {
                LabeledContent("Photos with a saved fit or crop", value: "\(adjustments.count)")
                Button("Forget Crop Choices") { adjustments.forgetAll() }
                    .disabled(adjustments.count == 0)
                Text("Your fit and crop choices are remembered between sessions. Photos from Finder are matched by where the file is, so moving or renaming a file starts it fresh. Photos are matched by their Photos library entry. Forgetting doesn't change photos already in the list.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .formStyle(.grouped)
        .confirmationDialog("Forget the upload history for this TV?", isPresented: $confirmingForget) {
            Button("Forget History", role: .destructive) { registry.forget(host: host) }
        }
    }
}

private struct ArtSettingsView: View {
    @AppStorage(SettingsKey.flickrAPIKey, store: .standard) private var flickrAPIKey = ""

    var body: some View {
        Form {
            Section("Flickr Commons") {
                TextField("Flickr API key", text: $flickrAPIKey, prompt: Text("Paste your key"))
                    .textContentType(.password)
                    .autocorrectionDisabled()
                Text("Flickr Commons (including the Library of Congress and NASA on the Commons) needs a free API key. Sign in to Flickr, create a non-commercial key, and paste the Key here (not the Secret).")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                Link("Get a Flickr API key", destination: URL(string: "https://www.flickr.com/services/apps/create/apply/")!)
            }

            Section("Collections") {
                ForEach(ArtProvider.browsable) { provider in
                    VStack(alignment: .leading, spacing: 2) {
                        Label(provider.name, systemImage: provider.systemImage)
                        Text(provider.blurb)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
                Text("Only works each collection marks as public domain, CC0 or with no known restrictions are shown. Each work keeps its title, artist, date, credit line and a link to its page; right-click a work in the upload list to see them.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .formStyle(.grouped)
    }
}

private struct AccountSettingsView: View {
    @ObservedObject private var cloud = PartyCloud.shared
    @State private var confirmingDelete = false
    @State private var isDeleting = false
    @State private var wasDeleted = false

    var body: some View {
        Form {
            Section("Your PixtureFrame account") {
                CloudSignInView(emailLabel: String(localized: "Your Email"))
                    .disabled(isDeleting)
                if let problem = cloud.problem {
                    Label(problem, systemImage: "exclamationmark.triangle")
                        .foregroundStyle(.orange)
                        .fixedSize(horizontal: false, vertical: true)
                }
                if wasDeleted, !cloud.isSignedIn {
                    Label("Your account was deleted.", systemImage: "checkmark.circle")
                }
                Text("The account is for hubs, web feed links and parties. PixtureFrame works without one.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                Link("Privacy Policy", destination: URL(string: "https://pixtureframe.com/privacy/")!)
            }

            if cloud.isSignedIn {
                Section("Delete account") {
                    HStack {
                        Button("Delete Account…", role: .destructive) { confirmingDelete = true }
                            .disabled(cloud.isBusy || isDeleting)
                        if isDeleting {
                            ProgressView().controlSize(.small)
                            Text("Deleting…").foregroundStyle(.secondary)
                        }
                    }
                    Text("This deletes your email address, your hubs and the photos sent to them, your web feeds, the parties you started with everyone's photos in them, the photos you added to other parties, and the record of your purchases. It happens right away.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                    Text("A yearly plan isn't cancelled with the account. Cancel it with Apple, or it keeps renewing.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                    Link("Manage Subscription…", destination: URL(string: "https://apps.apple.com/account/subscriptions")!)
                        .font(.caption)
                    Text("Photos already on your frames stay there. Pro and extra locations stay unlocked, because they belong to your Apple Account.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
        }
        .formStyle(.grouped)
        .confirmationDialog("Delete your PixtureFrame account?", isPresented: $confirmingDelete) {
            Button("Delete Account", role: .destructive) {
                isDeleting = true
                Task {
                    wasDeleted = await cloud.deleteAccount()
                    isDeleting = false
                }
            }
        } message: {
            Text("The account \(cloud.email ?? "") and everything stored with it are deleted for good. This can't be undone.")
        }
    }
}
