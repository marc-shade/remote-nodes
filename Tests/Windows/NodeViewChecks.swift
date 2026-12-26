import AppKit

/// Standalone AppKit integration test. Only local windows and controls are
/// linked. No session initializer, network, pasteboard or input posting.
@main @MainActor enum NodeViewChecks {
    struct Failure: Error, CustomStringConvertible {
        let description: String
        init(_ message: String) { description = message }
    }
    static var checkCount = 0
    static var windows = [NSWindow]()
    static let suite = "RemoteNodes.NodeViewTests." + UUID().uuidString
    static let defaults = UserDefaults(suiteName: suite)!
    static let views = NodeViewTabs(defaults: defaults)

    static func log(_ message: String) {
        FileHandle.standardOutput.write(Data((message + "\n").utf8))
    }
    static func check(_ condition: Bool, _ name: String) throws {
        guard condition else { throw Failure(name) }
        checkCount += 1
        log("PASS " + name)
    }

    static func idle(_ seconds: Double) -> Bool {
        guard let session = CGSessionCopyCurrentDictionary() as? [String: Any],
              session["kCGSSessionOnConsoleKey"] as? Bool == true,
              session["CGSSessionScreenIsLocked"] as? Bool != true else { return false }
        let types: [CGEventType] = [.keyDown, .keyUp, .flagsChanged, .leftMouseDown, .leftMouseUp,
                                    .rightMouseDown, .rightMouseUp, .mouseMoved, .leftMouseDragged,
                                    .rightMouseDragged, .otherMouseDown, .otherMouseUp, .otherMouseDragged,
                                    .scrollWheel, .tabletPointer, .tabletProximity]
        return [CGEventSourceStateID.hidSystemState, .combinedSessionState].allSatisfy { source in
            types.allSatisfy {
                let age = CGEventSource.secondsSinceLastEventType(source, eventType: $0)
                return age.isFinite && age >= seconds
            }
        }
    }

    static func wait(_ seconds: Double = 0.28) async throws {
        let end = ProcessInfo.processInfo.systemUptime + seconds
        repeat {
            guard idle(1.5) else { throw Failure("interrupted by input or lock") }
            try await Task.sleep(for: .milliseconds(40))
        } while ProcessInfo.processInfo.systemUptime < end
        guard idle(1.5) else { throw Failure("interrupted by input or lock") }
    }

    static func session(_ title: String, screen: NSScreen, id: UUID = UUID(), kind: String? = nil) -> SessionWindow {
        let window = SessionWindow.make(title: title, on: screen)
        let field = NSTextField(labelWithString: title)
        field.alignment = .center
        field.font = .systemFont(ofSize: 24, weight: .medium)
        field.frame = NSRect(x: 0, y: 196, width: 700, height: 44)
        field.autoresizingMask = [.width, .minYMargin, .maxYMargin]
        window.contentView?.addSubview(field)
        let control = NSButton(title: "Local window check", target: nil, action: nil)
        control.frame = NSRect(x: 255, y: 132, width: 190, height: 30)
        window.contentView?.addSubview(control)
        window.initialFirstResponder = control
        windows.append(window)
        log("START \(title) target \(NSScreen.screens.firstIndex(of: screen) ?? -1) actual \(window.screen.flatMap { NSScreen.screens.firstIndex(of: $0) } ?? -1) frame \(window.frame)")
        views.insert(window, nodeID: id, kind: kind)
        log("INSERT \(title) actual \(window.screen.flatMap { NSScreen.screens.firstIndex(of: $0) } ?? -1) frame \(window.frame)")
        return window
    }

    static func grouped(_ expected: [SessionWindow], selected: SessionWindow) -> Bool {
        guard let group = selected.tabGroup, group.selectedWindow === selected, group.isTabBarVisible,
              group.windows.count == expected.count else { return false }
        return expected.allSatisfy { w in w.tabGroup === group && group.windows.contains(where: { $0 === w }) }
    }

