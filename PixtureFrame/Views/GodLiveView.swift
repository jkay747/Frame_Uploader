import SwiftUI

/// A hub's latest report on one frame, for Omnipotent Mode.
struct GodLiveStatus {
    let hub: HubInfo
    let frame: HubFrame

    /// The hub is running and says so about once a minute.
    var isLive: Bool { hub.isOnline }

    var mode: FrameMode? { frame.status.mode.flatMap(FrameMode.init(rawValue:)) }

    /// "As of 7:42 PM", with the day if it isn't today.
    var asOf: String {
        guard let date = frame.reportedAt else { return String(localized: "Not reported yet") }
        let time = Calendar.current.isDateInToday(date)
            ? date.formatted(date: .omitted, time: .standard)
            : date.formatted(date: .abbreviated, time: .shortened)
        return String(localized: "As of \(time)")
    }

    var summary: String {
        var parts: [String] = []
        if let mode { parts.append(String(localized: "\(mode.title) mode")) }
        if let pictures = frame.status.pictures { parts.append(String(localized: "\(pictures) pictures")) }
        if let message = frame.status.message?.name { parts.append(message) }
        parts.append(asOf)
        return parts.joined(separator: " · ")
    }

    /// What the hub at this TV's location reports, unless that hub is this Mac, which knows it first hand.
    @MainActor
    static func of(_ tv: FrameTV) -> GodLiveStatus? {
        let remote = RemoteFrames.shared
        guard let frame = remote.frame(for: tv), let hub = remote.hub(of: frame), !isThisMac(hub) else { return nil }
        return GodLiveStatus(hub: hub, frame: frame)
    }

    @MainActor
    static func isThisMac(_ hub: HubInfo) -> Bool {
        HubService.shared.isOn && HubService.shared.hubID == hub.id
    }

    /// Frames on the account's hubs that aren't among this Mac's TVs, by hub.
    @MainActor
    static var framesOnlyOnHubs: [(hub: HubInfo, frames: [HubFrame])] {
        let remote = RemoteFrames.shared
        let known = Set(TVStore.shared.tvs.compactMap { remote.frame(for: $0) }.map(RemoteFrames.key))
        let identities = TVStore.shared.tvs.compactMap { TVLocator.savedIdentity(in: $0.defaults) }
        return remote.hubs.compactMap { hub in
            guard !isThisMac(hub) else { return nil }
            let frames = remote.frames(of: hub).filter { frame in
                if known.contains(RemoteFrames.key(frame)) { return false }
                guard let tv = frame.status.tv else { return true }
                return !identities.contains { $0.matches(tv) }
            }
            return frames.isEmpty ? nil : (hub, frames)
        }
    }
}

/// "Live", or since when the hub has been quiet.
struct GodLiveBadge: View {
    let live: GodLiveStatus

    var body: some View {
        let answering = live.isLive && live.frame.status.online == true
        Label(title, systemImage: "circle.fill")
            .labelStyle(.titleAndIcon)
            .font(.caption)
            .foregroundStyle(answering ? Color.green : live.isLive ? Color.orange : Color.secondary)
            .help(help)
    }

    private var title: String {
        guard live.isLive else { return String(localized: "Hub offline") }
        return live.frame.status.online == false ? String(localized: "Live · not answering") : String(localized: "Live")
    }

    private var help: String {
        guard live.isLive else {
            guard let seen = live.hub.lastSeen else { return String(localized: "The hub “\(live.hub.name)” hasn't checked in yet") }
            return String(localized: "The hub “\(live.hub.name)” last checked in \(seen.formatted(.relative(presentation: .named)))")
        }
        return live.frame.status.online == false
            ? String(localized: "The hub “\(live.hub.name)” is running, but the TV didn't answer it: asleep or off Wi-Fi")
            : String(localized: "Reported by the hub “\(live.hub.name)” about once a minute")
    }
}

/// The top of a device's details: how fresh what's below is, and the changes that can be made from here.
struct GodLiveHeader: View {
    let live: GodLiveStatus
    /// This Mac has its own saved copy to fall back on.
    let hasSavedCopy: Bool

    @ObservedObject private var remote = RemoteFrames.shared

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 10) {
                GodLiveBadge(live: live)
                Text(explanation).font(.caption).foregroundStyle(.secondary)
                Spacer()
            }
            if live.isLive {
                HStack(spacing: 12) {
                    Picker("Showing", selection: Binding(
                        get: { live.hub.frameMode },
                        set: { mode in Task { await remote.setMode(mode, on: live.hub) } }
                    )) {
                        ForEach(FrameMode.allCases) { Text($0.title).tag($0) }
                    }
                    .pickerStyle(.segmented)
                    .frame(maxWidth: 300)
                    .help("Changes every TV at “\(live.hub.name)”")
                    Button("Refresh Albums Now") {
                        Task { await remote.change(live.frame, HubWanted(refreshAlbums: true)) }
                    }
                    Spacer()
                    if live.hub.isPending || live.frame.isPending {
                        Label("Waiting for the hub to make your change.", systemImage: "clock")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
                .disabled(remote.isBusy)
            }
            if let problem = live.frame.problem ?? live.hub.problem ?? remote.problem {
                Label(problem, systemImage: "exclamationmark.triangle").font(.caption).foregroundStyle(.orange)
            }
        }
        .padding(10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(.quaternary.opacity(0.5), in: RoundedRectangle(cornerRadius: 8))
    }

    private var explanation: String {
        if live.isLive { return String(localized: "From the hub “\(live.hub.name)”. \(live.asOf).") }
        return hasSavedCopy
            ? String(localized: "The hub “\(live.hub.name)” isn't checking in, so this is what this Mac last saved.")
            : String(localized: "The hub “\(live.hub.name)” isn't checking in, so this is its last report. \(live.asOf).")
    }
}

