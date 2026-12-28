import AppKit
import SwiftUI

/// Frames reached through the internet rather than this network, and how PixtureFrame reaches each.
enum CloudBrand: String, CaseIterable, Identifiable {
    case aura
    case googleNest
    case nixplay
    case pixStar
    case skylight
    case frameo
    case amazon
    case trmnl
    case browser

    var id: String { rawValue }

    var title: String {
        switch self {
        case .aura: return "Aura"
        case .googleNest: return String(localized: "Google Nest Hub or Google TV")
        case .nixplay: return "Nixplay"
        case .pixStar: return "Pix-Star"
        case .skylight: return "Skylight"
        case .frameo: return String(localized: "Frameo, Pexar and other app frames")
        case .amazon: return String(localized: "Amazon Echo Show or Fire TV")
        case .trmnl: return String(localized: "TRMNL E Ink display")
        case .browser: return String(localized: "DAKboard, Home Assistant, Raspberry Pi or any browser")
        }
    }

    var systemImage: String {
        switch self {
        case .aura, .googleNest: return "photo.on.rectangle"
        case .nixplay, .pixStar, .skylight: return "envelope"
        case .frameo: return "externaldrive"
        case .amazon, .trmnl, .browser: return "link"
        }
    }

    var kind: DisplayKind {
        switch self {
        case .aura, .googleNest: return .googlePhotosAlbum
        case .nixplay, .pixStar, .skylight: return .email
        case .frameo: return .folderExport
        case .amazon, .trmnl, .browser: return .webFeed
        }
    }

    /// The domain of the frame's own email address, for email frames.
    var emailDomain: String? {
        switch self {
        case .nixplay: return "mynixplay.com"
        case .pixStar: return "mypixstar.com"
        case .skylight: return "ourskylight.com"
        default: return nil
        }
    }

    var displayName: String {
        switch self {
        case .aura: return "PixtureFrame"
        case .googleNest: return "PixtureFrame"
        case .nixplay: return "Nixplay Frame"
        case .pixStar: return "Pix-Star Frame"
        case .skylight: return "Skylight Frame"
        case .frameo: return "Frameo Card"
        case .amazon: return "Echo Show"
        case .trmnl: return "TRMNL"
        case .browser: return "Web Frame"
        }
    }

    var preset: FrameSizePreset {
        switch self {
        case .skylight: return .skylight
        case .frameo: return .frameo
        default: return .fullHD
        }
    }

    /// How it works, in a sentence or two.
    var how: String {
        switch self {
        case .aura:
            return String(localized: "Aura doesn't let other apps send to its frames. PixtureFrame fills a Google Photos album instead; in the Aura app, add that album to your frame and turn on Auto-Add.")
        case .googleNest:
            return String(localized: "PixtureFrame fills a Google Photos album. Pick it in Photo Frame (Nest Hub) or Ambient mode (Google TV) settings in the Google Home app.")
        case .nixplay:
            return String(localized: "Every Nixplay frame has its own address ending in @mynixplay.com, shown in the Nixplay app. PixtureFrame opens emails with the photos attached for you to send (up to 25 MB each).")
        case .pixStar:
            return String(localized: "Every Pix-Star frame has its own address ending in @mypixstar.com, shown on the frame and in the Pix-Star web app. PixtureFrame opens emails with the photos attached for you to send.")
        case .skylight:
            return String(localized: "Every Skylight frame has its own address ending in @ourskylight.com. PixtureFrame opens emails with the photos attached for you to send (up to 25 MB each).")
        case .frameo:
            return String(localized: "Frameo frames only take photos from the Frameo phone app, an SD card or a USB drive. PixtureFrame writes them, sized for the frame, to a card or drive you plug into this Mac.")
        case .amazon:
            return String(localized: "Echo Show and Fire TV have no way in for other apps. PixtureFrame puts your rotation on a private web link; open the slideshow page in the Silk browser and leave it full screen.")
        case .trmnl:
            return String(localized: "PixtureFrame puts your rotation on a private web link. In TRMNL, add the Image Display plugin and paste the image link; it checks for a new picture at the plugin's refresh rate.")
        case .browser:
            return String(localized: "PixtureFrame puts your rotation on a private web link: an image link for DAKboard or Home Assistant, and a full-screen slideshow page for any browser or kiosk.")
        }
    }
}

