import Darwin
import Foundation
import os

struct DiscoveredTV: Identifiable, Hashable, Sendable {
    let host: String
    let name: String
    let model: String?
    var identity = TVIdentity(deviceID: nil, mac: nil)

    var id: String { host }
}

/// Finds Frame TVs on the local network without the user typing an IP address.
///
/// Four searches run side by side, because each one misses TVs the others catch:
///
/// 1. **SSDP (UPnP)**, sent out of every Wi-Fi and Ethernet interface the Mac has (not only the
///    default one), so a Mac on both Wi-Fi and Ethernet hears TVs on either.
/// 2. **Bonjour** for AirPlay and Google Cast, which Frame TVs from 2019 on advertise. Some mesh
///    routers forward Bonjour more reliably than SSDP.
/// 3. **A sweep of the whole subnet**, sized from the interface's real netmask (up to a /22, which
///    covers eero's 192.168.4.0–7.255 default), after a "nudge" packet to every address that wakes
///    Wi-Fi TVs from power-save. This always runs: an earlier version skipped it as soon as SSDP found
///    any TV, which hid a second TV on Wi-Fi whenever the first one was on Ethernet.
/// 4. **A slower second pass** over addresses that timed out, only when nothing (or not the wanted
///    TV) has turned up, for TVs that wake up slowly.
///
/// iOS and iPadOS only let an app send SSDP's multicast with an entitlement Apple hands out on request, so the
/// iPhone and iPad app goes without the first search.
///
/// Every candidate is confirmed by asking it for `http://<ip>:8001/api/v2/` and checking that it
/// reports Frame (Art Mode) support.
enum TVDiscovery {
    private static let log = Logger(subsystem: "com.kay2ventures.FrameUploader", category: "discovery")

    struct Result {
        var tvs: [DiscoveredTV] = []
        /// macOS blocked the search; finding nothing says nothing about whether a TV is there.
        var localNetworkDenied = false
    }

    /// When looking for one particular TV (`wanted`), the search stops as soon as that TV answers, and
    /// also covers the /24 of `lastHost`, in case the Mac and TV sit on different subnets.
    static func findFrameTVs(wanted: TVIdentity? = nil, lastHost: String? = nil) async -> Result {
        let interfaces = LANScan.interfaces()
        var addresses = LANScan.sweepAddresses(on: interfaces)
        if let lastHost, let last = LANScan.parseIPv4(lastHost), LANScan.isPrivate(last) {
            let known = Set(addresses)
            // The last known address first, then the rest of its block.
            let extra = ([last] + LANScan.block(around: last)).filter { !known.contains($0) }
            addresses.removeAll { $0 == last }
            addresses = [last] + extra.filter { $0 != last } + addresses
        }
        let names = interfaces.map { "\($0.name) \(LANScan.dotted($0.address))/\($0.netmask.nonzeroBitCount)" }
        log.info("Searching on \(names.joined(separator: ", "), privacy: .public); \(addresses.count) addresses to sweep")

        LANScan.raiseOpenFileLimit()

        // Listen for announcements while the sweep runs.
        async let announced = Task.detached(priority: .userInitiated) { () -> Set<String> in
            #if os(iOS)
            return Set<String>()
            #else
            return ssdpSearch(on: interfaces, timeout: 3)
            #endif
        }.value
        async let advertised = LANScan.bonjourHosts(types: ["_airplay._tcp", "_googlecast._tcp"], timeout: 3)

        let sweepAddresses = addresses
        let sweepHosts = sweepAddresses.map(LANScan.dotted)
        await Task.detached(priority: .userInitiated) { LANScan.nudge(sweepAddresses) }.value
        try? await Task.sleep(nanoseconds: 400_000_000)
        async let swept = probe(sweepHosts, timeout: 2.5, concurrency: 192, stopAt: wanted)

        // Devices that announced themselves are up, so they get a longer timeout.
        let heard = (await announced).union(await advertised)
        log.info("SSDP and Bonjour heard \(heard.count) device(s)")
        var found = await probe(Array(heard), timeout: 4, concurrency: 16, stopAt: wanted)
        let sweep = await swept
        found.merge(sweep)

        if found.tvs.isEmpty || (wanted?.isKnown == true && !found.contains(wanted)) {
            let slow = sweep.timedOut.subtracting(found.tvs.map(\.host))
            if !slow.isEmpty {
                log.info("Second pass over \(slow.count) address(es) that didn't answer in time")
                await Task.detached(priority: .userInitiated) {
                    LANScan.nudge(slow.compactMap(LANScan.parseIPv4))
                }.value
                try? await Task.sleep(nanoseconds: 600_000_000)
                found.merge(await probe(Array(slow), timeout: 6, concurrency: 256, stopAt: wanted))
            }
        }

        if found.localNetworkDenied && found.tvs.isEmpty {
            log.error("Local network access is denied")
        }
        log.info("Found \(found.tvs.count) Frame TV(s): \(found.tvs.map(\.host).joined(separator: ", "), privacy: .public)")
        var result = Result(tvs: found.tvs, localNetworkDenied: found.localNetworkDenied)
        result.tvs.sort { $0.host.localizedStandardCompare($1.host) == .orderedAscending }
        return result
    }

