import StoreKit
import SwiftUI

/// Where a cloud feature would be: says it needs a plan and opens the plans. Nothing while there is one.
struct CloudPlanNotice: View {
    @ObservedObject private var store = ProStore.shared
    @ObservedObject private var account = AccountPurchases.shared
    @AppStorage(Premium.testUnlockKey, store: .standard) private var testUnlocked = false
    @State private var showingPlans = false

    var body: some View {
        if !CloudAccess.isActive {
            HStack {
                Label(CloudAccess.isNeededMessage, systemImage: "cloud")
                    .fixedSize(horizontal: false, vertical: true)
                Spacer()
                Button("See Plans…") { showingPlans = true }
            }
            .sheet(isPresented: $showingPlans) { CloudPlanView { showingPlans = false } }
        }
    }
}

/// The yearly plans, to buy, change or manage.
struct CloudPlanView: View {
    var onDone: () -> Void

    @ObservedObject private var store = ProStore.shared
    @ObservedObject private var account = AccountPurchases.shared
    @AppStorage(Premium.testUnlockKey, store: .standard) private var testUnlocked = false
    @Environment(\.purchase) private var purchase

    private var owned: CloudPlan? { CloudPlan.allCases.last { store.owned.contains($0.rawValue) } }
    /// Paid for with another Apple Account, so there's nothing to buy or change here.
    private var isFromAccount: Bool { owned == nil && account.cloudCover != nil }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Label("PixtureFrame Cloud", systemImage: "cloud.fill").font(.title2.bold())
            Text("Change your frames from anywhere. One yearly plan covers every home on your PixtureFrame account.")
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            VStack(alignment: .leading, spacing: 6) {
                Label("Remote frames, with a hub at each home", systemImage: "antenna.radiowaves.left.and.right")
                Label("Web feeds for Echo Show, Fire TV, TRMNL and browsers", systemImage: "link")
                Label("Pixture Party, where guests add photos from anywhere (needs Pro)", systemImage: "party.popper")
                Label("As many unlocked locations as the plan has homes, while it's active", systemImage: "house")
            }
            Divider()
            if isFromAccount, let homes = account.cloudCover?.homes {
                Label("Your PixtureFrame account has a plan for up to \(homes) homes.", systemImage: "checkmark.circle.fill")
            } else {
                plans
            }
            if let note = store.note {
                Text(note).font(.callout).foregroundStyle(.orange).fixedSize(horizontal: false, vertical: true)
            }
            Text("Plans renew every year and are charged to your Apple Account, until you cancel at least a day before the year ends.")
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            HStack(spacing: 14) {
                Link("Terms of Use", destination: URL(string: "https://www.apple.com/legal/internet-services/itunes/dev/stdeula/")!)
                Link("Privacy Policy", destination: URL(string: "https://pixtureframe.com/privacy/")!)
                Button("Restore Purchases") { Task { await store.restore() } }
                    .buttonStyle(.link)
                    .disabled(store.isBusy)
                if owned != nil {
                    Link("Manage Subscription…", destination: URL(string: "https://apps.apple.com/account/subscriptions")!)
                }
            }
            .font(.caption)
            HStack {
                Spacer()
                Button("Done", action: onDone).keyboardShortcut(.cancelAction)
            }
        }
        .padding(24)
        .frame(width: 500)
        .task { await store.loadProducts() }
    }

    @ViewBuilder
    private var plans: some View {
        let onSale = CloudPlan.allCases.compactMap { plan in store.product(for: plan).map { (plan: plan, product: $0) } }
        if onSale.isEmpty {
            if store.isLoading {
                ProgressView().controlSize(.small)
            } else {
                HStack(spacing: 8) {
                    Text("The App Store isn't answering, so a plan can't be bought right now.")
                        .foregroundStyle(.secondary)
                    Button("Try Again") { Task { await store.loadProducts() } }
                }
                .font(.callout)
            }
        }
        ForEach(onSale, id: \.plan) { plan, product in
            HStack {
                VStack(alignment: .leading) {
                    Text("Up to \(plan.homes) homes").font(.headline)
                    Text("\(product.displayPrice) a year").foregroundStyle(.secondary)
                }
                Spacer()
                if plan == owned {
                    Label("Your Plan", systemImage: "checkmark.circle.fill").foregroundStyle(.tint)
                } else {
                    Button(owned == nil ? "Subscribe" : "Switch") { Task { await store.buy(product, with: purchase) } }
                        .disabled(store.isBusy)
                }
            }
            .padding(12)
            .background(.quaternary.opacity(0.5), in: RoundedRectangle(cornerRadius: 10))
        }
    }
}
