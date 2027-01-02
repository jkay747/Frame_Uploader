import AppKit
import Foundation

/// The owner's side of hub mode: every hub on the account and its frames, and the changes to make on them.
///
/// A change is written down in the cloud and the hub picks it up within half a minute, so it works even
/// if the hub or the TV is off right now.
///
/// The last answer is kept on this Mac (`Hubs/` next to `tvs.json`) with the pictures' small copies, so the
/// window has something to show without the internet. Signing out deletes it.
@MainActor
final class RemoteFrames: ObservableObject {
    static let shared = RemoteFrames()

    @Published private(set) var hubs: [HubInfo] = []
    @Published private(set) var frames: [HubFrame] = []
    /// Pictures sent to each frame, by `key(_:)`.
    @Published private(set) var photos: [String: [HubPhoto]] = [:]
    @Published private(set) var thumbnails: [UUID: NSImage] = [:]
    @Published private(set) var hasLoaded = false
    /// What's being done now, e.g. "Sending 3 of 12…".
    @Published private(set) var progress: String?
    @Published private(set) var problem: String?
    @Published private(set) var note: String?

    var isBusy: Bool { progress != nil }

    /// The account the hubs and frames here belong to.
    private var account: String?
    private var lastSaved: Saved?
    /// The window asks every 15 seconds, so a list that hasn't changed isn't read again.
    private let photoLists = VersionedLists<HubPhoto>()
    private static let folder = AppSupport.directory.appendingPathComponent("Hubs", isDirectory: true)
    private static let fileURL = folder.appendingPathComponent("hubs.json")

    private struct Saved: Codable, Equatable {
        var account: String
        var hubs: [HubInfo]
        var frames: [HubFrame]
        var photos: [String: [HubPhoto]]
    }

    init() {
        useAccount(PartyCloud.shared.userID)
    }

    /// Shows what was last known for this account until the service answers. Another account's copy is deleted.
    func useAccount(_ userID: String?) {
        guard userID == nil || userID != account else { return }
        guard let userID, let data = try? Data(contentsOf: Self.fileURL),
              let saved = try? JSONDecoder().decode(Saved.self, from: data), saved.account == userID
        else {
            forget()
            account = userID
            return
        }
        account = userID
        lastSaved = saved
        hubs = saved.hubs
        frames = saved.frames
        photos = saved.photos
        thumbnails = [:]
        hasLoaded = false
        problem = nil
        note = nil
    }

    private func save() {
        guard let userID = PartyCloud.shared.userID else { return }
        account = userID
        let saved = Saved(account: userID, hubs: hubs, frames: frames, photos: photos)
        guard saved != lastSaved, let data = try? JSONEncoder().encode(saved) else { return }
        lastSaved = saved
        SavedPictures.write(data, to: Self.fileURL)
    }

    private static func thumbnailURL(_ photoID: UUID) -> URL {
        folder.appendingPathComponent("thumbnails", isDirectory: true).appendingPathComponent(photoID.uuidString + ".jpg")
    }

    /// Small copies of pictures that were taken back.
    private func removeOldThumbnails() {
        let directory = Self.folder.appendingPathComponent("thumbnails", isDirectory: true)
        let keep = Set(photos.values.joined().map { Self.thumbnailURL($0.id).lastPathComponent })
        for name in (try? FileManager.default.contentsOfDirectory(atPath: directory.path)) ?? [] where !keep.contains(name) {
            try? FileManager.default.removeItem(at: directory.appendingPathComponent(name))
        }
    }

    /// A frame's ID is only unique within its hub.
    static func key(_ frame: HubFrame) -> String { "\(frame.hubId)/\(frame.id)" }

    func frames(of hub: HubInfo) -> [HubFrame] { frames.filter { $0.hubId == hub.id } }
    func photos(on frame: HubFrame) -> [HubPhoto] { photos[Self.key(frame)] ?? [] }

    /// After signing out, or in to another account.
    func forget() {
        hubs = []
        frames = []
        photos = [:]
        thumbnails = [:]
        hasLoaded = false
        problem = nil
        note = nil
        account = nil
        lastSaved = nil
        photoLists.forget()
        try? FileManager.default.removeItem(at: Self.folder)
    }

