import AppKit
import SwiftUI

/// One device in Omnipotent Mode: a Samsung Frame TV, another frame from Other Frames, or a TV that only a hub has.
enum GodDevice: Hashable, Identifiable {
    case tv(UUID)
    case display(UUID)
    case hubFrame(hub: UUID, frame: UUID)

    var id: String {
        switch self {
        case .tv(let id): return "tv-" + id.uuidString
        case .display(let id): return "display-" + id.uuidString
        case .hubFrame(let hub, let frame): return "hub-\(hub.uuidString)-\(frame.uuidString)"
        }
    }
}

/// Omnipotent Mode (Pro): every location, with a tree of the devices in each. Double-click a device to see
/// the pictures on it, the guest messages waiting for Guest mode and the party waiting for Party mode.
///
/// A location with a hub shows the hub's live report. The rest is read from what the app has saved on this Mac,
/// so a location without a hub, or whose hub is offline, still shows what the Mac last knew.
struct GodModeView: View {
    var onDone: () -> Void

    @EnvironmentObject private var tvStore: TVStore
    @ObservedObject private var displayStore = DisplayStore.shared
    @ObservedObject private var remote = RemoteFrames.shared
    @ObservedObject private var cloud = PartyCloud.shared

    @State private var selection: GodDevice?
    @State private var detail: GodDevice?
    @State private var collapsed: Set<UUID> = []

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Omnipotent Mode").font(.title2.bold())
                    Text("Every location and the TVs and frames in it. Double-click one for its pictures, guest messages and parties.")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                }
                Spacer()
            }
            .padding(20)

            Divider()

            tree

            Divider()
            HStack {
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
                Spacer()
                Button("Show Details") { detail = selection }
                    .disabled(selection == nil)
                Button("Done", action: onDone)
                    .keyboardShortcut(.defaultAction)
            }
            .padding(16)
        }
        .frame(minWidth: 620, idealWidth: 700, minHeight: 500, idealHeight: 580)
        // What the hubs report, kept current while this window is open.
        .task(id: cloud.userID) {
            // Signed out: nothing a hub said belongs to anyone here any more.
            if cloud.userID == nil { remote.forget() }
            while !Task.isCancelled {
                await remote.refreshStatus()
                try? await Task.sleep(for: .seconds(15))
            }
        }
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
            ForEach(GodLiveStatus.framesOnlyOnHubs, id: \.hub.id) { group in
                DisclosureGroup(isExpanded: expanded(group.hub.id)) {
                    ForEach(group.frames.map { GodDevice.hubFrame(hub: $0.hubId, frame: $0.id) }) { device in
                        GodDeviceRow(device: device).tag(device)
                    }
                } label: {
                    Label("\(group.hub.name) (hub)", systemImage: "antenna.radiowaves.left.and.right")
                        .font(.headline)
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
            Text("\(count) devices")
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
}

// MARK: - A row in the tree

private struct GodDeviceRow: View {
    let device: GodDevice

    @EnvironmentObject private var tvStore: TVStore
    @ObservedObject private var displayStore = DisplayStore.shared
    @ObservedObject private var remote = RemoteFrames.shared

    var body: some View {
        switch device {
        case .hubFrame(let hubID, let frameID):
            if let hub = remote.hubs.first(where: { $0.id == hubID }),
               let frame = remote.frames(of: hub).first(where: { $0.id == frameID }) {
                let live = GodLiveStatus(hub: hub, frame: frame)
                HStack(spacing: 10) {
                    Image(systemName: "tv").frame(width: 20)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(frame.name)
                        Text(live.summary).font(.caption).foregroundStyle(.secondary)
                    }
                    Spacer()
                    GodLiveBadge(live: live)
                }
                .padding(.vertical, 2)
            }
        case .tv(let id):
            if let tv = tvStore.tv(id) {
                let live = GodLiveStatus.of(tv)
                HStack(spacing: 10) {
                    Image(systemName: "tv").frame(width: 20)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(tv.name)
                        Text(live.flatMap { $0.isLive ? $0.summary : nil } ?? GodDeviceInfo.tvSummary(tv, store: tvStore))
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    Spacer()
                    // The TV answering this Mac itself says more than a hub that has gone quiet.
                    if let live, live.isLive || !tvStore.reachable.contains(id) {
                        GodLiveBadge(live: live)
                    } else {
                        reachability(tvStore.reachable.contains(id))
                    }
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
        var parts = [String(localized: "\(appliedMode(tv).title) mode")]
        if let snapshot = TVPhotoIndex.shared.snapshot(for: tv.id) {
            parts.append(String(localized: "\(snapshot.photos.count) pictures"))
        } else {
            parts.append(String(localized: "pictures not read yet"))
        }
        if tv.host.isEmpty { parts.append(String(localized: "not set up")) }
        return parts.joined(separator: " · ")
    }

    static func displaySummary(_ display: SavedDisplay, store: TVStore) -> String {
        var parts: [String] = [display.kind.title]
        if let tvID = display.followsTVID, let tv = store.tv(tvID) {
            parts.append(String(localized: "follows \(tv.name)"))
        }
        let sent = DisplayStore.shared.records(for: display.id).count
        parts.append(String(localized: "\(sent) pictures"))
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
    @ObservedObject private var remote = RemoteFrames.shared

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

    /// What a hub reports about this device, or about the TV it follows.
    private var live: GodLiveStatus? {
        if case .hubFrame(let hubID, let frameID) = device {
            guard let hub = remote.hubs.first(where: { $0.id == hubID }),
                  let frame = remote.frames(of: hub).first(where: { $0.id == frameID })
            else { return nil }
            return GodLiveStatus(hub: hub, frame: frame)
        }
        return modeTV.flatMap(GodLiveStatus.of)
    }

    private var isOnlyOnHub: Bool {
        if case .hubFrame = device { return true }
        return false
    }

    /// The hub's report to show: while it's live, or when there's nothing saved on this Mac instead.
    private var report: GodLiveStatus? { live.flatMap { $0.isLive || isOnlyOnHub ? $0 : nil } }

    private var title: String {
        if isOnlyOnHub, let live { return live.frame.name }
        return tv?.name ?? display?.destinationLabel ?? String(localized: "Device")
    }

    private var place: String? {
        if isOnlyOnHub, let live { return live.frame.place.isEmpty ? live.hub.name : live.frame.place }
        return modeTV.flatMap { tvStore.location($0.locationID)?.name }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(alignment: .firstTextBaseline) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(title).font(.title2.bold())
                    Text([place, display?.kind.title ?? (tv != nil || isOnlyOnHub ? "Samsung Frame TV" : nil)].compactMap { $0 }.joined(separator: " · "))
                        .foregroundStyle(.secondary)
                }
                Spacer()
            }

            if let live { GodLiveHeader(live: live, hasSavedCopy: !isOnlyOnHub) }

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
                case .guestMessages:
                    if let report {
                        ScrollView { GodLiveMessages(live: report) }
                    } else if let modeTV {
                        GodSavedMessages(tv: modeTV, isTV: tv != nil).id(modeTV)
                    } else {
                        GodEmpty(title: String(localized: "This frame doesn't follow a TV"), detail: String(localized: "Guest messages reach frames that follow a TV's schedule. Pick a TV for it in Other Frames."))
                    }
                case .parties:
                    if let report {
                        ScrollView { GodLiveParty(live: report) }
                    } else if let modeTV {
                        GodSavedParty(tv: modeTV).id(modeTV)
                    } else {
                        GodEmpty(title: String(localized: "This frame doesn't follow a TV"), detail: String(localized: "Party photos reach frames that follow a TV's schedule. Pick a TV for it in Other Frames."))
                    }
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
        if isOnlyOnHub {
            if let report { ScrollView { GodLivePictures(status: report.frame.status) } }
        } else {
            VStack(alignment: .leading, spacing: 12) {
                if tv != nil, let report {
                    GodLivePictures(status: report.frame.status)
                    Divider()
                    Text("This Mac's last copy of the pictures").font(.headline)
                }
                savedPictures
            }
        }
    }

    @ViewBuilder
    private var savedPictures: some View {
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
                GodEmpty(
                    title: String(localized: "No pictures saved for this TV yet"),
                    detail: String(localized: "Open Photos on TV with this TV selected (at its location) and the app keeps a copy of the list here.")
                )
            }
        } else if let display {
            let records = displayStore.records(for: display.id).sorted { $0.sentAt > $1.sentAt }
            if records.isEmpty {
                GodEmpty(title: String(localized: "Nothing sent here yet"))
            } else {
                VStack(alignment: .leading, spacing: 8) {
                    if let pending = display.pendingItemID, !pending.isEmpty {
                        Label("A picture is waiting for the frame to wake up.", systemImage: "clock")
                            .foregroundStyle(.orange)
                    }
                    Text("\(records.count) pictures sent")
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
}

/// The guest message on this Mac for a TV, at the TV's location.
private struct GodSavedMessages: View {
    let tv: FrameTV
    /// False for a frame that follows the TV: it has no title card.
    let isTV: Bool

    @ObservedObject private var host: HostWelcome
    @ObservedObject private var titleCard = HostTitleCard.shared

    init(tv: FrameTV, isTV: Bool) {
        self.tv = tv
        self.isTV = isTV
        host = Guests.shared.at(tv).host
    }

    var body: some View {
        let message = host.message(for: tv)
        let info = message.info
        if !info.enabled {
            GodEmpty(title: String(localized: "Host cards are off"), detail: String(localized: "Turn them on in Home, Guest & Party → Host to show guests a welcome, the Wi-Fi and the house rules."))
        } else {
            let applied = GodDeviceInfo.appliedMode(tv)
            let showing = applied == .guest || (applied == .party && info.showInParty)
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    Label(
                        showing ? "Showing now (\(applied.title) mode)" : "Waiting: these go up when \(tv.name) is in Guest mode",
                        systemImage: showing ? "checkmark.circle.fill" : "clock"
                    )
                    .foregroundStyle(showing ? Color.green : Color.orange)

                    if host.allowsMultiple { LabeledContent("Message", value: host.title(of: message)) }
                    if let guest = info.activeGuestName() {
                        LabeledContent("Guest", value: guest)
                    }
                    if let checkout = info.checkoutDate {
                        LabeledContent("Checkout", value: checkout.formatted(date: .abbreviated, time: .omitted))
                    }
                    if isTV {
                        LabeledContent("Title card", value: titleCardState(tv, info: info))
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
        let state = titleCard.state(on: tv)
        guard state != .off, let note = titleCard.status[tv.id], !note.isEmpty else { return state.text }
        return state.text + " (\(note))"
    }
}

/// The party on this Mac at a TV's location.
private struct GodSavedParty: View {
    let tv: FrameTV

    private let place: LocationGuests
    @ObservedObject private var guestMode: GuestMode
    @ObservedObject private var partyUploads: PartyUploads
    @ObservedObject private var partyCloud: LocationParty

    init(tv: FrameTV) {
        self.tv = tv
        place = Guests.shared.at(tv)
        guestMode = place.guest
        partyUploads = place.uploads
        partyCloud = place.cloud
    }

    var body: some View {
        if !place.hasParty {
            GodEmpty(title: String(localized: "No party is set up"), detail: String(localized: "Pick party photos in Home, Guest & Party → Party."))
        } else {
            let applied = GodDeviceInfo.appliedMode(tv)
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    Label(partyState(applied: applied, tvName: tv.name), systemImage: applied == .party ? "party.popper.fill" : "clock")
                        .foregroundStyle(applied == .party ? Color.green : Color.orange)

                    Text(partyName).font(.headline)
                    LabeledContent("Photos picked", value: "\(guestMode.partyPhotos.count)")

                    if let party = partyCloud.party {
                        LabeledContent("Guest uploads", value: party.uploadsOpen ? String(localized: "Open, from anywhere") : String(localized: "Closed"))
                        LabeledContent("Party code", value: party.code)
                        LabeledContent("Guests signed up", value: "\(partyCloud.guests.count)")
                        LabeledContent("Photos from guests", value: "\(partyCloud.photoCount)")
                    } else if partyUploads.enabled {
                        LabeledContent("Guest uploads", value: String(localized: "On, from this Wi-Fi"))
                        LabeledContent("Guests who sent photos", value: "\(partyUploads.guests.count)")
                        LabeledContent("Photos from guests", value: "\(partyUploads.guests.reduce(0) { $0 + $1.photos })")
                    } else {
                        LabeledContent("Guest uploads", value: String(localized: "Off"))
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

    private var partyName: String {
        if let party = partyCloud.party { return party.name }
        return partyUploads.displayName
    }

    private func partyState(applied: FrameMode, tvName: String) -> String {
        if applied == .party { return String(localized: "Showing now on \(tvName)") }
        if guestMode.mode == .party { return String(localized: "Party mode is on; \(tvName) gets it at its next refresh") }
        return String(localized: "Waiting: shows when Party mode is turned on")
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
