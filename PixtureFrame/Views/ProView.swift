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
        case .agent: return "AI Agent"
        case .godMode: return "Omnipotent Mode"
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

    @AppStorage(Premium.unlockedKey, store: .standard) private var unlocked = false
    @ObservedObject private var guestMode = GuestMode.shared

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
                if unlocked {
                    Button("Lock Pro Again") { unlocked = false }
                        .buttonStyle(.link)
                        .font(.caption)
                        .disabled(guestMode.isOn)
                        .help(guestMode.isOn ? "Switch back to Home mode first" : "For testing: shows this tab the way it looks before Pro is unlocked")
                }
            }
            .padding(28)
            .frame(maxWidth: .infinity)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        // The wake phrase starts or stops with Pro.
        .onChange(of: unlocked) { _, _ in AgentAssistant.shared.updateListening() }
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
                Button("Unlock Pro for Testing") { unlocked = true }
                    .buttonStyle(.borderedProminent)
                    .controlSize(.large)
                Text("Purchasing isn't built yet, so this is free for now.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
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
                } else if feature == .modes, guestMode.isOn {
                    Text("\(guestMode.mode.title) Mode On")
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
