import AppKit
import Observation
import RFBProtocol
import SwiftUI
import rootshellVNC

// The app owns clipboard policy. A standalone VNC session can use the same
// display and input path without any access to the system pasteboard.
@MainActor
private protocol CanvasClipboardHost: AnyObject {
    var clipboard: VNCClipboardSynchronizer { get }
    var shareClipboard: Bool { get }
    var terminalShortcuts: Bool { get }
    var usesNativeClipboard: Bool { get }
    var verifiesMacText: Bool { get }
    func participateInClipboard(_ selected: Bool)
    func clipboardWindowResigned()
    func cancelClipboardTransfer()
    func transferClipboard(paste: Bool, shortcut: (@MainActor () -> Void)?)
}

#if !SWIFT_PACKAGE
extension Viewer: CanvasClipboardHost {}

struct RemoteCanvas: NSViewRepresentable {
    let viewer: Viewer
    let observe: Bool
    var video = false
    func makeNSView(context: Context) -> Canvas { Canvas(viewer) }
    func updateNSView(_ view: Canvas, context: Context) {
        view.observe = observe
        view.configure(video: video)
    }
}

extension Canvas: NSMenuItemValidation {
    convenience init(_ viewer: Viewer) {
        self.init(session: viewer.session, linux: viewer.node.nodeSystem == .linux, viewer: viewer)
        if let policy = viewer.macMotion {
            signalMotion = { [weak policy] in policy?.noteMotion() }
        }
        let key = "MouseWheelSpeed." + viewer.node.id.uuidString
        wheelKey = key
        let saved = UserDefaults.standard.integer(forKey: key)
        wheelSpeed = Self.wheelSpeeds.contains(saved) ? saved : (linux ? 1 : 3)
        if !linux {
            let key = "AlwaysShowArrow." + viewer.node.id.uuidString
            arrowKey = key
            alwaysShowArrow = UserDefaults.standard.bool(forKey: key)
        }
    }

    private static let wheelSpeeds = [1, 2, 3, 5]

    static func wheelMenu() -> NSMenu {
        let menu = NSMenu(title: "Mouse Wheel Speed")
        for speed in wheelSpeeds {
            let item = menu.addItem(withTitle: "\(speed)×", action: #selector(chooseWheelSpeed(_:)), keyEquivalent: "")
            item.tag = speed
        }
        return menu
    }

    @objc func chooseWheelSpeed(_ item: NSMenuItem) {
        guard let wheelKey, Self.wheelSpeeds.contains(item.tag) else { return }
        wheelSpeed = item.tag
        wheel = RemoteWheel()
        UserDefaults.standard.set(item.tag, forKey: wheelKey)
    }

    @objc func toggleAlwaysShowArrow(_ item: NSMenuItem) {
        guard let arrowKey, !observe else { return }
        endHover(finish: true)
        alwaysShowArrow.toggle()
        UserDefaults.standard.set(alwaysShowArrow, forKey: arrowKey)
        item.state = alwaysShowArrow ? .on : .off
        refreshCursor()
    }

    func validateMenuItem(_ item: NSMenuItem) -> Bool {
        if item.action == #selector(toggleAlwaysShowArrow(_:)) {
            item.state = alwaysShowArrow ? .on : .off
            return arrowKey != nil && !observe
        }
        guard item.action == #selector(chooseWheelSpeed(_:)) else { return true }
        item.state = wheelSpeed == item.tag ? .on : .off
        return wheelKey != nil && !observe
    }
}
#else
extension Canvas {
    convenience init(_ session: VNCSession) {
        self.init(session: session, linux: true, viewer: nil)
    }
}
#endif

// A line wheel reports accelerated notches. A continuous device reports
// points, often split across many small events. Keep the sub-notch travel
// local to this viewer, even when several viewers are open as tabs.
struct RemoteWheel {
    private var remainder = CGPoint.zero
    private var lastTime: TimeInterval?

