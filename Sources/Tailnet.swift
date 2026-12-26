import Darwin
import Foundation
import Network
import Security
import SwiftUI
import SystemConfiguration

/// An optional, read-only client of the installed Tailscale app. No API
/// tokens, daemon sockets, connection settings or Tailscale preferences.
enum Tailnet {
    enum Failure: String, LocalizedError {
        case missing = "Install the Tailscale macOS app to choose a peer."
        case signature = "Couldn’t verify the Tailscale application signature."
        case stopped = "Connect Tailscale on this Mac before opening this computer."
        case unavailable = "Couldn’t read Tailscale status. Check the app and try again."
        case missingPeer = "The saved Tailscale peer or its address has changed. Review this computer before reconnecting."
        case offline = "The selected Tailscale peer is offline."
        case expired = "The selected device’s Tailscale key expired. Reconnect that device in Tailscale."
        case differentRoute = "The route does not match this Mac’s active Tailscale tunnel."
        case custom = "A custom SSH or proxy route conflicts with Tailscale-only mode."
        case unverified = "The Tailscale backup has no matching SSH identity. Check the saved LAN host and peer before reconnecting."
        var errorDescription: String? { rawValue }
    }

    enum Path: String, Sendable {
        case direct = "Direct"
        case peerRelay = "Peer relay"
        case relay = "DERP relay"
        case idle = "Idle"
        case unknown = "Path pending"
        case offline = "Offline"
        case expired = "Key expired"
    }

    struct Peer: Identifiable, Sendable {
        let pin: TailnetPin
        let name: String
        let path: Path
        var id: String { pin.id }
        var label: String { "\(name) · \(pin.address) · \(path.rawValue)" }
    }

    struct State: Sendable {
        let source: String
        let peers: [Peer]
        func match(_ pin: TailnetPin) throws -> Peer {
            let matches = peers.filter { $0.id == pin.id || $0.pin.address == pin.address }
            guard matches.count == 1, let peer = matches.first, peer.pin == pin else { throw Failure.missingPeer }
            guard peer.path != .offline else { throw Failure.offline }
            guard peer.path != .expired else { throw Failure.expired }
            return peer
        }
    }

    private struct Status: Decodable {
        struct Device: Decodable {
            let ID: String?
            let DNSName, HostName: String?
            let TailscaleIPs: [String]?
            let Online, Active, Expired: Bool?
            let CurAddr, PeerRelay, Relay: String?
            var path: Path {
                if Expired == true { return .expired }
                guard Online == true else { return .offline }
                guard Active == true else { return .idle }
                if CurAddr?.isEmpty == false { return .direct }
                if PeerRelay?.isEmpty == false { return .peerRelay }
                if Relay?.isEmpty == false { return .relay }
                return .unknown
            }
        }
        let BackendState: String
        let local: Device?
        let Peer: [String: Device]?
        enum CodingKeys: String, CodingKey {
            case BackendState, local = "Self", Peer
        }
    }

    static func isAddress(_ ip: String) -> Bool {
        guard let address = IPv4Address(ip), address.debugDescription == ip else { return false }
        let bytes = address.rawValue
        return bytes[0] == 100 && (64...127).contains(bytes[1]) && ip != "100.100.100.100"
    }

    static func matchingTrust(_ primary: String?, _ backup: String?, presented: String? = nil) -> Bool {
        guard let primary, !primary.isEmpty, primary == backup else { return false }
        return presented == nil || presented == primary
    }

    static func parse(_ data: Data) throws -> State {
        guard let status = try? JSONDecoder().decode(Status.self, from: data) else { throw Failure.unavailable }
        guard status.BackendState == "Running", status.local?.Expired != true,
              let source = status.local?.TailscaleIPs?.first(where: isAddress) else { throw Failure.stopped }
        let peers = (status.Peer ?? [:]).values.compactMap { device -> Peer? in
            guard let id = device.ID, validHost(id), id != status.local?.ID,
                  let ip = device.TailscaleIPs?.first(where: isAddress), ip != source else { return nil }
            let labels = [device.DNSName?.trimmingCharacters(in: CharacterSet(charactersIn: ".")),
                          device.HostName].compactMap { $0 }.filter { validHost($0) }
            return Peer(pin: TailnetPin(id: id, address: ip), name: labels.first ?? ip, path: device.path)
        }.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
        return State(source: source, peers: peers)
    }

