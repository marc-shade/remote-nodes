import AppKit

/// Keep each viewer anchored to the top-left of its display's usable area.
struct WindowPlacement: Codable, Equatable {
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

    @MainActor static func restore(_ window: NSWindow, for id: UUID, kind: String? = nil,
                                   defaults: UserDefaults = .standard) -> Bool {
        guard let data = defaults.data(forKey: key(id, kind: kind)),
              let p = try? JSONDecoder().decode(Self.self, from: data),
              p.size.width > 0, p.size.height > 0 else { return false }
        let original = NSScreen.screens.first { p.display != nil && identifier($0) == p.display }
        guard let screen = original ?? NSScreen.main ?? NSScreen.screens.first else { return false }
        p.apply(to: window, on: screen)
        return original == nil
    }

    @MainActor func apply(to window: NSWindow, on screen: NSScreen) {
        let area = screen.visibleFrame
        let minFrame = window.frameRect(forContentRect: CGRect(origin: .zero, size: window.contentMinSize))
        let width = min(area.width, max(minFrame.width, size.width))
        let height = min(area.height, max(minFrame.height, size.height))
        let left = min(max(0, fromLeft), area.width - width)
        let top = min(max(0, fromTop), area.height - height)
        window.setFrame(CGRect(x: area.minX + left, y: area.maxY - top - height,
                               width: width, height: height), display: false)
    }

    @MainActor static func capture(_ window: NSWindow) -> Self? {
        guard !window.isMiniaturized, !window.styleMask.contains(.fullScreen),
              let screen = window.screen, !window.frame.isEmpty else { return nil }
        let frame = window.frame, area = screen.visibleFrame
        return Self(display: identifier(screen), fromLeft: frame.minX - area.minX,
                             fromTop: area.maxY - frame.maxY, size: frame.size)
    }

    func save(for id: UUID, kind: String?, defaults: UserDefaults) {
        if let data = try? JSONEncoder().encode(self) {
            defaults.set(data, forKey: Self.key(id, kind: kind))
        }
    }
}
