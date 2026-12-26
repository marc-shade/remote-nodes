import Darwin
import Foundation
import Network
import SystemConfiguration

/// A decision belongs to a new connection. Existing streams, DNS, VPNs and
/// Finder-owned file mounts never move when measurements change.
struct DesktopRoute: Sendable {
    enum Traffic: Sendable { case interactive, bulk }
    enum Kind: Int, Sendable { case thunderbolt, ethernet, wifi, tailnet }
    struct Link: Sendable, Equatable, Hashable {
        let device: String
        let source: String
        let name: String
        let kind: Kind
        var wired: Bool { kind == .ethernet || kind == .thunderbolt }
    }

    struct Sample: Sendable {
        let link: Link
        let milliseconds: Double
        var replies = 3
        var jitter = 0.0
        var complete: Bool { replies == 3 }
    }

    struct Survey: Sendable {
        let address: String
        let current: Link
        let links: [Link]
        var samples: [Sample]
        var measured: Bool

        func ordered(traffic: Traffic, avoiding: Set<String>) -> [Link] {
            let valid = samples.filter {
                $0.milliseconds.isFinite && $0.milliseconds >= 0 && $0.jitter.isFinite && $0.jitter >= 0
                    && (1...3).contains($0.replies) && links.contains($0.link)
            }
            let responsive = Set(valid.map(\.link))
            // An ICMP-filtering host is valid. If every probe is silent keep
            // the kernel's route first unless its actual TCP dial just failed.
            var ranked: [Link] = []
            let healthy = valid.filter { !avoiding.contains($0.link.source) }
            var left = healthy
            while let next = DesktopRoute.best(left, systemDevice: current.device, traffic: traffic) {
                ranked.append(next.link)
                left.removeAll { $0.link == next.link }
            }
            let other = links.filter { !avoiding.contains($0.source) && !responsive.contains($0) }
                .sorted { a, b in
                    if measured && valid.isEmpty && (a == current || b == current) { return a == current && b != current }
                    if a.kind != b.kind { return a.kind.rawValue < b.kind.rawValue }
                    if (a == current) != (b == current) { return a == current }
                    return a.device < b.device
                }
            ranked.append(contentsOf: other)
            ranked.append(contentsOf: links.filter { avoiding.contains($0.source) })
            return ranked.isEmpty ? [current] : ranked
        }
    }

    let address: String
    let preferred: Link
    let systemDevice: String
    let alternatives: [Link]
    let samples: [Sample]
    var required = false
    var redirect: [String] = []
    var binding: String? { required || preferred.device != systemDevice ? preferred.source : nil }
    var secondBinding: String? {
        guard !required, let fallback = alternatives.first, fallback.device != systemDevice else { return nil }
        return fallback.source
    }
    // -b is a batch filename for sftp. The common OpenSSH option works for both clients.
    var sshArguments: [String] {
        redirect + (binding.map { ["-o", "BindAddress=" + $0] } ?? [])
    }

    static var enabled: Bool {
        get { !UserDefaults.standard.bool(forKey: "UseSystemRoutes") }
        set {
            UserDefaults.standard.set(!newValue, forKey: "UseSystemRoutes")
            cache.invalidate()
        }
    }

    static func best(_ samples: [Sample], systemDevice: String,
                     traffic: Traffic = .interactive) -> Sample? {
        let valid = samples.filter { $0.milliseconds.isFinite && $0.milliseconds >= 0 &&
            $0.jitter.isFinite && $0.jitter >= 0 && (1...3).contains($0.replies) }
        guard let count = valid.map(\.replies).max() else { return nil }
        let reliable = valid.filter { $0.replies == count }
        func cost(_ sample: Sample) -> Double {
            sample.milliseconds + (traffic == .interactive ? 1 : 0.5) * sample.jitter
        }
        guard let quickest = reliable.map(cost).min() else { return nil }
        // Prefer a stable cable within a narrow delay band. A bulk send
        // tolerates more jitter than keystrokes or display updates.
        let close = reliable.filter { cost($0) <= quickest + (traffic == .interactive ? 2 : 6) }
        return close.min { a, b in
            if a.link.kind != b.link.kind { return a.link.kind.rawValue < b.link.kind.rawValue }
            if cost(a) != cost(b) { return cost(a) < cost(b) }
            if (a.link.device == systemDevice) != (b.link.device == systemDevice) { return a.link.device == systemDevice }
            return a.link.device < b.link.device
        }
    }

