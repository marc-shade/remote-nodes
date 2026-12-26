import AppKit

/// A Node View is an AppKit tab group. Each session keeps its own window,
/// content view, responder chain and connection for its entire lifetime.
@MainActor final class NodeViewTabs: NSObject, NSWindowDelegate {
    private struct Member {
        let id: UUID
        let kind: String?
        var placement: WindowPlacement?
        var fallback: Bool
    }

    private let defaults: UserDefaults
    private var members: [SessionWindow: Member] = [:]
    private var recent: [SessionWindow] = []
    private var unpresented: Set<SessionWindow> = []
    private var transitions: Set<SessionWindow> = []
    private var restoring: SessionWindow?
    private var afterExit: [SessionWindow: () -> Void] = [:]
    private var pendingSelection: SessionWindow?
    private var regroupTimer: Timer?
    private var arranging = false

    var shouldClose: ((SessionWindow) -> Bool)?
    var didClose: ((SessionWindow) -> Void)?
    var reportError: ((String) -> Void)?

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        super.init()
    }

    private func selected(_ window: SessionWindow) -> SessionWindow {
        window.tabGroup?.selectedWindow as? SessionWindow ?? window
    }

    private func tabs(_ window: SessionWindow) -> [SessionWindow] {
        let group = window.tabGroup?.windows.compactMap { $0 as? SessionWindow } ?? []
        return group.isEmpty ? [window] : group
    }

    private var hosts: [SessionWindow] {
        members.keys.filter { selected($0) === $0 }
    }

    private func onScreen(_ screen: NSScreen, excluding window: SessionWindow) -> SessionWindow? {
        hosts.first { $0 !== window && $0.screen == screen && !tabs($0).contains(window) }
    }

    func insert(_ window: SessionWindow, nodeID: UUID, kind: String?) {
        window.tabbingIdentifier = "RemoteNodes.Session"
        window.tab.title = window.title
        window.subtitle = "Node View"
        window.useWindowedDragBehavior()
        let fallback = WindowPlacement.restore(window, for: nodeID, kind: kind, defaults: defaults)
        members[window] = Member(id: nodeID, kind: kind, placement: nil, fallback: fallback)
        unpresented.insert(window)
        window.didDropWindow = { [weak self] item, screen, point, full in
            self?.move(item, to: screen, point: point, fullScreen: full)
        }
        window.regroup = { [weak self, weak window] in
            guard let self, let window else { return }
            self.remember(window, intentional: true)
            self.scheduleRegroup()
        }
        window.delegate = self
        show(window)
    }

    /// Routes from the widget, menus and launcher use this same entry point.
    /// A full-screen Space can finish switching after the next URL arrives.
    func show(_ window: SessionWindow) {
        guard members[window] != nil else { return }
        pendingSelection = window
        regroup()
    }

    private func present(_ window: SessionWindow) {
        if let group = window.tabGroup, group.windows.contains(where: { $0 === window }) {
            if group.isOverviewVisible { group.isOverviewVisible = false }
            if group.selectedWindow !== window { group.selectedWindow = window }
        }
        window.makeKeyAndOrderFront(nil)
        NSApp.activate()
    }

    private func join(_ item: SessionWindow, to host: SessionWindow) {
        guard item !== host, !tabs(host).contains(item) else { return }
        let placement = WindowPlacement.capture(host) ?? members[host]?.placement
        if host.isMiniaturized { host.deminiaturize(nil) }
        if item.isMiniaturized { item.deminiaturize(nil) }
        if let group = host.tabGroup {
            group.addWindow(item)
        } else {
            host.addTabbedWindow(item, ordered: .above)
        }
        if let placement { remember(placement, for: item) }
        updatePresentation(host)
    }

    func displaysChanged() { scheduleRegroup() }

    private func scheduleRegroup() {
        guard !arranging, regroupTimer == nil else { return }
        regroupTimer = Timer.scheduledTimer(withTimeInterval: 0.12, repeats: false) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.regroupTimer = nil
                self?.regroup()
            }
        }
    }

    /// Re-evaluate actual monitors after native tab drags, Space transitions
    /// and monitor changes. Never use the frame of an inactive tab as a host.
    func regroup() {
        guard !arranging, transitions.isEmpty, restoring == nil else { return }
        guard NSEvent.pressedMouseButtons == 0 else {
            scheduleRegroup()
            return
        }
        for window in members.keys where window.isDraggingSession { window.cancelInterruptedDrag() }
        arranging = true
        defer { arranging = false }
        // Deminiaturization restores the tab that was key when the group was
        // minimized. Select the requested tab only after that animation ends.
        if let requested = pendingSelection {
            let original = selected(requested)
            let destination = original.screen.flatMap { onScreen($0, excluding: requested) }
            if let mini = [original, destination].compactMap({ $0 }).first(where: { $0.isMiniaturized }) {
                restoring = mini
                mini.deminiaturize(nil)
                return
            }
        }
        var anchors: [NSScreen: SessionWindow] = [:]
        // Preserve an existing full-screen Space, then prefer an already
        // visible group over a session that has not yet been ordered in.
        let ordered = hosts.sorted { priority($0) > priority($1) }
        for w in ordered {
            guard let screen = w.screen ?? NSScreen.main else { continue }
            guard let anchor = anchors[screen] else {
                anchors[screen] = w
                if unpresented.contains(w) && w !== pendingSelection { w.orderFront(nil) }
                continue
            }
            if w.styleMask.contains(.fullScreen) {
                leaveFullScreen(w) { [weak self] in self?.regroup() }
                return
            }
            let keep = pendingSelection ?? NSApp.keyWindow as? SessionWindow
            for tab in tabs(w) where members[tab] != nil { join(tab, to: anchor) }
            if let keep, tabs(anchor).contains(keep) { anchor.tabGroup?.selectedWindow = keep }
        }
        if let requested = pendingSelection {
            pendingSelection = nil
            if members[requested] != nil { present(requested) }
        }
        unpresented.removeAll()
        for host in hosts {
            updatePresentation(host)
            remember(host)
        }
    }

    private func priority(_ window: SessionWindow) -> Int {
        if window.styleMask.contains(.fullScreen) { return 4 }
        if window.isKeyWindow { return 3 }
        if window.isVisible { return 2 }
        if window.isMiniaturized { return 1 }
        return 0
    }

    private func leaveFullScreen(_ window: SessionWindow, then: @escaping () -> Void) {
        afterExit[window] = then
        window.toggleFullScreen(nil)
    }

    func move(_ window: SessionWindow, to screen: NSScreen, point: CGPoint? = nil, fullScreen: Bool = false) {
        guard members[window] != nil, transitions.isEmpty, NSScreen.screens.contains(screen) else { return }
        let source = selected(window)
        let siblings = tabs(source).filter { $0 !== window }
        let previous = recent.last(where: siblings.contains) ?? siblings.first
        if source.styleMask.contains(.fullScreen) && previous == nil {
            leaveFullScreen(source) { [weak self, weak window] in
                guard let self, let window else { return }
                self.move(window, to: screen, point: point, fullScreen: fullScreen)
            }
            return
        }
        let target = onScreen(screen, excluding: window)
        let placement = members[window]?.placement ?? WindowPlacement.capture(source)
        members[window]?.fallback = false
        arranging = true
        // Transfer an inactive tab. Its siblings can then keep the existing
        // full-screen Space without exiting and animating back into it.
        if let previous, let group = source.tabGroup, group.windows.contains(previous) {
            group.selectedWindow = previous
        }
        if let target {
            join(window, to: target)
        } else {
            if let group = window.tabGroup, group.windows.count > 1 { group.removeWindow(window) }
            placement?.apply(to: window, on: screen)
            if let point {
                let r = CGRect(x: point.x - window.frame.width / 2, y: point.y - window.frame.height + 24,
                               width: window.frame.width, height: window.frame.height)
                window.setFrame(window.constrainFrameRect(r, to: screen), display: true)
            }
        }
        present(window)
        arranging = false
        remember(window, intentional: true)
        if target == nil && fullScreen && !window.styleMask.contains(.fullScreen) {
            window.toggleFullScreen(nil)
        }
        scheduleRegroup()
    }

    private func remember(_ placement: WindowPlacement, for window: SessionWindow) {
        guard let member = members[window], member.placement != placement else { return }
        members[window]?.placement = placement
        if !member.fallback { placement.save(for: member.id, kind: member.kind, defaults: defaults) }
    }

    private func remember(_ window: SessionWindow, intentional: Bool = false) {
        let host = selected(window)
        guard !host.isDraggingSession, !tabs(host).contains(where: transitions.contains),
              let placement = WindowPlacement.capture(host) else { return }
        for tab in tabs(host) {
            if intentional && members[tab]?.fallback == true {
                members[tab]?.fallback = false
                members[tab]?.placement = nil
            }
            remember(placement, for: tab)
        }
    }

    func saveAll() {
        for host in hosts { remember(host) }
    }

    private func updatePresentation(_ window: SessionWindow) {
        let full = selected(window).styleMask.contains(.fullScreen)
        for tab in tabs(window) { tab.fullDisplay = full }
    }

    func windowDidBecomeKey(_ notification: Notification) {
        guard let window = notification.object as? SessionWindow else { return }
        recent.removeAll { $0 === window }
        recent.append(window)
        updatePresentation(window)
        scheduleRegroup()
    }

    func windowDidMove(_ notification: Notification) {
        guard let window = notification.object as? SessionWindow, !window.isDraggingSession else { return }
        scheduleRegroup()
    }

    func windowDidChangeScreen(_ notification: Notification) { scheduleRegroup() }
    func windowDidDeminiaturize(_ notification: Notification) {
        if let w = notification.object as? SessionWindow, restoring === w {
            restoring = nil
            DispatchQueue.main.async { [weak self] in self?.regroup() }
        }
    }
    func windowDidEndLiveResize(_ notification: Notification) {
        if let window = notification.object as? SessionWindow { remember(window, intentional: true) }
    }

    func windowWillEnterFullScreen(_ notification: Notification) {
        guard let w = notification.object as? SessionWindow else { return }
        remember(w)
        transitions.insert(w)
    }
    func windowWillExitFullScreen(_ notification: Notification) {
        if let w = notification.object as? SessionWindow { transitions.insert(w) }
    }
    func windowDidEnterFullScreen(_ notification: Notification) {
        if let w = notification.object as? SessionWindow { finishTransition(w) }
    }
    func windowDidExitFullScreen(_ notification: Notification) {
        if let w = notification.object as? SessionWindow { finishTransition(w) }
    }
    func windowDidFailToEnterFullScreen(_ window: NSWindow) {
        if let w = window as? SessionWindow { finishTransition(w, failed: true) }
    }
    func windowDidFailToExitFullScreen(_ window: NSWindow) {
        if let w = window as? SessionWindow { finishTransition(w, failed: true) }
    }

    private func finishTransition(_ window: SessionWindow, failed: Bool = false) {
        transitions.remove(window)
        let completion = afterExit.removeValue(forKey: window)
        if !window.styleMask.contains(.fullScreen) { window.useWindowedDragBehavior() }
        updatePresentation(window)
        if failed {
            reportError?("macOS could not change full screen for \(window.title).")
        } else if let completion {
            DispatchQueue.main.async { completion() }
        }
        scheduleRegroup()
    }

    func windowShouldClose(_ sender: NSWindow) -> Bool {
        guard let window = sender as? SessionWindow else { return false }
        return shouldClose?(window) ?? true
    }
    func windowWillClose(_ notification: Notification) {
        guard let w = notification.object as? SessionWindow, members[w] != nil else { return }
        remember(w)
        transitions.remove(w)
        afterExit.removeValue(forKey: w)
        if pendingSelection === w { pendingSelection = nil }
        if restoring === w { restoring = nil }
        members.removeValue(forKey: w)
        unpresented.remove(w)
        recent.removeAll { $0 === w }
        didClose?(w)
        scheduleRegroup()
    }
}
