import Darwin
import Foundation
import Network
import os

/// A Wi-Fi or Ethernet interface on this Mac with a private IPv4 address.
struct LocalInterface: Hashable, Sendable {
    let name: String
    let address: UInt32
    let netmask: UInt32

    var broadcast: UInt32 { address | ~netmask }
}

/// Low-level helpers for finding devices on the Mac's local network: which subnets the Mac is on,
/// waking sleepy Wi-Fi devices before a sweep, Wake-on-LAN, and Bonjour lookups.
enum LANScan {
    private static let log = Logger(subsystem: "com.kay2ventures.FrameUploader", category: "lan-scan")

    /// The widest block swept around the Mac's own address: a /22 (1,022 addresses). That covers mesh
    /// systems such as eero, whose default network is 192.168.4.0–192.168.7.255, where the Mac and a TV
    /// can easily end up in different "192.168.x" blocks. Wider networks (a /16) are cut to this.
    static let widestSweepMask: UInt32 = 0xFFFF_FC00

    // MARK: - Interfaces

    /// Every up, non-loopback `en*` interface (Wi-Fi, built-in or USB/Thunderbolt Ethernet) that has a
    /// private IPv4 address, with its real netmask.
    static func interfaces() -> [LocalInterface] {
        var list: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&list) == 0, let first = list else { return [] }
        defer { freeifaddrs(list) }

