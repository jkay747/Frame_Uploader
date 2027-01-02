import Foundation
import os
import StoreKit

/// Puts what was bought on the App Store on the PixtureFrame account too, so the account knows it whichever
/// way PixtureFrame is sold later. The `record-purchase` function checks Apple's signature before it writes
/// anything down.
///
/// For Pro and locations it's only a record: this copy of the app still asks the App Store what's unlocked. A
/// yearly plan on the account counts here too, whoever bought it (see `CloudAccess`). Nothing here gets in the way
/// of a purchase, so trouble is logged and tried again at the next launch or change.
@MainActor
final class AccountPurchases: ObservableObject {
    static let shared = AccountPurchases()

    /// Products the signed-in account has on record, without refunded ones.
    @Published private(set) var recorded: Set<String> = []
    /// The yearly plan on the account.
    @Published private(set) var cloudCover: CloudCover?
    /// Bought with this Apple Account, but on record for another PixtureFrame account.
    @Published private(set) var belongElsewhere = false

    /// The account and purchases last sent, so nothing is sent twice.
    private static let sentKey = "purchasesRecordedOnAccount"
    private static let products = Set(ProStore.allIDs)

    private let log = Logger(subsystem: "com.kay2ventures.FrameUploader", category: "purchases")
    private var isSyncing = false
    private var syncAgain = false

    /// Call after signing in or out, and when a purchase changes.
    func sync() async {
        guard PartyCloud.shared.isSignedIn else {
            recorded = []
            cloudCover = nil
            CloudAccess.setFromAccount(nil)
            belongElsewhere = false
            return
        }
        guard !isSyncing else {
            syncAgain = true
            return
        }
        isSyncing = true
        defer { isSyncing = false }
        repeat {
            syncAgain = false
            do {
                try await sendNew()
                try await read()
            } catch {
                log.error("Purchases on the account: \(error.localizedDescription, privacy: .public)")
            }
        } while syncAgain
    }

    private func sendNew() async throws {
        let (_, userID) = try await PartyCloud.shared.session()
        // Each year of a plan is a transaction of its own with the same original ID. The last one says it all.
        var latest: [UInt64: (transaction: Transaction, signed: String)] = [:]
        // All of them, not only what's owned now: a refund has to get there as well.
        for await result in Transaction.all {
            guard case .verified(let transaction) = result, Self.products.contains(transaction.productID),
                  // Xcode's pretend purchases aren't signed by Apple.
                  transaction.environment != .xcode
            else { continue }
            if let known = latest[transaction.originalID]?.transaction, Self.end(of: known) >= Self.end(of: transaction) { continue }
            latest[transaction.originalID] = (transaction, result.jwsRepresentation)
        }
        let signed = latest.values.map(\.signed)
        let state = [userID] + latest.values.map { item in
            let revoked = item.transaction.revocationDate?.timeIntervalSince1970 ?? 0
            return "\(item.transaction.originalID):\(revoked):\(item.transaction.productID):\(Self.end(of: item.transaction).timeIntervalSince1970)"
        }
        let summary = state.sorted().joined(separator: ",")
        guard !signed.isEmpty, UserDefaults.standard.string(forKey: Self.sentKey) != summary else { return }

        let reply = try await PartyCloud.shared.call("POST", "/functions/v1/record-purchase", body: ["transactions": Array(signed.prefix(50))])
        guard let results = (reply as? [String: Any])?["results"] as? [[String: Any]] else {
            throw PartyCloudError.server(String(localized: "The PixtureFrame cloud's answer couldn't be read."))
        }
        let outcomes = results.compactMap { $0["result"] as? String }
        belongElsewhere = outcomes.contains("other_account")
        if outcomes.contains("not_valid") { log.error("The service didn't accept every purchase") }
        UserDefaults.standard.set(summary, forKey: Self.sentKey)
    }

    private static func end(of transaction: Transaction) -> Date { transaction.expirationDate ?? .distantPast }

    private func read() async throws {
        let reply = try await PartyCloud.shared.call("GET", "/rest/v1/purchases?select=*&revoked_at=is.null")
        guard let rows = reply as? [[String: Any]] else { return }
        // Test purchases cost nothing, so they only count in test builds.
        let counted = rows.filter { $0["environment"] as? String == "Production" || ProStore.shared.allowsTestUnlock }
        let cover = CloudCover.best(counted.compactMap { row in
            guard let product = row["product_id"] as? String, let text = row["expires_at"] as? String else { return nil }
            // "2027-01-02T00:00:00.123+00:00": the fraction doesn't matter here.
            let plain = text.replacingOccurrences(of: "\\.\\d+", with: "", options: .regularExpression)
            return (product, ISO8601DateFormatter().date(from: plain))
        })
        CloudAccess.setFromAccount(cover)
        cloudCover = cover
        recorded = Set(rows.compactMap { $0["product_id"] as? String })
    }
}