    private func phaseFields(_ event: NSEvent) -> (AppleScrollEvent.Phase, AppleScrollEvent.MomentumPhase) {
        let cg = event.cgEvent
        let phase = cg?.getIntegerValueField(.scrollWheelEventScrollPhase) ?? 0
        let momentum = cg?.getIntegerValueField(.scrollWheelEventMomentumPhase) ?? 0
        return (.init(rawValue: UInt32(clamping: phase)), .init(rawValue: UInt32(clamping: momentum)) ?? .none)
    }

    mutating func sample(_ event: NSEvent, native: Bool, speed: Int,
                         at position: (UInt16, UInt16)) -> AppleScrollEvent {
        let precise = event.hasPreciseScrollingDeltas
        let (phase, momentum) = phaseFields(event)
        // Speed applies to wheels, including high-resolution mice that supply
        // points without a touch gesture. Never amplify swipes or their inertia.
        let gain = phase.isEmpty && momentum == .none ? CGFloat(speed) : 1
        if !precise || phase.contains(.began) || lastTime.map({ event.timestamp < $0 || event.timestamp - $0 > 0.3 }) == true {
            remainder = .zero
        }
        lastTime = precise ? event.timestamp : nil

        func axis(_ value: CGFloat, _ carry: inout CGFloat) -> (steps: Int16, points: Int32) {
            guard value.isFinite, value != 0 else { return (0, 0) }
            // Bound any acceleration spike before converting to integer fields.
            if !precise {
                let magnitude = Int16(min(32, max(1, (abs(value) * gain).rounded())))
                let steps = value < 0 ? -magnitude : magnitude
                return (steps, Int32(steps) * 10)
            }
            // Native Mac records use 10 points per coarse unit. Conventional
            // VNC has only full clicks, so use 40 points as in the RDP viewer.
            let unit: CGFloat = native ? 10 : 40
            if carry.sign != value.sign { carry = 0 }
            let points = max(-32 * unit, min(32 * unit, value * gain))
            let total = points + carry
            let steps = Int16(total / unit)
            carry = total - CGFloat(steps) * unit
            return (steps, Int32(points.rounded()))
        }
        let x = axis(event.scrollingDeltaX, &remainder.x)
        let y = axis(event.scrollingDeltaY, &remainder.y)
        if !phase.intersection([.ended, .cancelled]).isEmpty || momentum == .ended { self = RemoteWheel() }
        var flags: AppleScrollEvent.Flags = precise ? .continuous : []
        if event.isDirectionInvertedFromDevice { flags.insert(.directionInvertedFromDevice) }
        return AppleScrollEvent(deltaX: x.steps, deltaY: y.steps,
                                fixedDeltaX: x.points * 65_536 / 10, fixedDeltaY: y.points * 65_536 / 10,
                                pointDeltaX: x.points, pointDeltaY: y.points,
                                scrollPhase: phase, momentumPhase: momentum, flags: flags,
                                x: position.0, y: position.1)
    }
}

enum MacHover {
    // Screen Sharing can sample the cursor just before the destination
    // handles a move. Approach along the incoming path, then finish at the
    // exact target once the Mac has had time to update its cursor.
    static func approach(from: (UInt16, UInt16), to: (UInt16, UInt16)) -> (UInt16, UInt16)? {
        let dx = Int(from.0) - Int(to.0), dy = Int(from.1) - Int(to.1)
        guard max(abs(dx), abs(dy)) > 1 else { return nil }
        if abs(dx) >= abs(dy) {
            return (UInt16(Int(to.0) + dx.signum()), to.1)
        }
        return (to.0, UInt16(Int(to.1) + dy.signum()))
    }
}