    func refresh() async {
        guard PartyCloud.shared.isSignedIn else { return }
        do {
            let hubs = try await HubCloud.hubs()
            let frames = try await HubCloud.frames()
            var photos: [String: [HubPhoto]] = [:]
            for frame in frames {
                photos[Self.key(frame)] = try await HubCloud.photos(on: frame, in: photoLists)
            }
            guard PartyCloud.shared.isSignedIn, !Task.isCancelled else { return }
            self.hubs = hubs
            self.frames = frames
            self.photos = photos
            hasLoaded = true
            save()
            removeOldThumbnails()
            if !isBusy { problem = nil }
        } catch {
            if !Task.isCancelled { problem = error.localizedDescription }
        }
    }

    /// Only what the hubs report, without the pictures sent to them: quick enough to ask for often.
    func refreshStatus() async {
        guard PartyCloud.shared.isSignedIn, !isBusy else { return }
        do {
            let hubs = try await HubCloud.hubs()
            let frames = try await HubCloud.frames()
            guard PartyCloud.shared.isSignedIn, !Task.isCancelled else { return }
            self.hubs = hubs
            self.frames = frames
            save()
            problem = nil
        } catch {
            if !Task.isCancelled { problem = error.localizedDescription }
        }
    }

    func hub(of frame: HubFrame) -> HubInfo? { hubs.first { $0.id == frame.hubId } }

    /// This Mac's TV as a hub reports it. The hub gives the TV an ID of its own, so they're matched by the TV's
    /// own identity. If several hubs have it, the one that reported last counts.
    func frame(for tv: FrameTV) -> HubFrame? {
        let identity = TVLocator.savedIdentity(in: tv.defaults)
        return frames
            .filter { frame in
                if frame.id == tv.id { return true }
                guard let identity, let reported = frame.status.tv else { return false }
                return identity.matches(reported)
            }
            .max { ($0.reportedAt ?? .distantPast) < ($1.reportedAt ?? .distantPast) }
    }

    func loadThumbnail(_ photo: HubPhoto) async {
        guard thumbnails[photo.id] == nil else { return }
        let file = Self.thumbnailURL(photo.id)
        if let saved = NSImage(contentsOf: file) {
            thumbnails[photo.id] = saved
            return
        }
        guard let data = try? await HubCloud.download(photo.thumbPath), let image = NSImage(data: data) else { return }
        thumbnails[photo.id] = image
        // Not if the account changed while it was on its way.
        if photos.values.joined().contains(where: { $0.id == photo.id }) { SavedPictures.write(data, to: file) }
    }

    // MARK: - Pictures

    /// Sends photos to a hub's frame, cropped as they are in the list. Ones already sent are skipped.
    func send(_ items: [PhotoItem], to frame: HubFrame) async {
        guard CloudAccess.isActive else {
            problem = CloudAccess.isNeededMessage
            return
        }
        await run(String(localized: "Getting ready…")) {
            let folder = try await HubCloud.folder(hubID: frame.hubId, frameID: frame.id)
            var known = Set(try await HubCloud.photos(hubID: frame.hubId, frameID: frame.id).map(\.fingerprint))
            var sent = 0, skipped = 0
            var failures: [String] = []
            for (index, item) in items.enumerated() {
                self.progress = String(localized: "Sending \(index + 1) of \(items.count)…")
                do {
                    if try await self.send(item, to: frame, folder: folder, known: &known) { sent += 1 } else { skipped += 1 }
                } catch PartyCloudError.signedOut {
                    throw PartyCloudError.signedOut
                } catch {
                    failures.append("\(item.name): \(error.localizedDescription)")
                }
            }
            var parts: [String] = []
            if sent > 0 { parts.append(String(localized: "Sent \(sent) photos. The hub puts them on “\(frame.name)” next time it checks.")) }
            if skipped > 0 { parts.append(String(localized: "\(skipped) had already been sent.")) }
            self.note = parts.isEmpty ? nil : parts.joined(separator: " ")
            if let first = failures.first {
                throw PartyCloudError.server(failures.count > 1
                    ? String(localized: "Couldn't send \(first) (and \(failures.count - 1) more)")
                    : String(localized: "Couldn't send \(first)"))
            }
        }
    }

