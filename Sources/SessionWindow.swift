import AppKit
import SwiftUI

private extension NSScreen {
    var displayID: CGDirectDisplayID? {
        (deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber)?.uint32Value
    }

}

extension NSView {
    // AppKit can leave a window itself as first responder when its previous
    // control disappears. Never take input from an editor, a sheet or another window.
    @MainActor func restoreRemoteScreenFocusIfUnclaimed() {
        guard let window, window.isKeyWindow, window.attachedSheet == nil,
              !isHiddenOrHasHiddenAncestor,
              window.firstResponder == nil || window.firstResponder === window else { return }
        window.makeFirstResponder(self)
    }
}

@MainActor final class SessionWindow: NSWindow {
    /// AppKit may constrain a newly created window to the key display before
    /// it is ordered in. Place it using global coordinates after initialization.
    static func make(title: String, on screen: NSScreen? = NSScreen.main) -> SessionWindow {
        let window = SessionWindow(contentRect: NSRect(x: 0, y: 0, width: 960, height: 650),
                                   styleMask: [.titled, .closable, .resizable, .miniaturizable],
                                   backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.title = title
        if let area = screen?.visibleFrame {
            let size = CGSize(width: min(window.frame.width, area.width), height: min(window.frame.height, area.height))
            window.setFrame(CGRect(x: area.midX - size.width / 2, y: area.midY - size.height / 2,
                                   width: size.width, height: size.height), display: false)
        } else {
            window.center()
        }
        return window
    }

    private struct Drag {
        let source: CGDirectDisplayID?
        let start: CGPoint
        let frame: CGRect
        let wasFullScreen: Bool
        let grouped: Bool
        var moved = false
    }
    private var drag: Drag?
    var isDraggingSession: Bool { drag != nil }
    var presentationChanged: ((Bool) -> Void)?
    var fullDisplay = false {
        didSet { if fullDisplay != oldValue { presentationChanged?(fullDisplay) } }
    }
    var didDropWindow: ((SessionWindow, NSScreen, CGPoint, Bool) -> Void)?
    var regroup: (() -> Void)?
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { true }

    private func desktopPoint(_ event: NSEvent) -> CGPoint {
        if let point = event.cgEvent?.location, let primary = NSScreen.screens.first {
            return CGPoint(x: point.x, y: primary.frame.maxY - point.y)
        }
        return convertPoint(toScreen: event.locationInWindow)
    }

    func beginLocalDrag(_ event: NSEvent) {
        guard let screen else { return }
        drag = Drag(source: screen.displayID, start: desktopPoint(event), frame: frame,
                    wasFullScreen: styleMask.contains(.fullScreen), grouped: (tabGroup?.windows.count ?? 0) > 1)
        NSApp.activate()
        makeKeyAndOrderFront(nil)
    }

    private func track(_ event: NSEvent) {
        guard var current = drag else { return }
        let p = desktopPoint(event)
        let released = event.type == .leftMouseUp
        if !current.moved {
            guard hypot(p.x - current.start.x, p.y - current.start.y) >= 3 else {
                if released { drag = nil }
                return
            }
            current.moved = true
            drag = current
            if !current.wasFullScreen && !current.grouped {
                collectionBehavior = [.canJoinAllApplications, .canJoinAllSpaces, .fullScreenAuxiliary]
            }
        }
        let target = NSScreen.screens.first { $0.frame.contains(p) }
        let crossDisplay = target != nil && target?.displayID != current.source
        if !current.wasFullScreen {
            // A grip moves just one tab to a different display. Leave the other
            // tabs in their original position when the pointer crosses the edge.
            let point = CGPoint(x: current.frame.minX + p.x - current.start.x,
                                y: current.frame.minY + p.y - current.start.y)
            setFrameOrigin(current.grouped && crossDisplay ? current.frame.origin : point)
        }
        guard released else { return }
        drag = nil
        if !current.wasFullScreen { useWindowedDragBehavior() }
        guard let target else { regroup?(); return }
        let full = current.wasFullScreen
        if crossDisplay {
            didDropWindow?(self, target, p, full)
        } else {
            regroup?()
        }
    }

    func useWindowedDragBehavior() {
        // Keep title-bar drags and their mouse-up together across Spaces.
        isMovable = false
        collectionBehavior = [.fullScreenPrimary]
    }

    func cancelInterruptedDrag() {
        // A Space switch can consume the mouse-up. Never let a stale drag
        // keep a later widget request from selecting a different session.
        guard let prior = drag, NSEvent.pressedMouseButtons & 1 == 0 else { return }
        drag = nil
        if !prior.wasFullScreen { useWindowedDragBehavior() }
    }

    override func toggleFullScreen(_ sender: Any?) {
        isMovable = true
        super.toggleFullScreen(sender)
    }

    override func mergeAllWindows(_ sender: Any?) { regroup?() }

    private func isTitleBackground(_ event: NSEvent) -> Bool {
        let p = event.locationInWindow
        guard event.clickCount == 1, !event.modifierFlags.contains(.control),
              let close = standardWindowButton(.closeButton),
              p.y >= max(contentLayoutRect.maxY, close.convert(close.bounds, to: nil).minY - 3),
              p.y < frame.height - 3,
              p.x >= 5, p.x < frame.width - 5 else { return false }
        for type in [NSWindow.ButtonType.closeButton, .miniaturizeButton, .zoomButton] {
            if let button = standardWindowButton(type),
               button.bounds.insetBy(dx: -3, dy: -3).contains(button.convert(p, from: nil)) { return false }
        }
        return true
    }

    private func selectSiblingTab(offset: Int) {
        guard let group = tabGroup, group.windows.count > 1,
              let selected = group.selectedWindow, let index = group.windows.firstIndex(of: selected) else { return }
        let windows = group.windows
        let next = windows[(index + offset + windows.count) % windows.count]
        group.selectedWindow = next
        next.makeKeyAndOrderFront(nil)
    }

    override func selectNextTab(_ sender: Any?) { selectSiblingTab(offset: 1) }
    override func selectPreviousTab(_ sender: Any?) { selectSiblingTab(offset: -1) }

    override func validateUserInterfaceItem(_ item: NSValidatedUserInterfaceItem) -> Bool {
        switch item.action {
        case #selector(moveTabToNewWindow(_:)), #selector(mergeAllWindows(_:)):
            return false
        case #selector(selectNextTab(_:)), #selector(selectPreviousTab(_:)):
            return (tabbedWindows?.count ?? 0) > 1
        default:
            return super.validateUserInterfaceItem(item)
        }
    }

    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        let modifiers = event.modifierFlags.intersection([.control, .shift, .option, .command])
        if event.keyCode == 48, (tabbedWindows?.count ?? 0) > 1,
           modifiers == .control || modifiers == [.control, .shift] {
            if modifiers.contains(.shift) { selectPreviousTab(nil) } else { selectNextTab(nil) }
            return true
        }
        return super.performKeyEquivalent(with: event)
    }

    override func sendEvent(_ event: NSEvent) {
        switch event.type {
        case .leftMouseDown where isTitleBackground(event):
            beginLocalDrag(event)
            return
        case .leftMouseDragged, .leftMouseUp:
            if drag != nil { track(event); return }
        default: break
        }
        super.sendEvent(event)
    }
}

struct SessionDragArea: NSViewRepresentable {
    final class Grip: NSView {
        override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
        override var mouseDownCanMoveWindow: Bool { false }
        override func mouseDown(with event: NSEvent) {
            (window as? SessionWindow)?.beginLocalDrag(event)
        }
    }
    func makeNSView(context: Context) -> Grip {
        let view = Grip()
        view.toolTip = "Drag this tab to another display to join its Node View."
        return view
    }
    func updateNSView(_ view: Grip, context: Context) {}
}
