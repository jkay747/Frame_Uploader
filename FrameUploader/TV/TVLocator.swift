import Foundation
import os

/// What identifies one TV no matter which address the router gives it.
struct TVIdentity: Codable, Hashable, Sendable {
    var deviceID: String?
    var mac: String?

    var isKnown: Bool { normalizedID != nil || normalizedMAC != nil }

    /// True when both sides name the same TV. Unknown identities never match.
    func matches(_ other: TVIdentity) -> Bool {
        if let id = normalizedID, let otherID = other.normalizedID, id == otherID { return true }
        if let mac = normalizedMAC, let otherMAC = other.normalizedMAC, mac == otherMAC { return true }
        return false
    }

    private var normalizedID: String? {
        guard let deviceID, !deviceID.isEmpty else { return nil }
        return deviceID.lowercased()
    }

    private var normalizedMAC: String? {
        let hex = (mac ?? "").lowercased().filter(\.isHexDigit)
        return hex.count == 12 && hex != "000000000000" ? hex : nil
    }
}

/// Connects to the user's Frame TV, finding it again when its IP address has changed.
///
/// The TV's device ID and Wi-Fi MAC address are saved alongside its address. Before each connection
/// the saved address is checked quickly (a few seconds, instead of waiting a minute for the websocket
/// to give up). If nothing answers there, or a different TV does, the network is searched for the
/// saved TV and the new address is saved, keeping the pairing and upload history.
@MainActor
enum TVLocator {
    private static let log = Logger(subsystem: "com.kay2ventures.FrameUploader", category: "locator")

    private enum Key {
        static let identity = "tvIdentity"
        /// The address the identity was learned at. If the user types a different address by hand,
        /// the old identity no longer applies and is learned again from whatever TV answers there.
        static let identityHost = "tvIdentityHost"
    }

    static var savedIdentity: TVIdentity? {
        let defaults = UserDefaults.standard
        guard defaults.string(forKey: Key.identityHost) == currentHost,
              let data = defaults.data(forKey: Key.identity),
              let identity = try? JSONDecoder().decode(TVIdentity.self, from: data),
              identity.isKnown
        else { return nil }
        return identity
    }

    private static var currentHost: String {
        AppSettings.normalizedHost(UserDefaults.standard.string(forKey: SettingsKey.tvHost) ?? "")
    }

    /// Saves `host` as the TV's address together with what identifies the TV.
    static func remember(_ identity: TVIdentity, at host: String) {
        let defaults = UserDefaults.standard
        defaults.set(host, forKey: SettingsKey.tvHost)
        guard identity.isKnown, let data = try? JSONEncoder().encode(identity) else { return }
        defaults.set(data, forKey: Key.identity)
        defaults.set(host, forKey: Key.identityHost)
    }

    /// Opens a connection to the saved TV, re-finding it on the network if needed.
    /// `status` receives progress text for the window; the returned host is where the TV is now.
    static func connect(status: (String) -> Void = { _ in }) async throws -> (client: FrameArtClient, host: String) {
        let host = currentHost
        let wanted = savedIdentity

        if !host.isEmpty {
            do {
                let info = try await TVDeviceInfo.fetch(host: host, timeout: 4)
                if info.isFrameTV && (wanted.map { $0.matches(info.identity) } ?? true) {
                    do {
                        let client = try await FrameArtClient.connected(to: host)
                        remember(info.identity, at: host)
                        return (client, host)
                    } catch let error as FrameTVError where error.isUnreachable {
                        log.error("TV answered at \(host, privacy: .public) but the art connection failed: \(error.localizedDescription, privacy: .public)")
                    }
                } else {
                    log.info("\(host, privacy: .public) is now \(info.displayName, privacy: .public), not the saved TV")
                }
            } catch FrameTVError.localNetworkDenied {
                throw FrameTVError.localNetworkDenied
            } catch {
                log.info("Nothing answered at \(host, privacy: .public): \(error.localizedDescription, privacy: .public)")
            }
            status("The TV didn't answer at \(host). Looking for it on the network…")
        } else {
            status("Looking for your TV on the network…")
        }

        let search = await TVDiscovery.findFrameTVs(wanted: wanted, lastHost: host.isEmpty ? nil : host)
        let tv: DiscoveredTV
        if let wanted, let match = search.tvs.first(where: { wanted.matches($0.identity) }) {
            tv = match
        } else if search.tvs.count == 1, let only = search.tvs.first {
            // Only one Frame TV around: it's the one (e.g. the TV was reset and got a new device ID).
            tv = only
        } else if search.localNetworkDenied {
            throw FrameTVError.localNetworkDenied
        } else if search.tvs.count > 1 {
            throw FrameTVError.severalTVsFound(search.tvs.map(\.name))
        } else {
            throw FrameTVError.tvNotFound(lastHost: host)
        }

        if tv.host != host {
            log.info("TV moved from \(host, privacy: .public) to \(tv.host, privacy: .public)")
            if !host.isEmpty {
                TokenStore.move(from: host, to: tv.host)
                UploadRegistry.shared.moveHost(from: host, to: tv.host)
            }
        }
        remember(tv.identity, at: tv.host)
        status("Found \(tv.name) at \(tv.host). Connecting…")
        return (try await FrameArtClient.connected(to: tv.host), tv.host)
    }
}