/// "Add a Frame": searches this network for frames and screens, then offers the cloud routes for
/// frames that can only be reached through the internet.
struct AddFrameWizard: View {
    /// Opens straight on the cloud frames (the first-run wizard has already searched the network).
    var startWithCloud = false
    /// Called with the last frame added (if any) when the wizard closes.
    let onClose: (UUID?) -> Void

    private enum Step { case start, scanning, results, cloud }

    @ObservedObject private var store = DisplayStore.shared
    @ObservedObject private var tvStore = TVStore.shared
    @ObservedObject private var cloud = PartyCloud.shared
    @State private var step = Step.start
    @State private var result: FrameScanner.Result?
    @State private var brand: CloudBrand?
    @State private var emailAddress = ""
    @State private var lastAdded: UUID?
    @State private var addedNote: String?

    var body: some View {
        VStack(spacing: 0) {
            Group {
                switch step {
                case .start: start
                case .scanning: scanning
                case .results: results
                case .cloud: cloudStep
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            Divider()
            footer.padding(14)
        }
        .frame(width: 640, height: 540)
        .onAppear {
            if startWithCloud, step == .start { step = .cloud }
        }
    }

    // MARK: Steps

    private var start: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text("Add a Frame").font(.title2.bold())
            Text("PixtureFrame can look for frames on this Wi-Fi, or set up a frame that gets its photos through the internet.")
                .foregroundStyle(.secondary)
            choice(
                title: String(localized: "Search This Network"),
                detail: String(localized: "Finds Samsung Frame TVs, Fraimic and Meural canvases, Google Nest Hubs and Google TVs, Apple TVs, and Amazon Fire TV and Echo Show. Takes about 15 seconds. Wake sleeping frames first: a Fraimic needs a tap."),
                systemImage: "wifi"
            ) {
                Task { await scan() }
            }
            choice(
                title: String(localized: "My Frame Uses the Cloud"),
                detail: String(localized: "Aura, Nixplay, Pix-Star, Skylight, Frameo, TRMNL, DAKboard, and screens that can open a web page."),
                systemImage: "cloud"
            ) {
                step = .cloud
            }
            Spacer()
        }
        .padding(24)
    }