final class Canvas: NSView {
    let session: VNCSession
    private let viewer: (any CanvasClipboardHost)?
    private var clipboard: VNCClipboardSynchronizer? { viewer?.clipboard }
    private let linux: Bool
    var observe = false {
        didSet {
            guard observe != oldValue else { return }
            if observe { releaseInput() }
            refreshCursor()
        }
    }
    private var video = false
    private var signalMotion: (() -> Void)?
    private var screenCursor: NSCursor = .arrow
    private var appliedCursor: NSCursor?
    private var hoverFinish: Task<Void, Never>?
    private var arrowKey: String?
    private var alwaysShowArrow = false
    private var mask: UInt8 = 0
    private var last = (UInt16(0), UInt16(0))
    private var wheel = RemoteWheel()
    private var wheelKey: String?
    private var wheelSpeed = 1
    private var scrollingGesture = false
    private var keys: [UInt16:UInt32] = [:]
    private var focusObservers = [NSObjectProtocol]()
    private var wakeObservers = [NSObjectProtocol]()
    // On Linux a bare Super release can open the shell overview. Defer it
    // until we can distinguish a remote Super chord from a local ⌘C or ⌘V.
    private var pendingSuper = [UInt16: UInt32]()
    private var usedSuper = Set<UInt16>()
    private var tracking: NSTrackingArea?
    override var acceptsFirstResponder: Bool { true }
    private init(session: VNCSession, linux: Bool, viewer: (any CanvasClipboardHost)?) {
        self.viewer = viewer
        self.session = session
        self.linux = linux
        super.init(frame: .zero)
        wantsLayer = true
        layer?.backgroundColor = NSColor.black.cgColor
        layer?.addSublayer(session.standardFramebufferRenderer.containerLayer)
        session.videoBandRenderer.containerLayer.isHidden = true
        layer?.addSublayer(session.videoBandRenderer.containerLayer)
        setAccessibilityElement(true)
        setAccessibilityLabel("Remote screen")
        setAccessibilityRole(.image)
        observeCursor()
    }
    required init?(coder: NSCoder) { nil }
    deinit {
        for observer in focusObservers { NotificationCenter.default.removeObserver(observer) }
        for observer in wakeObservers { workspaceCenter.removeObserver(observer) }
    }
    private let workspaceCenter = NSWorkspace.shared.notificationCenter

    private func attachDisplayLayers() {
        guard let layer, window != nil else { return }
        let standard = session.standardFramebufferRenderer.containerLayer
        let media = session.videoBandRenderer.containerLayer
        guard standard.superlayer !== layer || media.superlayer !== layer else { return }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        if standard.superlayer !== layer { layer.addSublayer(standard) }
        if media.superlayer !== layer { layer.addSublayer(media) }
        standard.isHidden = video
        media.isHidden = !video
        CATransaction.commit()
    }

    private func updateDisplayVisibility(woke: Bool = false) {
        guard let window else { return }
        // AppKit can report inactive tabs as visible windows. Stream only
        // the selected tab on each display, including a visible non-key one.
        let selected = window.tabGroup?.selectedWindow.map { $0 === window } ?? true
        let visible = selected && !window.isMiniaturized && !isHiddenOrHasHiddenAncestor
            && (window.occlusionState.contains(.visible) || window.isKeyWindow)
        if visible {
            attachDisplayLayers()
            needsLayout = true
        }
        session.setDisplayVisibility(visible, focused: window.isKeyWindow && NSApp.isActive)
        if visible && woke { session.displayDidResume() }
    }

    override func viewDidUnhide() {
        super.viewDidUnhide()
        updateDisplayVisibility()
    }

