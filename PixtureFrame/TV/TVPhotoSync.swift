import Foundation
import os

/// Keeps the saved copy of what's on each TV (`TVPhotoIndex`) up to date in the background: when the app opens,
/// every few hours after that, and when previews are missing. Only for paired TVs that answered the last network
/// check, and only while nothing else is talking to a TV.
@MainActor
final class TVPhotoSync {
    static let shared = TVPhotoSync()

    private static let interval: TimeInterval = 6 * 60 * 60
    private static let retryDelay: TimeInterval = 30 * 60

    private let index = TVPhotoIndex.shared
    private let log = Logger(subsystem: "com.kay2ventures.FrameUploader", category: "tv-photos")
    private var task: Task<Void, Never>?
    private var lastTry: [UUID: Date] = [:]
    /// Photos the TV has no preview for, so they aren't asked for again and again.
    private var withoutPreview: [UUID: Set<String>] = [:]

    /// Safe to call often. `isBusy` is asked along the way: an upload or refresh that starts goes first.
    func check(_ tvs: [FrameTV], isBusy: @escaping @MainActor () -> Bool) {
        guard task == nil, !isBusy() else { return }
        let due = tvs.filter(isDue)
        guard !due.isEmpty else { return }
        task = Task {
            for tv in due where !isBusy() {
                await read(tv, isBusy: isBusy)
            }
            task = nil
        }
    }

    private func isDue(_ tv: FrameTV) -> Bool {
        guard !tv.host.isEmpty, TokenStore.token(forTV: tv.id) != nil else { return false }
        // Once each time the app opens.
        guard let last = lastTry[tv.id] else { return true }
        guard Date().timeIntervalSince(last) > Self.retryDelay else { return false }
        guard let read = index.snapshot(for: tv.id)?.readAt, Date().timeIntervalSince(read) < Self.interval else { return true }
        return !missing(on: tv.id).isEmpty
    }

    private func missing(on tvID: UUID) -> [String] {
        let skip = withoutPreview[tvID] ?? []
        return index.withoutThumbnail(tvID: tvID).filter { !skip.contains($0) }
    }

    private func read(_ tv: FrameTV, isBusy: @MainActor () -> Bool) async {
        lastTry[tv.id] = Date()
        let target = SamsungFrameTarget(tvID: tv.id)
        do {
            try await target.connectAtSavedAddress()
            let artworks = try await target.artworks()
            // Each on its own: older firmware may not answer one of them.
            var onScreen: String?
            if (try? await target.artModeIsOn()) != false { onScreen = try? await target.currentItemID() }
            // An upload that started meanwhile knows better what's on the TV.
            guard !isBusy(), TVStore.shared.tv(tv.id) != nil else {
                lastTry[tv.id] = nil
                await target.finish()
                return
            }
            index.replace(tvID: tv.id, with: artworks, onScreen: onScreen)

            let wanted = missing(on: tv.id)
            for start in stride(from: 0, to: wanted.count, by: 12) {
                guard !isBusy(), TVStore.shared.tv(tv.id) != nil else {
                    lastTry[tv.id] = nil
                    break
                }
                let chunk = Array(wanted[start..<min(start + 12, wanted.count)])
                let previews = try await target.previews(of: chunk)
                for (id, data) in previews { index.saveThumbnail(data, for: id, tvID: tv.id) }
                withoutPreview[tv.id, default: []].formUnion(chunk.filter { previews[$0] == nil })
            }
            log.info("Saved what's on \(tv.name, privacy: .public): \(artworks.count) photo(s), \(wanted.count) preview(s) were missing")
        } catch {
            log.info("Couldn't read \(tv.name, privacy: .public) for the saved copy: \(error.localizedDescription, privacy: .public)")
        }
        await target.finish()
    }
}
