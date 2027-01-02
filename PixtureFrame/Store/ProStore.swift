import Foundation
import os
import StoreKit
import SwiftUI

/// What PixtureFrame sells on the App Store (Pro, extra locations and yearly cloud plans): prices, buying, and
/// what this Apple Account owns. What it finds is saved for `Premium.isUnlocked`, `TVStore.isLocked` and
/// `CloudAccess`, so it works offline.
@MainActor
final class ProStore: ObservableObject {
    static let shared = ProStore()

    /// Pro in App Store Connect. The price and name come from there.
    static let productID = "com.kay2ventures.FrameUploader.pro"
    /// Extra locations. A purchase that restores on every Mac can be bought only once, so there's one product
    /// for each extra location, all alike, and the app offers the next one that isn't owned.
    static let locationIDs = (1...5).map { "com.kay2ventures.FrameUploader.location\($0)" }
    static let allIDs = [productID] + locationIDs + CloudPlan.allCases.map(\.rawValue)

    @Published private var products: [String: Product] = [:]
    @Published private(set) var owned: Set<String> = []
    @Published private(set) var isLoading = false
    @Published private(set) var isBusy = false
    /// What the last purchase or restore came to, if there's something to say.
    @Published private(set) var note: String?
    /// Builds from Xcode and TestFlight can unlock Pro without buying it. App Store copies can't.
    @Published private(set) var allowsTestUnlock: Bool

    /// Pro.
    var product: Product? { products[Self.productID] }

    func product(for plan: CloudPlan) -> Product? { products[plan.rawValue] }

    /// The next extra location to buy, if the App Store has answered.
    var nextLocation: Product? { Self.locationIDs.first { !owned.contains($0) }.flatMap { products[$0] } }

    var ownsEveryLocation: Bool { owned.isSuperset(of: Self.locationIDs) }

    private var updates: Task<Void, Never>?
    private let log = Logger(subsystem: "com.kay2ventures.FrameUploader", category: "store")

    private init() {
        #if DEBUG
        allowsTestUnlock = true
        #else
        allowsTestUnlock = false
        #endif
    }

    /// Call at launch: purchases approved later, made on another Mac or refunded arrive while the app runs.
    func start() {
        guard updates == nil else { return }
        updates = Task {
            await refresh()
            for await update in Transaction.updates {
                if case .verified(let transaction) = update { await transaction.finish() }
                await refresh()
            }
        }
        #if !DEBUG
        Task { await checkForTestBuild() }
        #endif
    }

    /// Asks the App Store for what's for sale, unless it's here already.
    func loadProducts() async {
        let ids = Self.allIDs
        guard products.count < ids.count, !isLoading else { return }
        isLoading = true
        defer { isLoading = false }
        do {
            for product in try await Product.products(for: ids) { products[product.id] = product }
            let missing = ids.filter { products[$0] == nil }
            if !missing.isEmpty { log.error("The App Store doesn't have \(missing.joined(separator: ", "), privacy: .public)") }
        } catch {
            log.error("Couldn't load products from the App Store: \(error.localizedDescription, privacy: .public)")
        }
    }

    /// `purchase` is the view's purchase action, which shows the App Store's sheet on its window.
    func buy(_ product: Product, with purchase: PurchaseAction) async {
        guard !isBusy else { return }
        isBusy = true
        note = nil
        defer { isBusy = false }
        do {
            // Ties the purchase to the PixtureFrame account that's signed in, if there is one.
            let account = PartyCloud.shared.userID.flatMap(UUID.init(uuidString:))
            switch try await purchase(product, options: account.map { [.appAccountToken($0)] } ?? []) {
            case .success(.verified(let transaction)):
                await transaction.finish()
                await refresh()
            case .success(.unverified(_, let error)):
                log.error("Unverified purchase: \(error.localizedDescription, privacy: .public)")
                note = String(localized: "The App Store couldn't confirm this purchase. Try Restore Purchases in a few minutes.")
            case .pending:
                note = String(localized: "The purchase is waiting for approval. It unlocks by itself once it's approved.")
            case .userCancelled:
                break
            @unknown default:
                break
            }
        } catch {
            note = String(localized: "The purchase didn't go through: \(error.localizedDescription)")
        }
    }

    /// For someone who bought something on another Mac. Purchases normally arrive by themselves; this asks again,
    /// and may ask them to sign in.
    func restore() async {
        guard !isBusy else { return }
        isBusy = true
        note = nil
        defer { isBusy = false }
        do {
            try await AppStore.sync()
            await refresh()
            if owned.isEmpty { note = String(localized: "No purchase was found for this Apple Account.") }
        } catch StoreKitError.userCancelled {
            // Nothing to say.
        } catch {
            note = String(localized: "Couldn't check your purchases: \(error.localizedDescription)")
        }
    }

    /// Leaves out refunded purchases, and a plan that has run out. A hub calls it now and then, because nothing
    /// says so when a plan ends.
    func refresh() async {
        var found: Set<String> = []
        var plans: [(productID: String, until: Date?)] = []
        for await entitlement in Transaction.currentEntitlements {
            guard case .verified(let transaction) = entitlement else { continue }
            found.insert(transaction.productID)
            plans.append((transaction.productID, transaction.expirationDate))
        }
        CloudAccess.setFromStore(CloudCover.best(plans))
        if owned != found { owned = found }
        let hasPro = found.contains(Self.productID)
        if Premium.isPurchased != hasPro { UserDefaults.standard.set(hasPro, forKey: Premium.purchasedKey) }
        TVStore.shared.setExtraLocations(found.intersection(Self.locationIDs).count)
        Task { await AccountPurchases.shared.sync() }
    }

    private func checkForTestBuild() async {
        guard let result = try? await AppTransaction.shared, case .verified(let app) = result else { return }
        if app.environment == .production {
            // A tester who moved on to the App Store copy.
            UserDefaults.standard.removeObject(forKey: Premium.testUnlockKey)
        } else {
            allowsTestUnlock = true
        }
    }
}