    private static let identifiers = ["io.tailscale.ipn.macsys", "io.tailscale.ipn.macos"]
    static let appURL = URL(fileURLWithPath: "/Applications/Tailscale.app")
    static var installed: Bool { FileManager.default.fileExists(atPath: appURL.path) }

    private static func executable() throws -> URL {
        guard installed else { throw Failure.missing }
        let binary = appURL.appendingPathComponent("Contents/MacOS/Tailscale")
        let requirement = "anchor apple generic and certificate leaf[subject.OU] = \"W5364U7YZB\" and (" +
            identifiers.map { "identifier \"\($0)\"" }.joined(separator: " or ") + ")"
        var code: SecStaticCode?
        var constraint: SecRequirement?
        let flags = SecCSFlags(rawValue: 0)
        guard binary.resolvingSymlinksInPath().path == binary.path,
              SecStaticCodeCreateWithPath(binary as CFURL, flags, &code) == errSecSuccess, let code,
              SecRequirementCreateWithString(requirement as CFString, flags, &constraint) == errSecSuccess,
              let constraint, SecStaticCodeCheckValidity(code, flags, constraint) == errSecSuccess
        else { throw Failure.signature }
        return binary
    }

    /// A burst of tabs, clipboard requests and terminal discovery can share
    /// an in-flight read. A later dial always needs a new authorization check.
    private final class Reads: @unchecked Sendable {
        private final class Flight {
            let group = DispatchGroup()
            var result: Result<State, Error>?
            init() { group.enter() }
        }
        private let lock = NSLock()
        private var current: Flight?

        func read() throws -> State {
            lock.lock()
            if let flight = current {
                lock.unlock()
                guard flight.group.wait(timeout: .now() + 5) == .success,
                      let result = lock.withLock({ flight.result }) else { throw Failure.unavailable }
                return try result.get()
            }
            let flight = Flight()
            current = flight
            lock.unlock()
            let result = Result { try Tailnet.readStatus() }
            lock.withLock {
                flight.result = result
                current = nil
            }
            flight.group.leave()
            return try result.get()
        }
    }
    private static let reads = Reads()
    static func status() throws -> State { try reads.read() }

    /// Status may contain other peers' details. Parse in memory and retain
    /// only the fields required for this view. Never log the output or errors.
    private static func readStatus() throws -> State {
        let client = Process()
        let pipe = Pipe()
        client.executableURL = try executable()
        client.arguments = ["status", "--json"]
        client.standardInput = FileHandle.nullDevice
        client.standardOutput = pipe
        client.standardError = FileHandle.nullDevice
        client.environment = ["TAILSCALE_BE_CLI": "1", "PATH": "/usr/bin:/bin:/usr/sbin:/sbin", "LC_ALL": "C"]
        do {
            try client.run()
            let timer = DispatchWorkItem { if client.isRunning { client.terminate() } }
            DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + 4, execute: timer)
            defer { timer.cancel() }
            var data = Data()
            while let block = try pipe.fileHandleForReading.read(upToCount: 65536), !block.isEmpty {
                guard data.count + block.count <= 16 * 1024 * 1024 else { throw Failure.unavailable }
                data.append(block)
            }
            client.waitUntilExit()
            guard client.terminationStatus == 0 else { throw Failure.unavailable }
            return try parse(data)
        } catch {
            if client.isRunning { client.terminate() }
            throw error as? Failure ?? Failure.unavailable
        }
    }

    static func tunnel(source: String) -> String? {
        guard isAddress(source),
              let store = SCDynamicStoreCreate(nil, "Remote Nodes" as CFString, nil, nil),
              let keys = SCDynamicStoreCopyKeyList(store, "Setup:/Network/Service/[^/]+/Interface" as CFString) as? [String]
        else { return nil }
        for key in keys {
            guard let config = SCDynamicStoreCopyValue(store, key as CFString) as? [String: Any],
                  let kind = config["SubType"] as? String, identifiers.contains(kind),
                  config["Type"] as? String == "VPN" else { continue }
            let ipv4 = key.replacingOccurrences(of: "Setup:/", with: "State:/")
                .replacingOccurrences(of: "/Interface", with: "/IPv4")
            guard let state = SCDynamicStoreCopyValue(store, ipv4 as CFString) as? [String: Any],
                  let name = state["InterfaceName"] as? String, name.hasPrefix("utun"),
                  let addresses = state["Addresses"] as? [String], addresses.contains(source),
                  if_nametoindex(name) != 0 else { continue }
            return name
        }
        return nil
    }

    static func require(_ pin: TailnetPin, host: String, overSSH: Bool) throws -> DesktopRoute {
        guard isAddress(pin.address), validHost(pin.id) else { throw Failure.missingPeer }
        guard host == pin.address else { throw Failure.missingPeer }
        let state = try status()
        let peer = try state.match(pin)
        guard let device = tunnel(source: state.source),
              DesktopRoute.kernelSource(pin.address) == state.source else { throw Failure.differentRoute }
        let link = DesktopRoute.Link(device: device, source: state.source,
                                     name: "Tailscale · " + peer.path.rawValue, kind: .tailnet)
        return DesktopRoute(address: pin.address, preferred: link, systemDevice: device,
                            alternatives: [], samples: [], required: true)
    }
}