    static func isPrivateIPv4(_ ip: String) -> Bool {
        guard let parsed = IPv4Address(ip), parsed.debugDescription == ip else { return false }
        let bytes = parsed.rawValue
        return bytes[0] == 10 || (bytes[0] == 192 && bytes[1] == 168)
            || (bytes[0] == 172 && (16...31).contains(bytes[1]))
    }

    static func serviceNames() -> [String: String] {
        guard let prefs = SCPreferencesCreate(nil, "Remote Nodes" as CFString, nil),
              let services = SCNetworkServiceCopyAll(prefs) as? [SCNetworkService] else { return [:] }
        var names: [String: String] = [:]
        for service in services where SCNetworkServiceGetEnabled(service) {
            guard let net = SCNetworkServiceGetInterface(service),
                  let device = SCNetworkInterfaceGetBSDName(net) as String?,
                  let name = SCNetworkServiceGetName(service) as String? else { continue }
            names[device] = name
        }
        return names
    }

    /// Use only on-link, unicast IPv4 peers. Never expand a DNS name
    /// into a set of interchangeable machines or turn off IPv6 for a dial.
    static func singleAddress(_ host: String, family: Int32 = AF_UNSPEC) -> String? {
        guard validHost(host), family != AF_INET6 else { return nil }
        if IPv4Address(host) != nil { return isPrivateIPv4(host) ? host : nil }
        var hints = addrinfo()
        hints.ai_family = family
        hints.ai_socktype = SOCK_STREAM
        var first: UnsafeMutablePointer<addrinfo>?
        guard getaddrinfo(host, nil, &hints, &first) == 0 else { return nil }
        defer { freeaddrinfo(first) }
        var target: String?
        var item = first
        while let info = item?.pointee {
            guard info.ai_family == AF_INET, let peer = ipv4(info.ai_addr), isPrivateIPv4(peer),
                  target == nil || peer == target else { return nil }
            target = peer
            item = info.ai_next
        }
        return target
    }

    private static func ipv4(_ raw: UnsafePointer<sockaddr>?) -> String? {
        guard let raw, raw.pointee.sa_family == AF_INET else { return nil }
        var address = raw.withMemoryRebound(to: sockaddr_in.self, capacity: 1) { $0.pointee.sin_addr }
        var text = [CChar](repeating: 0, count: Int(INET_ADDRSTRLEN))
        guard inet_ntop(AF_INET, &address, &text, socklen_t(text.count)) != nil else { return nil }
        return String(cString: text)
    }