        var found: [LocalInterface] = []
        for interface in sequence(first: first, next: { $0.pointee.ifa_next }) {
            let flags = Int32(interface.pointee.ifa_flags)
            let name = String(cString: interface.pointee.ifa_name)
            guard flags & IFF_UP != 0, flags & IFF_LOOPBACK == 0, name.hasPrefix("en"),
                  let address = interface.pointee.ifa_addr,
                  address.pointee.sa_family == sa_family_t(AF_INET)
            else {
                continue
            }
            let own = address.withMemoryRebound(to: sockaddr_in.self, capacity: 1) {
                UInt32(bigEndian: $0.pointee.sin_addr.s_addr)
            }
            guard isPrivate(own) else { continue }
            var mask: UInt32 = 0xFFFF_FF00
            if let netmask = interface.pointee.ifa_netmask {
                let raw = netmask.withMemoryRebound(to: sockaddr_in.self, capacity: 1) {
                    UInt32(bigEndian: $0.pointee.sin_addr.s_addr)
                }
                // Ignore odd or point-to-point masks; fall back to a /24.
                if raw != 0, raw <= 0xFFFF_FFFC { mask = raw }
            }
            let entry = LocalInterface(name: name, address: own, netmask: mask)
            if !found.contains(entry) { found.append(entry) }
        }
        return found
    }

    /// The addresses worth sweeping on these interfaces, in the order they should be asked: each
    /// interface's own /24 first (where TVs usually are), then the rest of its subnet up to a /22.
    /// The Mac's own addresses are left out.
    static func sweepAddresses(on interfaces: [LocalInterface]) -> [UInt32] {
        let own = Set(interfaces.map(\.address))
        var seen = Set<UInt32>()
        var near: [UInt32] = []
        var far: [UInt32] = []
        for interface in interfaces {
            // OR-ing two contiguous masks gives the narrower one, so a /16 becomes a /22 but a /24 stays a /24.
            let mask = interface.netmask | widestSweepMask
            let base = interface.address & mask
            let count = ~mask
            guard count >= 2 else { continue }
            let ownBlock = interface.address & 0xFFFF_FF00
            for offset in UInt32(1)..<count {
                let host = base | offset
                guard !own.contains(host), seen.insert(host).inserted else { continue }
                if host & 0xFFFF_FF00 == ownBlock { near.append(host) } else { far.append(host) }
            }
        }
        return near + far
    }

    /// The 254 usable addresses of the /24 that `address` is on.
    static func block(around address: UInt32) -> [UInt32] {
        let base = address & 0xFFFF_FF00
        return (UInt32(1)...254).map { base | $0 }
    }

    // MARK: - Waking devices

    /// Sends one tiny UDP packet to every address. Nothing needs to answer: the point is to make the Mac
    /// ARP for each address, which wakes Wi-Fi devices from power-save and fills the Mac's address cache,
    /// so the HTTP probes that follow get through on the first try instead of timing out.
    static func nudge(_ hosts: [UInt32]) {
        let fd = socket(AF_INET, SOCK_DGRAM, IPPROTO_UDP)
        guard fd >= 0 else { return }
        defer { close(fd) }
        let flags = fcntl(fd, F_GETFL)
        _ = fcntl(fd, F_SETFL, flags | O_NONBLOCK)

        let payload: [UInt8] = [0]
        for (index, host) in hosts.enumerated() {
            sendDatagram(payload, to: host, port: 9, on: fd)
            // A short pause every 64 packets so the Wi-Fi radio isn't flooded.
            if index % 64 == 63 { usleep(2_000) }
        }
    }

    /// Sends a Wake-on-LAN magic packet for `mac` to the broadcast address of every interface (and to
    /// `lastHost` directly, if given). A Samsung TV only wakes from this if "Power On with Mobile"
    /// (Settings › All Settings › Connection › Network › Expert Settings; General › Network on 2021 and older) is turned on.
    static func wake(mac: String, lastHost: String? = nil, on interfaces: [LocalInterface]) {
        let hex = mac.lowercased().filter(\.isHexDigit)
        guard hex.count == 12, hex != "000000000000" else { return }
        var macBytes: [UInt8] = []
        var index = hex.startIndex
        while index < hex.endIndex {
            let next = hex.index(index, offsetBy: 2)
            guard let byte = UInt8(hex[index..<next], radix: 16) else { return }
            macBytes.append(byte)
            index = next
        }
        let packet = [UInt8](repeating: 0xFF, count: 6) + Array((0..<16).map { _ in macBytes }.joined())

        let fd = socket(AF_INET, SOCK_DGRAM, IPPROTO_UDP)
        guard fd >= 0 else { return }
        defer { close(fd) }
        var on: Int32 = 1
        setsockopt(fd, SOL_SOCKET, SO_BROADCAST, &on, socklen_t(MemoryLayout<Int32>.size))

        #if os(iOS)
        // Broadcast needs the same Apple entitlement as multicast, so only the TV's last address is asked.
        var targets: [UInt32] = []
        #else
        var targets = interfaces.map(\.broadcast) + [0xFFFF_FFFF]
        #endif
        if let lastHost, let last = parseIPv4(lastHost) { targets.append(last) }
        // Sent a few times on both common ports, since UDP can drop packets.
        for _ in 0..<3 {
            for target in targets {
                sendDatagram(packet, to: target, port: 9, on: fd)
                sendDatagram(packet, to: target, port: 7, on: fd)
            }
        }
        log.info("Sent Wake-on-LAN to \(targets.count) address(es)")
    }

    private static func sendDatagram(_ bytes: [UInt8], to host: UInt32, port: UInt16, on fd: Int32) {
        var destination = sockaddr_in()
        destination.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        destination.sin_family = sa_family_t(AF_INET)
        destination.sin_port = port.bigEndian
        destination.sin_addr.s_addr = host.bigEndian
        _ = withUnsafePointer(to: &destination) { pointer in
            pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) { address in
                sendto(fd, bytes, bytes.count, 0, address, socklen_t(MemoryLayout<sockaddr_in>.size))
            }
        }
    }

    /// Lets this process have more sockets open at once than the default 256 a Mac app starts with,
    /// so a wide sweep doesn't run out.
    static func raiseOpenFileLimit(to wanted: rlim_t = 2048) {
        var limit = rlimit()
        guard getrlimit(RLIMIT_NOFILE, &limit) == 0, limit.rlim_cur < wanted else { return }
        limit.rlim_cur = min(wanted, limit.rlim_max)
        setrlimit(RLIMIT_NOFILE, &limit)
    }

    // MARK: - Bonjour

    /// IPv4 addresses of every device advertising any of these Bonjour service types.
    static func bonjourHosts(types: [String], timeout: TimeInterval) async -> Set<String> {
        await withTaskGroup(of: [String].self) { group in
            for type in types {
                group.addTask { await browse(type: type, timeout: timeout) }
            }
            var hosts = Set<String>()
            for await found in group { hosts.formUnion(found) }
            return hosts
        }
    }

    private static func browse(type: String, timeout: TimeInterval) async -> [String] {
        let endpoints = await withCheckedContinuation { (continuation: CheckedContinuation<[NWEndpoint], Never>) in
            let browser = NWBrowser(for: .bonjour(type: type, domain: "local."), using: .tcp)
            let queue = DispatchQueue(label: "lan-bonjour-\(type)")
            let box = ResumeOnce<[NWEndpoint]>(initial: [])
            let finish: @Sendable () -> Void = {
                if let found = box.finish() {
                    browser.cancel()
                    continuation.resume(returning: found)
                }
            }
            browser.browseResultsChangedHandler = { results, _ in
                box.set(results.map(\.endpoint))
            }
            browser.stateUpdateHandler = { state in
                if case .failed = state { finish() }
            }
            browser.start(queue: queue)
            queue.asyncAfter(deadline: .now() + timeout) { finish() }
        }
        log.info("Bonjour \(type, privacy: .public): \(endpoints.count) service(s)")

        return await withTaskGroup(of: String?.self) { group in
            for endpoint in endpoints {
                group.addTask { await resolve(endpoint, timeout: 2.5) }
            }
            var hosts: [String] = []
            for await host in group {
                if let host { hosts.append(host) }
            }
            return hosts
        }
    }

    /// Connects to a Bonjour service just long enough to learn its IPv4 address.
    static func resolve(_ endpoint: NWEndpoint, timeout: TimeInterval) async -> String? {
        await withCheckedContinuation { (continuation: CheckedContinuation<String?, Never>) in
            let parameters = NWParameters.tcp
            if let ip = parameters.defaultProtocolStack.internetProtocol as? NWProtocolIP.Options {
                ip.version = .v4
            }
            let connection = NWConnection(to: endpoint, using: parameters)
            let queue = DispatchQueue(label: "lan-resolve")
            let box = ResumeOnce<Void>(initial: ())
            let finish: @Sendable (String?) -> Void = { host in
                if box.finish() != nil {
                    connection.cancel()
                    continuation.resume(returning: host)
                }
            }
            connection.stateUpdateHandler = { state in
                switch state {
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

    // MARK: - IPv4 text

    static func parseIPv4(_ text: String) -> UInt32? {
        let parts = text.split(separator: ".", omittingEmptySubsequences: false).compactMap { UInt32($0) }
        guard parts.count == 4, parts.allSatisfy({ $0 <= 255 }) else { return nil }
        return parts.reduce(0) { $0 << 8 | $1 }
    }

    static func isPrivate(_ address: UInt32) -> Bool {
        address >> 24 == 10
            || address >> 20 == (172 << 4 | 1)
            || address >> 16 == (192 << 8 | 168)
    }

    static func dotted(_ address: UInt32) -> String {
        "\(address >> 24).\(address >> 16 & 0xFF).\(address >> 8 & 0xFF).\(address & 0xFF)"
    }
}

/// A value set from callbacks on any queue, handed out once by `finish()`.
private final class ResumeOnce<Value>: @unchecked Sendable {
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
