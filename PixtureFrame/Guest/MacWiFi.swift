import CoreLocation
import CoreWLAN
import Foundation
import os

/// Reads the Wi-Fi network this Mac is on, and its saved password, so a host doesn't have to type them.
///
/// - The network's name: macOS 14 and later only give it to apps the user has allowed Location Services,
///   so the first use asks for that.
/// - The password: macOS keeps it in the keychain and shows an Allow / Deny prompt (sometimes asking for the
///   Mac's password) each time an app asks. If the user denies it, or macOS doesn't let the app read it, the
///   host types it instead.
///
/// It's this Mac's Wi-Fi, so it's the guest network only when the Mac is on the guest network.
@MainActor
final class MacWiFi: NSObject, CLLocationManagerDelegate {
    static let shared = MacWiFi()

    struct Reading {
        var network: String
        /// Nil when the password couldn't be read; empty for an open network.
        var password: String?
        /// Why the password is missing, for the host.
        var passwordNote: String?
    }

    enum Failure: LocalizedError {
        case locationDenied
        case noWiFi

        var errorDescription: String? {
            switch self {
            case .locationDenied:
                return String(localized: "macOS only tells apps the Wi-Fi name with Location Services on. Turn on PixtureFrame under System Settings › Privacy & Security › Location Services, or type the name.")
            case .noWiFi:
                return String(localized: "This Mac isn't on Wi-Fi right now (or macOS didn't say which network). Type the name and password instead.")
            }
        }
    }

    private let log = Logger(subsystem: "com.kay2ventures.FrameUploader", category: "wifi")
    private let locationManager = CLLocationManager()
    private var authorizationWaiters: [CheckedContinuation<Void, Never>] = []

    override init() {
        super.init()
        locationManager.delegate = self
    }

    /// The Mac's current network and, if macOS allows it, its saved password.
    func read() async throws -> Reading {
        try await ensureLocationAccess()
        guard let interface = CWWiFiClient.shared().interface(),
              let network = interface.ssid(), !network.isEmpty
        else {
            throw Failure.noWiFi
        }

        // An open network has no password to look up.
        if interface.security() == .none {
            return Reading(network: network, password: "")
        }
        guard let ssidData = interface.ssidData() else {
            return Reading(network: network, password: nil, passwordNote: String(localized: "Type the password: macOS didn't share it."))
        }
        // Wi-Fi passwords are saved in the System keychain; older setups kept some in the login keychain.
        var lastStatus = errSecItemNotFound
        for domain in [CWKeychainDomain.system, .user] {
            var password: NSString?
            let status = CWKeychainFindWiFiPassword(domain, ssidData, &password)
            if status == errSecSuccess, let password {
                return Reading(network: network, password: password as String)
            }
            lastStatus = status
            // The user chose Deny: don't ask again for the other keychain.
            if status == errSecUserCanceled || status == errSecAuthFailed { break }
        }
        log.info("Couldn't read the Wi-Fi password: OSStatus \(lastStatus)")
        let note: String
        switch lastStatus {
        case errSecUserCanceled, errSecAuthFailed:
            note = String(localized: "Type the password: the keychain prompt was denied.")
        case errSecItemNotFound:
            note = String(localized: "Type the password: this Mac hasn't saved one for \(network).")
        default:
            note = String(localized: "Type the password: macOS didn't let PixtureFrame read it.")
        }
        return Reading(network: network, password: nil, passwordNote: note)
    }

    // MARK: - Location Services

    private func ensureLocationAccess() async throws {
        switch locationManager.authorizationStatus {
        case .authorizedAlways, .authorizedWhenInUse:
            return
        case .denied, .restricted:
            throw Failure.locationDenied
        case .notDetermined:
            await withCheckedContinuation { continuation in
                authorizationWaiters.append(continuation)
                if authorizationWaiters.count == 1 { locationManager.requestWhenInUseAuthorization() }
            }
            switch locationManager.authorizationStatus {
            case .authorizedAlways, .authorizedWhenInUse: return
            default: throw Failure.locationDenied
            }
        @unknown default:
            throw Failure.locationDenied
        }
    }

    nonisolated func locationManagerDidChangeAuthorization(_ manager: CLLocationManager) {
        Task { @MainActor in
            guard manager.authorizationStatus != .notDetermined else { return }
            let waiters = authorizationWaiters
            authorizationWaiters = []
            for waiter in waiters { waiter.resume() }
        }
    }
}
