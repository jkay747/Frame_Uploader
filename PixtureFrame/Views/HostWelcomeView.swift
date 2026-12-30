import AppKit
import SwiftUI

/// Host mode settings for vacation rentals: the welcome card and guest info cards, with a preview.
struct HostWelcomeForm: View {
    let place: LocationGuests

    @EnvironmentObject private var scheduler: RefreshScheduler
    @ObservedObject private var host: HostWelcome
    @ObservedObject private var guest: GuestMode
    @ObservedObject private var titleCard = HostTitleCard.shared
    @ObservedObject private var tvStore = TVStore.shared
    @State private var previews: [CardPreview] = []

    struct CardPreview: Identifiable {
        var kind: HostCard.Kind
        var image: NSImage
        var id: HostCard.Kind { kind }
    }
    @State private var sentNote: String?
    @State private var readingWiFi = false
    @State private var wifiNote: String?
    @State private var removingMessage = false

    init(place: LocationGuests) {
        self.place = place
        host = place.host
        guest = place.guest
    }

    /// This location's TVs.
    private var tvs: [FrameTV] { tvStore.tvs(in: place.id) }

    var body: some View {
        Form {
            messagesSection
            titleSection
            welcomeSection
            wifiSection

            Section {
                Toggle("Show host info cards in the slideshow", isOn: $host.info.enabled)
                Text("Cards for the welcome, Wi-Fi, house rules, checkout and local favorites go in between the Guest showcase photos. The slideshow is shuffled: fewer showcase pictures means the cards come round more often.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            } header: {
                Text("Slideshow cards")
            }

            if host.info.enabled {
                rulesSection
                checkoutSection
                tipsSection
            }

            Section {
                Toggle("Also in Party mode", isOn: $host.info.showInParty)
                Picker("Look", selection: $host.info.style) {
                    ForEach(HostCardStyle.allCases) { style in
                        Text(style.title).tag(style)
                    }
                }
                .pickerStyle(.segmented)
            } header: {
                Text("Look")
            }

            previewSection
        }
        .formStyle(.grouped)
        .task(id: host.info) {
            // Wait for typing to pause before drawing the previews.
            try? await Task.sleep(for: .milliseconds(350))
            guard !Task.isCancelled else { return }
            renderPreviews()
        }
    }

    // MARK: Sections

    private var messagesSection: some View {
        Section {
            Toggle("Allow multiple messages at this location", isOn: Binding(
                get: { host.allowsMultiple },
                set: { host.setAllowsMultiple($0) }
            ))
            if host.allowsMultiple {
                Picker("Message to edit", selection: $host.editingID) {
                    ForEach(host.messages) { message in
                        Text(host.title(of: message)).tag(message.id)
                    }
                }
                TextField("Message name", text: $host.editingName, prompt: Text("Upstairs guests"))
                HStack {
                    Button("Add a Message") { host.addMessage() }
                        .help("Starts from a copy of this message, without the guest's name")
                    Button("Remove This Message…", role: .destructive) { removingMessage = true }
                        .disabled(host.messages.count < 2)
                    Spacer()
                }
                ForEach(tvs) { tv in
                    Picker("\(tv.name) shows", selection: Binding(
                        get: { host.message(for: tv).id },
                        set: { host.pick($0, for: tv) }
                    )) {
                        ForEach(host.messages) { message in
                            Text(host.title(of: message)).tag(message.id)
                        }
                    }
                }
            }
        } header: {
            Text("Messages")
        } footer: {
            Text(host.allowsMultiple
                ? "Everything below belongs to the message being edited. Frames that follow a TV show that TV's message."
                : "Every TV at this location shows the same message. Allow several to give each TV its own, such as one for each suite.")
                .font(.caption)
                .foregroundStyle(.secondary)
        }
        .confirmationDialog("Remove this message?", isPresented: $removingMessage) {
            Button("Remove Message", role: .destructive) { host.removeEditedMessage() }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("TVs that show it go back to the first message.")
        }
    }

    private var titleSection: some View {
        Section {
            Toggle("Show a title card when guests arrive", isOn: $host.info.titleCardEnabled)
            if host.info.titleCardEnabled {
                ForEach(tvs.filter { host.message(for: $0).id == host.editingID }) { tv in
                    if let status = titleCard.status[tv.id] {
                        Text(tvStore.hasSeveralTVs ? "\(tv.name): \(status)" : status)
                            .font(.caption)
                    }
                }
                HStack {
                    Button("Show It Again") {
                        host.showTitleAgain()
                        Task { await scheduler.checkHostTitleCard() }
                    }
                    .disabled(!titleShowsNow)
                    .help("Puts the title card back on the TVs, for a new guest")
                    Spacer()
                }
            }
        } header: {
            Text("Title card")
        } footer: {
            Text(titleFooter)
                .font(.caption)
                .foregroundStyle(.secondary)
        }
    }

    private var titleFooter: String {
        var text = String(localized: "For Airbnb and VRBO hosts. The title card welcomes your guests with the message below and stays on the TV, with no slideshow, until a guest presses OK on the remote, switches to TV, or turns the TV off and on. Then the Guest slideshow starts. It comes back when you switch to Guest mode, enter a new guest's name, or press Show It Again. The Mac needs to be on and running PixtureFrame to notice.")
        if host.info.titleCardEnabled, !titleShowsNow {
            text += " " + String(localized: "It goes up when you switch to Guest mode.")
        }
        return text
    }

    private var titleShowsNow: Bool {
        guest.mode == .guest || (guest.mode == .party && host.info.showInParty)
    }

    private var welcomeSection: some View {
        Section {
            Toggle("Show a welcome card in the slideshow", isOn: $host.info.showWelcome)
                .disabled(!host.info.enabled)
            TextField("Property name", text: $host.info.propertyName, prompt: Text("The Lake House"))
            TextField("Guest's name", text: $host.info.guestName, prompt: Text("the Garcia family"))
            Toggle("Take the guest's name off after checkout", isOn: Binding(
                get: { host.info.checkoutDate != nil },
                set: { on in
                    host.info.checkoutDate = on ? (host.info.checkoutDate ?? Calendar.current.date(byAdding: .day, value: 3, to: Date())) : nil
                }
            ))
            if let date = host.info.checkoutDate {
                DatePicker("Checkout day", selection: Binding(
                    get: { date },
                    set: { host.info.checkoutDate = $0 }
                ), displayedComponents: .date)
            }
            TextField("Welcome message", text: $host.info.welcomeMessage, prompt: Text("We're so glad you're here. Make yourselves at home, and text us any time if you need anything."), axis: .vertical)
                .lineLimit(3...8)
            TextField("Your name", text: $host.info.hostName, prompt: Text("Jason & Sam"))
            TextField("House guide link", text: $host.info.guideLink, prompt: Text("https://… (optional, shown as a QR code)"))
        } header: {
            Text("Welcome")
        } footer: {
            Text("Change the guest's name for each stay. After the checkout day the card simply welcomes whoever comes next. A blank line in the message starts a new paragraph.")
                .font(.caption)
                .foregroundStyle(.secondary)
        }
    }

    private var wifiSection: some View {
        Section("Wi-Fi") {
            TextField("Network name", text: $host.info.wifiName, prompt: Text("LakeHouse-Guest"))
            TextField("Password", text: $host.info.wifiPassword, prompt: Text("Leave blank for an open network"))
            HStack {
                Button("Use This Mac's Wi-Fi") { fillFromMac() }
                    .disabled(readingWiFi)
                    .help("Fills in the network this Mac is on, and its saved password if you allow it")
                if readingWiFi { ProgressView().controlSize(.small) }
                Spacer()
            }
            if let wifiNote {
                Text(wifiNote)
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            Toggle("Show the Wi-Fi on the title card", isOn: $host.info.titleShowsWifi)
                .disabled(!host.info.titleCardEnabled)
            Toggle("Show a Wi-Fi card in the slideshow", isOn: $host.info.showWifi)
                .disabled(!host.info.enabled)
            Text("The TV shows the network name and password, with a QR code guests can point their phone's camera at to join.")
                .font(.caption)
                .foregroundStyle(.secondary)
        }
    }

    private var rulesSection: some View {
        Section("House rules") {
            Toggle("Show a house rules card", isOn: $host.info.showRules)
            TextField("One rule per line", text: $host.info.houseRules, prompt: Text("No smoking inside\nQuiet hours 10 PM – 8 AM\nNo parties or events"), axis: .vertical)
                .lineLimit(3...10)
        }
    }

    private var checkoutSection: some View {
        Section("Checkout") {
            Toggle("Show a checkout card", isOn: $host.info.showCheckout)
            TextField("Checkout time", text: $host.info.checkoutTime, prompt: Text("11 AM"))
            TextField("One step per line", text: $host.info.checkoutSteps, prompt: Text("Start the dishwasher\nTake out the trash\nLock the door and return the key"), axis: .vertical)
                .lineLimit(3...10)
        }
    }

    private var tipsSection: some View {
        Section("Local favorites") {
            Toggle("Show a local favorites card", isOn: $host.info.showTips)
            ForEach($host.info.tips) { $tip in
                HStack {
                    TextField("Place", text: $tip.name, prompt: Text("Rosie's Diner"))
                        .frame(maxWidth: 200)
                    TextField("Why you love it", text: $tip.note, prompt: Text("Best pancakes in town, 5 min drive"))
                    Button {
                        host.info.tips.removeAll { $0.id == tip.id }
                    } label: {
                        Image(systemName: "minus.circle")
                    }
                    .buttonStyle(.borderless)
                    .help("Remove this place")
                }
                .labelsHidden()
            }
            Button("Add a Place") { host.info.tips.append(LocalTip()) }
                .disabled(host.info.tips.count >= 8)
        }
    }

    private var previewSection: some View {
        Section {
            if previews.isEmpty {
                Text("Turn on the title card or the slideshow cards, and fill in a section above, to make a card.")
                    .foregroundStyle(.secondary)
            } else {
                ScrollView(.horizontal) {
                    HStack(spacing: 10) {
                        ForEach(previews) { preview in
                            VStack(spacing: 4) {
                                Image(nsImage: preview.image)
                                    .resizable()
                                    .aspectRatio(16 / 9, contentMode: .fit)
                                    .frame(width: 240)
                                    .clipShape(RoundedRectangle(cornerRadius: 4))
                                Text(preview.kind.displayName).font(.caption)
                            }
                        }
                    }
                    .padding(.vertical, 4)
                }
            }
            HStack {
                Button("Put on the TVs Now") {
                    scheduler.guestModeChanged(at: place.id)
                    sentNote = String(localized: "Sending the cards to the TVs.")
                }
                .disabled(!showsNow || !host.info.enabled)
                Spacer()
            }
            Text(sentNote ?? (showsNow
                ? String(localized: "Changes also go up at the next scheduled refresh.")
                : host.info.showInParty
                    ? String(localized: "The cards go up when you switch to Guest mode or Party mode.")
                    : String(localized: "The cards go up when you switch to Guest mode.")))
                .font(.caption)
                .foregroundStyle(.secondary)
        } header: {
            Text("On the TV")
        }
    }

    /// Fills the Wi-Fi fields from the network this Mac is on. macOS may ask for Location Services
    /// (for the name) and show a keychain prompt (for the password).
    private func fillFromMac() {
        readingWiFi = true
        wifiNote = nil
        Task {
            defer { readingWiFi = false }
            do {
                let reading = try await MacWiFi.shared.read()
                // A password typed for another network doesn't belong with this one.
                if reading.password == nil, host.info.wifiName != reading.network { host.info.wifiPassword = "" }
                host.info.wifiName = reading.network
                if let password = reading.password {
                    host.info.wifiPassword = password
                    wifiNote = password.isEmpty
                        ? String(localized: "Filled in \(reading.network), an open network with no password. Check this is the network guests use.")
                        : String(localized: "Filled in \(reading.network) and its password. Check this is the network guests use.")
                } else {
                    wifiNote = String(localized: "Filled in \(reading.network).") + " " + (reading.passwordNote ?? String(localized: "Type the password."))
                }
            } catch {
                wifiNote = error.localizedDescription
            }
        }
    }

    /// The cards are on the TVs in the current mode.
    private var showsNow: Bool {
        guest.mode == .guest || (guest.mode == .party && host.info.showInParty)
    }

    private func renderPreviews() {
        let info = host.info
        let footer = info.propertyName.trimmingCharacters(in: .whitespacesAndNewlines)
        var cards: [(card: HostCard, footer: String)] = []
        if info.titleCardEnabled { cards.append((info.titleCard(), HostInfo.titleHint)) }
        if info.enabled { cards += info.cards().map { ($0, footer) } }
        previews = cards.compactMap { entry in
            guard let image = HostCardRenderer.render(entry.card, style: info.style, footer: entry.footer, scale: 0.25) else {
                return nil
            }
            return CardPreview(kind: entry.card.kind, image: NSImage(cgImage: image, size: NSSize(width: image.width, height: image.height)))
        }
        sentNote = nil
    }
}
