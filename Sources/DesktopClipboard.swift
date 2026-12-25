import CryptoKit
import Foundation

/// Compare plain-text clipboard updates without retaining the original text in receipts.
struct DesktopClipboard: Sendable {
    static func fingerprint(_ text: String) -> String {
        SHA256.hash(data: Data(text.utf8)).map { String(format: "%02x", $0) }.joined()
    }
}