    override func viewDidHide() {
        super.viewDidHide()
        updateDisplayVisibility()
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        endHover()
        for observer in focusObservers { NotificationCenter.default.removeObserver(observer) }
        focusObservers.removeAll()
        for observer in wakeObservers { workspaceCenter.removeObserver(observer) }
        wakeObservers.removeAll()
        viewer?.participateInClipboard(window?.isKeyWindow == true && window?.firstResponder === self)
        clipboard?.setHostFocused(window?.firstResponder === self)
        clipboard?.setHostWindowActive(window?.isKeyWindow == true)
        guard let window else {
            if let layer, session.standardFramebufferRenderer.containerLayer.superlayer === layer {
                session.setDisplayVisibility(false, focused: false)
            }
            releaseInput()
            return
        }
        window.makeFirstResponder(self)
        updateDisplayVisibility()
        for name in [NSWorkspace.didWakeNotification, NSWorkspace.screensDidWakeNotification] {
            wakeObservers.append(workspaceCenter.addObserver(
                forName: name, object: nil, queue: .main
            ) { [weak self] _ in
                MainActor.assumeIsolated { self?.updateDisplayVisibility(woke: true) }
            })
        }
        for name in [NSWindow.didChangeOcclusionStateNotification,
                     NSWindow.didMiniaturizeNotification, NSWindow.didDeminiaturizeNotification,
                     NSApplication.didBecomeActiveNotification, NSApplication.didResignActiveNotification] {
            let applicationEvent = name == NSApplication.didBecomeActiveNotification
                || name == NSApplication.didResignActiveNotification
            let source: AnyObject? = applicationEvent ? NSApp as AnyObject? : window
            focusObservers.append(NotificationCenter.default.addObserver(
                forName: name, object: source, queue: .main
            ) { [weak self] _ in
                MainActor.assumeIsolated { self?.updateDisplayVisibility() }
            })
        }
        focusObservers.append(NotificationCenter.default.addObserver(
            forName: NSApplication.didResignActiveNotification, object: NSApp, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.endHover() }
        })
        for name in [NSWindow.didBecomeKeyNotification, NSWindow.didResignKeyNotification] {
            let observedWindow = name == NSWindow.didBecomeKeyNotification ? nil : window
            let observer = NotificationCenter.default.addObserver(forName: name, object: observedWindow, queue: .main) { [weak self] note in
                MainActor.assumeIsolated {
                    guard let self else { return }
                    let active = note.name == NSWindow.didBecomeKeyNotification
                    self.updateDisplayVisibility()
                    if active {
                        let ownWindow = note.object as? NSWindow === self.window
                        #if !SWIFT_PACKAGE
                        if ownWindow { self.restoreRemoteScreenFocusIfUnclaimed() }
                        #endif
                        if ownWindow { self.refreshCursor() } else { self.releaseCursor() }
                        // A different app window took focus. Stop sharing so a
                        // later tab switch cannot upload an earlier host copy.
                        self.viewer?.participateInClipboard(ownWindow && self.window?.firstResponder === self)
                        self.clipboard?.setHostWindowActive(ownWindow)
                    } else {
                        self.clipboard?.setHostWindowActive(false)
                        self.viewer?.clipboardWindowResigned()
                        self.releaseInput()
                    }
                }
            }
            focusObservers.append(observer)
        }
    }
    func configure(video: Bool) {
        if self.video != video {
            endHover()
            self.video = video
            CATransaction.begin(); CATransaction.setDisableActions(true)
            session.standardFramebufferRenderer.containerLayer.isHidden = video
            session.videoBandRenderer.containerLayer.isHidden = !video
            CATransaction.commit()
            needsLayout = true
        }
    }

    // Cursor replies are independent of framebuffer updates. Subscribe on the
    // canvas itself and read the new shape after the session finishes setting it.
    private func observeCursor() {
        let (cursor, hidden) = withObservationTracking {
            (session.remoteCursor, session.remoteCursorPresence == .hidden)
        } onChange: { [weak self] in
            Task { @MainActor [weak self] in self?.observeCursor() }
        }
        // GNOME can send an empty cursor mask while the Mac is responsible
        // for drawing the pointer. Keep a visible arrow until the next shape.
        if linux && hidden {
            screenCursor = .arrow
        } else if hidden {
            let clear = NSImage(size: NSSize(width: 1, height: 1), flipped: false) { _ in true }
            screenCursor = NSCursor(image: clear, hotSpot: .zero)
        } else if let cursor {
            let image = NSImage(cgImage: cursor.image, size: NSSize(width: cursor.image.width, height: cursor.image.height))
            screenCursor = NSCursor(image: image, hotSpot: CGPoint(x: cursor.hotspotX, y: cursor.hotspotY))
        } else { screenCursor = .arrow }
        refreshCursor()
    }

    private var displayRect: CGRect {
        video ? session.videoBandRenderer.containerLayer.frame : session.standardFramebufferRenderer.containerLayer.frame
    }
    private func releaseCursor() {
        // Do not overwrite a cursor that another view has already installed.
        if let appliedCursor, NSCursor.current === appliedCursor { NSCursor.arrow.set() }
        appliedCursor = nil
    }
    private func refreshCursor(at location: NSPoint? = nil) {
        guard let window, window.isKeyWindow, NSApp.isActive, !isHiddenOrHasHiddenAncestor else {
            releaseCursor()
            return
        }
        let point = convert(location ?? window.mouseLocationOutsideOfEventStream, from: nil)
        guard visibleRect.contains(point) else {
            releaseCursor()
            return
        }
        let remote = !observe && session.connectionState.isConnected && displayRect.contains(point)
        // Keep receiving remote shapes so switching back takes effect immediately.
        let cursor: NSCursor = remote && !alwaysShowArrow ? screenCursor : .arrow
        if NSCursor.current !== cursor { cursor.set() }
        appliedCursor = remote ? cursor : nil
    }
    override func cursorUpdate(with event: NSEvent) { refreshCursor(at: event.locationInWindow) }
    override func mouseEntered(with event: NSEvent) {
        refreshCursor(at: event.locationInWindow)
        movePointer(event)
    }
    override func mouseExited(with event: NSEvent) {
        endHover()
        releaseCursor()
    }
    override func layout() {
        super.layout()
        attachDisplayLayers()
        let scale = window?.backingScaleFactor ?? 1
        if video {
            session.updateRemoteDisplaySize(viewSize: bounds.size, displayScale: scale)
            session.videoBandRenderer.setPixelScale(scale)
            session.videoBandRenderer.setViewBounds(bounds)
        } else {
            session.standardFramebufferRenderer.setPixelScale(scale)
            session.standardFramebufferRenderer.setViewBounds(bounds)
        }
        refreshCursor()
    }
    override func viewDidChangeBackingProperties() {
        super.viewDidChangeBackingProperties()
        needsLayout = true
    }
    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let tracking { removeTrackingArea(tracking) }
        let area = NSTrackingArea(rect: .zero, options: [.inVisibleRect, .activeInKeyWindow, .mouseMoved,
                                  .mouseEnteredAndExited, .cursorUpdate, .enabledDuringMouseDrag], owner: self)
        addTrackingArea(area); tracking = area
    }
    func releaseInput() {
        endHover()
        releaseCursor()
        finishScroll()
        viewer?.cancelClipboardTransfer()
        pendingSuper.removeAll()
        usedSuper.removeAll()
        for key in keys.values { session.sendKeyEvent(downFlag: false, key: key) }
        keys.removeAll()
        if mask != 0 { mask = 0; send() }
    }
    override func becomeFirstResponder() -> Bool {
        let accepted = super.becomeFirstResponder()
        if accepted {
            viewer?.participateInClipboard(window?.isKeyWindow == true)
            clipboard?.setHostFocused(true)
        }
        return accepted
    }
    override func resignFirstResponder() -> Bool {
        let resigned = super.resignFirstResponder()
        if resigned {
            releaseInput()
            viewer?.participateInClipboard(false)
            clipboard?.setHostFocused(false)
        }
        return resigned
    }
    private func send(extra: UInt8 = 0) { session.sendPointerEvent(buttonMask: mask | extra, x: last.0, y: last.1) }
    private func endHover(finish: Bool = false) {
        guard let hoverFinish else { return }
        hoverFinish.cancel()
        self.hoverFinish = nil
        if finish && !observe && mask == 0 && session.connectionState.isConnected { send() }
    }

    private func movePointer(_ event: NSEvent) {
        let previous = last
        guard locate(event, clamp: mask != 0) else { endHover(); return }
        if mask != 0 && last != previous { signalMotion?() }
        guard !linux, !video, !alwaysShowArrow, mask == 0, !scrollingGesture,
              event.type == .mouseMoved || event.type == .mouseEntered,
              NSEvent.pressedMouseButtons == 0,
              event.modifierFlags.intersection([.command, .option, .control, .shift]).isEmpty,
              session.connectionState.isConnected, session.activeCursorRendering == .client,
              session.getDiagnostics().clientVersion?.isApple == true,
              let window else {
            endHover()
            send()
            return
        }
        // Repeated entered/moved events at the same pixel must not cut
        // short the settling interval or keep restarting it.
        if previous == last && hoverFinish != nil { return }
        endHover()
        guard let near = MacHover.approach(from: previous, to: last) else { send(); return }
        let target = last, frame = displayRect
        let width = session.framebufferWidth, height = session.framebufferHeight
        session.sendPointerEvent(buttonMask: 0, x: near.0, y: near.1)
        hoverFinish = Task { @MainActor [weak self, weak window] in
            do { try await Task.sleep(for: .milliseconds(42)) } catch { return }
            guard !Task.isCancelled, let self else { return }
            self.hoverFinish = nil
            guard let window, self.window === window, !window.isMiniaturized,
                  !self.isHiddenOrHasHiddenAncestor, self.displayRect == frame,
                  self.session.framebufferWidth == width, self.session.framebufferHeight == height,
                  self.session.connectionState.isConnected, self.last == target,
                  !self.observe, self.mask == 0, NSEvent.pressedMouseButtons == 0 else { return }
            self.send()
        }
    }

    private func locate(_ event: NSEvent, clamp: Bool = false) -> Bool {
        let w = CGFloat(session.framebufferWidth), h = CGFloat(session.framebufferHeight)
        guard !observe, w > 0, h > 0 else { return false }
        let display = displayRect
        guard display.width > 0, display.height > 0 else { return false }
        let point = convert(event.locationInWindow, from: nil)
        let x = (point.x-display.minX)*w/display.width
        let y = (display.maxY-point.y)*h/display.height
        guard clamp || (x >= 0 && y >= 0 && x < w && y < h) else { return false }
        last = (UInt16(clamping: Int(max(0,min(w-1,x)))), UInt16(clamping: Int(max(0,min(h-1,y)))))
        return true
    }
    private func button(_ event: NSEvent, _ bit: UInt8, _ down: Bool) {
        endHover()
        if down { viewer?.cancelClipboardTransfer(); window?.makeFirstResponder(self) }
        guard locate(event, clamp: mask != 0) else { return }
        if down { forwardPendingSuper() }
        if down { mask |= bit } else { mask &= ~bit }
        send()
    }
    override func mouseDown(with e: NSEvent) { button(e,1,true) }
    override func mouseUp(with e: NSEvent) { button(e,1,false) }
    override func rightMouseDown(with e: NSEvent) { button(e,4,true) }
    override func rightMouseUp(with e: NSEvent) { button(e,4,false) }
    override func otherMouseDown(with e: NSEvent) { if e.buttonNumber == 2 { button(e,2,true) } }
    override func otherMouseUp(with e: NSEvent) { if e.buttonNumber == 2 { button(e,2,false) } }
    override func mouseMoved(with e: NSEvent) {
        refreshCursor(at: e.locationInWindow)
        movePointer(e)
    }
    override func mouseDragged(with e: NSEvent) { mouseMoved(with: e) }
    override func rightMouseDragged(with e: NSEvent) { mouseMoved(with: e) }
    override func otherMouseDragged(with e: NSEvent) { mouseMoved(with: e) }
    private func finishScroll() {
        wheel = RemoteWheel()
        if scrollingGesture {
            session.sendScrollEvent(.init(scrollPhase: .cancelled, flags: .continuous, x: last.0, y: last.1))
            session.sendGestureEvent(.init(kind: .ended, x: last.0, y: last.1))
            scrollingGesture = false
        }
    }
    override func scrollWheel(with e: NSEvent) {
        endHover()
        guard session.connectionState.isConnected, locate(e) else {
            finishScroll()
            return
        }
        if scrollingGesture && (e.phase.contains(.began) || !e.hasPreciseScrollingDeltas) { finishScroll() }
        let native = session.getDiagnostics().clientVersion?.isApple == true ||
            session.serverCapabilities?.supportsServerCommand(AppleServerCapabilities.preciseScrollCommand) == true
        let sample = wheel.sample(e, native: native, speed: wheelSpeed, at: last)
        if sample.deltaX != 0 || sample.deltaY != 0 || sample.pointDeltaX != 0 || sample.pointDeltaY != 0 {
            signalMotion?()
        }
        if !native {
            // The transport batches vertical clicks in one write and preserves
            // held buttons. Its conventional fallback omits the horizontal axis.
            if sample.deltaY != 0 { session.sendScrollEvent(sample) }
            for _ in 0..<abs(Int(sample.deltaX)) {
                send(extra: sample.deltaX > 0 ? 32 : 64)
                send()
            }
            return
        }
        let phase = sample.scrollPhase
        let mouse = phase.isEmpty && sample.momentumPhase == .none
        guard !mouse || sample.pointDeltaX != 0 || sample.pointDeltaY != 0 else { return }
        // Mac hit testing follows the pointer, even for a scroll with coordinates.
        if mouse || phase.contains(.began) { send() }
        if phase.contains(.began) {
            session.sendGestureEvent(.init(kind: .began, x: last.0, y: last.1))
            scrollingGesture = true
        }
        session.sendScrollEvent(sample)
        if scrollingGesture && !phase.intersection([.ended, .cancelled]).isEmpty {
            session.sendGestureEvent(.init(kind: .ended, x: last.0, y: last.1))
            scrollingGesture = false
        }
    }
    private static let specials: [UInt16:UInt32] = [36:0xff0d,76:0xff8d,48:0xff09,51:0xff08,53:0xff1b,117:0xffff,123:0xff51,124:0xff53,125:0xff54,126:0xff52,115:0xff50,119:0xff57,116:0xff55,121:0xff56,122:0xffbe,120:0xffbf,99:0xffc0,118:0xffc1,96:0xffc2,97:0xffc3,98:0xffc4,100:0xffc5,101:0xffc6,109:0xffc7,103:0xffc8,111:0xffc9]
    private var acceptsKeyboardInput: Bool {
        !observe && window?.isKeyWindow == true && window?.firstResponder === self
    }
    override func keyDown(with e: NSEvent) {
        guard acceptsKeyboardInput else { return }
        endHover(finish: true)
        let modifiers = e.modifierFlags.intersection([.command, .control, .shift, .option])
        if linux, let viewer, !viewer.usesNativeClipboard, viewer.shareClipboard,
           modifiers == .control || modifiers == [.control, .shift] {
            let character = e.charactersIgnoringModifiers?.lowercased()
            let copy = e.keyCode == 114 || (modifiers.contains(.shift) && character == "c")
            if copy || character == "v" {
                if !e.isARepeat { clipboardShortcut(paste: !copy, terminal: modifiers.contains(.shift)) }
                return
            }
        }
        if !e.isARepeat { viewer?.cancelClipboardTransfer() }
        forwardPendingSuper()
        if linux && (modifiers == .control || modifiers == [.control, .shift]),
           e.charactersIgnoringModifiers?.lowercased() == "v", let clipboard, clipboard.sharedClipboardEnabled {
            clipboard.sendClipboard()
        }
        let scalar = e.charactersIgnoringModifiers?.unicodeScalars.first?.value
        guard let key = Self.specials[e.keyCode] ?? scalar.map({ $0 < 256 ? $0 : $0 | 0x01000000 }) else { return }
        keys[e.keyCode] = key; session.sendKeyEvent(downFlag: true, key: key)
    }
    override func keyUp(with e: NSEvent) {
        if let key = keys.removeValue(forKey: e.keyCode) { session.sendKeyEvent(downFlag: false, key: key) }
    }
    override func flagsChanged(with e: NSEvent) {
        guard acceptsKeyboardInput else { return }
        endHover(finish: true)
        let map: [UInt16:(NSEvent.ModifierFlags,UInt32)] = [56:(.shift,0xffe1),60:(.shift,0xffe2),59:(.control,0xffe3),62:(.control,0xffe4),58:(.option,session.serverUsesAppleModifierConvention ? 0xffe7 : 0xffe9),61:(.option,session.serverUsesAppleModifierConvention ? 0xffe8 : 0xffea),55:(.command,0xffeb),54:(.command,0xffec)]
        guard let (flag,key) = map[e.keyCode] else { return }
        if linux, flag == .command {
            if let held = keys.removeValue(forKey: e.keyCode) {
                session.sendKeyEvent(downFlag: false, key: held)
            } else if pendingSuper.removeValue(forKey: e.keyCode) != nil {
                if usedSuper.remove(e.keyCode) == nil { tap(key) }
            } else if e.modifierFlags.contains(.command) {
                pendingSuper[e.keyCode] = key
            }
            return
        }
        let down = e.modifierFlags.contains(flag) && keys[e.keyCode] == nil
        if down { keys[e.keyCode] = key } else { keys.removeValue(forKey: e.keyCode) }
        session.sendKeyEvent(downFlag: down, key: key)
    }
    override func performKeyEquivalent(with e: NSEvent) -> Bool {
        guard acceptsKeyboardInput else {
            return super.performKeyEquivalent(with: e)
        }
        let modifiers = e.modifierFlags.intersection([.command, .control, .shift, .option])
        if modifiers == .command || (linux && modifiers == [.command, .shift]),
           let character = e.charactersIgnoringModifiers?.lowercased(), ["c", "v"].contains(character) {
            if !e.isARepeat {
                clipboardShortcut(paste: character == "v", terminal: modifiers.contains(.shift) || viewer?.terminalShortcuts == true)
            }
            return true
        }
        guard e.modifierFlags.contains(.command), !["w","q"].contains(e.charactersIgnoringModifiers?.lowercased() ?? "") else { return super.performKeyEquivalent(with: e) }
        keyDown(with: e); return true
    }

    @objc func paste(_ sender: Any?) { clipboardShortcut(paste: true, terminal: viewer?.terminalShortcuts == true) }
    @objc func copy(_ sender: Any?) { clipboardShortcut(paste: false, terminal: viewer?.terminalShortcuts == true) }

    private func tap(_ key: UInt32) {
        session.sendKeyEvent(downFlag: true, key: key)
        session.sendKeyEvent(downFlag: false, key: key)
    }

    private func forwardPendingSuper() {
        for (code, key) in pendingSuper {
            session.sendKeyEvent(downFlag: true, key: key)
            keys[code] = key
        }
        pendingSuper.removeAll()
        usedSuper.removeAll()
    }

    private func clipboardShortcut(paste: Bool, terminal: Bool = false) {
        guard acceptsKeyboardInput, session.connectionState.isConnected else { return }
        usedSuper.formUnion(pendingSuper.keys)
        if let viewer, viewer.shareClipboard,
           (linux && !viewer.usesNativeClipboard) || (paste && viewer.verifiesMacText) {
            viewer.transferClipboard(paste: paste) { [weak self] in
                self?.sendClipboardKeys(paste: paste, terminal: terminal)
            }
            return
        }
        if paste, let clipboard, clipboard.sharedClipboardEnabled { clipboard.sendClipboard() }
        sendClipboardKeys(paste: paste, terminal: terminal)
    }

    private func sendClipboardKeys(paste: Bool, terminal: Bool) {
        guard acceptsKeyboardInput, session.connectionState.isConnected else { return }
        let modifier: UInt32 = linux ? 0xffe3 : 0xffeb
        let held = Set(keys.values)
        let pressModifier = !held.contains(modifier) && !held.contains(modifier + 1)
        if pressModifier { session.sendKeyEvent(downFlag: true, key: modifier) }
        if linux {
            for (code, superKey) in keys.filter({ $0.key == 55 || $0.key == 54 }) {
                session.sendKeyEvent(downFlag: false, key: superKey)
                keys.removeValue(forKey: code)
                pendingSuper[code] = superKey
                usedSuper.insert(code)
            }
        }
        let pressShift = terminal && held.isDisjoint(with: [0xffe1, 0xffe2])
        if pressShift { session.sendKeyEvent(downFlag: true, key: 0xffe1) }
        // Ctrl+Insert copies in Linux editors without sending a terminal SIGINT.
        let key: UInt32 = paste ? 0x76 : (linux && !terminal ? 0xff63 : 0x63)
        tap(key)
        if pressShift { session.sendKeyEvent(downFlag: false, key: 0xffe1) }
        if pressModifier { session.sendKeyEvent(downFlag: false, key: modifier) }
    }
}