    // MARK: - Probing

    private struct ProbeResults {
        var tvs: [DiscoveredTV] = []
        var localNetworkDenied = false
        /// Addresses that neither answered nor refused before the timeout: worth asking again.
        var timedOut = Set<String>()

        func contains(_ wanted: TVIdentity?) -> Bool {
            guard let wanted else { return false }
            return tvs.contains { wanted.matches($0.identity) }
        }

        /// Adds TVs from `other`, skipping any already found at the same address or with the same identity.
        mutating func merge(_ other: ProbeResults) {
            for tv in other.tvs where !tvs.contains(where: { $0.host == tv.host || $0.identity.matches(tv.identity) }) {
                tvs.append(tv)
            }
            localNetworkDenied = localNetworkDenied || other.localNetworkDenied
            timedOut.formUnion(other.timedOut)
        }
    }

    private enum Probe: Sendable {
        case frameTV(DiscoveredTV)
        case denied
        case timedOut(String)
        case nothing
    }

    /// A session just for probing, so a sweep's hundreds of requests don't share limits with the
    /// app's real traffic, and nothing is cached.
    private static let session: URLSession = {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.waitsForConnectivity = false
        configuration.httpMaximumConnectionsPerHost = 1
        configuration.requestCachePolicy = .reloadIgnoringLocalCacheData
        return URLSession(configuration: configuration)
    }()

    /// Asks each host for TV info, at most `concurrency` at a time, keeping the ones that are Frame TVs.
    /// Stops early once `stopAt` answers.
    private static func probe(_ hosts: [String], timeout: TimeInterval, concurrency: Int, stopAt wanted: TVIdentity?) async -> ProbeResults {
        await withTaskGroup(of: Probe.self) { group in
            var pending = hosts.makeIterator()
            for _ in 0..<concurrency {
                guard let host = pending.next() else { break }
                group.addTask { await probe(host: host, timeout: timeout) }
            }
            var results = ProbeResults()
            for await probe in group {
                switch probe {
                case .frameTV(let tv):
                    results.merge(ProbeResults(tvs: [tv]))
                    if let wanted, wanted.isKnown, wanted.matches(tv.identity) {
                        group.cancelAll()
                        return results
                    }
                case .denied: results.localNetworkDenied = true
                case .timedOut(let host): results.timedOut.insert(host)
                case .nothing: break
                }
                if let host = pending.next() {
                    group.addTask { await Self.probe(host: host, timeout: timeout) }
                }
            }
            return results
        }
    }

