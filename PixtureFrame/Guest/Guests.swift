import Combine
import Foundation
import os

/// What one location shows its guests: its mode (Home, Guest or Party), its showcase and party photos,
/// the host's messages, guest uploads and the cloud party. Nothing in here is shared between locations.
@MainActor
final class LocationGuests: Identifiable {
    let id: UUID
    let guest: GuestMode
    let host: HostWelcome
    let uploads: PartyUploads
    let cloud: LocationParty

    init(_ id: UUID) {
        self.id = id
        host = HostWelcome(locationID: id)
        guest = GuestMode(locationID: id, host: host)
        cloud = LocationParty(locationID: id, guest: guest)
        uploads = PartyUploads(locationID: id, guest: guest, cloud: cloud)
        cloud.uploads = uploads
    }

    /// Something is set up for Party mode here.
    var hasParty: Bool { !guest.partyPhotos.isEmpty || cloud.party != nil || uploads.enabled }
}

/// Every location's guest messages, party and mode, by location. It publishes a change when any location's
/// mode changes; the details are published by the objects in `LocationGuests`.
///
/// Each location keeps its own files in ~/Library/Application Support/FrameUploader/Locations/<id>/.
@MainActor
final class Guests: ObservableObject {
    static let shared = Guests()

    /// The scheduler, to put new photos on the TVs. Set when the window opens.
    weak var scheduler: RefreshScheduler?

    private var places: [UUID: LocationGuests] = [:]
    private var watch: AnyCancellable?

    private init() {
        LocationFiles.copyAppWideSetupIfNeeded()
        for location in TVStore.shared.locations {
            places[location.id] = LocationGuests(location.id)
        }
        // A guest upload page runs only while the Mac is at the party.
        watch = TVStore.shared.$currentLocationID.removeDuplicates().dropFirst().sink { [weak self] _ in
            // The publisher fires just before the location changes.
            Task { @MainActor in
                self?.objectWillChange.send()
                await self?.syncParties()
            }
        }
    }

    // MARK: - Looking things up

    func at(_ locationID: UUID) -> LocationGuests {
        if let place = places[locationID] { return place }
        let place = LocationGuests(locationID)
        places[locationID] = place
        return place
    }

    func at(_ tv: FrameTV) -> LocationGuests { at(tv.locationID) }

    /// Where the Mac is, or the selected TV's location while that isn't known.
    var here: LocationGuests {
        let store = TVStore.shared
        return at(store.location(store.currentLocationID)?.id ?? store.activeTV.locationID)
    }

    func mode(for tv: FrameTV) -> FrameMode { at(tv).guest.mode }

    /// The mode for a frame that isn't a Samsung TV: the one at the TV it follows, else the one here.
    func mode(for display: SavedDisplay) -> FrameMode {
        if let tv = TVStore.shared.tv(display.followsTVID) { return mode(for: tv) }
        return here.guest.mode
    }

    /// Locations in Guest or Party mode.
    var notHome: [LocationGuests] {
        TVStore.shared.locations.map { at($0.id) }.filter { $0.guest.isOn }
    }

    /// Guests may be around this Mac. While it isn't known where the Mac is, any location in Guest mode counts.
    var mayHaveGuestsHere: Bool {
        let store = TVStore.shared
        if store.location(store.currentLocationID) != nil { return here.guest.mode == .guest }
        return notHome.contains { $0.guest.mode == .guest }
    }

    // MARK: - Changes

    func modeChanged() { objectWillChange.send() }

    /// Starts or stops every location's guest upload page to match its mode and where the Mac is.
    func syncParties() async {
        for location in TVStore.shared.locations {
            await at(location.id).uploads.syncWithMode()
        }
    }

    /// After signing out of the account: no location has a cloud party any more.
    func leaveCloudParties() {
        for place in places.values { place.cloud.leaveParty() }
    }

    /// A location was removed: forgets its messages and party.
    func forget(_ locationID: UUID) {
        let place = at(locationID)
        place.uploads.stop()
        place.cloud.stopPolling()
        places[locationID] = nil
        for photo in place.guest.partyPhotos { deleteFile(of: photo) }
        try? FileManager.default.removeItem(at: LocationFiles.folder(locationID))
        objectWillChange.send()
    }

    /// Deletes a party photo's copy, unless another location's party still has it.
    func deleteFile(of photo: PartyPhoto) {
        guard case .file(let fileName) = photo.source else { return }
        let stillUsed = places.values.contains { place in
            place.guest.partyPhotos.contains { $0.source == photo.source }
        }
        guard !stillUsed else { return }
        try? FileManager.default.removeItem(at: GuestMode.partyURL(fileName))
    }
}

/// Where each location's setup is saved.
enum LocationFiles {
    static let guestMode = "guest-mode.json"
    static let hostWelcome = "host-welcome.json"
    static let partyUploads = "party-uploads.json"
    static let partyCloud = "party-cloud.json"

    private static let copiedKey = "guestSetupIsPerLocation"

    nonisolated static func folder(_ locationID: UUID) -> URL {
        AppSupport.directory
            .appendingPathComponent("Locations", isDirectory: true)
            .appendingPathComponent(locationID.uuidString, isDirectory: true)
    }

    nonisolated static func url(_ name: String, at locationID: UUID) -> URL {
        folder(locationID).appendingPathComponent(name)
    }

    nonisolated static func write(_ data: Data, _ name: String, at locationID: UUID) {
        do {
            try FileManager.default.createDirectory(at: folder(locationID), withIntermediateDirectories: true)
            try data.write(to: url(name, at: locationID), options: .atomic)
        } catch {
            Logger(subsystem: "com.kay2ventures.FrameUploader", category: "guest")
                .error("Couldn't save \(name, privacy: .public): \(error.localizedDescription, privacy: .public)")
        }
    }

    /// Guest messages, parties and the mode used to be set once for the whole app. Every location that
    /// exists then starts with a copy, so nothing changes on the TVs. Runs once, before anything is read.
    @MainActor
    static func copyAppWideSetupIfNeeded() {
        guard !UserDefaults.standard.bool(forKey: copiedKey) else { return }
        let files = FileManager.default
        for location in TVStore.shared.locations {
            for name in [guestMode, hostWelcome, partyUploads, partyCloud] {
                let old = AppSupport.directory.appendingPathComponent(name)
                let new = url(name, at: location.id)
                guard files.fileExists(atPath: old.path), !files.fileExists(atPath: new.path) else { continue }
                do {
                    try files.createDirectory(at: folder(location.id), withIntermediateDirectories: true)
                    try files.copyItem(at: old, to: new)
                } catch {
                    // Not marked as done, so the next launch tries again.
                    return
                }
            }
        }
        UserDefaults.standard.set(true, forKey: copiedKey)
    }
}
