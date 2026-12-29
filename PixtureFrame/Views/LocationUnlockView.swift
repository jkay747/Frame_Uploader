import StoreKit
import SwiftUI

/// Buying another location: the first one is free, and each purchase adds one more.
struct LocationUnlockView: View {
    let location: TVLocation
    let onDone: () -> Void

    @ObservedObject private var store = ProStore.shared
    @ObservedObject private var tvStore = TVStore.shared
    @Environment(\.purchase) private var purchase

    private var isLocked: Bool { tvStore.isLocked(location.id) }
    /// Locations before this one that are locked too, and would be unlocked first.
    private var lockedBefore: Int { tvStore.locations.prefix { $0.id != location.id }.filter { tvStore.isLocked($0.id) }.count }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack(spacing: 12) {
                Image(systemName: isLocked ? "house.badge.plus" : "lock.open.fill")
                    .font(.system(size: 28))
                    .foregroundStyle(.tint)
                Text(isLocked ? "Unlock “\(location.name)”" : "“\(location.name)” Is Unlocked")
                    .font(.title2.weight(.semibold))
            }
            if isLocked {
                Text("PixtureFrame works with one location for free, with as many TVs and frames as you like. Each extra location is a one-time purchase.")
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                Text("Until it's unlocked you can set up its TVs, but PixtureFrame doesn't put photos on them or refresh their albums.")
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                if lockedBefore > 0 {
                    Label("Locations unlock in the order you added them. Others to unlock first: \(lockedBefore).", systemImage: "info.circle")
                        .font(.callout)
                        .fixedSize(horizontal: false, vertical: true)
                }
                buyButton
                if let note = store.note {
                    Text(note)
                        .font(.callout)
                        .foregroundStyle(.orange)
                        .fixedSize(horizontal: false, vertical: true)
                }
            } else {
                Text("Its TVs get their photos and albums like the ones at your first location.")
                    .foregroundStyle(.secondary)
            }
            HStack {
                if isLocked {
                    Button("Restore Purchases") { Task { await store.restore() } }
                        .buttonStyle(.link)
                        .disabled(store.isBusy)
                }
                Spacer()
                Button(isLocked ? "Not Now" : "Done", action: onDone)
                    .keyboardShortcut(isLocked ? .cancelAction : .defaultAction)
            }
        }
        .padding(24)
        .frame(width: 460)
        .task { await store.loadProducts() }
    }

    @ViewBuilder
    private var buyButton: some View {
        if store.ownsEveryLocation {
            Text("You've bought every extra location there is.")
                .fixedSize(horizontal: false, vertical: true)
        } else if let product = store.nextLocation {
            Button("Add a Location for \(product.displayPrice)") { Task { await store.buy(product, with: purchase) } }
                .buttonStyle(.borderedProminent)
                .controlSize(.large)
                .disabled(store.isBusy)
        } else if store.isLoading {
            ProgressView().controlSize(.small)
        } else {
            HStack(spacing: 8) {
                Text("The App Store isn't answering, so a location can't be bought right now.")
                    .foregroundStyle(.secondary)
                Button("Try Again") { Task { await store.loadProducts() } }
            }
            .font(.callout)
        }
    }
}
