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
    private struct Drag {
        let source: CGDirectDisplayID?
        let start: CGPoint
        let horizontalFraction: CGFloat
        let distanceFromTop: CGFloat
        let wasFullScreen: Bool
        let returnFrame: CGRect?
        var moved = false
    }
    private struct Drop {
        let screenID: CGDirectDisplayID?
        let point: CGPoint
        let drag: Drag
        let enterFullScreen: Bool
    }
    private var drag: Drag?
    private var presentation: DisplayPanel?
    var visibleSessionWindow: NSWindow { presentation ?? self }
    private var pendingDrop: Drop?
    var movingBetweenDisplays: Bool { drag?.moved == true || pendingDrop != nil || presentation != nil }
    var presentationChanged: ((Bool) -> Void)?
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { true }
    var didDropWindow: ((NSWindow) -> Void)?

    private func desktopPoint(_ event: NSEvent) -> CGPoint {
        if let point = event.cgEvent?.location, let primary = NSScreen.screens.first {
            return CGPoint(x: point.x, y: primary.frame.maxY - point.y)
        }
        return convertPoint(toScreen: event.locationInWindow)
    }

    func beginLocalDrag(_ event: NSEvent) {
        let visible = visibleSessionWindow
        guard pendingDrop == nil, let screen = visible.screen else { return }
        let frame = visible.frame
        let p = desktopPoint(event)
        drag = Drag(source: screen.displayID, start: p,
                    horizontalFraction: (p.x - frame.minX) / max(1, frame.width),
                    distanceFromTop: frame.maxY - p.y, wasFullScreen: presentation != nil || styleMask.contains(.fullScreen),
                    returnFrame: presentation?.returnFrame ?? (styleMask.contains(.fullScreen) ? nil : frame))
        NSApp.activate()
        visible.makeKeyAndOrderFront(nil)
    }

    private func move(to point: CGPoint, holding drag: Drag) {
        setFrameOrigin(CGPoint(x: point.x - drag.horizontalFraction * frame.width,
                               y: point.y + drag.distanceFromTop - frame.height))
    }

    fileprivate func handlePanelDrag(_ event: NSEvent) -> Bool {
        guard drag != nil, event.type == .leftMouseDragged || event.type == .leftMouseUp else { return false }
        track(event)
        return true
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
            if !current.wasFullScreen {
                // Keep the window under the pointer while crossing another app's Space.
                collectionBehavior = [.canJoinAllApplications, .canJoinAllSpaces, .fullScreenAuxiliary]
            }
        }
        if !current.wasFullScreen { move(to: p, holding: current) }
        guard released else { return }
        drag = nil
        guard let target = NSScreen.screens.first(where: { $0.frame.contains(p) }),
              target.displayID != current.source else {
            if !current.wasFullScreen {
                collectionBehavior = [.fullScreenPrimary]
                didDropWindow?(self)
            }
            return
        }
        let drop = Drop(screenID: target.displayID, point: p, drag: current,
                        enterFullScreen: current.wasFullScreen)
        if presentation != nil {
            leavePresentation()
            finish(drop)
        } else if current.wasFullScreen {
            pendingDrop = drop
            toggleFullScreen(nil)
        } else {
            finish(drop)
        }
    }

    private func finish(_ drop: Drop) {
        if !drop.enterFullScreen { useWindowedDragBehavior() }
        guard let target = NSScreen.screens.first(where: { $0.displayID == drop.screenID }) else { return }
        move(to: drop.point, holding: drop.drag)
        if drop.enterFullScreen && screen?.displayID != target.displayID {
            setFrameOrigin(CGPoint(x: target.frame.midX - frame.width / 2,
                                   y: target.frame.midY - frame.height / 2))
        }
        didDropWindow?(self)
        guard drop.enterFullScreen, let content = contentView else {
            makeKeyAndOrderFront(nil)
            return
        }
        if (tabbedWindows?.count ?? 0) > 1 {
            // The tab strip belongs to AppKit. Take the complete group to a
            // native full-screen Space on this display so it stays usable.
            useWindowedDragBehavior()
            makeKeyAndOrderFront(nil)
            toggleFullScreen(nil)
            return
        }

        // A nonactivating panel can join the other app's active full-screen Space.
        // Move the existing view so the framebuffer, input and session stay live.
        let responder = firstResponder as? NSView
        let panel = DisplayPanel(sessionWindow: self, display: target, returnFrame: drop.drag.returnFrame ?? frame)
        presentation = panel
        contentView = nil
        panel.contentView = content
        panel.setFrame(target.frame, display: true)
        orderOut(nil)
        presentationChanged?(true)
        NSApp.activate()
        panel.makeKeyAndOrderFront(nil)
        panel.orderFrontRegardless()
        if let responder, responder.window === panel { panel.makeFirstResponder(responder) }
    }

    func leavePresentation() {
        guard let panel = presentation else { return }
        let content = panel.contentView
        let responder = panel.firstResponder as? NSView
        panel.contentView = nil
        panel.orderOut(nil)
        contentView = content
        setFrame(panel.returnFrame, display: true)
        if let responder, responder.window === self { makeFirstResponder(responder) }
        presentation = nil
        presentationChanged?(false)
        useWindowedDragBehavior()
    }

    func displaysChanged() {
        guard let panel = presentation else { return }
        if let target = NSScreen.screens.first(where: { $0.displayID == panel.displayID }) {
            panel.setFrame(target.frame, display: true)
        } else {
            leavePresentation()
            if let screen = NSScreen.main { setFrame(constrainFrameRect(frame, to: screen), display: true) }
            makeKeyAndOrderFront(nil)
        }
    }

    func didLeaveFullScreen() {
        useWindowedDragBehavior()
        guard let drop = pendingDrop else { return }
        pendingDrop = nil
        DispatchQueue.main.async { [weak self] in self?.finish(drop) }
    }
    func failedToLeaveFullScreen() { pendingDrop = nil }

    func useWindowedDragBehavior() {
        // WindowServer can otherwise swallow a title-bar drag and its mouse-up.
        // SessionWindow handles that area and the grip, including cross-Space drops.
        isMovable = false
        collectionBehavior = [.fullScreenPrimary]
    }

    override func toggleFullScreen(_ sender: Any?) {
        if presentation != nil {
            leavePresentation()
            didDropWindow?(self)
            makeKeyAndOrderFront(nil)
        } else {
            isMovable = true
            super.toggleFullScreen(sender)
        }
    }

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
        case #selector(selectNextTab(_:)), #selector(selectPreviousTab(_:)), #selector(moveTabToNewWindow(_:)):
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

