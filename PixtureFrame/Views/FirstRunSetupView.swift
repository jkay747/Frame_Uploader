import SwiftUI

/// The setup wizard a new installation opens with: it searches the network for every Frame TV and
/// other frame at once, lets the user tick which to use, sets them all up in one go, and then offers
/// the cloud frames (Aura, Nixplay, Skylight, TRMNL…) that a network search can't see.
struct FirstRunSetupView: View {
    /// Saved once the wizard is finished or skipped, so it only opens by itself on a new installation.
    static let doneKey = "firstRunSetupDone"

    /// False when opened from the Frame Setup menu on an installation that's already set up.
    var isFirstRun = true
    let onFinish: () -> Void

    private enum Step { case welcome, searching, results, done }

    @EnvironmentObject private var tvStore: TVStore
    @ObservedObject private var store = DisplayStore.shared
    @AppStorage(FirstRunSetupView.doneKey, store: .standard) private var setupDone = false
    @State private var step = Step.welcome
    @State private var result: FrameScanner.Result?
    @State private var chosen: Set<String> = []
    @State private var summary: [String] = []
    @State private var showingCloud = false

    var body: some View {
        VStack(spacing: 0) {
            Group {
                switch step {
                case .welcome: welcome
                case .searching: searching
                case .results: results
                case .done: done
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            Divider()
            footer.padding(14)
        }
        .frame(width: 640, height: 560)
        .sheet(isPresented: $showingCloud) {
            AddFrameWizard(startWithCloud: true) { added in
                showingCloud = false
                if let added, let display = store.display(added) {
                    summary.append(String(localized: "Added \(display.name). Finish its settings in Other Frames."))
                }
            }
        }
    }

    // MARK: Steps

    private var welcome: some View {
        VStack(alignment: .leading, spacing: 16) {
            Image(systemName: "photo.artframe")
                .font(.system(size: 44))
                .foregroundStyle(.tint)
            Text(isFirstRun ? "Welcome to PixtureFrame" : "Frame Setup").font(.largeTitle.bold())
            Text((isFirstRun ? String(localized: "Let's find your frames.") : String(localized: "Let's look for frames you haven't set up yet.")) + " " + String(localized: "PixtureFrame will look on this Wi-Fi for Samsung Frame TVs, Fraimic and Meural canvases, Google Nest Hubs and Google TVs, Apple TVs and Amazon Echo Show or Fire TV, then set up the ones you pick."))
                .font(.title3)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            VStack(alignment: .leading, spacing: 8) {
                Label("Turn the TVs on, or leave them in Art Mode.", systemImage: "tv")
                Label("Tap a Fraimic to wake it: its Wi-Fi is off while it sleeps.", systemImage: "hand.tap")
                Label("If your Mac asks to find devices on your local network, click Allow.", systemImage: "network")
            }
            .foregroundStyle(.secondary)
            Spacer()
        }
        .padding(28)
    }

    private var searching: some View {
        VStack(spacing: 14) {
            Spacer()
            ProgressView()
            Text("Looking for your frames…").font(.headline)
            Text("This takes about 15 seconds.")
                .font(.callout)
                .foregroundStyle(.secondary)
            Spacer()
        }
        .frame(maxWidth: .infinity)
        .padding(28)
    }

    private var results: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(devices.isEmpty ? "No Frames Found Yet" : "Found \(devices.count) Devices")
                .font(.title2.bold())
            if devices.isEmpty {
                Text(result?.localNetworkDenied == true
                     ? "macOS is blocking PixtureFrame from the local network. Turn it on in System Settings > Privacy & Security > Local Network, then search again."
                     : "Nothing answered. Check the TV is on and on the same Wi-Fi as this Mac, wake any Fraimic with a tap, and search again. Frames that only use the cloud, such as Aura, Nixplay or Skylight, can be added on the next step.")
                    .foregroundStyle(.orange)
                    .fixedSize(horizontal: false, vertical: true)
            } else {
                Text("Tick the ones to use with PixtureFrame. Frames and TVs are ticked for you; ones already set up aren't listed.")
                    .foregroundStyle(.secondary)
            }
            List(devices) { device in
                Toggle(isOn: Binding(
                    get: { chosen.contains(device.id) },
                    set: { isOn in
                        if isOn { chosen.insert(device.id) } else { chosen.remove(device.id) }
                    }
                )) {
                    HStack(alignment: .top, spacing: 10) {
                        Image(systemName: device.kind.systemImage)
                            .frame(width: 22)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(device.name).fontWeight(.medium)
                            Text(([FrameSetup.label(for: device)] + [device.detail, device.host].compactMap { $0 }).joined(separator: " · "))
                                .font(.caption)
                                .foregroundStyle(.secondary)
                            Text(FrameSetup.plan(for: device))
                                .font(.caption)
                                .foregroundStyle(.secondary)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                    }
                }
                .toggleStyle(.checkbox)
                .padding(.vertical, 3)
            }
            .listStyle(.inset(alternatesRowBackgrounds: true))
        }
        .padding(24)
    }

