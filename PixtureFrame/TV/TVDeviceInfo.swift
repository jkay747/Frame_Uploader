import Foundation

/// Basic facts the TV publishes over plain HTTP at http://<tv>:8001/api/v2/.
struct TVDeviceInfo: Decodable {
    struct Device: Decodable {
        let id: String?
        let name: String?
        let modelName: String?
        let frameTVSupport: String?
        let wifiMac: String?

        enum CodingKeys: String, CodingKey {
            case id
            case name
            case modelName
            case frameTVSupport = "FrameTVSupport"
            case wifiMac
        }
    }

    let id: String?
    let name: String?
    let device: Device?

    /// What stays the same about this TV when the router gives it a new address.
    var identity: TVIdentity {
        TVIdentity(deviceID: device?.id ?? id, mac: device?.wifiMac)
    }

    var displayName: String {
        let raw = device?.name ?? name ?? "Samsung TV"
        // The name comes HTML-escaped, e.g. "[TV] Samsung Frame (55&quot;)".
        return raw
            .replacingOccurrences(of: "&quot;", with: "\"")
            .replacingOccurrences(of: "&amp;", with: "&")
    }

    var isFrameTV: Bool {
        device?.frameTVSupport?.lowercased() == "true"
    }

    static func fetch(host: String, timeout: TimeInterval = 6) async throws -> TVDeviceInfo {
        guard let url = URL(string: "http://\(host):8001/api/v2/") else {
            throw FrameTVError.invalidHost(host)
        }
        var request = URLRequest(url: url)
        request.timeoutInterval = timeout
        let data: Data
        do {
            (data, _) = try await URLSession.shared.data(for: request)
        } catch {
            if LocalNetworkAccess.isDenied(error) { throw FrameTVError.localNetworkDenied }
            throw FrameTVError.connectionLost(String(localized: "no TV answered at \(host): \(error.localizedDescription)"))
        }
        return try JSONDecoder().decode(TVDeviceInfo.self, from: data)
    }
}

extension FrameArtClient {
    /// Opens a connection to the TV at `host`, saving any new pairing token it hands out under `tvID`.
    static func connected(to host: String, tvID: UUID) async throws -> FrameArtClient {
        let client = FrameArtClient(host: host)
        do {
            if let token = try await client.connect(token: TokenStore.token(forTV: tvID)) {
                TokenStore.save(token, forTV: tvID)
            }
        } catch FrameTVError.unauthorized {
            TokenStore.remove(forTV: tvID)
            throw FrameTVError.unauthorized
        }
        return client
    }
}