extension DesktopRoute {
    static func plan(host: String, overSSH: Bool, pin: TailnetPin?,
                     backup: TailnetPin? = nil, primaryKey: String? = nil, backupKey: String? = nil,
                     traffic: Traffic = .interactive) async throws -> DesktopRoute? {
        try Task.checkCancellation()
        guard pin != nil || (overSSH && enabled && backup != nil) else {
            return await select(host: host, overSSH: overSSH, traffic: traffic)
        }
        let result = try await Task.detached(priority: .userInitiated) { () throws -> DesktopRoute? in
            if let pin { return try Tailnet.require(pin, host: host, overSSH: overSSH) }
            let primary = selectBlocking(host: host, overSSH: true, traffic: traffic)
            guard let backup, needsAlternate(host, route: primary, reach: reachability(host)) else { return primary }
            guard Tailnet.matchingTrust(primaryKey, backupKey) else { throw Tailnet.Failure.unverified }
            return try Tailnet.require(backup, host: backup.address, overSSH: true)
        }.value
        try Task.checkCancellation()
        return result
    }

}

/// Never create computers from a discovery result. An explicit choice and
/// Save are required before a peer becomes a Tailscale-only destination.
struct TailnetControls: View {
    @Binding var node: Node
    let trustsBackup: (TailnetPin) -> Bool
    @State private var choosing = false
    @State private var revision = 0
    @State private var peers: [Tailnet.Peer] = []
    @State private var error: String?
    @State private var search = ""
    @State private var loading = false

    var body: some View {
        if node.tailnetPin != nil || node.sshBackup != nil || Tailnet.installed {
            LabeledContent("Tailscale") {
                if let pin = node.tailnetPin {
                    Text(pin.address).monospacedDigit()
                    Button("Change…") { choosing = true }
                    Button(node.host?.isEmpty == false ? "Use saved host" : "Enter host…") {
                        node.tailnetPin = nil
                        if node.host == nil { node.host = "" }
                    }
                } else if let backup = node.sshBackup {
                    Text("Backup · " + backup.address).monospacedDigit()
                    Button("Change…") { choosing = true }
                    Button("Remove Backup") { node.tailnetBackup = nil }
                } else {
                    Button("Choose Peer…") { choosing = true }
                }
            }
            .sheet(isPresented: $choosing) {
                VStack(alignment: .leading, spacing: 12) {
                    Text("Choose a Tailscale peer").font(.title2.bold())
                    Text("Tailscale Only requires the selected peer. Confirm the name and address before saving. Changing the destination clears saved logins for the previous address.")
                        .foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                    if canChooseBackup {
                        Text("SSH Backup keeps the saved LAN host first for SSH connections. Choose only another address for this computer. Direct screen sharing stays on its saved host.")
                            .font(.caption).fixedSize(horizontal: false, vertical: true)
                        Text("A disabled backup needs matching, independently verified SSH fingerprints on both addresses at the same port.")
                            .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                    }
                    TextField("Filter by name or address", text: $search)
                    if loading {
                        ProgressView("Reading Tailscale status…").frame(maxWidth: .infinity, maxHeight: .infinity)
                    } else if let error {
                        Text(error).frame(maxWidth: .infinity, maxHeight: .infinity)
                    } else if peers.isEmpty {
                        Text("No peers are visible to this Mac.").frame(maxWidth: .infinity, maxHeight: .infinity)
                    } else {
                        List(peers.filter { search.isEmpty || $0.label.localizedCaseInsensitiveContains(search) }) { peer in
                            HStack {
                                VStack(alignment: .leading, spacing: 3) {
                                    Text(peer.name).lineLimit(1).truncationMode(.middle)
                                    Text(peer.pin.address + " · " + peer.path.rawValue)
                                        .font(.caption).foregroundStyle(.secondary)
                                }
                                Spacer()
                                if canChooseBackup {
                                    Button("SSH Backup") {
                                        node.tailnetBackup = peer.pin
                                        choosing = false
                                    }.accessibilityLabel("Use as SSH backup " + peer.label)
                                    .disabled(!trustsBackup(peer.pin))
                                }
                                Button("Tailscale Only") {
                                    node.tailnetPin = peer.pin
                                    node.tailnetBackup = nil
                                    if (node.label ?? "").isEmpty && node.name.isEmpty { node.label = peer.name }
                                    choosing = false
                                }
                                .accessibilityLabel("Use " + peer.label)
                            }.padding(.vertical, 3).buttonStyle(.bordered)
                                .disabled(peer.path == .expired || peer.path == .offline)
                        }
                    }
                    HStack {
                        Button("Refresh") { revision += 1 }.disabled(loading)
                        Spacer()
                        Button("Cancel") { choosing = false }.keyboardShortcut(.cancelAction)
                    }
                }
                .padding(20).frame(width: 590, height: 480)
                .task(id: revision) {
                    loading = true
                    error = nil
                    do {
                        let result = try await Task.detached { try Tailnet.status() }.value
                        guard !Task.isCancelled else { return }
                        peers = result.peers
                    } catch {
                        guard !Task.isCancelled else { return }
                        self.error = error.localizedDescription
                    }
                    loading = false
                }
                .onDisappear { peers = []; search = "" }
            }
            if node.tailnetPin != nil {
                Text("Tailscale only. A missing or changed peer stops the connection. Saving a new destination clears the previous login.")
                    .font(.caption).foregroundStyle(.secondary)
            } else if node.sshBackup != nil {
                Text("Smart Routing requires matching trusted SSH fingerprints on both addresses before using this backup.")
                    .font(.caption).foregroundStyle(.secondary)
            }
        }
    }

