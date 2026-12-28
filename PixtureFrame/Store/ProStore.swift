import Foundation
import os
import StoreKit
import SwiftUI

/// PixtureFrame Pro on the App Store: its price, buying it, and whether this Apple Account owns it.
/// What it finds is saved for `Premium.isUnlocked`, so Pro stays unlocked offline.
@MainActor
final class ProStore: ObservableObject {
    static let shared = ProStore()

    /// The product in App Store Connect. The price and name come from there.
    static let productID = "com.kay2ventures.FrameUploader.pro"

    @Published private(set) var product: Product?
    @Published private(set) var isLoading = false
    @Published private(set) var isBusy = false
    /// What the last purchase or restore came to, if there's something to say.
    @Published private(set) var note: String?
    /// Builds from Xcode and TestFlight can unlock Pro without buying it. App Store copies can't.
    @Published private(set) var allowsTestUnlock: Bool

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

    /// Asks the App Store for the product, unless it's here already.
    func loadProduct() async {
        guard product == nil, !isLoading else { return }
        isLoading = true
        defer { isLoading = false }
        do {
            product = try await Product.products(for: [Self.productID]).first
            if product == nil { log.error("The App Store has no product \(Self.productID, privacy: .public)") }
        } catch {
            log.error("Couldn't load Pro from the App Store: \(error.localizedDescription, privacy: .public)")
        }
    }

    /// `purchase` is the view's purchase action, which shows the App Store's sheet on its window.
    func buy(with purchase: PurchaseAction) async {
        guard let product, !isBusy else { return }
        isBusy = true
        note = nil
        defer { isBusy = false }
        do {
            switch try await purchase(product) {
            case .success(.verified(let transaction)):
                await transaction.finish()
                await refresh()
            case .success(.unverified(_, let error)):
                log.error("Unverified purchase: \(error.localizedDescription, privacy: .public)")
                note = String(localized: "The App Store couldn't confirm this purchase. Try Restore Purchases in a few minutes.")
            case .pending:
                note = String(localized: "The purchase is waiting for approval. Pro unlocks by itself once it's approved.")
            case .userCancelled:
                break
            @unknown default:
                break
            }
        } catch {
            note = String(localized: "The purchase didn't go through: \(error.localizedDescription)")
        }
    }

    /// For someone who bought Pro on another Mac. Purchases normally arrive by themselves; this asks again,
    /// and may ask them to sign in.
    func restore() async {
        guard !isBusy else { return }
        isBusy = true
        note = nil
        defer { isBusy = false }
        do {
            try await AppStore.sync()
            await refresh()
            if !Premium.isPurchased { note = String(localized: "No Pro purchase was found for this Apple Account.") }
        } catch StoreKitError.userCancelled {
            // Nothing to say.
        } catch {
            note = String(localized: "Couldn't check your purchases: \(error.localizedDescription)")
        }
    }

    /// Leaves out refunded purchases, and a subscription that has run out, if Pro is ever sold as one.
    private func refresh() async {
        var owned = false
        for await entitlement in Transaction.currentEntitlements {
            if case .verified(let transaction) = entitlement, transaction.productID == Self.productID { owned = true }
        }
        if Premium.isPurchased != owned { UserDefaults.standard.set(owned, forKey: Premium.purchasedKey) }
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
