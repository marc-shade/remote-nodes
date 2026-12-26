import Darwin
import CryptoKit
import ImageIO
import Foundation
import SwiftUI
import WidgetKit


enum ViewerMode: String, Codable, CaseIterable, Identifiable {
    case apple = "Mac account"
    case ssh = "VNC over SSH"
    case tls = "VNC with trusted TLS"
    var id: Self { self }
}

enum StreamProfile: String, Codable, CaseIterable, Identifiable {
    case balanced = "Balanced compression"
    case lossless = "Lossless"
    case bandwidth = "Lower bandwidth"
    case accelerated = "Apple high performance"
    var id: Self { self }
}

enum NodeAction: String, Codable, CaseIterable, Identifiable {
    case desktop = "Desktop"
    case terminal = "Terminal"
    var id: Self { self }
}

enum NodeSystem: String, Codable, CaseIterable, Identifiable {
    case mac = "macOS"
    case linux = "Linux"
    var id: Self { self }
}

/// A second address proven to belong to the same boot as the primary address.
/// No credentials or boot identifier are stored in this record.
struct ScreenBackup: Codable, Equatable, Sendable {
    let primary: String
    let alias: String
    let address: String
}

/// Immutable bytes keep one cache identity across redraws and equal catalog reads.
/// Only the normalized PNG is serialized, so a saved file cannot supply its own key.
struct PortraitPNG: Codable, Equatable {
    let bytes: Data
    let cacheID: String

    init(_ data: Data) {
        bytes = data
        cacheID = Data(SHA256.hash(data: data)).base64EncodedString()
    }

    init(from decoder: Decoder) throws {
        let value = try decoder.singleValueContainer()
        let data = try value.decode(Data.self)
        guard data.count <= 280_000 else {
            throw DecodingError.dataCorruptedError(in: value, debugDescription: "Portrait is too large.")
        }
        self.init(data)
    }

    func encode(to encoder: Encoder) throws {
        var value = encoder.singleValueContainer()
        try value.encode(bytes)
    }

    static func == (lhs: Self, rhs: Self) -> Bool { lhs.cacheID == rhs.cacheID && lhs.bytes == rhs.bytes }
}

/// Opt-in binding to one Tailscale node. A name or an address by itself
/// is insufficient. The rest of the peer inventory stays out of the catalog.
struct TailnetPin: Codable, Hashable, Sendable {
    let id: String
    let address: String
}

struct Node: Codable, Identifiable, Equatable {
    let id: UUID
    var name: String
    let model: String
    var badge: String

    var avatar: String?
    var label: String?
    var host: String?
    var port: UInt16?
    var fleetID: String?
    var sshHost: String?
    var tailnetPin: TailnetPin?
    var tailnetBackup: TailnetPin?
    var sshBackup: TailnetPin? {
        guard tailnetPin == nil else { return nil }
        return tailnetBackup
    }
    var mode: ViewerMode?
    var system: NodeSystem?
    var preferredAction: NodeAction?
    var smbShare: String?
    var fleetAddress: String?
    var followsFleetAddress: Bool?
    var primaryAction: NodeAction { preferredAction ?? .desktop }
    /// The app and widget consume the same normalized square, never a user file URL.
    var artwork: PortraitPNG?
    var portraitPNG: Data? {
        get { artwork?.bytes }
        set { artwork = newValue.map(PortraitPNG.init) }
    }
    var sshPort: UInt16?
    var shellAddress: String {
        let address = endpoint.contains(":") ? "[\(endpoint)]" : endpoint
        return "\(address):\(sshPort ?? 22)"
    }
    var streamProfile: StreamProfile?
    // Keep the stored profile readable by older installations.
    var macMotion: Bool?
    var linuxMotionVideo: Bool?
    var usesMacMotion: Bool {
        viewerMode == .apple && effectiveProfile == .balanced && macMotion == true
    }
    var usesLinuxVideo: Bool {
        nodeSystem == .linux && viewerMode == .ssh && effectiveProfile == .balanced &&
            usesAdaptiveUpdates && linuxMotionVideo == true
    }
    /// Older catalogs did not store this switch. Use adaptive delivery on
    /// conventional VNC unless the user needs strict request/reply behavior.
    var adaptiveUpdates: Bool?
    /// Opt-in observation only. Kept separate from the connection address
    /// and Keychain account so enabling this never redirects a login.
    var restartCheckHost: String?
    var screenBackup: ScreenBackup?
    var useScreenBackup: Bool?
    var activeScreenBackup: ScreenBackup? {
        guard tailnetPin == nil, useScreenBackup == true, let backup = screenBackup,
              nodeSystem == .mac, viewerMode == .apple, viewerPort == 5900,
              fleetID == backup.alias, sshHost == backup.alias, endpoint == backup.primary,
              !backup.alias.isEmpty, backup.primary != backup.address else { return nil }
        return backup
    }
    var usesAdaptiveUpdates: Bool { viewerMode != .apple && (adaptiveUpdates ?? true) }
    var effectiveProfile: StreamProfile {
        guard let streamProfile else { return viewerMode == .apple ? .lossless : .balanced }
        if tailnetPin != nil && streamProfile == .accelerated { return .balanced }
        return streamProfile == .accelerated && viewerMode != .apple ? .balanced : streamProfile
    }
    var endpoint: String { tailnetPin?.address ?? host ?? name }
    var sshEndpoint: String {
        return tailnetPin?.address ?? sshHost ?? endpoint
    }
    var viewerPort: UInt16 { port ?? 5900 }
    var viewerMode: ViewerMode { mode ?? (model.isEmpty ? .ssh : .apple) }
    var nodeSystem: NodeSystem { system ?? (model.isEmpty ? .linux : .mac) }
    var displayName: String { label ?? name }

