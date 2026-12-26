import Foundation

@main struct RouteChecks {
    static var checks = 0
    static func expect(_ result: Bool, _ title: String) {
        if !result { print("FAIL \(title)"); exit(1) }
        checks += 1
    }

    static func rejects(_ expected: Tailnet.Failure, _ operation: () throws -> Void) {
        do {
            try operation()
            expect(false, "expected \(expected.rawValue)")
        } catch let failure as Tailnet.Failure { expect(failure == expected, "fail closed \(expected)") }
        catch { expect(false, "unexpected error type") }
    }

    static func main() async throws {
        typealias Link = DesktopRoute.Link
        typealias Sample = DesktopRoute.Sample
        let cable = Link(device: "bridge0", source: "10.42.7.1", name: "Thunderbolt Bridge", kind: .thunderbolt)
        let lan = Link(device: "en7", source: "10.42.7.2", name: "Ethernet", kind: .ethernet)
        let radio = Link(device: "en0", source: "10.42.7.3", name: "Wi-Fi", kind: .wifi)
        let fast = Sample(link: lan, milliseconds: 0.6)
        let air = Sample(link: radio, milliseconds: 3.7)
        let noisy = Sample(link: lan, milliseconds: 0.5, replies: 2)
        let shaky = Sample(link: lan, milliseconds: 1, jitter: 8)
        let slow = Sample(link: lan, milliseconds: 7.0)
        func pick(_ items: [Sample], _ traffic: DesktopRoute.Traffic = .interactive) -> Link? {
            DesktopRoute.best(items, systemDevice: radio.device, traffic: traffic)?.link
        }
        expect(pick([air, fast]) == lan && pick([fast, air]) == lan, "order independent")
        expect(pick([fast, Sample(link: cable, milliseconds: 0.8)]) == cable, "stable Thunderbolt")
        expect(pick([noisy, air]) == radio, "packet loss")
        expect(pick([shaky, air]) == radio, "jitter")
        expect(pick([slow, air]) == radio, "interactive latency")
        expect(pick([slow, air], .bulk) == lan, "bulk wired preference")
        expect(pick([Sample(link: lan, milliseconds: .nan), air]) == radio, "invalid measurement")
        expect(pick([]) == nil, "no samples")
        expect(DesktopRoute.kernelSource("127.0.0.1") == "127.0.0.1", "live kernel source")
        expect(DesktopRoute.singleAddress("10.3.4.1") == "10.3.4.1", "private destination")
        for host in ["127.0.0.1", "169.254.1.1", "224.0.0.1", "100.70.1.9", "192.0.2.1", "::1", "-oProxy", "bad name"] {
            expect(DesktopRoute.singleAddress(host) == nil, "system-owned route \(host)")
        }
        expect(DesktopRoute.singleAddress("10.3.4.1", family: AF_INET6) == nil, "IPv6 preference")
        expect(await DesktopRoute.select(host: "127.0.0.1", overSSH: false) == nil, "loopback untouched")
        var survey = DesktopRoute.Survey(address: "10.42.7.9", current: lan, links: [lan, radio],
                                         samples: [fast, air], measured: true)
        let state = DesktopRoute.Measurements(monitorChanges: false)
        let primary = state.route(for: survey, traffic: .interactive, now: 1)
        expect(primary.preferred == lan && primary.binding == nil, "system already uses preferred source")
        expect(primary.secondBinding == radio.source, "second direct attempt can take other interface")
        state.failure(survey.address, source: lan.source, now: 2)
        let backup = state.route(for: survey, traffic: .interactive, now: 3)
        expect(backup.preferred == radio && backup.binding == radio.source, "recover on Wi-Fi")
        expect(backup.sshArguments == ["-o", "BindAddress=" + radio.source], "shared SSH and SFTP binding")
        expect(backup.secondBinding == nil, "return via system")
        expect(state.route(for: survey, traffic: .interactive, now: 23).preferred == lan, "cooldown expires")
        expect(state.route(for: survey, traffic: .interactive, now: 3).binding != nil, "temporary cooldown retained")
        state.invalidate()
        expect(state.route(for: survey, traffic: .interactive, now: 3).preferred == lan, "path invalidation")
        survey.samples = []
        survey = DesktopRoute.Survey(address: survey.address, current: radio, links: [lan,radio],
                                     samples: [], measured: true)
        expect(state.route(for: survey, traffic: .interactive).preferred == radio, "filtered ICMP")
        survey.measured = false
        expect(state.route(for: survey, traffic: .interactive).preferred == lan, "passive wired selection")
        var reads = 0
        for _ in 0..<5 {
            _ = state.survey(survey.address, until: .now() + .seconds(1)) { reads += 1; return survey }
        }
        expect(reads == 1, "coalesce related connections")
        state.invalidate()
        let late = state.survey(survey.address, until: .now() + .seconds(1)) {
            state.invalidate()
            return survey
        }
        expect(late == nil, "discard old network generation")
        let first = state.survey(survey.address, until: .now() + .seconds(1)) {
            state.pathUpdate()
            return survey
        }
        expect(first?.address == survey.address, "initial path notification preserves first dial")
        state.pathUpdate()
        expect(state.survey(survey.address, until: .now() + .seconds(1)) { nil } == nil,
               "a later path notification clears old samples")
        expect(state.survey(survey.address, until: .now()) { survey } == nil, "expired deadline")
        let pin = TailnetPin(id: "n-test", address: "100.66.8.1")
        let wrong = TailnetPin(id: "n-other", address: pin.address)
        let peer = Tailnet.Peer(pin: pin, name: "unit", path: .direct)
        let status = Tailnet.State(source: "100.66.7.2", peers: [peer])
        expect(try status.match(pin).pin == pin, "matching peer")
        rejects(.missingPeer) { _ = try status.match(wrong) }
        rejects(.missingPeer) { _ = try status.match(.init(id: pin.id, address: "100.66.8.2")) }
        rejects(.missingPeer) {
            _ = try Tailnet.State(source: status.source, peers: [peer, peer]).match(pin)
        }
        rejects(.offline) {
            _ = try Tailnet.State(source: status.source, peers: [.init(pin: pin, name: peer.name, path: .offline)]).match(pin)
        }
        rejects(.missingPeer) { _ = try Tailnet.require(pin, host: "10.7.8.9", overSSH: false) }
        rejects(.unavailable) { _ = try Tailnet.parse(Data()) }
        rejects(.stopped) { _ = try Tailnet.parse(Data(#"{"BackendState":"Stopped"}"#.utf8)) }
        expect(!Tailnet.isAddress("100.100.100.100") && !Tailnet.isAddress("100.128.1.1"), "Tailscale address bounds")
        for (flags, expected) in [
            (["Active": true, "Relay": "region", "CurAddr": "direct"] as [String: Any], Tailnet.Path.direct),
            (["Active": true, "Relay": "region", "PeerRelay": "forwarder"], .peerRelay),
            (["Active": true, "Relay": "region"], .relay),
            (["Active": false, "Relay": "region", "CurAddr": "previous"], .idle),
            (["Online": false, "Active": true, "CurAddr": "previous"], .offline),
            (["Active": true], .unknown),
            (["Expired": true, "Online": true, "Active": true, "CurAddr": "previous"], .expired)
        ] {
            var item = flags
            if item["Online"] == nil { item["Online"] = true }
            item["ID"] = pin.id
            item["TailscaleIPs"] = [pin.address]
            let obj: [String: Any] = ["BackendState": "Running", "Self": ["TailscaleIPs": [status.source]], "Peer": ["id": item]]
            let parsed = try Tailnet.parse(JSONSerialization.data(withJSONObject: obj))
            expect(parsed.peers.first?.path == expected, "classify \(expected)")
        }
        let original = Node(id: UUID(), name: "workstation", model: "", badge: "WS", host: "10.8.7.4")
        var current = try JSONDecoder().decode(Node.self, from: JSONEncoder().encode(original))
        expect(current.tailnetPin == nil && current.endpoint == original.endpoint, "legacy catalog")
        current.tailnetPin = pin
        current.sshHost = "custom"
        current.streamProfile = .accelerated
        let saved = try JSONDecoder().decode(Node.self, from: JSONEncoder().encode(current))
        expect(saved.endpoint == pin.address && saved.sshEndpoint == pin.address && saved.tailnetPin == pin,
               "both desktop and terminal tied to the saved peer")
        expect(saved.activeScreenBackup == nil && saved.effectiveProfile != .accelerated, "no unsupported side path")
        current.tailnetPin = nil
        expect(current.endpoint == original.endpoint && current.sshEndpoint == "custom", "restore existing address")
        current.tailnetBackup = pin
        let alternate = try JSONDecoder().decode(Node.self, from: JSONEncoder().encode(current))
        expect(alternate.sshBackup == pin && alternate.endpoint == original.endpoint &&
               alternate.sshEndpoint == "custom", "backup preserves the primary endpoint")
        current.tailnetPin = wrong
        expect(current.sshBackup == nil && current.endpoint == wrong.address, "strict peer takes precedence")
        rejects(.expired) {
            _ = try Tailnet.State(source: status.source, peers: [.init(pin: pin, name: peer.name, path: .expired)]).match(pin)
        }
        let unknownPeer = try Tailnet.parse(Data(#"{"BackendState":"Running","Self":{"TailscaleIPs":["100.66.7.2"]},"Peer":{"p":{"ID":"n-test","TailscaleIPs":["100.66.8.1"]}}}"#.utf8))
        rejects(.offline) { _ = try unknownPeer.match(pin) }
        rejects(.stopped) {
            _ = try Tailnet.parse(Data(#"{"BackendState":"Running","Self":{"TailscaleIPs":["100.66.7.2"],"Expired":true}}"#.utf8))
        }
        expect(Tailnet.matchingTrust("one", "one", presented: "one"), "same presented SSH identity")
        expect(!Tailnet.matchingTrust("one", "two"), "different saved identities")
        expect(!Tailnet.matchingTrust("one", "one", presented: "two"), "replacement identity refused")
        expect(!Tailnet.matchingTrust("one", nil) && !Tailnet.matchingTrust(nil, nil) &&
               !Tailnet.matchingTrust("", ""), "backup needs existing trust at both addresses")
        let off = UserDefaults.standard
        let previous = off.object(forKey: "UseSystemRoutes")
        defer { off.set(previous, forKey: "UseSystemRoutes") }
        DesktopRoute.enabled = true
        func chooseAlternate(_ reach: DesktopRoute.Reachability, _ route: DesktopRoute?) -> Bool {
            DesktopRoute.needsAlternate(primary.address, route: route, reach: reach)
        }
        expect(!chooseAlternate(.onLink, nil), "slow lookup stays on the primary network")
        expect(!chooseAlternate(.unmanaged, nil), "unmanaged path cannot redirect")
        expect(chooseAlternate(.away, nil), "off LAN can try a verified backup")
        expect(!DesktopRoute.needsAlternate(pin.address, route: nil, reach: .away), "never override an overlay address")
        primary.failedDial()
        expect(!chooseAlternate(.onLink, primary), "another local interface remains")
        backup.failedDial()
        expect(chooseAlternate(.onLink, primary), "all local dials failed")
        expect(!chooseAlternate(.unmanaged, primary), "failure does not override VPN policy")
        var required = primary
        required.required = true
        expect(!chooseAlternate(.away, required) && required.secondBinding == nil, "no alternate for a mandatory path")
        DesktopRoute.cache.invalidate()
        required.failedDial()
        expect(!primary.failedRecently, "required path cannot downgrade routing")
        DesktopRoute.enabled = false
        expect(!chooseAlternate(.away, nil), "system routing disables alternate addresses")
        expect(try await DesktopRoute.plan(host: "127.0.0.1", overSSH: true, pin: nil, backup: pin) == nil,
               "backup never starts a Tailscale check when smart routing is disabled")
        do {
            _ = try await DesktopRoute.plan(host: "127.0.0.1", overSSH: false, pin: pin)
            expect(false, "disabling ranking must not disable peer verification")
        } catch Tailnet.Failure.missingPeer { expect(true, "policy still enforced") }
        expect(try await DesktopRoute.plan(host: "10.0.0.2", overSSH: false, pin: nil) == nil, "system mode")
        print("PASS \(checks) routing, cache, catalog and optional Tailscale checks")
    }
}
