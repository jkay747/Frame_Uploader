import Foundation

/// Who put a photo on the TV: an upload by hand, or a connected album's refresh.
enum UploadOwner: Hashable, Sendable {
    case manual
    case source(UUID)
}

struct UploadRecord: Codable, Hashable {
    var contentID: String
    /// SHA-256 of the original photo file plus any crop/fit adjustment, used to spot duplicates.
    var fingerprint: String
    /// SHA-256 of the original file alone, so an earlier crop of the same photo can be replaced.
    /// Missing in records saved before adjustments existed, where `fingerprint` is the same thing.
    var sourceFingerprint: String?
    var matteID: String
    var sourceName: String
    var uploadedAt: Date
    /// Identifies the photo in its album (see `PhotoOrigin.stableKey`), so refreshes can skip it cheaply.
    var stableKey: String?
    /// Part of the user's own uploads, which "Replace my previous upload" manages.
    var isManual = true
    /// Connected albums that include this photo. A refresh removes the photo from the TV only
    /// once no album and no manual upload still wants it.
    var sourceIDs: [UUID] = []

    enum CodingKeys: String, CodingKey {
        case contentID, fingerprint, sourceFingerprint, matteID, sourceName, uploadedAt, stableKey, isManual, sourceIDs
    }

    func isOwned(by owner: UploadOwner) -> Bool {
        switch owner {
        case .manual: return isManual
        case .source(let id): return sourceIDs.contains(id)
        }
    }

    var hasOwners: Bool { isManual || !sourceIDs.isEmpty }

    /// How many owners (manual uploads and connected albums) want this photo.
    var ownerCount: Int { (isManual ? 1 : 0) + sourceIDs.count }

    mutating func addOwner(_ owner: UploadOwner) {
        switch owner {
        case .manual: isManual = true
        case .source(let id): if !sourceIDs.contains(id) { sourceIDs.append(id) }
        }
    }

    mutating func removeOwner(_ owner: UploadOwner) {
        switch owner {
        case .manual: isManual = false
        case .source(let id): sourceIDs.removeAll { $0 == id }
        }
    }
}

extension UploadRecord {
    /// Records saved before connected albums existed have no owners and count as manual uploads.
    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        contentID = try container.decode(String.self, forKey: .contentID)
        fingerprint = try container.decode(String.self, forKey: .fingerprint)
        sourceFingerprint = try container.decodeIfPresent(String.self, forKey: .sourceFingerprint)
        matteID = try container.decode(String.self, forKey: .matteID)
        sourceName = try container.decode(String.self, forKey: .sourceName)
        uploadedAt = try container.decode(Date.self, forKey: .uploadedAt)
        stableKey = try container.decodeIfPresent(String.self, forKey: .stableKey)
        isManual = try container.decodeIfPresent(Bool.self, forKey: .isManual) ?? true
        sourceIDs = try container.decodeIfPresent([UUID].self, forKey: .sourceIDs) ?? []
    }
}

/// Remembers which photos on each TV this app uploaded, so it can skip duplicates and
/// remove earlier uploads without touching anything else in the TV's My Photos.
///
/// Records are filed by TV: the `host` parameters below take the TV's ID string (`FrameTV.registryKey`),
/// since two houses can have TVs at the same address. Files from before several TVs were filed by
/// IP address; `TVStore` moves those under the first TV's ID once, with `moveHost`.
@MainActor
final class UploadRegistry: ObservableObject {
    static let shared = UploadRegistry()

    /// TV ID → content ID → record
    @Published private(set) var recordsByHost: [String: [String: UploadRecord]] = [:]

    private let fileURL: URL

    init(fileURL: URL? = nil) {
        if let fileURL {
            self.fileURL = fileURL
        } else {
            self.fileURL = AppSupport.directory.appendingPathComponent("uploads.json")
        }
        load()
    }

    func records(for host: String) -> [UploadRecord] {
        Array((recordsByHost[host] ?? [:]).values)
    }

    func records(for host: String, ownedBy owner: UploadOwner) -> [UploadRecord] {
        records(for: host).filter { $0.isOwned(by: owner) }
    }

    func record(for host: String, fingerprint: String) -> UploadRecord? {
        recordsByHost[host]?.values.first { $0.fingerprint == fingerprint }
    }

