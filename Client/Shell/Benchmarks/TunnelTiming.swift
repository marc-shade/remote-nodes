import NodeSSH
import Foundation
import Darwin

struct Address: Decodable {
    let ssh: UInt16
    let port: UInt16
    let fingerprint: String
}

struct Result: Encodable {
    let samplesNs: [UInt64]
    let mode: String
    let roundTripBytes: Int
}

@main struct TunnelTiming {
    /// Only a child of the comparison runner receives this pipe and one-use login.
    static func main() async {
        do {
            guard isatty(STDIN_FILENO) == 0, let request = readLine(), request.utf8.count < 4096,
                  let oneUse = ProcessInfo.processInfo.environment["RN_TEST_SESSION"],
                  UUID(uuidString: oneUse) != nil else { exit(64) }
            let info = try JSONDecoder().decode(Address.self, from: Data(request.utf8))
            let tunnel = SSHConnection()
            let endpoint = try SSHEndpoint(host: "127.0.0.1", port: info.ssh, account: "test")
            try await tunnel.connect(to: endpoint, method: .password(oneUse), purpose: .desktop(port: info.port)) {
                guard $0.fingerprint == info.fingerprint else { throw SSHFailure.untrusted }
            }
            defer { tunnel.close() }
            var results = [Result]()
            for (mode, lengths, repeats) in [("headers", [1, 3, 8, 12, 4, 2, 28, 6], 32),
                                             ("rectangles", [12, 1024, 16, 8192, 24, 4583], 4),
                                             ("bulk", [65531, 65536, 9422], 1)] {
                let batch = lengths.reduce(0, +) * repeats
                let bytes = Data((0..<batch).map { UInt8(truncatingIfNeeded: $0 &* 31 &+ ($0 >> 8)) })
                var timings: [UInt64] = []
                for sample in -2..<9 {
                    var received = Data()
                    received.reserveCapacity(batch * 8)
                    let start = DispatchTime.now().uptimeNanoseconds
                    for _ in 0..<8 {
                        try await tunnel.send(bytes)
                        for _ in 0..<repeats {
                            for n in lengths { received.append(try await tunnel.read(exactly: n)) }
                        }
                    }
                    let elapsed = DispatchTime.now().uptimeNanoseconds - start
                    guard received.count == batch * 8, tunnel.lastReceiveUptimeNanoseconds >= start,
                          (0..<8).allSatisfy({ received[($0 * batch)..<(($0 + 1) * batch)] == bytes })
                    else { exit(65) }
                    if sample >= 0 { timings.append(elapsed) }
                }
                results.append(Result(samplesNs: timings, mode: mode, roundTripBytes: batch * 8))
            }
            print(String(decoding: try JSONEncoder().encode(results), as: UTF8.self))
        } catch { print("Loopback timing failed: \(error.localizedDescription)"); exit(1) }
    }
}