    /// Ask the kernel for its source address without sending any datagrams.
    static func kernelSource(_ ip: String) -> String? {
        var remote = sockaddr_in()
        remote.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        remote.sin_family = sa_family_t(AF_INET)
        remote.sin_port = UInt16(9).bigEndian
        guard inet_pton(AF_INET, ip, &remote.sin_addr) == 1 else { return nil }
        let fd = socket(AF_INET, SOCK_DGRAM, IPPROTO_UDP)
        guard fd >= 0 else { return nil }
        defer { Darwin.close(fd) }
        var length = socklen_t(MemoryLayout<sockaddr_in>.size)
        guard withUnsafePointer(to: &remote, { pointer in
            pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) { Darwin.connect(fd, $0, length) }
        }) == 0 else { return nil }
        var local = sockaddr_in()
        return withUnsafeMutablePointer(to: &local) { pointer in
            pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                guard getsockname(fd, $0, &length) == 0 else { return nil }
                return ipv4($0)
            }
        }
    }

    private struct Physical {
        let link: Link
        let mask: in_addr_t

        func includes(_ ip: in_addr_t) -> Bool {
            (ip & mask) == (inet_addr(link.source) & mask)
        }

        func supports(_ ip: in_addr_t) -> Bool {
            includes(ip) && ip & ~mask != 0 && ip & ~mask != ~mask
        }
    }

    private static func physicalLinks() -> [Physical]? {
        var first: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&first) == 0 else { return nil }
        defer { freeifaddrs(first) }
        let services = serviceNames()
        let interfaces = SCNetworkInterfaceCopyAll() as? [SCNetworkInterface] ?? []
        var links: [Physical] = []
        var entry = first
        while let row = entry?.pointee {
            entry = row.ifa_next
            guard (Int32(row.ifa_flags) & (IFF_UP | IFF_RUNNING)) == (IFF_UP | IFF_RUNNING),
                  (Int32(row.ifa_flags) & (IFF_LOOPBACK | IFF_POINTOPOINT)) == 0,
                  let local = ipv4(row.ifa_addr), let netmask = row.ifa_netmask else { continue }
            let mask = netmask.withMemoryRebound(to: sockaddr_in.self, capacity: 1) { $0.pointee.sin_addr.s_addr }
            let id = String(cString: row.ifa_name)
            guard mask != 0, let name = services[id] else { continue }
            let type = interfaces.first { SCNetworkInterfaceGetBSDName($0) as String? == id }
                .flatMap { SCNetworkInterfaceGetInterfaceType($0) as String? }
            let kind: Kind
            if id.hasPrefix("bridge") && name.localizedCaseInsensitiveContains("Thunderbolt") { kind = .thunderbolt }
            else if type == kSCNetworkInterfaceTypeEthernet as String { kind = .ethernet }
            else if type == kSCNetworkInterfaceTypeIEEE80211 as String { kind = .wifi }
            else { continue }
            links.append(Physical(link: Link(device: id, source: local, name: name, kind: kind), mask: mask))
        }
        return links
    }

    static func candidates(address: String) -> [Link] {
        guard isPrivateIPv4(address), let physical = physicalLinks(),
              !physical.contains(where: { $0.link.source == address }) else { return [] }
        let target = inet_addr(address)
        var devices = Set<String>()
        return physical.filter { $0.supports(target) && devices.insert($0.link.device).inserted }
            .map(\.link).sorted { $0.device < $1.device }
    }

    enum Reachability: Equatable { case onLink, away, unmanaged }

    /// A private source on a VPN is still a VPN. Only consider a second
    /// address if the system selected a known physical interface or the
    /// original LAN really disappeared. A slow survey alone is insufficient.
    static func reachability(_ address: String) -> Reachability {
        guard isPrivateIPv4(address), let links = physicalLinks(), !links.isEmpty,
              !links.contains(where: { $0.link.source == address }) else { return .unmanaged }
        let target = inet_addr(address)
        let source = kernelSource(address)
        if let source, !links.contains(where: { $0.link.source == source }) { return .unmanaged }
        if !links.contains(where: { $0.includes(target) }) { return .away }
        return links.contains(where: { $0.link.source == source && $0.supports(target) }) ? .onLink : .unmanaged
    }

    static func needsAlternate(_ address: String, route: DesktopRoute?, reach: Reachability) -> Bool {
        guard enabled, isPrivateIPv4(address),
              route == nil || (route?.address == address && route?.required == false) else { return false }
        switch reach {
        case .unmanaged: return false
        case .away: return true
        case .onLink:
            guard let route else { return false }
            return ([route.preferred] + route.alternatives).allSatisfy { cache.failed(address, source: $0.source) }
        }
    }

    /// Only one set of probes per address and path epoch, shared by all
    /// viewers, terminals and short-lived helper operations in this process.
    final class Measurements: @unchecked Sendable {
        private final class Flight {
            let done = DispatchGroup()
            init() { done.enter() }
        }
        private let lock = NSLock()
        private var recent: [String: (Survey, Double)] = [:]
        private var active: [String: Flight] = [:]
        private var failures: [String: [String: Double]] = [:]
        private let monitor: NWPathMonitor?
        private var epoch: UInt = 0
        private var receivedInitialPath = false

        init(monitorChanges: Bool) {
            monitor = monitorChanges ? NWPathMonitor() : nil
            monitor?.pathUpdateHandler = { [weak self] _ in self?.pathUpdate() }
            monitor?.start(queue: DispatchQueue(label: "RemoteNodes.PathChanges", qos: .utility))
        }

        deinit { monitor?.cancel() }
        func pathUpdate() {
            // The first callback describes the starting network. Cancelling
            // a concurrent first survey here would discard its decision.
            let changed = lock.withLock {
                defer { receivedInitialPath = true }
                return receivedInitialPath
            }
            if changed { invalidate() }
        }
        func invalidate() {
            lock.withLock {
                epoch &+= 1
                recent.removeAll()
                active.removeAll()
                failures.removeAll()
            }
        }

        func failure(_ peer: String, source: String, now: Double = ProcessInfo.processInfo.systemUptime) {
            lock.withLock {
                if failures.count >= 128 { failures = failures.filter { $0.value.values.contains { $0 > now } } }
                if failures.count >= 128 && failures[peer] == nil { failures.removeAll() }
                failures[peer, default: [:]][source] = now + 20
                recent[peer] = nil
            }
        }

        func failed(_ peer: String, source: String) -> Bool {
            lock.withLock { (failures[peer]?[source] ?? 0) > ProcessInfo.processInfo.systemUptime }
        }

        func lastSurvey(_ peer: String) -> Survey? {
            lock.withLock { recent[peer]?.0 }
        }

        func route(for survey: Survey, traffic: Traffic,
                   now: Double = ProcessInfo.processInfo.systemUptime) -> DesktopRoute {
            let avoid = lock.withLock {
                Set((failures[survey.address] ?? [:]).filter { $0.value > now }.keys)
            }
            let choices = survey.ordered(traffic: traffic, avoiding: avoid)
            return DesktopRoute(address: survey.address, preferred: choices[0],
                                systemDevice: survey.current.device,
                                alternatives: Array(choices.dropFirst()), samples: survey.samples)
        }

        func survey(_ address: String, until deadline: DispatchTime, using read: () -> Survey?) -> Survey? {
            let now = ProcessInfo.processInfo.systemUptime
            lock.lock()
            if let (cached, expiry) = recent[address], expiry > now {
                lock.unlock()
                return cached
            }
            if let pending = active[address] {
                lock.unlock()
                guard pending.done.wait(timeout: deadline) == .success else { return nil }
                return lock.withLock { recent[address]?.0 }
            }
            guard active.count < 12 else { lock.unlock(); return nil }
            let flight = Flight()
            active[address] = flight
            let version = epoch
            lock.unlock()
            defer { flight.done.leave() }
            let measured = read()
            return lock.withLock {
                guard epoch == version, active[address] === flight else { return nil }
                active[address] = nil
                guard let measured, DispatchTime.now() < deadline else { return nil }
                recent = recent.filter { $0.value.1 > now }
                if recent.count >= 128 { recent.removeAll() }
                recent[address] = (measured, now + (measured.measured && measured.samples.isEmpty ? 2 : 12))
                return measured
            }
        }
    }

    static let cache = Measurements(monitorChanges: true)
    var failedRecently: Bool { Self.cache.failed(address, source: preferred.source) }
    func failedDial() {
        if !required { Self.cache.failure(address, source: preferred.source) }
    }

    static func inspect(_ address: String, until deadline: DispatchTime) -> Survey? {
        guard isPrivateIPv4(address), DispatchTime.now() < deadline,
              let source = kernelSource(address) else { return nil }
        let links = candidates(address: address)
        guard (1...6).contains(links.count), let current = links.first(where: { $0.source == source }) else { return nil }
        return Survey(address: address, current: current, links: links, samples: [], measured: false)
    }


    /// A single deadline covers SSH expansion, name resolution and measurement.
    /// A late answer can never replace a connection that is already starting.
    private final class Choice: @unchecked Sendable {
        private let lock = NSLock()
        private var route: DesktopRoute?
        func finish(_ choice: DesktopRoute?) { lock.withLock { route = choice } }
        func read() -> DesktopRoute? { lock.withLock { route } }
    }

    private static let workers = DispatchSemaphore(value: 12)

    static func select(host: String, overSSH: Bool, traffic: Traffic = .interactive) async -> DesktopRoute? {
        guard !Task.isCancelled, enabled else { return nil }
        return await withCheckedContinuation { reply in
            DispatchQueue.global(qos: .userInitiated).async {
                reply.resume(returning: selectBlocking(host: host, overSSH: overSSH, traffic: traffic))
            }
        }
    }

    /// Called only from a background worker. The operating system remains
    /// in charge of indirect routes, ambiguous names and unmeasurable paths.
    static func selectBlocking(host: String, overSSH: Bool,
                               traffic: Traffic = .interactive) -> DesktopRoute? {
        guard enabled, validHost(host), workers.wait(timeout: .now()) == .success else { return nil }
        let deadline = DispatchTime.now() + .milliseconds(500)
        let group = DispatchGroup()
        let slot = Choice()
        DispatchQueue.global(qos: .userInitiated).async(group: group) {
            defer { workers.signal() }
            let remote = host
            let family = AF_UNSPEC
            guard let address = singleAddress(remote, family: family), DispatchTime.now() < deadline else { return }
            let survey = cache.survey(address, until: deadline) { inspect(address, until: deadline) }
            let chosen = survey.map { cache.route(for: $0, traffic: traffic) }
            slot.finish(chosen)
        }
        guard group.wait(timeout: deadline) == .success, enabled else { return nil }
        let result = slot.read()
        if let result {
            let initial = ([result.preferred] + result.alternatives).first { $0.device == result.systemDevice }
            guard let initial, kernelSource(result.address) == initial.source else { return nil }
        }
        return result
    }
}