    #if RN_LOCAL_INSTALL
    static let launchScheme = "remotenodes-local"
    #else
    static let launchScheme = "remotenodes-direct"
    #endif
    var launchURL: URL { URL(string: Self.launchScheme + "://open/" + id.uuidString)! }
    var controlURL: URL { URL(string: Self.launchScheme + "://control/" + id.uuidString)! }
}

/// Category changes never alter the connection records.
/// Missing assignments follow the computer's actual operating system.
struct ComputerArrangement: Codable, Equatable {
    struct Category: Identifiable, Codable, Equatable {
        let id: String
        var name: String
        var system: NodeSystem? { NodeSystem(rawValue: id) }
    }

    var categories = NodeSystem.allCases.map { Category(id: $0.rawValue, name: $0.rawValue) }
    var assignments: [String: String] = [:]
    var order: [UUID] = []
    var grouped = true
}

/// Keep the independent order even while the widget follows the launcher.
/// An older catalog's node sequence is exactly its previous widget order.
struct WidgetLayout: Codable, Equatable {
    enum Mode: String, Codable { case followApp, custom }
    var mode: Mode = .followApp
    var customOrder: [UUID]
}

struct Catalog: Codable, Equatable {
    var nodes: [Node]
    var page = 0
    var arrangement: ComputerArrangement?
    var widgetLayout: WidgetLayout?
    static let capacity = 8
    var pages: Int { max(1, (nodes.count + Self.capacity - 1) / Self.capacity) }

    // Both targets share a private App Group. Only the app writes the catalog.
    static func file() throws -> URL {
        #if RN_LOCAL_INSTALL
        let directory = try FileManager.default.url(for: .applicationSupportDirectory,
            in: .userDomainMask, appropriateFor: nil, create: true)
        return directory.appendingPathComponent("Remote Nodes Local/catalog.json")
        #else
        guard let identifier = Bundle.main.object(forInfoDictionaryKey: "RNGroupIdentifier") as? String,
              !identifier.isEmpty, !identifier.hasPrefix("."),
              let group = FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: identifier) else {
            throw CocoaError(.fileReadNoPermission)
        }
        return group.appendingPathComponent("Library/Application Support/Remote Nodes/catalog.json")
        #endif
    }

    static func read(from url: URL? = nil) throws -> Catalog {
        try JSONDecoder().decode(Self.self, from: Data(contentsOf: url ?? file()))
    }

    func save(to url: URL? = nil) throws {
        let destination = try url ?? Self.file()
        try FileManager.default.createDirectory(at: destination.deletingLastPathComponent(),
                                               withIntermediateDirectories: true,
                                               attributes: [.posixPermissions: 0o700])
        try JSONEncoder().encode(self).write(to: destination, options: .atomic)
    }
}

struct NodeIcon: View {
    let node: Node
    var side: CGFloat = 48

    private static let thumbnails: NSCache<NSString, NSImage> = {
        let cache = NSCache<NSString, NSImage>()
        cache.countLimit = 96
        return cache
    }()

    var portrait: NSImage? {
        if let artwork = node.artwork, artwork.bytes.count <= 280_000 {
            let bytes = artwork.bytes
            let key = "custom/\(artwork.cacheID)/\(side)" as NSString
            if let cached = Self.thumbnails.object(forKey: key) { return cached }
            guard let source = CGImageSourceCreateWithData(bytes as CFData, nil),
                  let type = CGImageSourceGetType(source), type as String == "public.png",
                  let props = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
                  props[kCGImagePropertyPixelWidth] as? Int == 256,
                  props[kCGImagePropertyPixelHeight] as? Int == 256 else { return nil }
            return thumbnail(source, key: key)
        }
        return nil
    }

    private func thumbnail(_ source: CGImageSource, key cacheKey: NSString) -> NSImage? {
        let options: [CFString: Any] = [kCGImageSourceCreateThumbnailFromImageAlways: true,
                                        kCGImageSourceThumbnailMaxPixelSize: Int(side * 3)]
        guard let thumbnail = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) else {
            return nil
        }
        let image = NSImage(cgImage: thumbnail, size: NSSize(width: side, height: side))
        Self.thumbnails.setObject(image, forKey: cacheKey)
        return image
    }

    var body: some View {
        let image = portrait
        ZStack(alignment: .bottomTrailing) {
            if let image {
                let picture = Image(nsImage: image).resizable()
                if #available(macOS 15.0, *) {
                    picture.widgetAccentedRenderingMode(.fullColor).aspectRatio(contentMode: .fill)
                } else {
                    picture.aspectRatio(contentMode: .fill)
                }
            }
            if image == nil {
                ZStack {
                    Rectangle().fill(Color.accentColor.gradient)
                    if node.badge.isEmpty {
                        Image(systemName: "desktopcomputer").font(.system(size: side * 0.42))
                    } else {
                        Text(node.badge).font(.system(size: side * 0.35, weight: .semibold, design: .rounded))
                            .lineLimit(1).minimumScaleFactor(0.6)
                    }
                }.foregroundStyle(.white)
            }
        }
        .frame(width: side, height: side)
        .clipShape(RoundedRectangle(cornerRadius: side * 0.21, style: .continuous))
        .accessibilityHidden(true)
    }
}