    private var canChooseBackup: Bool {
        guard node.tailnetPin == nil, validHost(node.sshEndpoint) else { return false }
        return DesktopRoute.isPrivateIPv4(node.sshEndpoint)
    }
}

struct TailnetPathLabel: View {
    let address: String
    let source: String?
    @State private var path: Tailnet.Path?
    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            if let path {
                Label("Tailscale · " + path.rawValue, systemImage: "network")
                    .help("Reported by Tailscale for this peer. An idle connection may have no current path.")
                if path == .relay || path == .peerRelay {
                    Text("Traffic is being relayed. Use Lower bandwidth to reduce display traffic.")
                        .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                }
            }
        }
        .task(id: address + (source ?? "")) {
            path = nil
            guard let source, Tailnet.isAddress(address), Tailnet.isAddress(source) else { return }
            while !Task.isCancelled {
                let next = await Task.detached(priority: .utility) { () -> Tailnet.Path? in
                    guard let status = try? Tailnet.status(), status.source == source,
                          Tailnet.tunnel(source: source) != nil else { return nil }
                    return status.peers.first { $0.pin.address == address }?.path
                }.value
                guard !Task.isCancelled else { return }
                path = next
                do { try await Task.sleep(for: .seconds(15)) } catch { return }
            }
        }
    }
}

struct NetworkChoiceDetail: View {
    let peer: String
    let source: String?
    var body: some View {
        if let survey = DesktopRoute.cache.lastSurvey(peer), let source,
           let current = survey.links.first(where: { $0.source == source }) {
            VStack(alignment: .leading, spacing: 3) {
                Text("Connected via " + current.name).fontWeight(.medium)
                if survey.measured {
                    Text("Last link check").foregroundStyle(.secondary)
                }
                ForEach(survey.links, id: \.device) { link in
                    HStack {
                        Image(systemName: link.kind == .wifi ? "wifi" : link.kind == .thunderbolt ? "bolt" : "cable.connector")
                        Text(link.name)
                        Spacer()
                        if let sample = survey.samples.first(where: { $0.link == link }) {
                            Text(String(format: "%.1f ms · %d/3", sample.milliseconds, sample.replies))
                        } else if survey.measured { Text("No sample") }
                        else { Text(link.device) }
                    }
                }
            }.font(.caption).frame(maxWidth: 320)
        }
    }
}
