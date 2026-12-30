import Foundation
import os
import StoreKit

/// Puts what was bought on the App Store on the PixtureFrame account too, so the account knows it whichever
/// way PixtureFrame is sold later. The `record-purchase` function checks Apple's signature before it writes
/// anything down.
///
/// Only a record: this copy of the app still asks the App Store what's unlocked. Nothing here gets in the way
/// of a purchase, so trouble is logged and tried again at the next launch or change.
@MainActor
final class AccountPurchases: ObservableObject {
    static let shared = AccountPurchases()

    /// Products the signed-in account has on record, without refunded ones.
    @Published private(set) var recorded: Set<String> = []
    /// Bought with this Apple Account, but on record for another PixtureFrame account.
    @Published private(set) var belongElsewhere = false

    /// The account and purchases last sent, so nothing is sent twice.
    private static let sentKey = "purchasesRecordedOnAccount"
    private static let products = Set([ProStore.productID] + ProStore.locationIDs)

    private let log = Logger(subsystem: "com.kay2ventures.FrameUploader", category: "purchases")
    private var isSyncing = false
    private var syncAgain = false

    /// Call after signing in or out, and when a purchase changes.
    func sync() async {
        guard PartyCloud.shared.isSignedIn else {
            recorded = []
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
        var signed: [String] = []
        var state = [userID]
        // All of them, not only what's owned now: a refund has to get there as well.
        for await result in Transaction.all {
            guard case .verified(let transaction) = result, Self.products.contains(transaction.productID),
                  // Xcode's pretend purchases aren't signed by Apple.
                  transaction.environment != .xcode
            else { continue }
            signed.append(result.jwsRepresentation)
            state.append("\(transaction.originalID):\(transaction.revocationDate?.timeIntervalSince1970 ?? 0)")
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

    private func read() async throws {
        let reply = try await PartyCloud.shared.call("GET", "/rest/v1/purchases?select=product_id&revoked_at=is.null")
        guard let rows = reply as? [[String: Any]] else { return }
        recorded = Set(rows.compactMap { $0["product_id"] as? String })
    }
}
