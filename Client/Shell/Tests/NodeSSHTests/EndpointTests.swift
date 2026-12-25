import XCTest
import CryptoKit
import NIOSSH
@testable import NodeSSH

final class EndpointTests: XCTestCase {
    func testBinding() throws {
        let value = try SSHEndpoint(host: "LOCALHOST", port: 22, account: "Viewer")
        XCTAssertEqual(value.host, "localhost")
        XCTAssertEqual(value.account, "Viewer")
        for host in ["", "-F", "user@localhost", "localhost /tcp", "one\nnode"] {
            XCTAssertThrowsError(try SSHEndpoint(host: host, port: 22, account: "Viewer"))
        }
        XCTAssertThrowsError(try SSHEndpoint(host: "localhost", port: 0, account: "Viewer"))
        XCTAssertThrowsError(try SSHEndpoint(host: "localhost", port: 22, account: ""))
    }

    func testPublicKeyRoundTrip() throws {
        let key = Curve25519.Signing.PrivateKey()
        let line = SSHHostKey.publicLine(for: key)
        let decoded = try NIOSSHPublicKey(openSSHPublicKey: line)
        let value = try SSHHostKey(decoded)
        XCTAssertTrue(line.hasPrefix("ssh-ed25519 "))
        XCTAssertEqual(value.publicKey, line)
        XCTAssertTrue(value.fingerprint.hasPrefix("SHA256:"))
        let wire = try XCTUnwrap(Data(base64Encoded: String(line.split(separator: " ")[1])))
        XCTAssertEqual(value.fingerprint, "SHA256:" + Data(SHA256.hash(data: wire)).base64EncodedString().dropLast())
    }
}
