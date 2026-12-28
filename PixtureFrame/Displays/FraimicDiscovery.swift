import Foundation
import Network
import os

/// A Fraimic canvas that answered on this network.
struct DiscoveredFraimic: Identifiable, Hashable, Sendable {
    /// IPv4 address the frame answered at.
    let host: String
    /// Its Bonjour name (e.g. "fraimic"), when it was found that way.
    var serviceName: String?
    /// The frame's stable ID from `/api/info`, used to tell two frames apart.
    var deviceKey: String?
    /// "battery 80%, firmware 0.2.31", if the frame says.
    var summary: String?

    var id: String { deviceKey ?? host }
}

/// Finds Fraimic canvases without the user typing an address.
///
/// A Fraimic runs a small web server with no sign-in and announces itself over Bonjour as an
/// `_http._tcp` service whose name starts with "fraimic" (that is also how it answers to
/// `fraimic.local`). Some routers block multicast, so every address on the Mac's /24 is also asked for
/// `GET /api/info`, the same check the Home Assistant integrations use. A frame in deep sleep has its
/// Wi-Fi off and can't be found by any of these: it has to be tapped awake first.
enum FraimicDiscovery {
    private static let log = Logger(subsystem: "com.kay2ventures.FrameUploader", category: "fraimic-discovery")

    struct Result {
        var frames: [DiscoveredFraimic] = []
        /// macOS blocked the search; finding nothing says nothing about whether a frame is there.
        var localNetworkDenied = false
    }

    static func find() async -> Result {
        async let bonjour = browseBonjour(timeout: 3)
        async let named = probe(host: "fraimic.local", timeout: 3)

        var result = Result()
        var byHost: [String: DiscoveredFraimic] = [:]

        for (name, host) in await bonjour {
            if case .frame(var frame) = await probe(host: host, timeout: 3) {
                frame.serviceName = name
                byHost[frame.host] = frame
            }
        }
        switch await named {
        case .frame(let frame):
            // fraimic.local answers from the same frame Bonjour found; keep the IP so it's stable.
            if !byHost.values.contains(where: { $0.deviceKey != nil && $0.deviceKey == frame.deviceKey }) {
                byHost[frame.host] = frame
            }
        case .denied: result.localNetworkDenied = true
        case .nothing: break
        }

        let hosts = TVDiscovery.localSubnetHosts().subtracting(byHost.keys)
        log.info("Bonjour found \(byHost.count) Fraimic(s); sweeping \(hosts.count) local addresses")
        let swept = await sweep(hosts)
        for frame in swept.frames where !byHost.values.contains(where: { $0.deviceKey != nil && $0.deviceKey == frame.deviceKey }) {
            byHost[frame.host] = frame
        }
        result.localNetworkDenied = result.localNetworkDenied || swept.localNetworkDenied

        result.frames = byHost.values.sorted { $0.host.localizedStandardCompare($1.host) == .orderedAscending }
        return result
    }

    // MARK: - Probing

    private enum Probe: Sendable {
        case frame(DiscoveredFraimic)
        case denied
        case nothing
    }

    /// Asks `host` for `/api/info` and keeps it only if it looks like a Fraimic.
    private static func probe(host: String, timeout: TimeInterval) async -> Probe {
        guard let url = URL(string: "http://\(host)/api/info") else { return .nothing }
        var request = URLRequest(url: url)
        request.timeoutInterval = timeout
        let data: Data
        let response: URLResponse
        do {
            (data, response) = try await URLSession.shared.data(for: request)
        } catch {
            return LocalNetworkAccess.isDenied(error) ? .denied : .nothing
        }
        guard (response as? HTTPURLResponse)?.statusCode == 200,
              let json = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
        else {
            return .nothing
        }
        let device = json["device"] as? [String: Any] ?? [:]
        let deviceKey = (device["device_key"] ?? json["device_key"]) as? String
        let firmware = (json["firmware_version"] ?? device["firmware_version"]) as? String
        let battery = json["battery"] as? [String: Any]
        let percent = (battery?["percent"] ?? json["battery_pct"] ?? json["battery_percent"]) as? NSNumber
        let wifi = json["wifi"] as? [String: Any]
        let reportedIP = (wifi?["ip"] ?? json["ip_address"] ?? json["ip"]) as? String

        // Other gadgets have an /api/info too. A Fraimic always reports a device key, or at least
        // firmware plus a battery; anything else is skipped.
        guard deviceKey != nil || (firmware != nil && percent != nil) else { return .nothing }

        var parts: [String] = []
        if let percent { parts.append(String(localized: "battery \(percent.intValue.formatted(.percent))")) }
        if let firmware { parts.append(String(localized: "firmware \(firmware)")) }
        let ip = isIPv4(host) ? host : (reportedIP.flatMap { isIPv4($0) ? $0 : nil } ?? host)
        return .frame(DiscoveredFraimic(
            host: ip,
            deviceKey: deviceKey,
            summary: parts.isEmpty ? nil : parts.joined(separator: ", ")
        ))
    }