    private func choice(title: String, detail: String, systemImage: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(alignment: .top, spacing: 14) {
                Image(systemName: systemImage)
                    .font(.title2)
                    .frame(width: 32)
                VStack(alignment: .leading, spacing: 4) {
                    Text(title).font(.headline)
                    Text(detail).font(.callout).foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Spacer()
                Image(systemName: "chevron.right").foregroundStyle(.tertiary)
            }
            .padding(14)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .background(RoundedRectangle(cornerRadius: 10).fill(Color.primary.opacity(0.05)))
    }

    private var scanning: some View {
        VStack(spacing: 14) {
            Spacer()
            ProgressView()
            Text("Searching this network…").font(.headline)
            Text("Asking every address on this Wi-Fi and listening for frames that announce themselves.")
                .font(.callout)
                .foregroundStyle(.secondary)
            Spacer()
        }
        .frame(maxWidth: .infinity)
        .padding(24)
    }

    private var results: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Found on This Network").font(.title2.bold())
            if let result, result.devices.isEmpty {
                Text(result.localNetworkDenied
                     ? "macOS is blocking PixtureFrame from the local network. Turn it on in System Settings > Privacy & Security > Local Network, then search again."
                     : "Nothing answered. Make sure the frame is on, awake and on the same Wi-Fi as this Mac, then search again. Frames that only use the cloud won't show up here: choose Cloud Frames.")
                    .foregroundStyle(.orange)
            }
            if let addedNote {
                Label(addedNote, systemImage: "checkmark.circle.fill")
                    .foregroundStyle(.green)
                    .font(.callout)
            }
            List(result?.devices ?? []) { device in
                deviceRow(device)
            }
            .listStyle(.inset(alternatesRowBackgrounds: true))
        }
        .padding(24)
    }

    private func deviceRow(_ device: FoundDevice) -> some View {
        HStack(alignment: .top, spacing: 12) {
            Image(systemName: device.kind.systemImage)
                .font(.title3)
                .frame(width: 28)
            VStack(alignment: .leading, spacing: 2) {
                Text(device.name).fontWeight(.medium)
                Text(([kindLabel(device)] + [device.detail, device.host].compactMap { $0 }).joined(separator: " · "))
                    .font(.caption)
                    .foregroundStyle(.secondary)
                if let advice = advice(for: device) {
                    Text(advice)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            Spacer()
            deviceAction(device)
        }
        .padding(.vertical, 4)
    }

    private func kindLabel(_ device: FoundDevice) -> String {
        switch device.kind {
        case .samsungFrame: return "Samsung Frame TV"
        case .fraimic: return "Fraimic"
        case .meural: return "Meural Canvas"
        case .googleCast:
            let model = device.detail?.lowercased() ?? ""
            return model.contains("hub") ? "Google Nest Hub" : "Google Cast"
        case .appleTV: return "Apple TV"
        case .amazon: return String(localized: "Amazon Fire TV or Echo Show")
        }
    }

    private func advice(for device: FoundDevice) -> String? {
        switch device.kind {
        case .samsungFrame, .fraimic, .meural:
            return nil
        case .googleCast:
            return String(localized: "Shows a Google Photos album in Photo Frame or Ambient mode.")
        case .appleTV:
            return String(localized: "Apple TV shows iCloud Shared Albums as its screen saver (Settings > Screen Saver > Photos). PixtureFrame can't fill a Shared Album by itself yet: send to a folder and add it to a Shared Album in Photos.")
        case .amazon:
            return String(localized: "Opens PixtureFrame's slideshow page in its Silk browser, through a web feed link.")
        }
    }

    @ViewBuilder
    private func deviceAction(_ device: FoundDevice) -> some View {
        switch device.kind {
        case .samsungFrame:
            if tvStore.tvs.contains(where: { $0.host == device.host }) {
                Label("Set up", systemImage: "checkmark.circle.fill").foregroundStyle(.green)
            } else {
                Text("Add it with TV Setup")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        case .fraimic, .meural:
            let kind: DisplayKind = device.kind == .fraimic ? .fraimic : .meural
            if store.displays.contains(where: { $0.kind == kind && $0.resolvedHost == device.host }) {
                Label("Added", systemImage: "checkmark.circle.fill").foregroundStyle(.green)
            } else {
                Button("Add") { addLocal(device, kind: kind) }
            }
        case .googleCast:
            if store.displays.contains(where: { $0.kind == .googlePhotosAlbum }) {
                Label("Album ready", systemImage: "checkmark.circle.fill").foregroundStyle(.green)
            } else {
                Button("Add Album") { added(store.add(.googlePhotosAlbum), String(localized: "Added a Google Photos album. Sign in to Google in Other Frames, then pick the album on \(device.name).")) }
            }
        case .appleTV:
            Button("Add Folder") { added(store.add(.folderExport, named: String(localized: "Apple TV Folder")) { $0.sizePreset = .uhd4K }, String(localized: "Added a folder. Choose it in Other Frames, then add its photos to a Shared Album in Photos.")) }
        case .amazon:
            Button("Add Web Feed") {
                added(store.add(.webFeed, named: device.name) { $0.sizePreset = .fullHD }, String(localized: "Added a web feed. Sign in to PixtureFrame in Other Frames to get its link."))
            }
        }
    }

    // MARK: Cloud

    private var cloudStep: some View {
        HStack(spacing: 0) {
            List(CloudBrand.allCases, selection: $brand) { brand in
                Label(brand.title, systemImage: brand.systemImage)
                    .tag(brand)
            }
            .frame(width: 250)
            Divider()
            Group {
                if let brand {
                    brandDetail(brand)
                        .id(brand)
                } else {
                    VStack(alignment: .leading, spacing: 8) {
                        Text("Cloud Frames").font(.title2.bold())
                        Text("Pick your frame on the left to see how PixtureFrame reaches it.")
                            .foregroundStyle(.secondary)
                        if let addedNote {
                            Label(addedNote, systemImage: "checkmark.circle.fill")
                                .foregroundStyle(.green)
                                .font(.callout)
                        }
                        Spacer()
                    }
                    .padding(20)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        }
    }

    private func brandDetail(_ brand: CloudBrand) -> some View {
        Form {
            Section {
                Label(brand.title, systemImage: brand.systemImage).font(.headline)
                Text(brand.how)
                    .font(.callout)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if let domain = brand.emailDomain {
                Section("Frame's Email Address") {
                    TextField("Address", text: $emailAddress, prompt: Text("yourframe@\(domain)"))
                    if !emailAddress.isEmpty, !emailAddress.lowercased().hasSuffix("@\(domain)") {
                        Text("\(brand.title) addresses end in @\(domain). Check it, or add it anyway if yours is different.")
                            .font(.caption)
                            .foregroundStyle(.orange)
                    }
                }
            }
            if brand.kind == .webFeed {
                Section("PixtureFrame Account") {
                    CloudSignInView()
                    Text("The link is private but not secret-proof: anyone you give it to can see the pictures on it.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
            Section {
                Button("Add \(brand.title)") { addCloud(brand) }
                    .disabled(!canAdd(brand))
                if let addedNote {
                    Label(addedNote, systemImage: "checkmark.circle.fill")
                        .foregroundStyle(.green)
                        .font(.callout)
                }
            }
        }
        .formStyle(.grouped)
        .onAppear {
            emailAddress = ""
            addedNote = nil
        }
    }

    private func canAdd(_ brand: CloudBrand) -> Bool {
        switch brand.kind {
        case .email: return emailAddress.contains("@")
        case .webFeed: return cloud.isSignedIn
        default: return true
        }
    }

    private func addCloud(_ brand: CloudBrand) {
        let display = store.add(brand.kind, named: brand.displayName) { display in
            display.sizePreset = brand.preset
            if brand.kind == .email {
                display.emailAddress = emailAddress.trimmingCharacters(in: .whitespaces)
            }
        }
        let next: String
        switch brand.kind {
        case .googlePhotosAlbum: next = String(localized: "Sign in to Google in Other Frames; the album is made at the first send.")
        case .folderExport: next = String(localized: "Choose the card or drive in Other Frames.")
        case .webFeed: next = String(localized: "Its links are in Other Frames.")
        default: next = String(localized: "Tick photos and click Send to Frames.")
        }
        added(display, String(localized: "Added \(display.name). \(next)"))
    }

    // MARK: Actions

    private func scan() async {
        step = .scanning
        addedNote = nil
        result = await FrameScanner.scan()
        step = .results
    }

    private func addLocal(_ device: FoundDevice, kind: DisplayKind) {
        let display = store.add(kind, named: device.name == "fraimic" ? nil : device.name) { $0.host = device.host }
        if kind == .fraimic {
            Task { await store.refreshFraimicModel(display.id) }
        }
        added(display, String(localized: "Added \(display.name)."))
    }

    private func added(_ display: SavedDisplay, _ note: String) {
        lastAdded = display.id
        addedNote = note
    }

    private var footer: some View {
        HStack {
            if step != .start {
                Button("Back") {
                    addedNote = nil
                    step = .start
                }
                .disabled(step == .scanning)
            }
            if step == .results {
                Button("Search Again") { Task { await scan() } }
                Button("Cloud Frames…") {
                    addedNote = nil
                    step = .cloud
                }
            }
            Spacer()
            Button(lastAdded == nil ? "Cancel" : "Done") { onClose(lastAdded) }
                .keyboardShortcut(lastAdded == nil ? .cancelAction : .defaultAction)
        }
    }
}
