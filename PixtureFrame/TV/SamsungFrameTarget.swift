import Foundation

/// A Samsung Frame TV as a `DisplayTarget`. Everything that puts photos on a TV goes through here;
/// only this file and the rest of `TV/` know about `FrameArtClient` and Samsung's protocol.
///
/// Sending, removing, listing and showing work as on any other frame. What only a Frame TV has (mats,
/// its own slideshow, previews of what's on it, Art Mode) is declared in `capabilities` and offered below.
///
/// On the Mac, what's sent, removed and shown is also noted in the saved copy of the TV (`TVPhotoIndex`).
///
/// Open a connection first, with `prepare` or `connectAtSavedAddress`, and close it with `finish`.
/// Errors are `FrameTVError`, whose cases tell a dropped connection from a refusal.
@MainActor
final class SamsungFrameTarget: DisplayTarget {
    nonisolated let id: UUID
    nonisolated let kind = DisplayKind.samsungFrame
    nonisolated let name: String
    nonisolated let capabilities: DisplayCapabilities = [
        .list, .delete, .liveStatus, .localNetwork, .mats, .slideshow, .previews, .artMode,
    ]
    nonisolated let renderSpec = RenderSpec.samsungFrame

    private var client: FrameArtClient?

    init(tvID: UUID) {
        id = tvID
        name = TVStore.shared.label(for: tvID)
    }

    // MARK: - Connection

    func prepare() async throws {
        try await prepare { _ in }
    }

    /// Connects to the saved TV. If it doesn't answer at its saved address (routers often hand out a
    /// new one), finds it on the network and switches to it, keeping the pairing and history.
    /// `status` receives progress text for the window.
    func prepare(status: (String) -> Void) async throws {
        client = try await TVLocator.connect(tvID: id, status: status).client
    }

    /// Connects only if the TV is still where it was last, without searching the network. For checks
    /// that run on their own and can wait for the next time.
    func connectAtSavedAddress() async throws {
        client = try await FrameArtClient.connected(to: savedHost, tvID: id)
    }

    /// Opens a fresh connection to the same address after the TV dropped the old one.
    func reconnect() async throws {
        let old = try connected()
        await old.disconnect()
        client = try await FrameArtClient.connected(to: old.host, tvID: id)
    }

    func finish() async {
        await client?.disconnect()
        client = nil
    }

    /// A quick look (a few seconds) that needs no connection: a TV that's asleep or off doesn't answer.
    func isReachable() async -> Bool? {
        (try? await TVDeviceInfo.fetch(host: savedHost, timeout: 4)) != nil
    }

    private var savedHost: String {
        AppSettings.normalizedHost(TVSettings.defaults(for: id).string(forKey: SettingsKey.tvHost) ?? "")
    }

    private func connected() throws -> FrameArtClient {
        guard let client else { throw FrameTVError.notConnected }
        return client
    }

    /// Photos only go to TVs at a location that's free or bought. Everything else, such as deleting, still works.
    func checkUnlocked() throws {
        let store = TVStore.shared
        guard let tv = store.tv(id), store.isLocked(tv) else { return }
        throw LocationLockedError(location: store.location(tv.locationID)?.name ?? tv.name)
    }

    // MARK: - Photos

    /// Adds a photo to My Photos without a mat; returns the TV's content ID for it.
    func send(_ image: RenderedImage, name: String) async throws -> String {
        try await send(image, matteID: "none")
    }

    func send(_ image: RenderedImage, matteID: String) async throws -> String {
        try checkUnlocked()
        let contentID = try await connected().upload(jpeg: image.payload, matteID: matteID)
        #if os(macOS)
        TVPhotoIndex.shared.add(contentID, tvID: id, picture: image.viewable)
        #endif
        return contentID
    }

    func remove(_ ids: [String]) async throws {
        try await connected().delete(contentIDs: ids)
        #if os(macOS)
        TVPhotoIndex.shared.update(tvID: id, removing: ids)
        #endif
    }

    /// Everything in My Photos, including photos added another way. The TV doesn't keep file names.
    func list() async throws -> [RemoteItem] {
        try await connected().contentIDs().map { RemoteItem(id: $0, name: $0) }
    }

    func show(_ id: String) async throws {
        try await connected().selectImage(contentID: id)
        #if os(macOS)
        TVPhotoIndex.shared.setOnScreen(id, tvID: self.id)
        #endif
    }

    // MARK: - Only on a Frame TV

    /// The photos in My Photos, newest first, with what the TV knows about each.
    func artworks() async throws -> [TVArtwork] {
        try await connected().artworks()
    }

    /// Small previews of photos on the TV, by ID. Photos the TV has no preview for are left out.
    func previews(of ids: [String]) async throws -> [String: Data] {
        try await connected().thumbnails(contentIDs: ids)
    }

    func setMat(_ matteID: String, on id: String) async throws {
        try await connected().changeMatte(contentID: id, matteID: matteID)
    }

    /// Turns on the TV's own slideshow of My Photos. `minutes` of 0 turns it off.
    func setSlideshow(minutes: Int, shuffle: Bool) async throws {
        try await connected().setSlideshow(minutes: minutes, shuffle: shuffle)
    }

    /// The picture Art Mode is showing, if the TV says.
    func currentItemID() async throws -> String? {
        try await connected().currentArtworkID()
    }

    /// Whether Art Mode is on: false while the TV shows a channel, an input or an app. Nil if the TV didn't say.
    func artModeIsOn() async throws -> Bool? {
        try await connected().artModeIsOn()
    }
}