    /// Returns false if the frame already has it.
    private func send(_ item: PhotoItem, to frame: HubFrame, folder: String, known: inout Set<String>) async throws -> Bool {
        let data = try await PhotoLoader.data(for: item.origin)
        let adjustment = item.adjustment
        let (fingerprint, jpeg, thumbnail) = try await Task.detached(priority: .userInitiated) {
            let processor = PhotoProcessor.shared
            let jpeg = try processor.makeTVImage(from: data, adjustment: adjustment).jpeg
            let small = try ImageLoader.image(from: jpeg, maxPixelSize: 480)
            return (PhotoLoader.fingerprint(of: data) + adjustment.key, jpeg, try processor.jpegData(small, quality: 0.7))
        }.value
        guard !known.contains(fingerprint) else { return false }

        let id = UUID()
        let path = "\(folder)/\(id.uuidString.lowercased()).jpg"
        let thumbPath = "\(folder)/\(id.uuidString.lowercased())-small.jpg"
        do {
            try await HubCloud.upload(jpeg, to: path)
            try await HubCloud.upload(thumbnail, to: thumbPath)
            // Last, so the hub never sees a picture that isn't there yet.
            try await HubCloud.insert("hub_photos", [
                "id": id.uuidString, "hub_id": frame.hubId.uuidString, "frame_id": frame.id.uuidString,
                "name": String(item.name.prefix(300)), "fingerprint": fingerprint,
                "storage_path": path, "thumb_path": thumbPath,
            ])
        } catch {
            try? await HubCloud.deleteFiles([path, thumbPath])
            throw error
        }
        known.insert(fingerprint)
        return true
    }

    /// Takes sent pictures back; the hub removes them from the TV.
    func remove(_ doomed: [HubPhoto]) async {
        await run(String(localized: "Removing…")) {
            for start in stride(from: 0, to: doomed.count, by: 100) {
                let batch = doomed[start..<min(start + 100, doomed.count)]
                try await HubCloud.delete("hub_photos", where: "id=in.(\(batch.map(\.id.uuidString).joined(separator: ",")))")
                try await HubCloud.deleteFiles(batch.flatMap { [$0.storagePath, $0.thumbPath] })
            }
        }
    }

    // MARK: - Settings

    func setMode(_ mode: FrameMode, on hub: HubInfo) async {
        await run(String(localized: "Saving…")) {
            try await HubCloud.update("hubs", where: "id=eq.\(hub.id.uuidString)", [
                "wanted": try HubCloud.json(HubWanted(mode: mode.rawValue)),
                "wanted_id": UUID().uuidString,
                "problem": NSNull(),
            ])
        }
    }

    func change(_ frame: HubFrame, _ wanted: HubWanted) async {
        await run(String(localized: "Saving…")) {
            let merged = frame.isPending ? wanted.merged(over: frame.wanted) : wanted
            try await HubCloud.update("hub_frames", where: "hub_id=eq.\(frame.hubId.uuidString)&id=eq.\(frame.id.uuidString)", [
                "wanted": try HubCloud.json(merged),
                "wanted_id": UUID().uuidString,
                "problem": NSNull(),
            ])
        }
    }

    /// Removes a hub and everything sent to it from the account. The hub switches itself off;
    /// pictures already on its TVs stay.
    func removeHub(_ hub: HubInfo) async {
        await run(String(localized: "Removing…")) {
            var files: [String] = []
            for frame in try await HubCloud.frames(of: hub.id) {
                files += try await HubCloud.photos(hubID: hub.id, frameID: frame.id).flatMap { [$0.storagePath, $0.thumbPath] }
            }
            try await HubCloud.delete("hubs", where: "id=eq.\(hub.id.uuidString)")
            try await HubCloud.deleteFiles(files)
        }
    }

    private func run(_ start: String, _ work: () async throws -> Void) async {
        guard !isBusy else { return }
        progress = start
        note = nil
        var trouble: String?
        do {
            try await work()
        } catch {
            trouble = error.localizedDescription
        }
        await refresh()
        progress = nil
        problem = trouble ?? problem
    }
}
