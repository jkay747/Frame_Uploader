import Foundation

/// A PixtureFrame web feed: a public link to the frame's current picture, for anything that can show
/// a picture from a URL. TRMNL (Image Display plugin), DAKboard, Home Assistant, a browser on an Echo
/// Show, Fire TV, old iPad or Raspberry Pi kiosk all follow it without an app of their own.
///
/// Photos go to the PixtureFrame cloud (Supabase Storage, bucket `frame-feeds`) under
/// `<account id>/<feed id>/`: `photos/<item>.jpg` for every photo sent, `current.jpg` for the one on
/// screen now, and `feed.json` listing both. Like the Meural, this Mac keeps the rotation and changes
/// `current.jpg` when the next picture is due, so the Mac has to be awake for it to change.
final class WebFeedTarget: DisplayTarget {
    static let bucket = "frame-feeds"

    let id: UUID
    let kind = DisplayKind.webFeed
    let name: String
    let capabilities: DisplayCapabilities = [.list, .delete, .showsOneImage]
    let renderSpec: RenderSpec
    private let feedID: String
    private let rotationMinutes: Int
    private let currentItem: String?

    init(display: SavedDisplay) {
        id = display.id
        name = display.name
        renderSpec = display.renderSpec
        feedID = display.feedID ?? ""
        rotationMinutes = display.rotationMinutes ?? 0
        currentItem = display.currentItemID
    }

    // MARK: Links

    /// The folder this feed lives in, e.g. "<account id>/<feed id>".
    static func folder(userID: String, feedID: String) -> String { "\(userID)/\(feedID)" }

    static func publicURL(_ path: String) -> URL? {
        URL(string: "\(PartyCloudConfig.supabaseURL)/storage/v1/object/public/\(bucket)/\(path)")
    }

    /// The link to the picture on screen now (TRMNL, DAKboard, Home Assistant).
    static func imageLink(userID: String, feedID: String) -> URL? {
        publicURL(folder(userID: userID, feedID: feedID) + "/current.jpg")
    }

    /// A full-screen page that follows the feed (browsers on an Echo Show, Fire TV, iPad or Raspberry Pi).
    static func pageLink(userID: String, feedID: String) -> URL? {
        URL(string: "https://pixtureframe.com/frame/?f=\(folder(userID: userID, feedID: feedID))")
    }

    static func feedLink(userID: String, feedID: String) -> URL? {
        publicURL(folder(userID: userID, feedID: feedID) + "/feed.json")
    }

    // MARK: DisplayTarget

    func prepare() async throws {
        guard !feedID.isEmpty else { throw DisplayError.notSetUp(String(localized: "This web feed has no link yet. Remove it and add it again.")) }
        _ = try await session()
        try FileManager.default.createDirectory(at: FraimicLibrary.directory(for: id), withIntermediateDirectories: true)
    }

    func send(_ image: RenderedImage, name: String) async throws -> String {
        try requirePlan()
        let item = UUID().uuidString
        try image.payload.write(to: FraimicLibrary.bufferURL(for: id, item: item), options: .atomic)
        try image.viewable.write(to: FraimicLibrary.previewURL(for: id, item: item), options: .atomic)
        let (token, userID) = try await session()
        try await upload(image.payload, to: Self.folder(userID: userID, feedID: feedID) + "/photos/\(item).jpg", type: "image/jpeg", token: token)
        return item
    }

    func remove(_ ids: [String]) async throws {
        guard !ids.isEmpty else { return }
        let (token, userID) = try await session()
        let folder = Self.folder(userID: userID, feedID: feedID)
        let left = try await list().map(\.id).filter { !ids.contains($0) }
        if left.isEmpty {
            // Nothing to show any more, so the picture on screen and the feed itself go too.
            try await PartyCloud.shared.deleteFolder(folder, in: Self.bucket)
            forget(ids)
            return
        }
        var request = storageRequest("DELETE", path: "/storage/v1/object/\(Self.bucket)", token: token)
        request.httpBody = try JSONSerialization.data(withJSONObject: ["prefixes": ids.map { "\(folder)/photos/\($0).jpg" }])
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        try await perform(request)
        // Only now: what's still online has to stay in the list, so it can be removed later.
        forget(ids)
        if let currentItem, ids.contains(currentItem) {
            // The link shows a copy of it. Put another picture there.
            try await putOnScreen(left[0])
        } else {
            try await writeFeed(current: currentItem, token: token, userID: userID)
        }
    }

    private func forget(_ ids: [String]) {
        for item in ids {
            try? FileManager.default.removeItem(at: FraimicLibrary.bufferURL(for: id, item: item))
            try? FileManager.default.removeItem(at: FraimicLibrary.previewURL(for: id, item: item))
        }
    }

