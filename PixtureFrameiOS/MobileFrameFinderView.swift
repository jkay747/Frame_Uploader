import SwiftUI

/// Finds a Frame TV on the Wi-Fi network (or takes its IP address) and pairs with it.
struct MobileFrameFinderView: View {
    /// The saved TV being set up.
    let tvID: UUID
    let onPaired: () -> Void

    @EnvironmentObject private var tvStore: TVStore
    @Environment(\.scenePhase) private var scenePhase
    @State private var state = SearchState.searching
    @State private var searchNumber = 0
    @State private var manualHost = ""
    @State private var pairing: Task<Void, Never>?
    @State private var pairingStatus = ""
    @State private var pairingError: String?

    private enum SearchState {
        case searching
        case found([DiscoveredTV])
        case notFound
        case localNetworkDenied
    }

    var body: some View {
        Form {
            if pairing != nil {
                Section {
                    HStack(spacing: 12) {
                        ProgressView()
                        Text(pairingStatus)
                    }
                    Button("Cancel", role: .cancel) { cancelPairing() }
                } footer: {
                    Text("The TV can't ask while it's in Art Mode. If nothing appears, press the power button on its remote to leave Art Mode, then try again.")
                }
            } else {
                if let pairingError {
                    Section { Label(pairingError, systemImage: "exclamationmark.triangle") }
                }
                results
                Section {
                    TextField("TV IP address", text: $manualHost, prompt: Text("e.g. 192.168.1.50"))
                        .keyboardType(.numbersAndPunctuation)
                        .autocorrectionDisabled()
                        .textInputAutocapitalization(.never)
                        .onSubmit(useManualHost)
                    Button("Use This Address", action: useManualHost)
                        .disabled(AppSettings.normalizedHost(manualHost).isEmpty)
                } header: {
                    Text("To find your TV's IP address:")
                } footer: {
                    Text(TVHelp.findIPAddress)
                }
            }
        }
        .task(id: searchNumber) { await search() }
        .onChange(of: scenePhase) { _, phase in
            // Answering the system's local network question, or coming back from Settings, makes the app active
            // again. The search before that couldn't see the network.
            guard phase == .active, pairing == nil else { return }
            switch state {
            case .notFound, .localNetworkDenied: searchNumber += 1
            case .searching, .found: break
            }
        }
        .onDisappear { pairing?.cancel() }
    }

    @ViewBuilder private var results: some View {
        switch state {
        case .searching:
            Section {
                HStack(spacing: 12) {
                    ProgressView()
                    Text("Looking for your Frame TV on the network…")
                }
            } footer: {
                Text("Make sure the TV is on or in Art Mode. If you're asked whether PixtureFrame may find devices on your local network, tap Allow.")
            }
        case .found(let tvs):
            Section {
                ForEach(tvs) { tv in
                    let savedAs = tvStore.savedTV(matching: tv.identity, excluding: tvID)
                    Button { pair(with: tv.host) } label: {
                        HStack {
                            Image(systemName: "tv")
                            VStack(alignment: .leading) {
                                Text(tv.name)
                                Text([tv.model, tv.host].compactMap { $0 }.joined(separator: " · "))
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }
                            Spacer()
                            if let savedAs {
                                Text("Already added as “\(savedAs.name)”").foregroundStyle(.secondary)
                            } else {
                                Text("Use This TV")
                            }
                        }
                    }
                    .disabled(savedAs != nil)
                }
                searchAgain
            } header: {
                Text(tvs.count == 1 ? "Found your Frame TV:" : "Found \(tvs.count) Frame TVs. Choose one:")
            }
        case .notFound:
            Section {
                Label("Couldn't find a Frame TV on your network.", systemImage: "exclamationmark.magnifyingglass")
                searchAgain
            } footer: {
                Text("Check that the TV is on and connected to the same network as this device, then search again, or enter the TV's IP address below.")
            }
        case .localNetworkDenied:
            Section {
                Label("PixtureFrame can't use your local network.", systemImage: "network.slash")
                Link("Open Local Network Settings", destination: LocalNetworkAccess.settingsURL)
                searchAgain
            } footer: {
                Text("PixtureFrame needs permission to reach devices on your home network to find and talk to the TV.")
            }
        }
    }

    private var searchAgain: some View {
        Button("Search Again") { searchNumber += 1 }
    }

    private func search() async {
        state = .searching
        let result = await TVDiscovery.findFrameTVs()
        guard !Task.isCancelled else { return }
        if !result.tvs.isEmpty {
            state = .found(result.tvs)
        } else {
            state = result.localNetworkDenied ? .localNetworkDenied : .notFound
        }
    }

    private func useManualHost() {
        let host = AppSettings.normalizedHost(manualHost)
        guard !host.isEmpty else { return }
        pair(with: host)
    }

    /// Saves the address and connects once, which makes the TV ask whether to allow PixtureFrame.
    private func pair(with host: String) {
        guard pairing == nil, let tv = tvStore.tv(tvID) else { return }
        let previousHost = tv.host
        pairingError = nil
        pairingStatus = String(localized: "Connecting… Check your TV and choose Allow if asked.")
        tvStore.setHost(host, for: tvID)
        pairing = Task {
            let target = SamsungFrameTarget(tvID: tvID)
            do {
                try await target.connectAtSavedAddress()
                await target.finish()
                guard !Task.isCancelled else { return }
                pairing = nil
                onPaired()
            } catch {
                await target.finish()
                // Keep the address that worked before, or stay "not set up".
                tvStore.setHost(previousHost, for: tvID)
                guard !Task.isCancelled else { return }
                pairing = nil
                pairingError = error.localizedDescription
            }
        }
    }

    private func cancelPairing() {
        pairing?.cancel()
        pairing = nil
    }
}
