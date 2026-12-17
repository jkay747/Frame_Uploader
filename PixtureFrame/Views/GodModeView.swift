import AppKit
import SwiftUI

/// One device in God Mode: a Samsung Frame TV, or another frame from Other Frames.
enum GodDevice: Hashable, Identifiable {
    case tv(UUID)
    case display(UUID)

    var id: String {
        switch self {
        case .tv(let id): return "tv-" + id.uuidString
        case .display(let id): return "display-" + id.uuidString
        }
    }
}

/// God Mode (paid): every location, with a tree of the devices in each. Double-click a device to see
/// the pictures on it, the guest messages waiting for Guest mode and the party waiting for Party mode.
///
/// Everything here is read from what the app has saved on this Mac, so a location the Mac isn't at
/// still shows what it last knew. Nothing is sent to a TV or frame from this window.
struct GodModeView: View {
    var onDone: () -> Void

    @EnvironmentObject private var tvStore: TVStore
    @ObservedObject private var displayStore = DisplayStore.shared
    @AppStorage(Premium.godModeKey, store: .standard) private var unlocked = false

    @State private var selection: GodDevice?
    @State private var detail: GodDevice?
    @State private var collapsed: Set<UUID> = []

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Text("God Mode").font(.title2.bold())
                    Text("Every location and the TVs and frames in it. Double-click one for its pictures, guest messages and parties.")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                }
                Spacer()
            }
            .padding(20)

            Divider()

            if unlocked {
                tree
            } else {
                locked
            }

            Divider()
            HStack {
                if unlocked {
                    Button {
                        Task { await tvStore.checkNetwork() }
                    } label: {
                        Label(tvStore.isCheckingNetwork ? "Checking…" : "Check Which TVs Answer", systemImage: "arrow.clockwise")
                    }
                    .disabled(tvStore.isCheckingNetwork)
                    if let last = tvStore.lastNetworkCheck {
                        Text("Last checked \(last.formatted(date: .omitted, time: .shortened))")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
                Spacer()
                if unlocked {
                    Button("Show Details") { detail = selection }
                        .disabled(selection == nil)
                }
                Button("Done", action: onDone)
                    .keyboardShortcut(.defaultAction)
            }
            .padding(16)
        }
        .frame(minWidth: 620, idealWidth: 700, minHeight: 500, idealHeight: 580)
        .sheet(item: $detail) { device in
            GodDeviceDetailView(device: device) { detail = nil }
                .environmentObject(tvStore)
        }
    }

    // MARK: - The tree

    private var tree: some View {
        List(selection: $selection) {
            ForEach(tvStore.locations) { location in
                DisclosureGroup(isExpanded: expanded(location.id)) {
                    let items = devices(in: location.id)
                    if items.isEmpty {
                        Text("No TVs or frames here yet").foregroundStyle(.secondary)
                    }
                    ForEach(items) { device in
                        GodDeviceRow(device: device).tag(device)
                    }
                } label: {
                    locationLabel(location)
                }
            }
            let loose = looseDisplays
            if !loose.isEmpty {
                DisclosureGroup(isExpanded: expanded(Self.looseGroupID)) {
                    ForEach(loose) { device in
                        GodDeviceRow(device: device).tag(device)
                    }
                } label: {
                    Label("Frames That Don't Follow a TV", systemImage: "questionmark.folder")
                        .font(.headline)
                }
            }
        }
        .listStyle(.inset(alternatesRowBackgrounds: false))
        .contextMenu(forSelectionType: GodDevice.self) { devices in
            if let device = devices.first {
                Button("Show Details…") { detail = device }
                if case .tv(let id) = device {
                    Button("Work with This TV in the Main Window") {
                        tvStore.select(id)
                        onDone()
                    }
                }
            }
        } primaryAction: { devices in
            // Double-click (or Return) opens the device.
            detail = devices.first
        }
    }

    /// The group for frames that follow no TV, so they have no location.
    private static let looseGroupID = UUID(uuidString: "00000000-0000-0000-0000-00000000600D")!

    private func expanded(_ id: UUID) -> Binding<Bool> {
        Binding(
            get: { !collapsed.contains(id) },
            set: { open in
                if open { collapsed.remove(id) } else { collapsed.insert(id) }
            }
        )
    }

    private func locationLabel(_ location: TVLocation) -> some View {
        let isHere = tvStore.currentLocationID == location.id
        let count = devices(in: location.id).count
        return HStack(spacing: 8) {
            Label(location.name, systemImage: isHere ? "location.fill" : "house")
                .font(.headline)
            if isHere {
                Text("This Mac is here")
                    .font(.caption)
                    .padding(.horizontal, 6)
                    .padding(.vertical, 2)
                    .background(Capsule().fill(Color.accentColor.opacity(0.18)))
            }
            Spacer()
            Text(count == 1 ? "1 device" : "\(count) devices")
                .font(.caption)
                .foregroundStyle(.secondary)
        }
    }

    /// A location's Frame TVs, each followed by the other frames that follow it.
    private func devices(in locationID: UUID) -> [GodDevice] {
        var list: [GodDevice] = []
        for tv in tvStore.tvs(in: locationID) {
            list.append(.tv(tv.id))
            list += displayStore.followers(of: tv.id).map { .display($0.id) }
        }
        return list
    }

    /// Frames that follow no TV, or a TV that's been removed.
    private var looseDisplays: [GodDevice] {
        displayStore.displays
            .filter { display in display.followsTVID.flatMap { tvStore.tv($0) } == nil }
            .map { .display($0.id) }
    }

    // MARK: - Not bought yet

    private var locked: some View {
        VStack(spacing: 14) {
            Image(systemName: "square.grid.3x3.topleft.filled").font(.system(size: 44)).foregroundStyle(.secondary)
            Text("See every location at a glance")
                .font(.title3.bold())
            Text("God Mode lists all your locations with the TVs and frames in each. Double-click one to see the pictures on it, the guest messages waiting for Guest mode and the party waiting for Party mode, even from another house.")
                .multilineTextAlignment(.center)
                .foregroundStyle(.secondary)
                .frame(maxWidth: 460)
            Text("God Mode will be a paid feature. Purchasing isn't built yet.")
                .font(.callout)
            Button("Unlock for Testing") { unlocked = true }
                .buttonStyle(.borderedProminent)
        }
        .padding(30)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

// MARK: - A row in the tree

private struct GodDeviceRow: View {
    let device: GodDevice

    @EnvironmentObject private var tvStore: TVStore
    @ObservedObject private var displayStore = DisplayStore.shared

    var body: some View {
        switch device {
        case .tv(let id):
            if let tv = tvStore.tv(id) {
                HStack(spacing: 10) {
                    Image(systemName: "tv").frame(width: 20)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(tv.name)
                        Text(GodDeviceInfo.tvSummary(tv, store: tvStore))
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    Spacer()
                    reachability(tvStore.reachable.contains(id))
                }
                .padding(.vertical, 2)
            }
        case .display(let id):
            if let display = displayStore.display(id) {
                HStack(spacing: 10) {
                    Image(systemName: display.kind.systemImage).frame(width: 20)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(display.destinationLabel)
                        Text(GodDeviceInfo.displaySummary(display, store: tvStore))
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    Spacer()
                }
                .padding(.vertical, 2)
                .padding(.leading, display.followsTVID == nil ? 0 : 18)
            }
        }
    }

    private func reachability(_ answered: Bool) -> some View {
        Label(answered ? "Answering" : "Not answering", systemImage: "circle.fill")
            .labelStyle(.titleAndIcon)
            .font(.caption)
            .foregroundStyle(answered ? Color.green : Color.secondary)
            .help(answered ? "Answered at the last network check" : "Didn't answer at the last check: asleep, off Wi-Fi, or at another location")
    }
}

/// Short descriptions shared by the tree and the detail window.
@MainActor
enum GodDeviceInfo {
    /// The mode a TV last had put on it by a refresh.
    static func appliedMode(_ tv: FrameTV) -> FrameMode {
        FrameMode(rawValue: tv.defaults.string(forKey: SettingsKey.appliedGuestMode) ?? "") ?? .home
    }

    static func tvSummary(_ tv: FrameTV, store: TVStore) -> String {
        var parts = ["\(appliedMode(tv).title) mode"]
        if let snapshot = TVPhotoIndex.shared.snapshot(for: tv.id) {
            parts.append(snapshot.photos.count == 1 ? "1 picture" : "\(snapshot.photos.count) pictures")
        } else {
            parts.append("pictures not read yet")
        }
        if tv.host.isEmpty { parts.append("not set up") }
        return parts.joined(separator: " · ")
    }

    static func displaySummary(_ display: SavedDisplay, store: TVStore) -> String {
        var parts: [String] = [display.kind.title]
        if let tvID = display.followsTVID, let tv = store.tv(tvID) {
            parts.append("follows \(tv.name)")
        }
        let sent = DisplayStore.shared.records(for: display.id).count
        parts.append(sent == 1 ? "1 picture" : "\(sent) pictures")
        return parts.joined(separator: " · ")
    }
}

// MARK: - A device's details

struct GodDeviceDetailView: View {
    enum Tab: Hashable {
        case pictures, guestMessages, parties
    }

    let device: GodDevice
    var onDone: () -> Void

    @EnvironmentObject private var tvStore: TVStore
    @ObservedObject private var displayStore = DisplayStore.shared
    @ObservedObject private var guestMode = GuestMode.shared
    @ObservedObject private var host = HostWelcome.shared
    @ObservedObject private var titleCard = HostTitleCard.shared
    @ObservedObject private var partyUploads = PartyUploads.shared
    @ObservedObject private var partyCloud = PartyCloud.shared

    @State private var tab: Tab = .pictures

    private var tv: FrameTV? {
        if case .tv(let id) = device { return tvStore.tv(id) }
        return nil
    }

    private var display: SavedDisplay? {
        if case .display(let id) = device { return displayStore.display(id) }
        return nil
    }

    /// The TV whose modes this device shows: itself, or the TV a frame follows.
    private var modeTV: FrameTV? {
        tv ?? display?.followsTVID.flatMap { tvStore.tv($0) }
    }

    private var title: String {
        tv?.name ?? display?.destinationLabel ?? "Device"
    }

    private var place: String? {
        modeTV.flatMap { tvStore.location($0.locationID)?.name }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(alignment: .firstTextBaseline) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(title).font(.title2.bold())
                    Text([place, display?.kind.title ?? (tv != nil ? "Samsung Frame TV" : nil)].compactMap { $0 }.joined(separator: " · "))
                        .foregroundStyle(.secondary)
                }
                Spacer()
            }

            Picker("", selection: $tab) {
                Text("Pictures").tag(Tab.pictures)
                Text("Guest Messages").tag(Tab.guestMessages)
                Text("Parties").tag(Tab.parties)
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .frame(maxWidth: 420)
            .frame(maxWidth: .infinity)

            Group {
                switch tab {
                case .pictures: pictures
                case .guestMessages: guestMessages
                case .parties: parties
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)

            Divider()
            HStack {
                if let tv {
                    Button("Work with This TV in the Main Window") {
                        tvStore.select(tv.id)
                        onDone()
                    }
                    .disabled(tvStore.activeTVID == tv.id)
                }
                Spacer()
                Button("Done", action: onDone)
                    .keyboardShortcut(.defaultAction)
            }
        }
        .padding(20)
        .frame(minWidth: 680, idealWidth: 760, minHeight: 540, idealHeight: 620)
    }

    // MARK: Pictures

    @ViewBuilder
    private var pictures: some View {
        if let tv {
            if let snapshot = TVPhotoIndex.shared.snapshot(for: tv.id), !snapshot.photos.isEmpty {
                VStack(alignment: .leading, spacing: 8) {
                    Text("\(snapshot.photos.count) in My Photos, as of \(snapshot.updatedAt.formatted(date: .abbreviated, time: .shortened))")
                        .foregroundStyle(.secondary)
                    ScrollView {
                        LazyVGrid(columns: [GridItem(.adaptive(minimum: 130), spacing: 10)], spacing: 10) {
                            ForEach(snapshot.photos.sorted { ($0.addedAt ?? .distantPast) > ($1.addedAt ?? .distantPast) }, id: \.id) { entry in
                                GodThumbnail(tvID: tv.id, contentID: entry.id, addedAt: entry.addedAt)
                            }
                        }
                    }
                }
            } else {
                empty(
                    "No pictures saved for this TV yet",
                    detail: "Open Photos on TV with this TV selected (at its location) and the app keeps a copy of the list here."
                )
            }
        } else if let display {
            let records = displayStore.records(for: display.id).sorted { $0.sentAt > $1.sentAt }
            if records.isEmpty {
                empty("Nothing sent here yet", detail: nil)
            } else {
                VStack(alignment: .leading, spacing: 8) {
                    if let pending = display.pendingItemID, !pending.isEmpty {
                        Label("A picture is waiting for the frame to wake up.", systemImage: "clock")
                            .foregroundStyle(.orange)
                    }
                    Text(records.count == 1 ? "1 picture sent" : "\(records.count) pictures sent")
                        .foregroundStyle(.secondary)
                    List(records, id: \.remoteID) { record in
                        HStack {
                            Image(systemName: "photo")
                            Text(record.name)
                            Spacer()
                            Text(record.sentAt.formatted(date: .abbreviated, time: .shortened))
                                .foregroundStyle(.secondary)
                        }
                    }
                }
            }
        }
    }

    // MARK: Guest messages

    @ViewBuilder
    private var guestMessages: some View {
        let info = host.info
        if !Premium.guestModeUnlocked {
            empty("Guest mode isn't unlocked", detail: "Guest messages come from the Host tab of Home, Guest & Party, which is part of PixtureFrame Plus.")
        } else if !info.enabled {
            empty("Host cards are off", detail: "Turn them on in Home, Guest & Party → Host to show guests a welcome, the Wi-Fi and the house rules.")
        } else if modeTV == nil {
            empty("This frame doesn't follow a TV", detail: "Guest messages reach frames that follow a TV's schedule. Pick a TV for it in Other Frames.")
        } else if let modeTV {
            let applied = GodDeviceInfo.appliedMode(modeTV)
            let showing = applied == .guest || (applied == .party && info.showInParty)
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    Label(
                        showing ? "Showing now (\(applied.title) mode)" : "Waiting: these go up when \(modeTV.name) is in Guest mode",
                        systemImage: showing ? "checkmark.circle.fill" : "clock"
                    )
                    .foregroundStyle(showing ? Color.green : Color.orange)

                    if let guest = info.activeGuestName() {
                        LabeledContent("Guest", value: guest)
                    }
                    if let checkout = info.checkoutDate {
                        LabeledContent("Checkout", value: checkout.formatted(date: .abbreviated, time: .omitted))
                    }
                    if tv != nil {
                        LabeledContent("Title card", value: titleCardState(modeTV, info: info))
                    }

                    Text("Cards in the guest showcase").font(.headline)
                    let cards = info.cards()
                    if cards.isEmpty {
                        Text("None: every card is turned off.").foregroundStyle(.secondary)
                    }
                    ForEach(Array(cards.enumerated()), id: \.offset) { _, card in
                        HStack(alignment: .top, spacing: 10) {
                            Image(systemName: card.symbol).frame(width: 20)
                            VStack(alignment: .leading, spacing: 2) {
                                Text(card.kind.displayName).font(.caption).foregroundStyle(.secondary)
                                Text(card.title)
                                if let subtitle = card.subtitle { Text(subtitle).foregroundStyle(.secondary) }
                            }
                        }
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
    }

    private func titleCardState(_ tv: FrameTV, info: HostInfo) -> String {
        guard info.titleCardEnabled else { return "Off" }
        var state: String
        if titleCard.isUp(on: tv) {
            state = "On the TV now"
        } else if titleCard.isWaiting(on: tv) {
            state = "Waiting to go up"
        } else if titleCard.wasDismissed(on: tv) {
            state = "The guest has moved past it"
        } else {
            state = "Goes up when Guest mode starts"
        }
        if let note = titleCard.status[tv.id], !note.isEmpty { state += " (\(note))" }
        return state
    }

    // MARK: Parties

    @ViewBuilder
    private var parties: some View {
        if !Premium.guestModeUnlocked {
            empty("Party mode isn't unlocked", detail: "Parties are part of PixtureFrame Plus.")
        } else if modeTV == nil {
            empty("This frame doesn't follow a TV", detail: "Party photos reach frames that follow a TV's schedule. Pick a TV for it in Other Frames.")
        } else if let modeTV {
            let hasParty = !guestMode.partyPhotos.isEmpty || partyCloud.party != nil || partyUploads.enabled
            if !hasParty {
                empty("No party is set up", detail: "Pick party photos in Home, Guest & Party → Party.")
            } else {
                let applied = GodDeviceInfo.appliedMode(modeTV)
                ScrollView {
                    VStack(alignment: .leading, spacing: 14) {
                        Label(partyState(applied: applied, tvName: modeTV.name), systemImage: applied == .party ? "party.popper.fill" : "clock")
                            .foregroundStyle(applied == .party ? Color.green : Color.orange)

                        Text(partyName).font(.headline)
                        LabeledContent("Photos picked", value: "\(guestMode.partyPhotos.count)")

                        if let party = partyCloud.party {
                            LabeledContent("Guest uploads", value: party.uploadsOpen ? "Open, from anywhere" : "Closed")
                            LabeledContent("Party code", value: party.code)
                            LabeledContent("Guests signed up", value: "\(partyCloud.guests.count)")
                            LabeledContent("Photos from guests", value: "\(partyCloud.photoCount)")
                        } else if partyUploads.enabled {
                            LabeledContent("Guest uploads", value: "On, from this Wi-Fi")
                            LabeledContent("Guests who sent photos", value: "\(partyUploads.guests.count)")
                            LabeledContent("Photos from guests", value: "\(partyUploads.guests.reduce(0) { $0 + $1.photos })")
                        } else {
                            LabeledContent("Guest uploads", value: "Off")
                        }

                        let names = guestMode.partyPhotos.prefix(12).map(\.name)
                        if !names.isEmpty {
                            Text("Photos").font(.headline)
                            ForEach(Array(names.enumerated()), id: \.offset) { _, name in
                                Label(name, systemImage: "photo")
                            }
                            if guestMode.partyPhotos.count > names.count {
                                Text("and \(guestMode.partyPhotos.count - names.count) more").foregroundStyle(.secondary)
                            }
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
            }
        }
    }

    private var partyName: String {
        if let party = partyCloud.party { return party.name }
        let name = partyUploads.partyName.trimmingCharacters(in: .whitespacesAndNewlines)
        return name.isEmpty ? PartyUploads.defaultPartyName : name
    }

    private func partyState(applied: FrameMode, tvName: String) -> String {
        if applied == .party { return "Showing now on \(tvName)" }
        if guestMode.mode == .party { return "Party mode is on; \(tvName) gets it at its next refresh" }
        return "Waiting: shows when Party mode is turned on"
    }

    // MARK: Shared

    private func empty(_ title: String, detail: String?) -> some View {
        VStack(spacing: 8) {
            Text(title).font(.headline)
            if let detail {
                Text(detail)
                    .multilineTextAlignment(.center)
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: 440)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

/// A saved preview of a picture on a TV.
private struct GodThumbnail: View {
    let tvID: UUID
    let contentID: String
    let addedAt: Date?

    @State private var image: NSImage?

    var body: some View {
        VStack(spacing: 4) {
            ZStack {
                RoundedRectangle(cornerRadius: 6).fill(Color.secondary.opacity(0.12))
                if let image {
                    Image(nsImage: image)
                        .resizable()
                        .scaledToFit()
                } else {
                    Image(systemName: "photo").foregroundStyle(.secondary)
                }
            }
            .frame(height: 80)
            .clipShape(RoundedRectangle(cornerRadius: 6))
            if let addedAt {
                Text(addedAt.formatted(date: .abbreviated, time: .omitted))
                    .font(.caption2)
                    .foregroundStyle(.secondary)
            }
        }
        .task(id: contentID) {
            image = TVPhotoIndex.shared.thumbnail(contentID, tvID: tvID)
        }
    }
}
