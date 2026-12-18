import Foundation
import Network
import os

/// A frame, TV or screen that answered on this network, and what PixtureFrame can do with it.
struct FoundDevice: Identifiable, Hashable, Sendable {
    enum Kind: String, Sendable, CaseIterable {
        case samsungFrame
        case fraimic
        case meural
        case googleCast
        case appleTV
        case amazon

        /// Lower is more specific: when one address answers as two kinds, the lower one is kept
        /// (a Samsung Frame also advertises AirPlay; a Google TV is also a Cast device).
        var rank: Int { Self.allCases.firstIndex(of: self) ?? 99 }

        var systemImage: String {
            switch self {
            case .samsungFrame: return "tv"
            case .fraimic: return "photo.artframe"
            case .meural: return "rectangle.inset.filled"
            case .googleCast: return "tv.and.mediabox"
            case .appleTV: return "appletv"
            case .amazon: return "play.tv"
            }
        }
    }

    var kind: Kind
    var host: String
    var name: String
    /// Model, firmware or battery, when the device says.
    var detail: String?

    var id: String { "\(kind.rawValue)-\(host)" }
}

/// Searches the local network for every kind of frame PixtureFrame knows, all at once:
///
/// - **Samsung Frame TVs**, with the TV search the app already uses (SSDP, Bonjour, subnet sweep).
/// - **Fraimic** canvases, with their own search (Bonjour `fraimic*`, fraimic.local, `/api/info` sweep).
/// - **Meural** canvases, by asking every local address for `/remote/identify/`, the same local
///   web server that takes postcards.
/// - **Google Cast** devices (Nest Hub, Google TV, Chromecast), **Apple TV** and **Amazon** Fire TV and
///   Echo Show, from their Bonjour adverts. These have no way to take a picture straight from a Mac,
///   so the wizard points each one at the route that reaches it: a Google Photos album, an iCloud
///   Shared Album or a web feed link.
enum FrameScanner {
    private static let log = Logger(subsystem: "com.kay2ventures.FrameUploader", category: "frame-scanner")

    struct Result: Sendable {
        var devices: [FoundDevice] = []
        /// macOS blocked the search; finding nothing says nothing about what's there.
        var localNetworkDenied = false
    }

    static func scan() async -> Result {
        async let tvs = TVDiscovery.findFrameTVs()
        async let fraimics = FraimicDiscovery.find()
        async let meurals = findMeurals()
        async let adverts = bonjourDevices(timeout: 4)

        var found: [FoundDevice] = []
        let tvResult = await tvs
        found += tvResult.tvs.map { FoundDevice(kind: .samsungFrame, host: $0.host, name: $0.name, detail: $0.model) }
        let fraimicResult = await fraimics
        found += fraimicResult.frames.map {
            FoundDevice(kind: .fraimic, host: $0.host, name: $0.serviceName ?? "Fraimic Canvas", detail: $0.summary)
        }
        let meuralResult = await meurals
        found += meuralResult.devices
        found += await adverts

        // One entry per address, the most specific kind wins.
        var byHost: [String: FoundDevice] = [:]
        for device in found {
            if let existing = byHost[device.host], existing.kind.rank <= device.kind.rank { continue }
            byHost[device.host] = device
        }
        var result = Result()
        result.devices = byHost.values.sorted {
            $0.kind.rank != $1.kind.rank ? $0.kind.rank < $1.kind.rank
                : $0.host.localizedStandardCompare($1.host) == .orderedAscending
        }
        result.localNetworkDenied = tvResult.localNetworkDenied || fraimicResult.localNetworkDenied || meuralResult.localNetworkDenied
        log.info("Found \(result.devices.count) device(s): \(result.devices.map { "\($0.kind.rawValue)@\($0.host)" }.joined(separator: ", "), privacy: .public)")
        return result
    }

    // MARK: - Meural

    private enum Probe: Sendable {
        case found(FoundDevice)
        case denied
        case nothing
    }

    private static func findMeurals() async -> Result {
        let hosts = TVDiscovery.localSubnetHosts()
        return await withTaskGroup(of: Probe.self) { group in
            var pending = hosts.makeIterator()
            for _ in 0..<48 {
                guard let host = pending.next() else { break }
                group.addTask { await probeMeural(host: host) }
            }
            var result = Result()
            for await probe in group {
                switch probe {
                case .found(let device): result.devices.append(device)
                case .denied: result.localNetworkDenied = true
                case .nothing: break
                }
                if let host = pending.next() {
                    group.addTask { await probeMeural(host: host) }
                }
            }
            return result
        }
    }