    /// Other uploads of the same original photo (e.g. with a different crop).
    func otherVersions(for host: String, sourceFingerprint: String, excluding fingerprint: String) -> [UploadRecord] {
        (recordsByHost[host] ?? [:]).values.filter {
            ($0.sourceFingerprint ?? $0.fingerprint) == sourceFingerprint && $0.fingerprint != fingerprint
        }
    }

    func record(for host: String, stableKey: String) -> UploadRecord? {
        recordsByHost[host]?.values.first { $0.stableKey == stableKey }
    }

    func add(_ record: UploadRecord, for host: String) {
        recordsByHost[host, default: [:]][record.contentID] = record
        save()
    }

    /// Marks a photo that's already on the TV as wanted by `owner` too.
    func claim(contentID: String, by owner: UploadOwner, stableKey: String?, for host: String) {
        guard var record = recordsByHost[host]?[contentID] else { return }
        let before = record
        record.addOwner(owner)
        if record.stableKey == nil, let stableKey { record.stableKey = stableKey }
        guard record != before else { return }
        recordsByHost[host]?[contentID] = record
        save()
    }

    func updateMatte(contentID: String, matteID: String, for host: String) {
        recordsByHost[host]?[contentID]?.matteID = matteID
        save()
    }

    /// What letting go of everything `owner` has outside `keeping` would do: the photos `owner`
    /// gives up, and the subset nobody else wants, which should be deleted from the TV.
    func releasePlan(for owner: UploadOwner, keeping: Set<String>, host: String) -> (release: [String], delete: [String]) {
        var release: [String] = []
        var delete: [String] = []
        for record in records(for: host, ownedBy: owner) where !keeping.contains(record.contentID) {
            release.append(record.contentID)
            var remaining = record
            remaining.removeOwner(owner)
            if !remaining.hasOwners { delete.append(record.contentID) }
        }
        return (release, delete)
    }

    /// Removes `owner` from these photos and forgets any that no longer have an owner.
    /// Call after deleting the ownerless ones from the TV.
    func release(_ contentIDs: [String], from owner: UploadOwner, host: String) {
        guard !contentIDs.isEmpty else { return }
        for contentID in contentIDs {
            guard var record = recordsByHost[host]?[contentID] else { continue }
            record.removeOwner(owner)
            recordsByHost[host]?[contentID] = record.hasOwners ? record : nil
        }
        save()
    }

    /// When an album is disconnected but its photos stay on the TV, they become manual uploads.
    func convertToManual(sourceID: UUID) {
        for host in recordsByHost.keys {
            for (contentID, record) in recordsByHost[host] ?? [:] where record.sourceIDs.contains(sourceID) {
                var updated = record
                updated.removeOwner(.source(sourceID))
                updated.isManual = true
                recordsByHost[host]?[contentID] = updated
            }
        }
        save()
    }

    func remove(contentIDs: [String], for host: String) {
        for contentID in contentIDs {
            recordsByHost[host]?[contentID] = nil
        }
        save()
    }

    /// Drops records for photos that were deleted on the TV itself.
    func prune(host: String, keepingOnly contentIDsOnTV: Set<String>) {
        guard let records = recordsByHost[host] else { return }
        let kept = records.filter { contentIDsOnTV.contains($0.key) }
        if kept.count != records.count {
            recordsByHost[host] = kept
            save()
        }
    }

    /// Keeps the history when the TV turns up at a new address.
    func moveHost(from oldHost: String, to newHost: String) {
        guard let records = recordsByHost.removeValue(forKey: oldHost) else { return }
        recordsByHost[newHost, default: [:]].merge(records) { current, _ in current }
        save()
    }

    func forget(host: String) {
        recordsByHost[host] = nil
        save()
    }

    private func load() {
        guard let data = try? Data(contentsOf: fileURL) else { return }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        recordsByHost = (try? decoder.decode([String: [String: UploadRecord]].self, from: data)) ?? [:]
    }

    private func save() {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        guard let data = try? encoder.encode(recordsByHost) else { return }
        try? data.write(to: fileURL, options: .atomic)
    }
}

/// The app's folder in ~/Library/Application Support.
enum AppSupport {
    static let directory: URL = {
        let url = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("FrameUploader", isDirectory: true)
        try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }()
}
