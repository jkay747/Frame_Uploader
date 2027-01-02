import Foundation

/// A Mac left running at a house, which keeps that house's frames up to date (see `HubService`).
struct HubInfo: Codable, Identifiable, Equatable {
    var id: UUID
    var name: String
    var lastSeen: Date?
    var mode: String
    var wanted: HubWanted
    var wantedId: UUID?
    var appliedId: UUID?
    var problem: String?

    /// Hubs report every minute.
    var isOnline: Bool { lastSeen.map { Date().timeIntervalSince($0) < 200 } ?? false }
    var isPending: Bool { wantedId != nil && wantedId != appliedId }
    var frameMode: FrameMode { FrameMode(rawValue: (isPending ? wanted.mode : nil) ?? mode) ?? .home }
}

/// What the owner asked for from another Mac. Only the parts that should change are filled in.
struct HubWanted: Codable, Equatable {
    // For a hub: home, guest or party.
    var mode: String?
    // For a frame.
    var slideshowEnabled: Bool?
    var slideshowMinutes: Int?
    var slideshowShuffle: Bool?
    var refreshAlbums: Bool?

    var changesSlideshow: Bool { slideshowEnabled != nil || slideshowMinutes != nil || slideshowShuffle != nil }

    /// This request on top of an earlier one the hub hasn't picked up yet.
    func merged(over earlier: HubWanted) -> HubWanted {
        HubWanted(
            mode: mode ?? earlier.mode,
            slideshowEnabled: slideshowEnabled ?? earlier.slideshowEnabled,
            slideshowMinutes: slideshowMinutes ?? earlier.slideshowMinutes,
            slideshowShuffle: slideshowShuffle ?? earlier.slideshowShuffle,
            refreshAlbums: refreshAlbums ?? earlier.refreshAlbums
        )
    }
}

/// What a hub last saw of one of its frames.
struct HubFrameStatus: Codable, Equatable {
    var online: Bool?
    var pictures: Int?
    var slideshowEnabled: Bool?
    var slideshowMinutes: Int?
    var slideshowShuffle: Bool?
    /// Titles of the albums connected to it on the hub.
    var albums: [String]?
    /// Other frames that get the same pictures (a Fraimic that follows the TV, say).
    var followers: [String]?
    var lastRefresh: String?
    // Everything below is missing from hubs that run an older version.
    /// Which TV this is, so another Mac that knows the same TV can tell.
    var tv: TVIdentity?
    /// What's on the TV: home, guest or party.
    var mode: String?
    var message: HubMessageStatus?
    var party: HubPartyStatus?
}

/// The guest message picked for a frame on the hub. The Wi-Fi password and the host's texts stay on the hub.
struct HubMessageStatus: Codable, Equatable {
    enum TitleCard: String, Codable {
        case off, showing, waiting, dismissed, later
    }

    /// Only when the location has several.
    var name: String?
    var guest: String?
    var checkout: Date?
    /// `HostCard.Kind` raw values, if the cards are on.
    var cards: [String]?
    var titleCard: String?
    var inParty: Bool?
}

/// The party set up at the hub.
struct HubPartyStatus: Codable, Equatable {
    var name: String
    var photos: Int
    /// Guests can add photos now.
    var uploads: Bool
    /// The cloud party's code.
    var code: String?
    var guests: Int
    var guestPhotos: Int
}

struct HubFrame: Codable, Identifiable, Equatable {
    var id: UUID
    var hubId: UUID
    var name: String
    var place: String
    var status: HubFrameStatus
    var reportedAt: Date?
    var wanted: HubWanted
    var wantedId: UUID?
    var appliedId: UUID?
    var problem: String?
    /// Changes whenever a picture is sent to this frame or taken back.
    var photosVersion: UUID?

    var isPending: Bool { wantedId != nil && wantedId != appliedId }
}

/// A picture sent to a hub's frame from another Mac.
struct HubPhoto: Codable, Identifiable, Equatable {
    var id: UUID
    var hubId: UUID
    var frameId: UUID
    var name: String
    var fingerprint: String
    var storagePath: String
    var thumbPath: String
}

/// Reading and writing hubs, their frames and the pictures sent to them (Supabase tables `hubs`,
/// `hub_frames`, `hub_photos` and the private bucket `hub-photos`), as the signed-in account.
/// Row level security keeps every account to its own.
@MainActor
enum HubCloud {
    private static let bucket = "hub-photos"
    private static var cloud: PartyCloud { .shared }

    // MARK: Rows

    static func hubs() async throws -> [HubInfo] {
        try await rows("/rest/v1/hubs?select=*&order=created_at")
    }

    static func hub(_ id: UUID) async throws -> HubInfo? {
        try await rows("/rest/v1/hubs?select=*&id=eq.\(id.uuidString)").first
    }

    static func frames(of hubID: UUID? = nil) async throws -> [HubFrame] {
        let filter = hubID.map { "&hub_id=eq.\($0.uuidString)" } ?? ""
        return try await rows("/rest/v1/hub_frames?select=*&order=name\(filter)")
    }

    /// Every picture sent to a frame. Reads page by page: the service answers with at most 1,000 rows,
    /// and a short list would make the hub take the rest off the TV.
    static func photos(hubID: UUID, frameID: UUID) async throws -> [HubPhoto] {
        let page = 500
        var all: [HubPhoto] = []
        while true {
            let batch: [HubPhoto] = try await rows(
                "/rest/v1/hub_photos?select=id,hub_id,frame_id,name,fingerprint,storage_path,thumb_path&hub_id=eq.\(hubID.uuidString)&frame_id=eq.\(frameID.uuidString)&order=created_at,id&limit=\(page)&offset=\(all.count)"
            )
            all += batch
            if batch.count < page { return all }
        }
    }

