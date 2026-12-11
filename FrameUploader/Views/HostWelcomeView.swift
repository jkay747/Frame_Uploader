import AppKit
import SwiftUI

/// Host mode settings for vacation rentals: the welcome card and guest info cards, with a preview.
struct HostWelcomeForm: View {
    @EnvironmentObject private var scheduler: RefreshScheduler
    @ObservedObject private var host = HostWelcome.shared
    @ObservedObject private var guest = GuestMode.shared
    @State private var previews: [CardPreview] = []

    struct CardPreview: Identifiable {
        var kind: HostCard.Kind
        var image: NSImage
        var id: HostCard.Kind { kind }
    }
    @State private var sentNote: String?

    var body: some View {
        Form {
            Section {
                Toggle("Show host info cards on the TV", isOn: $host.info.enabled)
                if host.info.enabled {
                    Toggle("Also in Party mode", isOn: $host.info.showInParty)
                    Picker("Look", selection: $host.info.style) {
                        ForEach(HostCardStyle.allCases) { style in
                            Text(style.title).tag(style)
                        }
                    }
                    .pickerStyle(.segmented)
                }
                Text("For Airbnb and VRBO hosts. The cards go in between the Guest showcase photos, so turn on Guest mode above for your guests' stay. The slideshow is shuffled: fewer showcase pictures means the cards come round more often.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            } header: {
                Text("Host info")
            }

            if host.info.enabled {
                welcomeSection
                wifiSection
                rulesSection
                checkoutSection
                tipsSection
                previewSection
            }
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

    private var welcomeSection: some View {
        Section {
            Toggle("Show a welcome card", isOn: $host.info.showWelcome)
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
            Toggle("Show a Wi-Fi card", isOn: $host.info.showWifi)
            TextField("Network name", text: $host.info.wifiName, prompt: Text("LakeHouse-Guest"))
            TextField("Password", text: $host.info.wifiPassword, prompt: Text("Leave blank for an open network"))
            Text("The card has a QR code guests can point their phone's camera at to join.")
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
                Text("Fill in a section above to make a card.")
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
                    scheduler.guestModeChanged()
                    sentNote = "Sending the cards to the TVs."
                }
                .disabled(!showsNow)
                Spacer()
            }
            Text(sentNote ?? (showsNow
                ? "Changes also go up at the next scheduled refresh."
                : "The cards go up when you switch to Guest mode\(host.info.showInParty ? " or Party mode" : "")."))
                .font(.caption)
                .foregroundStyle(.secondary)
        } header: {
            Text("On the TV")
        }
    }

    /// The cards are on the TVs in the current mode.
    private var showsNow: Bool {
        guest.mode == .guest || (guest.mode == .party && host.info.showInParty)
    }

    private func renderPreviews() {
        let info = host.info
        previews = info.cards().compactMap { card in
            guard let image = HostCardRenderer.render(card, style: info.style, footer: info.propertyName.trimmingCharacters(in: .whitespacesAndNewlines), scale: 0.25) else {
                return nil
            }
            return CardPreview(kind: card.kind, image: NSImage(cgImage: image, size: NSSize(width: image.width, height: image.height)))
        }
        sentNote = nil
    }
}
