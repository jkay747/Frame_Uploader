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

/// Connects to one of the user's Frame TVs, finding it again when its IP address has changed.
///
/// Each TV's device ID and Wi-Fi MAC address are saved alongside its address, in its own settings
/// store. Before each connection the saved address is checked quickly (a few seconds, instead of
/// waiting a minute for the websocket to give up). If nothing answers there, or a different TV does,
/// the network is searched for the saved TV and the new address is saved. Pairing and upload history
/// are filed under the TV's ID in the app, so they come along without moving anything.
///
/// With several TVs saved, a search never takes over a TV that belongs to another saved TV, and only
/// adopts an unknown TV for one that hasn't been identified yet. Otherwise the house A TV's settings
/// could latch onto the house B TV when the Mac is at house B.
@MainActor
enum TVLocator {
    private static let log = Logger(subsystem: "com.kay2ventures.FrameUploader", category: "locator")

    /// What identifies the TV whose settings these are, if it's been learned at its current address.
    /// If the user types a different address by hand, the old identity no longer applies and is
    /// learned again from whatever TV answers there.
    nonisolated static func savedIdentity(in defaults: UserDefaults) -> TVIdentity? {
        let host = AppSettings.normalizedHost(defaults.string(forKey: SettingsKey.tvHost) ?? "")
        guard defaults.string(forKey: SettingsKey.tvIdentityHost) == host,
              let data = defaults.data(forKey: SettingsKey.tvIdentity),
              let identity = try? JSONDecoder().decode(TVIdentity.self, from: data),
              identity.isKnown
        else { return nil }
        return identity
    }

    /// Saves `host` as the TV's address together with what identifies the TV.
    nonisolated static func remember(_ identity: TVIdentity, at host: String, in defaults: UserDefaults) {
        defaults.set(host, forKey: SettingsKey.tvHost)
        guard identity.isKnown, let data = try? JSONEncoder().encode(identity) else { return }
        defaults.set(data, forKey: SettingsKey.tvIdentity)
        defaults.set(host, forKey: SettingsKey.tvIdentityHost)
    }

    /// Opens a connection to a saved TV, re-finding it on the network if needed.
    /// `status` receives progress text for the window; the returned host is where the TV is now.
    static func connect(tvID: UUID, status: (String) -> Void = { _ in }) async throws -> (client: FrameArtClient, host: String) {
        let store = TVStore.shared
        let defaults = TVSettings.defaults(for: tvID)
        let host = AppSettings.normalizedHost(defaults.string(forKey: SettingsKey.tvHost) ?? "")
        let wanted = savedIdentity(in: defaults)
        let name = store.label(for: tvID)
        let whose = name

        if !host.isEmpty {
            do {
                let info = try await TVDeviceInfo.fetch(host: host, timeout: 4)
                let isWanted = wanted.map { $0.matches(info.identity) }
                    // Not identified yet: fine, unless it's one of the other saved TVs.
                    ?? (store.savedTV(matching: info.identity, excluding: tvID) == nil)
                if info.isFrameTV && isWanted {
                    do {
                        let client = try await FrameArtClient.connected(to: host, tvID: tvID)
                        remember(info.identity, at: host, in: defaults)
                        store.found(tvID, name: info.displayName)
                        return (client, host)
                    } catch let error as FrameTVError where error.isUnreachable {
                        log.error("TV answered at \(host, privacy: .public) but the art connection failed: \(error.localizedDescription, privacy: .public)")
                    }
                } else {
                    log.info("\(host, privacy: .public) is now \(info.displayName, privacy: .public), not the saved TV")
                }
            } catch FrameTVError.localNetworkDenied {
                throw FrameTVError.localNetworkDenied
            } catch let error as FrameTVError where error.needsPersonAtTV {
                // The TV answered; searching the network won't help until someone allows PixtureFrame.
                throw error
            } catch {
                log.info("Nothing answered at \(host, privacy: .public): \(error.localizedDescription, privacy: .public)")
            }
            status(String(localized: "\(whose.prefix(1).uppercased() + whose.dropFirst()) didn't answer at \(host). Looking for it on the network…"))
        } else {
            status(String(localized: "Looking for \(whose) on the network…"))
        }

        // A TV on Wi-Fi often drops off the network in standby. If its MAC address is known, ask it to
        // wake up (works when "Power On with Mobile" is on) while the search gets going.
        if let mac = wanted?.mac {
            let lastHost = host.isEmpty ? nil : host
            await Task.detached(priority: .userInitiated) {
                LANScan.wake(mac: mac, lastHost: lastHost, on: LANScan.interfaces())
            }.value
        }
        let search = await TVDiscovery.findFrameTVs(wanted: wanted, lastHost: host.isEmpty ? nil : host)
        // TVs on this network that aren't already saved as one of the other TVs.
        let unclaimed = search.tvs.filter { store.savedTV(matching: $0.identity, excluding: tvID) == nil }
        let tv: DiscoveredTV
        if let wanted, let match = search.tvs.first(where: { wanted.matches($0.identity) }) {
            tv = match
        } else if unclaimed.count == 1, let only = unclaimed.first, wanted == nil || store.tvs.count == 1 {
            // One unknown Frame TV around, and this TV hasn't been identified yet (or it's the only
            // saved TV, which covers a TV that was reset and got a new device ID): it's the one.
            tv = only
        } else if search.localNetworkDenied {
            throw FrameTVError.localNetworkDenied
        } else if unclaimed.count > 1, wanted == nil {
            throw FrameTVError.severalTVsFound(unclaimed.map(\.name))
        } else {
            throw FrameTVError.tvNotFound(lastHost: host)
        }

        if tv.host != host {
            log.info("TV moved from \(host, privacy: .public) to \(tv.host, privacy: .public)")
        }
        remember(tv.identity, at: tv.host, in: defaults)
        status(String(localized: "Found \(tv.name) at \(tv.host). Connecting…"))
        let client = try await FrameArtClient.connected(to: tv.host, tvID: tvID)
        store.found(tvID, name: tv.name)
        return (client, tv.host)
    }
}