    private var done: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("You're Set Up").font(.title2.bold())
            if summary.isEmpty {
                Text("Nothing was added yet. You can add frames any time from Other Frames, and set up a Frame TV with Find My TV.")
                    .foregroundStyle(.secondary)
            } else {
                ForEach(summary, id: \.self) { line in
                    Label(line, systemImage: "checkmark.circle.fill")
                        .foregroundStyle(.primary)
                        .symbolRenderingMode(.multicolor)
                }
            }
            if !tvStore.activeTV.host.isEmpty {
                Text("The first time you upload, the TV asks to allow PixtureFrame: press Allow on the TV remote.")
                    .font(.callout)
                    .foregroundStyle(.secondary)
            }
            Divider()
            Text("Have an Aura, Nixplay, Pix-Star, Skylight, Frameo, TRMNL, or a screen that can open a web page? Those get photos through the internet, so a network search can't see them.")
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            Button("Add a Cloud Frame…") { showingCloud = true }
            Spacer()
        }
        .padding(28)
    }

    // MARK: Footer

    private var footer: some View {
        HStack {
            switch step {
            case .welcome:
                Button(isFirstRun ? "Skip Setup" : "Cancel") { finish() }
                    .keyboardShortcut(.cancelAction)
                Spacer()
                Button("Search for Frames") { Task { await search() } }
                    .keyboardShortcut(.defaultAction)
            case .searching:
                Spacer()
            case .results:
                Button("Search Again") { Task { await search() } }
                Spacer()
                Button(chosen.isEmpty ? "Continue" : "Set Up \(chosen.count) Selected") { setUpChosen() }
                    .keyboardShortcut(.defaultAction)
            case .done:
                Spacer()
                Button(isFirstRun ? "Start Using PixtureFrame" : "Done") { finish() }
                    .keyboardShortcut(.defaultAction)
            }
        }
    }

    // MARK: Actions

    /// Devices worth listing: everything found, minus TVs and frames this Mac already has.
    private var devices: [FoundDevice] {
        (result?.devices ?? []).filter { !FrameSetup.isSetUp($0, tvStore: tvStore, store: store) }
    }

    private func search() async {
        step = .searching
        result = await FrameScanner.scan()
        chosen = Set(devices.filter { FrameSetup.tickedByDefault($0) }.map(\.id))
        step = .results
    }

    private func setUpChosen() {
        for device in devices where chosen.contains(device.id) {
            if let line = FrameSetup.add(device, tvStore: tvStore, store: store) {
                summary.append(line)
            }
        }
        step = .done
    }

    private func finish() {
        setupDone = true
        onFinish()
    }
}