    private static func probe(host: String, timeout: TimeInterval) async -> Probe {
        guard let url = URL(string: "http://\(host):8001/api/v2/") else { return .nothing }
        var request = URLRequest(url: url)
        request.timeoutInterval = timeout
        let data: Data
        do {
            (data, _) = try await session.data(for: request)
        } catch {
            if LocalNetworkAccess.isDenied(error) { return .denied }
            if (error as? URLError)?.code == .timedOut { return .timedOut(host) }
            return .nothing
        }
        guard let info = try? JSONDecoder().decode(TVDeviceInfo.self, from: data), info.isFrameTV else {
            return .nothing
        }
        return .frameTV(DiscoveredTV(
            host: host,
            name: info.displayName,
            model: info.device?.modelName,
            identity: info.identity
        ))
    }

    // MARK: - SSDP

    /// Sends M-SEARCH out of every interface (by setting the multicast interface before each round),
    /// then collects the addresses of Samsung devices that reply.
    private static func ssdpSearch(on interfaces: [LocalInterface], timeout: TimeInterval) -> Set<String> {
        let fd = socket(AF_INET, SOCK_DGRAM, IPPROTO_UDP)
        guard fd >= 0 else { return [] }
        defer { close(fd) }

        var receiveTimeout = timeval(tv_sec: 0, tv_usec: 250_000)
        setsockopt(fd, SOL_SOCKET, SO_RCVTIMEO, &receiveTimeout, socklen_t(MemoryLayout<timeval>.size))
        var ttl: UInt8 = 4
        setsockopt(fd, IPPROTO_IP, IP_MULTICAST_TTL, &ttl, socklen_t(MemoryLayout<UInt8>.size))

        var destination = sockaddr_in()
        destination.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        destination.sin_family = sa_family_t(AF_INET)
        destination.sin_port = in_port_t(1900).bigEndian
        destination.sin_addr.s_addr = inet_addr("239.255.255.250")

        let searchTargets = [
            "urn:samsung.com:device:RemoteControlReceiver:1",
            "urn:samsung.com:service:MainTVAgent2:1",
            "urn:dial-multiscreen-org:service:dial:1",
            "urn:schemas-upnp-org:device:MediaRenderer:1",
        ]
        func sendSearches() {
            // UDP can drop packets, so each search goes out twice.
            for target in searchTargets + searchTargets {
                let message = "M-SEARCH * HTTP/1.1\r\nHOST: 239.255.255.250:1900\r\nMAN: \"ssdp:discover\"\r\nMX: 2\r\nST: \(target)\r\n\r\n"
                let bytes = Array(message.utf8)
                _ = withUnsafePointer(to: &destination) { pointer in
                    pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) { address in
                        sendto(fd, bytes, bytes.count, 0, address, socklen_t(MemoryLayout<sockaddr_in>.size))
                    }
                }
            }
        }
        if interfaces.isEmpty {
            sendSearches()
        } else {
            for interface in interfaces {
                var address = in_addr(s_addr: interface.address.bigEndian)
                setsockopt(fd, IPPROTO_IP, IP_MULTICAST_IF, &address, socklen_t(MemoryLayout<in_addr>.size))
                sendSearches()
            }
        }

        var hosts = Set<String>()
        let bufferSize = 4096
        var buffer = [UInt8](repeating: 0, count: bufferSize)
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            var sender = sockaddr_in()
            var senderLength = socklen_t(MemoryLayout<sockaddr_in>.size)
            let count = withUnsafeMutablePointer(to: &sender) { pointer in
                pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) { address in
                    recvfrom(fd, &buffer, bufferSize, 0, address, &senderLength)
                }
            }
            guard count > 0 else { continue }
            let reply = String(decoding: buffer[0..<count], as: UTF8.self).lowercased()
            if reply.contains("samsung") || reply.contains("tizen") {
                hosts.insert(String(cString: inet_ntoa(sender.sin_addr)))
            }
        }
        return hosts
    }

    // MARK: - Subnet

    /// Every other address on the subnet of each Wi-Fi or Ethernet interface (up to a /22). Also used
    /// by the Fraimic search.
    static func localSubnetHosts() -> Set<String> {
        Set(LANScan.sweepAddresses(on: LANScan.interfaces()).map(LANScan.dotted))
    }
}
