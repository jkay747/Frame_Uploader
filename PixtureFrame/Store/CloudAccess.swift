import Foundation

/// Whether PixtureFrame Cloud is paid for. A plan counts if this Apple Account bought it, or if it's on the
/// PixtureFrame account that's signed in: the Mac left at a house as its hub often uses another Apple Account.
/// What was last seen is kept, so it works offline.
enum CloudAccess {
    private static let storeKey = "cloudPlanFromAppStore"
    private static let accountKey = "cloudPlanFromAccount"

    /// How many homes are covered now; 0 without a plan.
    static var homes: Int {
        // The test unlock in builds from Xcode and TestFlight covers this too.
        if Premium.hasTestUnlock { return CloudPlan.homes20.homes }
        return [storeKey, accountKey].compactMap { read($0)?.homes(at: Date()) }.max() ?? 0
    }

    static var isActive: Bool { homes > 0 }

    static var isNeededMessage: String {
        String(localized: "Web feeds, remote frames and Pixture Parties need a yearly PixtureFrame Cloud plan.")
    }

    @MainActor static func setFromStore(_ cover: CloudCover?) { write(cover, storeKey) }
    @MainActor static func setFromAccount(_ cover: CloudCover?) { write(cover, accountKey) }

    private static func read(_ key: String) -> CloudCover? {
        UserDefaults.standard.data(forKey: key).flatMap { try? JSONDecoder().decode(CloudCover.self, from: $0) }
    }

    @MainActor private static func write(_ cover: CloudCover?, _ key: String) {
        guard cover != read(key) else { return }
        // A plan unlocks locations as well.
        TVStore.shared.objectWillChange.send()
        if let cover, let data = try? JSONEncoder().encode(cover) {
            UserDefaults.standard.set(data, forKey: key)
        } else {
            UserDefaults.standard.removeObject(forKey: key)
        }
    }
}
