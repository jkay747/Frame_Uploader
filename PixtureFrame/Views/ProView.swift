import StoreKit
import SwiftUI

/// A paid feature on the Pro tab. A new one needs a case here and its window opened in `ContentView.open(_:)`.
enum ProFeature: CaseIterable, Identifiable {
    case modes
    case smartFolders
    case morning
    case agent
    case godMode

    var id: Self { self }

    var title: String {
        switch self {
        case .modes: return String(localized: "Home, Guest & Party")
        case .smartFolders: return String(localized: "Smart Folders")
        case .morning: return String(localized: "Morning Calendar & Kay2-dos")
        case .agent: return String(localized: "AI Agent")
        case .godMode: return String(localized: "Omnipotent Mode")
        }
    }

    var systemImage: String {
        switch self {
        case .modes: return "party.popper"
        case .smartFolders: return "sparkles.rectangle.stack"
        case .morning: return "calendar"
        case .agent: return "waveform.badge.mic"
        case .godMode: return "square.grid.3x3.topleft.filled"
        }
    }

    var summary: String {
        switch self {
        case .modes:
            return String(localized: "One switch swaps your albums for scenery with no faces, or for only the photos from a party. Rental hosts can add a welcome, the Wi-Fi and house rules.")
        case .smartFolders:
            return String(localized: "Pick a few photos you love and PixtureFrame finds more like them in Apple Photos, on this Mac, and keeps looking as you take new ones.")
        case .morning:
            return String(localized: "Each morning your frames show the day's events from your Google, Outlook and iCloud calendars, and your Kay2-dos if you like. Then your pictures come back.")
        case .agent:
            return String(localized: "Say “Hey Frame” and a question. ChatGPT, Claude, Gemini or your own agent answers on your frame for a few minutes.")
        case .godMode:
            return String(localized: "Every location and the TVs and frames in it, in one window. Open one to see its pictures, guest messages and parties.")
        }
    }
}

/// The Pro tab: every paid feature in one place, locked until Pro is unlocked.
struct ProView: View {
    var onOpen: (ProFeature) -> Void

    @AppStorage(Premium.purchasedKey, store: .standard) private var purchased = false
    @AppStorage(Premium.testUnlockKey, store: .standard) private var testUnlocked = false
    @ObservedObject private var store = ProStore.shared
    @ObservedObject private var account = AccountPurchases.shared
    @ObservedObject private var cloud = PartyCloud.shared
    @ObservedObject private var guests = Guests.shared
    @ObservedObject private var tvStore = TVStore.shared
    @EnvironmentObject private var scheduler: RefreshScheduler
    @Environment(\.purchase) private var purchase
    @State private var confirmingLock = false
    @State private var showingSignIn = false
    @State private var showingPlans = false

    private var unlocked: Bool { purchased || testUnlocked }

    private let columns = [GridItem(.adaptive(minimum: 240, maximum: 340), spacing: 16, alignment: .top)]

    var body: some View {
        ScrollView {
            VStack(spacing: 24) {
                header
                LazyVGrid(columns: columns, spacing: 16) {
                    ForEach(ProFeature.allCases) { feature in
                        card(feature)
                    }
                }
                cloudPlan
                if testUnlocked, !purchased {
                    Button("Lock Pro Again") {
                        if !guests.notHome.isEmpty { confirmingLock = true } else { testUnlocked = false }
                    }
                    .buttonStyle(.link)
                    .font(.caption)
                    .help("For testing: shows this tab the way it looks before Pro is unlocked")
                    .confirmationDialog("Switch to Home and lock Pro?", isPresented: $confirmingLock) {
                        Button("Switch to Home and Lock") { switchHomeAndLock() }
                        Button("Cancel", role: .cancel) {}
                    } message: {
                        Text("\(guests.notHome.first?.guest.mode.title ?? "") mode is part of Pro. Your TVs go back to your albums.")
                    }
                }
            }
            .padding(28)
            .frame(maxWidth: .infinity)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .task { await store.loadProducts() }
        // The wake phrase starts or stops with Pro.
        .onChange(of: unlocked) { _, _ in AgentAssistant.shared.updateListening() }
    }

    /// Guest and Party are Pro features, so the TVs go back to the albums before Pro locks.
    private func switchHomeAndLock() {
        Task {
            for place in guests.notHome {
                await place.guest.setMode(.home)
                scheduler.guestModeChanged(at: place.id)
            }
            testUnlocked = false
        }
    }

    private var header: some View {
        VStack(spacing: 10) {
            Image(systemName: unlocked ? "lock.open.fill" : "lock.fill")
                .font(.system(size: 34))
                .foregroundStyle(.tint)
            Text(unlocked ? "PixtureFrame Pro Is Unlocked" : "PixtureFrame Pro")
                .font(.title.bold())
            if !unlocked {
                Text("Uploading photos, albums and art to your frames works without Pro. Unlock it to add everything below.")
                    .multilineTextAlignment(.center)
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: 460)
                buyButton
                if let note = store.note {
                    Text(note)
                        .font(.callout)
                        .foregroundStyle(.orange)
                        .multilineTextAlignment(.center)
                        .frame(maxWidth: 460)
                }
                HStack(spacing: 16) {
                    Button("Restore Purchases") { Task { await store.restore() } }
                        .disabled(store.isBusy)
                    if store.allowsTestUnlock {
                        Button("Unlock for Testing") { testUnlocked = true }
                            .help("Only in test builds: unlocks Pro without buying it")
                    }
                }
                .buttonStyle(.link)
                .font(.caption)
            }
            if purchased { accountLine }
        }
    }