/// Turning a found device into a saved TV or frame, shared by the first-run wizard.
@MainActor
enum FrameSetup {
    static func label(for device: FoundDevice) -> String {
        switch device.kind {
        case .samsungFrame: return "Samsung Frame TV"
        case .fraimic: return "Fraimic"
        case .meural: return "Meural Canvas"
        case .googleCast: return (device.detail ?? "").lowercased().contains("hub") ? "Google Nest Hub" : "Google Cast"
        case .appleTV: return "Apple TV"
        case .amazon: return String(localized: "Amazon Fire TV or Echo Show")
        }
    }

    /// What setting it up will do, in one line.
    static func plan(for device: FoundDevice) -> String {
        switch device.kind {
        case .samsungFrame: return String(localized: "Uploads straight to the TV's Art Mode.")
        case .fraimic: return String(localized: "Sends straight to the canvas; this Mac rotates the pictures.")
        case .meural: return String(localized: "Sends straight to the Canvas as a postcard; this Mac rotates the pictures.")
        case .googleCast: return String(localized: "Fills a Google Photos album that it shows in Photo Frame or Ambient mode (Google sign-in next).")
        case .appleTV: return String(localized: "Writes photos to a folder you add to an iCloud Shared Album for its screen saver.")
        case .amazon: return String(localized: "Gets a private web feed to open in its Silk browser (PixtureFrame sign-in next).")
        }
    }

    /// Frames and TVs PixtureFrame talks to directly are ticked; the indirect routes are left to the user.
    static func tickedByDefault(_ device: FoundDevice) -> Bool {
        [.samsungFrame, .fraimic, .meural].contains(device.kind)
    }

    static func isSetUp(_ device: FoundDevice, tvStore: TVStore, store: DisplayStore) -> Bool {
        switch device.kind {
        case .samsungFrame: return tvStore.tvs.contains { $0.host == device.host }
        case .fraimic: return store.displays.contains { $0.kind == .fraimic && $0.resolvedHost == device.host }
        case .meural: return store.displays.contains { $0.kind == .meural && $0.resolvedHost == device.host }
        default: return false
        }
    }

    /// Saves the device as a TV or frame; returns a line for the summary.
    @discardableResult
    static func add(_ device: FoundDevice, tvStore: TVStore, store: DisplayStore) -> String? {
        switch device.kind {
        case .samsungFrame:
            // The first TV fills the empty "Frame TV" a new installation starts with; others are added beside it.
            let tvID: UUID
            if tvStore.activeTV.host.isEmpty {
                tvID = tvStore.activeTVID
            } else {
                tvID = tvStore.addTV(in: tvStore.activeTV.locationID).id
            }
            tvStore.setHost(device.host, for: tvID)
            return String(localized: "\(device.name): set up as a Frame TV.")
        case .fraimic, .meural:
            let kind: DisplayKind = device.kind == .fraimic ? .fraimic : .meural
            let display = store.add(kind, named: device.name.lowercased() == "fraimic" ? nil : device.name) { $0.host = device.host }
            if kind == .fraimic {
                Task { await store.refreshFraimicModel(display.id) }
            }
            return String(localized: "\(display.name): added to Other Frames.")
        case .googleCast:
            if store.displays.contains(where: { $0.kind == .googlePhotosAlbum }) {
                return String(localized: "\(device.name): show your PixtureFrame Google Photos album on it.")
            }
            let display = store.add(.googlePhotosAlbum)
            return String(localized: "\(device.name): added the Google Photos album “\(display.name)”. Sign in to Google in Other Frames.")
        case .appleTV:
            let display = store.add(.folderExport, named: String(localized: "\(device.name) Folder")) { $0.sizePreset = .uhd4K }
            return String(localized: "\(device.name): added \(display.name). Choose the folder in Other Frames.")
        case .amazon:
            store.add(.webFeed, named: device.name) { $0.sizePreset = .fullHD }
            return String(localized: "\(device.name): added a web feed. Sign in to PixtureFrame in Other Frames for its link.")
        }
    }
}