@MainActor private final class DisplayPanel: NSPanel {
    weak var sessionWindow: SessionWindow?
    let displayID: CGDirectDisplayID?
    override var canBecomeKey: Bool { true }

    let returnFrame: CGRect

    init(sessionWindow: SessionWindow, display: NSScreen, returnFrame: CGRect) {
        self.returnFrame = returnFrame
        self.sessionWindow = sessionWindow
        self.displayID = display.displayID
        super.init(contentRect: display.frame, styleMask: [.borderless, .nonactivatingPanel],
                   backing: .buffered, defer: false)
        title = sessionWindow.title
        setAccessibilityLabel(sessionWindow.title)
        hidesOnDeactivate = false
        becomesKeyOnlyIfNeeded = false
        isFloatingPanel = true
        hasShadow = false
        level = .floating
        collectionBehavior = [.canJoinAllApplications, .canJoinAllSpaces, .fullScreenAuxiliary]
    }

    override func sendEvent(_ event: NSEvent) {
        if sessionWindow?.handlePanelDrag(event) == true { return }
        super.sendEvent(event)
    }
    override func toggleFullScreen(_ sender: Any?) { sessionWindow?.toggleFullScreen(sender) }
    override func performClose(_ sender: Any?) {
        guard let owner = sessionWindow, owner.delegate?.windowShouldClose?(owner) != false else { return }
        owner.close()
    }
}

struct SessionDragArea: NSViewRepresentable {
    final class Grip: NSView {
        override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
        override var mouseDownCanMoveWindow: Bool { false }
        override func mouseDown(with event: NSEvent) {
            let session = (window as? DisplayPanel)?.sessionWindow ?? window as? SessionWindow
            session?.beginLocalDrag(event)
        }
    }
    func makeNSView(context: Context) -> Grip {
        let view = Grip()
        view.toolTip = "Drag to another display. Drop over a full-screen app to enter full screen."
        return view
    }
    func updateNSView(_ view: Grip, context: Context) {}
}