    /// Separate from Pro: a yearly plan for what runs in the cloud.
    private var cloudPlan: some View {
        HStack(spacing: 14) {
            Image(systemName: "cloud").font(.title).foregroundStyle(.tint)
            VStack(alignment: .leading, spacing: 4) {
                Text("PixtureFrame Cloud").font(.headline)
                Text(CloudAccess.isActive ? String(localized: "On for up to \(CloudAccess.homes) homes.") : CloudAccess.isNeededMessage)
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer()
            Button("See Plans…") { showingPlans = true }
        }
        .padding(16)
        .background(.quaternary.opacity(0.5), in: RoundedRectangle(cornerRadius: 12))
        .sheet(isPresented: $showingPlans) { CloudPlanView { showingPlans = false } }
    }

    /// Whether the purchase is on the PixtureFrame account too.
    @ViewBuilder
    private var accountLine: some View {
        if let email = cloud.email {
            if account.recorded.contains(ProStore.productID) {
                Label("Pro is on your PixtureFrame account, \(email).", systemImage: "person.crop.circle.badge.checkmark")
                    .font(.callout)
                    .foregroundStyle(.secondary)
            } else if account.belongElsewhere {
                Text("This purchase is on another PixtureFrame account. Pro still works here.")
                    .font(.callout)
                    .foregroundStyle(.secondary)
            }
        } else {
            Button("Add Pro to Your PixtureFrame Account…") { showingSignIn = true }
                .buttonStyle(.link)
                .font(.callout)
                .help("Keeps a record of the purchase on your account. Pro works without it.")
                .popover(isPresented: $showingSignIn) {
                    Form {
                        CloudSignInView(emailLabel: String(localized: "Your Email"))
                        if let problem = cloud.problem {
                            Text(problem).font(.callout).foregroundStyle(.orange)
                        }
                    }
                    .formStyle(.grouped)
                    .frame(width: 400, height: 220)
                }
        }
    }

    @ViewBuilder
    private var buyButton: some View {
        if let product = store.product {
            Button("Unlock Pro for \(product.displayPrice)") { Task { await store.buy(product, with: purchase) } }
                .buttonStyle(.borderedProminent)
                .controlSize(.large)
                .disabled(store.isBusy)
        } else if store.isLoading {
            ProgressView().controlSize(.small)
        } else {
            HStack(spacing: 8) {
                Text("The App Store isn't answering, so Pro can't be bought right now.")
                    .foregroundStyle(.secondary)
                Button("Try Again") { Task { await store.loadProducts() } }
            }
            .font(.callout)
        }
    }

    private func card(_ feature: ProFeature) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Image(systemName: feature.systemImage)
                    .font(.title)
                    .foregroundStyle(.tint)
                Spacer()
                if !unlocked {
                    Image(systemName: "lock.fill")
                        .foregroundStyle(.secondary)
                        .accessibilityLabel("Locked")
                } else if feature == .modes, let mode = guests.notHome.first?.guest.mode {
                    Text("\(mode.title) Mode On")
                        .font(.caption.bold())
                        .foregroundStyle(.tint)
                }
            }
            // The icons differ in height; this keeps the titles level across cards.
            .frame(height: 32)
            Text(feature.title).font(.headline)
            Text(feature.summary)
                .font(.callout)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 0)
            Button("Open…") { onOpen(feature) }
                .accessibilityLabel("Open \(feature.title)")
                .disabled(!unlocked)
        }
        .padding(16)
        .frame(maxWidth: .infinity, minHeight: 210, alignment: .topLeading)
        .background(.quaternary.opacity(0.5), in: RoundedRectangle(cornerRadius: 12))
    }
}