    private static func sweep(_ hosts: Set<String>) async -> Result {
        await withTaskGroup(of: Probe.self) { group in
            // At most 32 requests at a time, so a /24 sweep takes a few seconds without flooding Wi-Fi.
            var pending = hosts.makeIterator()
            for _ in 0..<32 {
                guard let host = pending.next() else { break }
                group.addTask { await probe(host: host, timeout: 1.5) }
            }
            var result = Result()
            for await probe in group {
                switch probe {
                case .frame(let frame): result.frames.append(frame)
                case .denied: result.localNetworkDenied = true
                case .nothing: break
                }
                if let host = pending.next() {
                    group.addTask { await Self.probe(host: host, timeout: 1.5) }
                }
            }
            return result
        }
    }

    private static func isIPv4(_ text: String) -> Bool {
        let parts = text.split(separator: ".", omittingEmptySubsequences: false)
        return parts.count == 4 && parts.allSatisfy { UInt8($0) != nil }
    }

    // MARK: - Bonjour

    /// `_http._tcp` services named "fraimic…", resolved to an IPv4 address: (service name, address).
    private static func browseBonjour(timeout: TimeInterval) async -> [(String, String)] {
        let names = await withCheckedContinuation { (continuation: CheckedContinuation<[NWEndpoint], Never>) in
            let browser = NWBrowser(for: .bonjour(type: "_http._tcp", domain: "local."), using: .tcp)
            let queue = DispatchQueue(label: "fraimic-bonjour")
            let state = OnceBox<[NWEndpoint]>(initial: [])
            let finish: @Sendable () -> Void = {
                if let found = state.finish() {
                    browser.cancel()
                    continuation.resume(returning: found)
                }
            }
            browser.browseResultsChangedHandler = { results, _ in
                state.set(results.map(\.endpoint).filter { endpoint in
                    if case .service(let name, _, _, _) = endpoint {
                        return name.lowercased().hasPrefix("fraimic")
                    }
                    return false
                })
            }
            browser.stateUpdateHandler = { browserState in
                if case .failed = browserState { finish() }
            }
            browser.start(queue: queue)
            queue.asyncAfter(deadline: .now() + timeout) { finish() }
        }

        var resolved: [(String, String)] = []
        for endpoint in names {
            guard case .service(let name, _, _, _) = endpoint else { continue }
            if let ip = await resolve(endpoint, timeout: 3) {
                resolved.append((name, ip))
            }
        }
        return resolved
    }

    /// Connects to a Bonjour service just long enough to learn its IPv4 address.
    private static func resolve(_ endpoint: NWEndpoint, timeout: TimeInterval) async -> String? {
        await withCheckedContinuation { (continuation: CheckedContinuation<String?, Never>) in
            let parameters = NWParameters.tcp
            if let ip = parameters.defaultProtocolStack.internetProtocol as? NWProtocolIP.Options {
                ip.version = .v4
            }
            let connection = NWConnection(to: endpoint, using: parameters)
            let queue = DispatchQueue(label: "fraimic-resolve")
            let state = OnceBox<Void>(initial: ())
            let finish: @Sendable (String?) -> Void = { host in
                if state.finish() != nil {
                    connection.cancel()
                    continuation.resume(returning: host)
                }
            }
            connection.stateUpdateHandler = { connectionState in
                switch connectionState {
                case .ready:
                    if case .hostPort(let host, _) = connection.currentPath?.remoteEndpoint,
                       case .ipv4(let address) = host {
                        finish("\(address)".components(separatedBy: "%").first)
                    } else {
                        finish(nil)
                    }
                case .failed, .cancelled:
                    finish(nil)
                default:
                    break
                }
            }
            connection.start(queue: queue)
            queue.asyncAfter(deadline: .now() + timeout) { finish(nil) }
        }
    }
}

/// A value set from callbacks on any queue, handed out once by `finish()`.
private final class OnceBox<Value>: @unchecked Sendable {
    private let lock = NSLock()
    private var value: Value
    private var finished = false

    init(initial: Value) { value = initial }

    func set(_ new: Value) {
        lock.lock(); defer { lock.unlock() }
        value = new
    }

    /// The value the first time; nil after that.
    func finish() -> Value? {
        lock.lock(); defer { lock.unlock() }
        guard !finished else { return nil }
        finished = true
        return value
    }
}