    /// A Meural answers `GET /remote/identify/` with `{"status": "pass", "response": {"alias": …}}`.
    private static func probeMeural(host: String) async -> Probe {
        guard let url = URL(string: "http://\(host)/remote/identify/") else { return .nothing }
        var request = URLRequest(url: url)
        request.timeoutInterval = 1.5
        request.setValue("close", forHTTPHeaderField: "Connection")
        let data: Data
        let response: URLResponse
        do {
            (data, response) = try await URLSession.shared.data(for: request)
        } catch {
            return LocalNetworkAccess.isDenied(error) ? .denied : .nothing
        }
        guard (response as? HTTPURLResponse)?.statusCode == 200,
              let json = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
              json["status"] as? String == "pass",
              let details = json["response"] as? [String: Any]
        else {
            return .nothing
        }
        let alias = (details["alias"] as? String).flatMap { $0.isEmpty ? nil : $0 } ?? "Meural Canvas"
        let detail = ["model", "version"].compactMap { key in details[key].map { "\($0)" } }.joined(separator: ", ")
        return .found(FoundDevice(kind: .meural, host: host, name: alias, detail: detail.isEmpty ? nil : detail))
    }

    // MARK: - Bonjour

    private struct Advert: Sendable {
        var type: String
        var name: String
        var txt: [String: String]
        var endpoint: NWEndpoint
    }

    private static func bonjourDevices(timeout: TimeInterval) async -> [FoundDevice] {
        let adverts = await withTaskGroup(of: [Advert].self) { group in
            for type in ["_googlecast._tcp", "_airplay._tcp", "_amzn-wplay._tcp"] {
                group.addTask { await browse(type: type, timeout: timeout) }
            }
            var all: [Advert] = []
            for await found in group { all += found }
            return all
        }
        return await withTaskGroup(of: FoundDevice?.self) { group in
            for advert in adverts {
                guard let kind = classify(advert) else { continue }
                group.addTask {
                    guard let host = await LANScan.resolve(advert.endpoint, timeout: 2.5) else { return nil }
                    return device(kind, advert: advert, host: host)
                }
            }
            var devices: [FoundDevice] = []
            for await device in group {
                if let device { devices.append(device) }
            }
            return devices
        }
    }

    private static func classify(_ advert: Advert) -> FoundDevice.Kind? {
        switch advert.type {
        case "_googlecast._tcp":
            return .googleCast
        case "_airplay._tcp":
            // Many TVs and speakers speak AirPlay; only an Apple TV can show a Shared Album screen saver.
            return (advert.txt["model"] ?? "").hasPrefix("AppleTV") ? .appleTV : nil
        case "_amzn-wplay._tcp":
            return .amazon
        default:
            return nil
        }
    }

    private static func device(_ kind: FoundDevice.Kind, advert: Advert, host: String) -> FoundDevice {
        switch kind {
        case .googleCast:
            // Cast adverts carry the friendly name in "fn" and the model in "md".
            let model = advert.txt["md"]
            return FoundDevice(kind: kind, host: host, name: advert.txt["fn"] ?? advert.name, detail: model)
        case .appleTV:
            return FoundDevice(kind: kind, host: host, name: advert.name, detail: advert.txt["model"])
        default:
            return FoundDevice(kind: kind, host: host, name: advert.name, detail: nil)
        }
    }

    private static func browse(type: String, timeout: TimeInterval) async -> [Advert] {
        await withCheckedContinuation { (continuation: CheckedContinuation<[Advert], Never>) in
            let browser = NWBrowser(for: .bonjourWithTXTRecord(type: type, domain: "local."), using: .tcp)
            let queue = DispatchQueue(label: "frame-scanner-\(type)")
            let box = ScanOnce<[Advert]>(initial: [])
            let finish: @Sendable () -> Void = {
                if let found = box.finish() {
                    browser.cancel()
                    continuation.resume(returning: found)
                }
            }
            browser.browseResultsChangedHandler = { results, _ in
                box.set(results.compactMap { result in
                    guard case .service(let name, _, _, _) = result.endpoint else { return nil }
                    var txt: [String: String] = [:]
                    if case .bonjour(let record) = result.metadata {
                        txt = record.dictionary
                    }
                    return Advert(type: type, name: name, txt: txt, endpoint: result.endpoint)
                })
            }
            browser.stateUpdateHandler = { state in
                if case .failed = state { finish() }
            }
            browser.start(queue: queue)
            queue.asyncAfter(deadline: .now() + timeout) { finish() }
        }
    }
}

/// A value set from callbacks on any queue, handed out once by `finish()`.
private final class ScanOnce<Value>: @unchecked Sendable {
    private let lock = NSLock()
    private var value: Value
    private var finished = false

    init(initial: Value) { value = initial }

    func set(_ new: Value) {
        lock.lock(); defer { lock.unlock() }
        value = new
    }

    func finish() -> Value? {
        lock.lock(); defer { lock.unlock() }
        guard !finished else { return nil }
        finished = true
        return value
    }
}