    static func front(_ w: SessionWindow) -> Bool {
        NSApp.isActive && w.isVisible && w.isKeyWindow && NSApp.keyWindow === w && !w.isMiniaturized
    }

    static func shortcut(_ w: SessionWindow, _ modifiers: NSEvent.ModifierFlags) throws {
        guard let down = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: modifiers,
                                          timestamp: ProcessInfo.processInfo.systemUptime,
                                          windowNumber: w.windowNumber, context: nil, characters: "\t",
                                          charactersIgnoringModifiers: "\t", isARepeat: false, keyCode: 48),
              w.performKeyEquivalent(with: down) else { throw Failure("tab keyboard command") }
    }

    static func run() async throws {
        guard let first = NSScreen.screens.first else { throw Failure("no desktop") }
        let otherScreen = NSScreen.screens.dropFirst().sorted { $0.frame.height > $1.frame.height }.first
        var closed = [String]()
        var errors = [String]()
        views.didClose = { closed.append($0.title) }
        views.reportError = { errors.append($0) }
        let list = NSWindow(contentRect: CGRect(x: first.visibleFrame.minX + 15, y: first.visibleFrame.minY + 45,
                                                width: 440, height: 320), styleMask: [.titled, .closable, .resizable],
                            backing: .buffered, defer: false)
        list.isReleasedWhenClosed = false
        list.tabbingMode = .disallowed
        list.title = "All Computers · window check"
        windows.append(list)
        list.makeKeyAndOrderFront(nil)
        let identity = UUID()
        let a = session("Desktop A", screen: first, id: identity)
        let aContents = a.contentView
        try await wait()
        try check(front(a) && a.screen == first, "first desktop on requested screen")
        let b = session("Desktop B", screen: first)
        try await wait()
        try check(grouped([a,b], selected: b) && front(b), "two desktop sessions in one Node View")
        try check(list.isVisible && list.tabGroup !== b.tabGroup, "launcher stays separate")
        views.show(a)
        try await wait()
        try check(grouped([a,b], selected: a) && front(a) && a.contentView === aContents,
                  "route to existing first tab with original content")
        try shortcut(a, .control)
        try await wait()
        try check(front(b), "Control-Tab selects sibling")
        try shortcut(b, [.control, .shift])
        try await wait()
        try check(front(a), "Control-Shift-Tab returns")
        a.miniaturize(nil)
        try await wait(0.8)
        try check(a.isMiniaturized, "minimize the group")
        views.show(b)
        try await wait(0.9)
        try check(grouped([a,b], selected: b) && front(b), "reveal a hidden tab of a minimized group")
        b.toggleFullScreen(nil)
        try await wait(1.5)
        try check(b.styleMask.contains(.fullScreen) && front(b), "enter native full screen")
        views.show(a)
        try await wait(0.5)
        try check(a.styleMask.contains(.fullScreen) && grouped([a,b], selected: a) && front(a),
                  "select existing desktop inside full screen")
        let t = session("Desktop A · Terminal", screen: first, id: identity, kind: "terminal")
        try await wait(0.6)
        try check(front(t) && t.styleMask.contains(.fullScreen) && grouped([a,b,t], selected: t),
                  "open another session type directly in full screen")
        let r = session("Desktop C · Current Desktop", screen: first, kind: "rdp")
        try await wait(0.6)
        try check(front(r) && r.styleMask.contains(.fullScreen) && grouped([a,b,t,r], selected: r),
                  "new RDP tab shares the full-screen group")
        views.shouldClose = { $0 !== t }
        views.show(t)
        try await wait()
        t.performClose(nil)
        try await wait()
        try check(closed.isEmpty && grouped([a,b,t,r], selected: t), "temporary shell close can be cancelled")
        views.shouldClose = { _ in true }
        t.performClose(nil)
        try await wait()
        try check(closed == [t.title] && a.tabGroup?.windows.count == 3 && a.contentView === aContents,
                  "close only the selected tab")
        views.show(a)
        try await wait()
        a.toggleFullScreen(nil)
        views.show(b)
        try await wait(1.6)
        try check(front(b) && !b.styleMask.contains(.fullScreen) && grouped([a,b,r], selected: b),
                  "route during full-screen exit selects requested tab")
        if let second = otherScreen {
            let c = session("Desktop D", screen: second)
            try await wait(0.4)
            try check(front(c) && c.screen == second && c.tabGroup !== b.tabGroup
                      && grouped([a,b,r], selected: b), "second display has its own Node View")
            views.move(a, to: second)
            try await wait(0.6)
            try check(grouped([a,c], selected: a) && front(a) && a.screen == second && b.screen == first
                      && b.tabGroup?.windows.count == 2, "move a tab into an occupied display")
            views.show(c)
            try await wait()
            views.show(a)
            try await wait()
            try check(front(a) && a.contentView === aContents && grouped([a,c], selected: a),
                      "original content remains attached on second display")
            views.saveAll()
            a.performClose(nil)
            try await wait()
            let reopened = session("Desktop A", screen: first, id: identity)
            try await wait()
            try check(grouped([reopened,c], selected: reopened) && reopened.screen == second,
                      "reopen moved tab on saved display")
            let shell = session("Desktop A · Terminal", screen: second, id: identity, kind: "terminal")
            try await wait()
            try check(shell.screen == first && grouped([b,r,shell], selected: shell),
                      "independent position for another session kind")
            views.move(shell, to: second)
            try await wait()
            try check(grouped([c,reopened,shell], selected: shell) && front(shell) && grouped([b,r], selected: b),
                      "move active tab without moving its siblings")
            views.displaysChanged()
            try await wait()
            try check(grouped([c,reopened,shell], selected: shell) && grouped([b,r], selected: b),
                      "display notification preserves separate groups")
            for item in [b, c, r, shell, c, b, reopened, r] { views.show(item) }
            try await wait(0.5)
            try check(front(r) && grouped([b,r], selected: r) && grouped([c,reopened,shell], selected: reopened),
                      "rapid requests select the last destination per display")
            r.toggleFullScreen(nil)
            try await wait(1.5)
            try check(r.fullDisplay && b.fullDisplay && !c.fullDisplay, "full-screen state belongs only to the group")
            views.move(reopened, to: first)
            try await wait(0.6)
            try check(grouped([b,r,reopened], selected: reopened) && front(reopened) && reopened.fullDisplay
                      && c.tabGroup?.windows.count == 2, "move a tab into another full-screen group")
            views.move(reopened, to: second)
            try await wait(3.4)
            try check(grouped([c,reopened,shell], selected: reopened) && reopened.screen == second
                      && !reopened.fullDisplay && r.fullDisplay && b.fullDisplay && r.tabGroup?.windows.count == 2,
                      "move out of a full-screen group and keep its siblings full screen")
            views.show(r)
            try await wait(0.6)
            r.toggleFullScreen(nil)
            try await wait(1.6)
            try check(front(r) && !r.fullDisplay && !b.fullDisplay && grouped([b,r], selected: r),
                      "return to windowed mode after a transfer")
            views.show(c)
            try await wait()
            c.moveTabToNewWindow(nil)
            try await wait(0.9)
            try check(grouped([c,reopened,shell], selected: c) && front(c) && c.screen == second,
                      "a detached tab on the same display rejoins its Node View")
            views.show(b)
            try await wait()
            b.miniaturize(nil)
            try await wait(0.8)
            let added = session("Desktop E", screen: first)
            try await wait(1.2)
            try check(grouped([added,b,r], selected: added) && front(added), "new session enters a minimized group")
            views.show(r)
            try await wait()
            r.toggleFullScreen(nil)
            views.show(added)
            views.show(b)
            try await wait(1.7)
            try check(grouped([added,b,r], selected: b) && front(b) && b.fullDisplay,
                      "last request wins during full-screen entry")
            b.toggleFullScreen(nil)
            try await wait(1.5)
            try check(b.contentView?.window === b && b.isKeyWindow && !r.isKeyWindow && !added.isKeyWindow,
                      "only the selected tab owns keyboard focus")
        } else {
            log("SKIP second display unavailable")
        }
        try check(errors.isEmpty, "no presentation errors")
    }

    static func main() {
        guard idle(15) else { log("SKIP wait for idle, unlocked Mac"); exit(75) }
        if CommandLine.arguments.contains("--check-idle") { return }
        if CommandLine.arguments.contains("--launch") {
            do { try launch() }
            catch { log("STOP \(error)"); exit(1) }
            return
        }
        let app = NSApplication.shared
        NSWindow.allowsAutomaticWindowTabbing = false
        app.setActivationPolicy(.regular)
        Task { @MainActor in
            var status: Int32 = 0
            do {
                try await wait(0.1)
                for _ in 0..<30 where !app.isActive {
                    _ = NSRunningApplication.current.activate(options: [])
                    try await wait(0.08)
                }
                guard app.isActive else { throw Failure("test app could not take focus") }
                try await run()
                log("PASS \(checkCount) Node View checks")
            } catch {
                log("STOP \(error)")
                log("STATE active \(app.isActive) displays \(NSScreen.screens.count)")
                for w in windows {
                    let display = w.screen.flatMap { NSScreen.screens.firstIndex(of: $0) } ?? -1
                    let count = w.tabGroup?.windows.count ?? 0
                    log("STATE \(w.title) display \(display) visible \(w.isVisible) key \(w.isKeyWindow) full \(w.styleMask.contains(.fullScreen)) mini \(w.isMiniaturized) tabs \(count) selected \(w.tabGroup?.selectedWindow === w)")
                }
                status = idle(1.5) ? 1 : 75
            }
            for window in windows.reversed() {
                window.delegate = nil
                if window.isVisible || window.isMiniaturized || window.tabGroup != nil { window.orderOut(nil) }
            }
            defaults.removePersistentDomain(forName: suite)
            exit(status)
        }
        app.run()
    }

    /// Launch via Launch Services so a real window becomes key. The parent
    /// process observes completion and restores focus only if the Mac stayed idle.
    private static func launch() throws {
        let bundle = Bundle.main.bundleURL
        guard bundle.pathExtension == "app",
              Bundle.main.bundleIdentifier == "org.remotenodes.tests.view",
              let previous = NSWorkspace.shared.frontmostApplication else { throw Failure("test bundle") }
        let report = bundle.deletingLastPathComponent().appendingPathComponent("results.txt")
        guard !FileManager.default.fileExists(atPath: report.path) else { throw Failure("use a fresh test directory") }
        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: "/usr/bin/open")
        #if arch(arm64)
        let architecture = "arm64"
        #else
        let architecture = "x86_64"
        #endif
        proc.arguments = ["-W", "-n", "--arch", architecture, "--stdout", report.path, bundle.path]
        guard previous.isActive && idle(15) else { exit(75) }
        try proc.run()
        proc.waitUntilExit()
        if idle(1.5) && !previous.isTerminated && !previous.isHidden && !previous.isActive {
            _ = previous.activate(options: [])
            RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.4))
        }
        let result = try String(contentsOf: report, encoding: .utf8)
        log(result)
        if !idle(1.5) || result.contains("interrupted by input") || result.hasPrefix("SKIP") { exit(75) }
        guard proc.terminationStatus == 0, result.hasSuffix(" Node View checks\n"), previous.isActive else {
            throw Failure("window checks or focus restoration failed")
        }
        log("PASS previous application restored after \(architecture) checks")
    }
}
