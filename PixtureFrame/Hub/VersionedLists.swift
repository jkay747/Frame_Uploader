import Foundation

/// Keeps lists read from the cloud, and only reads one again when its version changed.
///
/// A hub checks every 30 seconds which pictures each TV should have, and the list can be long, so reading it
/// every time would cost more than the pictures themselves.
@MainActor
final class VersionedLists<Item> {
    /// A list is read again after this long even if nothing says it changed, in case something went wrong.
    static var recheckAfter: TimeInterval { 6 * 60 * 60 }

    private var known: [String: (version: UUID, readAt: Date, items: [Item])] = [:]

    /// `version` has to be from before this call, so a change while the list is being read shows up as a new
    /// version next time. Without one (the cloud doesn't say), the list is always read.
    func items(_ key: String, version: UUID?, now: Date = Date(), read: () async throws -> [Item]) async throws -> [Item] {
        if let version, let last = known[key], last.version == version {
            let age = now.timeIntervalSince(last.readAt)
            if age >= 0, age < Self.recheckAfter { return last.items }
        }
        let items = try await read()
        known[key] = version.map { ($0, now, items) }
        return items
    }

    func forget() { known = [:] }
}