    /// The same, but only asks the service if the frame says its pictures changed since `lists` last read them.
    static func photos(on frame: HubFrame, in lists: VersionedLists<HubPhoto>) async throws -> [HubPhoto] {
        try await lists.items("\(frame.hubId)/\(frame.id)", version: frame.photosVersion) {
            try await photos(hubID: frame.hubId, frameID: frame.id)
        }
    }

    /// Creates or updates a row; only the columns in `values` change.
    static func upsert(_ table: String, conflict: String, _ values: [String: Any]) async throws {
        _ = try await cloud.call("POST", "/rest/v1/\(table)?on_conflict=\(conflict)", body: values, prefer: "resolution=merge-duplicates")
    }

    static func insert(_ table: String, _ values: [String: Any]) async throws {
        _ = try await cloud.call("POST", "/rest/v1/\(table)", body: values)
    }

    /// Returns whether a row matched. Asks for the ID only, because the hub does this every minute.
    @discardableResult
    static func update(_ table: String, where filter: String, _ values: [String: Any]) async throws -> Bool {
        let reply = try await cloud.call("PATCH", "/rest/v1/\(table)?\(filter)&select=id", body: values, prefer: "return=representation")
        guard let rows = reply as? [Any] else { throw PartyCloudError.server(String(localized: "The PixtureFrame cloud's answer couldn't be read.")) }
        return !rows.isEmpty
    }

    static func delete(_ table: String, where filter: String) async throws {
        _ = try await cloud.call("DELETE", "/rest/v1/\(table)?\(filter)")
    }

    static func json(_ value: some Encodable) throws -> Any {
        // Dates the way `rows` reads them.
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        return try JSONSerialization.jsonObject(with: encoder.encode(value))
    }

    /// A column's new value, or null to clear it.
    static func orNull(_ text: String?) -> Any {
        if let text { return text }
        return NSNull()
    }

    static func timestamp(_ date: Date = Date()) -> String { ISO8601DateFormatter().string(from: date) }

    private static func rows<Row: Decodable>(_ path: String) async throws -> [Row] {
        // Anything that isn't a list of rows is an error, never "no rows": the hub acts on what's missing.
        guard let reply = try await cloud.call("GET", path) as? [[String: Any]] else {
            throw PartyCloudError.server(String(localized: "The PixtureFrame cloud's answer couldn't be read."))
        }
        let decoder = JSONDecoder()
        decoder.keyDecodingStrategy = .convertFromSnakeCase
        decoder.dateDecodingStrategy = .custom { decoder in
            let text = try decoder.singleValueContainer().decode(String.self)
            // "2026-12-23T23:05:15.123456+00:00": the fraction doesn't matter here.
            let plain = text.replacingOccurrences(of: "\\.\\d+", with: "", options: .regularExpression)
            guard let date = ISO8601DateFormatter().date(from: plain) else {
                throw DecodingError.dataCorrupted(.init(codingPath: decoder.codingPath, debugDescription: "Not a date: \(text)"))
            }
            return date
        }
        return try decoder.decode([Row].self, from: JSONSerialization.data(withJSONObject: reply))
    }

    // MARK: Pictures

    /// Where a frame's pictures go: "<owner>/<hub>/<frame>".
    static func folder(hubID: UUID, frameID: UUID) async throws -> String {
        let (_, userID) = try await cloud.session()
        return [userID, hubID.uuidString, frameID.uuidString].map { $0.lowercased() }.joined(separator: "/")
    }

    static func upload(_ jpeg: Data, to path: String) async throws {
        _ = try await cloud.call("POST", "/storage/v1/object/\(bucket)/\(path)", data: jpeg, contentType: "image/jpeg")
    }

    static func download(_ path: String) async throws -> Data {
        let (token, _) = try await cloud.session()
        guard let url = URL(string: PartyCloudConfig.supabaseURL + "/storage/v1/object/authenticated/\(bucket)/\(path)") else {
            throw PartyCloudError.server(String(localized: "A picture has a bad address."))
        }
        var request = URLRequest(url: url, timeoutInterval: 120)
        request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        request.setValue(PartyCloudConfig.publishableKey, forHTTPHeaderField: "apikey")
        let (data, response) = try await URLSession.shared.data(for: request)
        guard (response as? HTTPURLResponse)?.statusCode == 200, !data.isEmpty else {
            throw PartyCloudError.server(String(localized: "A picture didn't download from the PixtureFrame cloud."))
        }
        return data
    }

    static func deleteFiles(_ paths: [String]) async throws {
        for start in stride(from: 0, to: paths.count, by: 200) {
            let batch = Array(paths[start..<min(start + 200, paths.count)])
            _ = try await cloud.call("DELETE", "/storage/v1/object/\(bucket)", body: ["prefixes": batch])
        }
    }

    /// Deletes a frame from the cloud with everything sent to it. Nothing on the TV changes.
    static func removeFrame(_ frame: HubFrame) async throws {
        let photos = try await photos(hubID: frame.hubId, frameID: frame.id)
        try await delete("hub_frames", where: "hub_id=eq.\(frame.hubId.uuidString)&id=eq.\(frame.id.uuidString)")
        try await deleteFiles(photos.flatMap { [$0.storagePath, $0.thumbPath] })
    }
}