/// What the hub says about the pictures on a frame.
struct GodLivePictures: View {
    let status: HubFrameStatus

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            if let pictures = status.pictures { LabeledContent("Pictures on the TV", value: "\(pictures)") }
            LabeledContent("Slideshow", value: slideshow)
            if let albums = status.albums, !albums.isEmpty { LabeledContent("Connected albums", value: albums.joined(separator: ", ")) }
            if let followers = status.followers, !followers.isEmpty { LabeledContent("Frames that follow it", value: followers.joined(separator: ", ")) }
            if let last = status.lastRefresh { Text(last).font(.callout).foregroundStyle(.secondary) }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var slideshow: String {
        guard status.slideshowEnabled == true else { return String(localized: "Off") }
        let every = status.slideshowMinutes.map(SlideshowInterval.label(for:)) ?? String(localized: "On")
        return status.slideshowShuffle == true ? String(localized: "\(every), shuffled") : every
    }
}

/// The guest message a hub's frame has.
struct GodLiveMessages: View {
    let live: GodLiveStatus

    var body: some View {
        if let message = live.frame.status.message {
            let showing = live.mode == .guest || (live.mode == .party && message.inParty == true)
            VStack(alignment: .leading, spacing: 14) {
                Label(
                    showing ? "Showing now (\(live.mode?.title ?? "") mode)" : "Waiting: these go up when \(live.frame.name) is in Guest mode",
                    systemImage: showing ? "checkmark.circle.fill" : "clock"
                )
                .foregroundStyle(showing ? Color.green : Color.orange)
                if let name = message.name { LabeledContent("Message", value: name) }
                if let guest = message.guest { LabeledContent("Guest", value: guest) }
                if let checkout = message.checkout {
                    LabeledContent("Checkout", value: checkout.formatted(date: .abbreviated, time: .omitted))
                }
                if let state = message.titleCard.flatMap(HubMessageStatus.TitleCard.init(rawValue:)) {
                    LabeledContent("Title card", value: state.text)
                }
                if let cards = message.cards {
                    let names = cards.compactMap { HostCard.Kind(rawValue: $0)?.displayName }
                    LabeledContent("Cards in the guest showcase", value: names.isEmpty ? String(localized: "None") : names.joined(separator: ", "))
                }
                Text("The hub keeps the full text and the Wi-Fi password to itself.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        } else if live.mode == nil {
            GodEmpty(title: String(localized: "This hub doesn't report guest messages yet"), detail: String(localized: "Update PixtureFrame on the hub to see them here."))
        } else {
            GodEmpty(title: String(localized: "Host cards are off"), detail: String(localized: "Turn them on at the hub, in Home, Guest & Party → Host."))
        }
    }
}

/// The party a hub has.
struct GodLiveParty: View {
    let live: GodLiveStatus

    var body: some View {
        if let party = live.frame.status.party {
            let showing = live.mode == .party
            VStack(alignment: .leading, spacing: 14) {
                Label(
                    showing ? "Showing now on \(live.frame.name)" : "Waiting: shows when Party mode is turned on",
                    systemImage: showing ? "party.popper.fill" : "clock"
                )
                .foregroundStyle(showing ? Color.green : Color.orange)
                Text(party.name).font(.headline)
                LabeledContent("Photos picked", value: "\(party.photos)")
                LabeledContent("Guest uploads", value: party.uploads ? String(localized: "On") : String(localized: "Off"))
                if let code = party.code { LabeledContent("Party code", value: code) }
                LabeledContent("Guests", value: "\(party.guests)")
                LabeledContent("Photos from guests", value: "\(party.guestPhotos)")
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        } else if live.mode == nil {
            GodEmpty(title: String(localized: "This hub doesn't report parties yet"), detail: String(localized: "Update PixtureFrame on the hub to see them here."))
        } else {
            GodEmpty(title: String(localized: "No party is set up"), detail: String(localized: "Pick party photos at the hub, in Home, Guest & Party → Party."))
        }
    }
}

/// Nothing to show in a tab, and why.
struct GodEmpty: View {
    let title: String
    var detail: String?

    var body: some View {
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

extension HubMessageStatus.TitleCard {
    var text: String {
        switch self {
        case .off: return String(localized: "Off")
        case .showing: return String(localized: "On the TV now")
        case .waiting: return String(localized: "Waiting to go up")
        case .dismissed: return String(localized: "The guest has moved past it")
        case .later: return String(localized: "Goes up when Guest mode starts")
        }
    }
}
