import AppKit

/// Keep each viewer anchored to the top-left of its display's usable area.
struct WindowPlacement: Codable {
    let display: String?
    let fromLeft: CGFloat
    let fromTop: CGFloat
    let size: CGSize

    private static func identifier(_ screen: NSScreen) -> String? {
        guard let number = screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber,
              let uuid = CGDisplayCreateUUIDFromDisplayID(number.uint32Value)?.takeRetainedValue() else { return nil }
        return CFUUIDCreateString(nil, uuid) as String
    }
    private static func key(_ id: UUID, kind: String?) -> String {
        "ViewerWindow." + id.uuidString + (kind.map { "." + $0 } ?? "")
    }

    @MainActor static func restore(_ window: NSWindow, for id: UUID, kind: String? = nil) -> Bool {
        guard let data = UserDefaults.standard.data(forKey: key(id, kind: kind)),
              let p = try? JSONDecoder().decode(Self.self, from: data),
              p.size.width > 0, p.size.height > 0 else { return false }
        let original = NSScreen.screens.first { p.display != nil && identifier($0) == p.display }
        guard let screen = original ?? NSScreen.main ?? NSScreen.screens.first else { return false }
        let area = screen.visibleFrame
        let minFrame = window.frameRect(forContentRect: CGRect(origin: .zero, size: window.contentMinSize))
        let width = min(area.width, max(minFrame.width, p.size.width))
        let height = min(area.height, max(minFrame.height, p.size.height))
        let left = min(max(0, p.fromLeft), area.width - width)
        let top = min(max(0, p.fromTop), area.height - height)
        window.setFrame(CGRect(x: area.minX + left, y: area.maxY - top - height,
                               width: width, height: height), display: false)
        return original == nil
    }

    @MainActor static func save(_ window: NSWindow, for id: UUID, kind: String? = nil) {
        guard !window.isMiniaturized, !window.styleMask.contains(.fullScreen),
              let screen = window.screen, !window.frame.isEmpty else { return }
        let frame = window.frame, area = screen.visibleFrame
        let placement = Self(display: identifier(screen), fromLeft: frame.minX - area.minX,
                             fromTop: area.maxY - frame.maxY, size: frame.size)
        if let data = try? JSONEncoder().encode(placement) {
            UserDefaults.standard.set(data, forKey: key(id, kind: kind))
        }
    }
}