    /// Takes the whole feed off the web: every photo, the picture on screen and the feed. `hasPictures`: this Mac
    /// has sent photos that should be there, so finding none means the feed is in another account.
    func takeOffline(hasPictures: Bool) async throws {
        guard !feedID.isEmpty else { return }
        let (_, userID) = try await session()
        let deleted = try await PartyCloud.shared.deleteFolder(Self.folder(userID: userID, feedID: feedID), in: Self.bucket)
        if deleted == 0, hasPictures {
            throw DisplayError.notSetUp(String(localized: "This web feed's pictures aren't in the account you're signed in to. Sign in to the account you made it with and try again."))
        }
    }

    func list() async throws -> [RemoteItem] {
        let folder = FraimicLibrary.directory(for: id)
        let files = (try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? []
        return files
            .filter { $0.hasSuffix(".bin") }
            .map { RemoteItem(id: String($0.dropLast(4)), name: $0) }
    }

    func show(_ item: String) async throws {
        try requirePlan()
        try await putOnScreen(item)
    }

    /// New pictures need a yearly plan. Taking them off never does.
    private func requirePlan() throws {
        guard CloudAccess.isActive else { throw DisplayError.notSetUp(CloudAccess.isNeededMessage) }
    }

    private func putOnScreen(_ item: String) async throws {
        let jpeg = try Data(contentsOf: FraimicLibrary.bufferURL(for: id, item: item))
        let (token, userID) = try await session()
        try await upload(jpeg, to: Self.folder(userID: userID, feedID: feedID) + "/current.jpg", type: "image/jpeg", token: token)
        try await writeFeed(current: item, token: token, userID: userID)
    }

    // MARK: Cloud

    private func session() async throws -> (token: String, userID: String) {
        do {
            return try await PartyCloud.shared.session()
        } catch {
            throw DisplayError.notSetUp(String(localized: "Sign in to your PixtureFrame account in the Other Frames window to use a web feed."))
        }
    }

    /// feed.json: the picture on screen now and every photo in the rotation, newest last.
    private func writeFeed(current: String?, token: String, userID: String) async throws {
        let folder = Self.folder(userID: userID, feedID: feedID)
        let items = try await list().map(\.id).sorted { lhs, rhs in
            created(lhs) < created(rhs)
        }
        var feed: [String: Any] = [
            "name": name,
            "updated": ISO8601DateFormatter().string(from: Date()),
            "photos": items.compactMap { Self.publicURL("\(folder)/photos/\($0).jpg")?.absoluteString },
            "rotationMinutes": rotationMinutes,
        ]
        if let image = Self.publicURL("\(folder)/current.jpg")?.absoluteString {
            feed["current"] = image
        }
        if let current { feed["currentPhoto"] = Self.publicURL("\(folder)/photos/\(current).jpg")?.absoluteString }
        let data = try JSONSerialization.data(withJSONObject: feed, options: [.prettyPrinted, .sortedKeys])
        try await upload(data, to: "\(folder)/feed.json", type: "application/json", token: token)
    }

    private func created(_ item: String) -> Date {
        let path = FraimicLibrary.bufferURL(for: id, item: item).path
        return ((try? FileManager.default.attributesOfItem(atPath: path))?[.creationDate] as? Date) ?? .distantPast
    }

    private func upload(_ data: Data, to path: String, type: String, token: String) async throws {
        var request = storageRequest("POST", path: "/storage/v1/object/\(Self.bucket)/\(path)", token: token)
        request.setValue(type, forHTTPHeaderField: "Content-Type")
        request.setValue("true", forHTTPHeaderField: "x-upsert")
        // Short, so frames polling the link see a change within a minute.
        request.setValue("max-age=60", forHTTPHeaderField: "cache-control")
        request.httpBody = data
        try await perform(request)
    }

    private func storageRequest(_ method: String, path: String, token: String) -> URLRequest {
        var request = URLRequest(url: URL(string: PartyCloudConfig.supabaseURL + path)!, timeoutInterval: 60)
        request.httpMethod = method
        request.setValue(PartyCloudConfig.publishableKey, forHTTPHeaderField: "apikey")
        request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        return request
    }

    private func perform(_ request: URLRequest) async throws {
        let reply: (Data, URLResponse)
        do {
            reply = try await URLSession.shared.data(for: request)
        } catch {
            throw DisplayError.unreachable(String(localized: "The PixtureFrame cloud didn't answer (\(error.localizedDescription)). Check this Mac is online."))
        }
        let status = (reply.1 as? HTTPURLResponse)?.statusCode ?? 0
        guard (200..<300).contains(status) else { throw DisplayError.http(status, String(localized: "The PixtureFrame cloud")) }
    }
}
