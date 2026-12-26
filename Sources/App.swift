import AppKit
import SwiftUI
import WidgetKit

struct LauncherError: LocalizedError {
    let message: String
    init(_ message: String) { self.message = message }
    var errorDescription: String? { message }
}

@MainActor final class NodeStore: ObservableObject {
    @Published var catalog = Catalog(nodes: [])
    @Published var sheet: NodeSheet?
    @Published var search = ""
    @Published var error: String?
    @Published var categoryEditor: CategoryEditorRequest?
    @Published var revealCategory: String?
    var clearSearchField: (() -> Void)?
    var hasOpenSession: ((UUID) -> Bool)?
    private let catalogFile: URL?
    #if !RN_LOCAL_INSTALL
    private let requestReload: (String) -> Void
    #endif
    private var writable = true
    init(catalogFile: URL? = nil, requestReload: ((String) -> Void)? = nil) {
        self.catalogFile = catalogFile
        #if !RN_LOCAL_INSTALL
        self.requestReload = requestReload ?? { WidgetCenter.shared.reloadTimelines(ofKind: $0) }
        #endif
        do { catalog = try Catalog.read(from: catalogFile) }
        catch let e as CocoaError where e.code == .fileReadNoSuchFile { catalog = Catalog(nodes: []) }
        catch { writable = false; self.error = "Could not read the computer list. \(error.localizedDescription)" }
    }
    func clearSearch() {
        search = ""
        clearSearchField?()
    }
    func publish(_ next: Catalog) throws {
        guard writable else { throw LauncherError("Repair the unreadable catalog before saving changes.") }
        var copy = next
        copy.page = copy.currentWidgetPage
        if copy.arrangement != nil { copy.arrangement = copy.computerArrangement }
        #if RN_LOCAL_INSTALL
        try copy.save(to: catalogFile)
        catalog = copy
        #else
        // Reconcile the inactive custom order too. New computers append and
        // removed computers cannot reappear when switching back to Custom.
        if copy.widgetLayout != nil { copy.widgetLayout = copy.resolvedWidgetLayout }
        let computersChanged = copy.nodes != catalog.nodes
        let widgetChanged = computersChanged || copy.page != catalog.page ||
            copy.resolvedWidgetLayout.mode != catalog.resolvedWidgetLayout.mode ||
            copy.widgetNodes != catalog.widgetNodes
        try copy.save(to: catalogFile)
        catalog = copy
        if widgetChanged { requestReload("RemoteNodes") }
        if computersChanged { requestReload("RemoteNodesFavorite") }
        #endif
    }

    func saveWidgetLayout(_ draft: WidgetLayout) throws {
        var next = catalog
        next.widgetLayout = draft.reconciled(with: next.nodes)
        guard next.widgetLayout != catalog.resolvedWidgetLayout else { return }
        try publish(next)
    }

    func changeArrangement(_ edit: (inout ComputerArrangement) throws -> Void) throws {
        var next = catalog
        let current = next.computerArrangement
        var modified = current
        try edit(&modified)
        guard modified != current else { return }
        next.arrangement = modified
        try publish(next)
    }

    func organize(_ edit: (inout ComputerArrangement) -> Void) {
        do { try changeArrangement(edit) }
        catch { self.error = "Couldn’t save the computer layout. " + error.localizedDescription }
    }

    func moveCard(_ id: UUID, to target: ComputerArrangement.Destination) {
        organize { $0.move(id, to: target, nodes: catalog.nodes) }
    }
    func save(_ node: Node) throws {
        var next = catalog
        guard let i = next.nodes.firstIndex(where: { $0.id == node.id }) else {
            next.nodes.append(node)
            try publish(next)
            return
        }
        let old = next.nodes[i]
        if (old.tailnetPin != node.tailnetPin || old.sshBackup != node.sshBackup),
           hasOpenSession?(old.id) == true {
            throw LauncherError("Close the sessions for this computer before changing its Tailscale settings.")
        }
        next.nodes[i] = node
        try publish(next)
        do {
            guard Vault.canRemember else { return }
            let changedSSH = old.tailnetPin != node.tailnetPin || old.endpoint != node.endpoint || (old.sshPort ?? 22) != (node.sshPort ?? 22)
            if old.tailnetPin != node.tailnetPin || old.endpoint != node.endpoint || old.viewerPort != node.viewerPort || old.viewerMode != node.viewerMode ||
                    (old.viewerMode == .ssh && changedSSH) { try Vault.forget(old) }
            if changedSSH { try Vault.forget(old, service: .secureShell) }
        } catch {
            self.error = "The computer was saved. Its previous login could not be removed from Keychain. " + error.localizedDescription
        }
    }
    func remove(_ node: Node) throws {
        var next = catalog; next.nodes.removeAll { $0.id == node.id }
        if Vault.canRemember {
            try Vault.forgetViewerLogins(node)
            try Vault.forget(node, service: .deviceIdentity)
        }
        try publish(next)
    }
}
@main @MainActor final class App: NSObject, NSApplicationDelegate {
    lazy var store = NodeStore()
    private var window: NSWindow?
    private enum SessionKind: String {
        case desktop, terminal

        func destination(for node: Node) -> SessionDestination {
            switch self {
            case .desktop:
                return .viewer(node.endpoint, node.viewerPort, node.viewerMode, node.viewerMode == .ssh ? node.shellAddress : nil)
            case .terminal:
                return .ssh(node.shellAddress)
            }
        }
    }

    private enum SessionDestination: Equatable, CustomStringConvertible {
        case viewer(String, UInt16, ViewerMode, String?)
        case ssh(String)

        var description: String {
            switch self {
            case let .viewer(host, port, mode, ssh):
                let address = host.contains(":") ? "[\(host)]" : host
                return "\(address):\(port) (\(mode.rawValue))" + (ssh.map { " via " + $0 } ?? "")
            case let .ssh(host): return "SSH " + host
            }
        }
    }
    private struct SessionKey: Hashable {
        let nodeID: UUID
        let kind: SessionKind
        var placementName: String? { kind == .desktop ? nil : kind.rawValue }
    }
    private struct OpenSession {
        let window: SessionWindow
        let destination: SessionDestination
        let tailnetPin: TailnetPin?
        let sshBackup: TailnetPin?
        let terminal: TerminalSession?
        let close: () -> Void
    }
    private var sessions: [SessionKey: OpenSession] = [:]
    private lazy var nodeViews: NodeViewTabs = {
        let tabs = NodeViewTabs()
        tabs.shouldClose = { [weak self] window in
            guard let self else { return false }
            return self.confirmShellExit(self.sessions.values.filter { $0.window === window }, quitting: false)
        }
        tabs.didClose = { [weak self] window in
            guard let self, let key = self.sessions.first(where: { $0.value.window === window })?.key else { return }
            self.sessions.removeValue(forKey: key)?.close()
        }
        tabs.reportError = { [weak self] message in
            self?.store.error = message
            self?.showList()
        }
        return tabs
    }()
    private var openedURL = false
    var statusItem: NSStatusItem?
    var computersMenu: NSMenu?
    var displaysMenu: NSMenu?
    var searchItem: NSSearchToolbarItem?

    // Run the installation check before opening windows or handling launch URLs.
    #if RN_LOCAL_INSTALL
    private static func checkInstallation() throws {
        guard let info = Bundle.main.infoDictionary,
              let id = Bundle.main.bundleIdentifier, id == "com.2acrestudios.RemoteNodes.Local",
              let version = info["CFBundleShortVersionString"] as? String,
              let build = info["CFBundleVersion"] as? String,
              info["RNGroupIdentifier"] == nil, !Vault.canRemember,
              Node.launchScheme == "remotenodes-local" else {
            throw LauncherError("Unexpected local installation configuration.")
        }
        let directory = try Catalog.file().deletingLastPathComponent()
        let manager = FileManager.default
        try manager.createDirectory(at: directory, withIntermediateDirectories: true)
        let check = directory.appendingPathComponent("check-\(UUID().uuidString).json")
        let catalog = Catalog(nodes: [])
        try catalog.save(to: check)
        let readback = try Catalog.read(from: check)
        try manager.removeItem(at: check)
        guard readback == catalog else { throw LauncherError("The local catalog check failed.") }
        print("Remote Nodes Local \(version) (\(build)) | VNC + SSH | One-time sign-in")
    }
    #else
    private static func checkInstallation() throws {
        let bundle = Bundle.main
        guard let info = bundle.infoDictionary,
              let version = info["CFBundleShortVersionString"] as? String,
              let build = info["CFBundleVersion"] as? String,
              let plugIns = bundle.builtInPlugInsURL,
              let widget = Bundle(url: plugIns.appendingPathComponent("RemoteNodesWidget.appex")),
              widget.bundleIdentifier == (bundle.bundleIdentifier ?? "") + ".Widget",
              widget.object(forInfoDictionaryKey: "CFBundleVersion") as? String == build,
              widget.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String == version,
              let executable = widget.executableURL, FileManager.default.isExecutableFile(atPath: executable.path) else {
            throw LauncherError("Remote Nodes and its widget are missing or have mismatched versions.")
        }
        guard let group = info["RNGroupIdentifier"] as? String,
              group == widget.object(forInfoDictionaryKey: "RNGroupIdentifier") as? String,
              try Catalog.file().isFileURL else { throw LauncherError("The widget group is unavailable.") }
        let desktop = "VNC + SSH"
        print("Remote Nodes \(version) (\(build)) | Widget \(build) | \(desktop)")
    }

    #endif
    static func main() {
        if CommandLine.arguments.dropFirst().elementsEqual(["--check-installation"]) {
            do { try checkInstallation(); return }
            catch { FileHandle.standardError.write(Data((error.localizedDescription + "\n").utf8)); exit(1) }
        }
        let app = NSApplication.shared
        let delegate = App()
        app.delegate = delegate
        app.setActivationPolicy(.regular)
        withExtendedLifetime(delegate) { app.run() }
    }

    func applicationWillFinishLaunching(_ notification: Notification) {
        // A launch URL can show the first viewer before didFinishLaunching.
        // AppKit adds the viewer to the Window menu when it orders the window in.
        NSWindow.allowsAutomaticWindowTabbing = false
        installMenus()
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        store.hasOpenSession = { [weak self] id in
            self?.sessions.keys.contains(where: { $0.nodeID == id }) == true
        }
        // A previously installed widget may still have the old catalog order
        // cached. Read the current order on launch without rewriting the list.
        #if !RN_LOCAL_INSTALL
        WidgetCenter.shared.reloadTimelines(ofKind: "RemoteNodes")
        #endif
        DispatchQueue.main.async { if !self.openedURL { self.showList() } }
    }
    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        // A reopen event can accompany activating a viewer or one of its menus.
        // Leave the requested tab key, including a terminal or RDP session.
        if flag, let current = sender.keyWindow ?? sender.mainWindow,
           sessions.values.contains(where: { $0.window === current }) {
            return false
        }
        showList()
        return false
    }
    func application(_ application: NSApplication, open urls: [URL]) {
        openRoutes(urls)
    }
    func openRoutes(_ urls: [URL]) {
        if urls.isEmpty { showList(); return }
        for url in urls where url.scheme == Node.launchScheme {
            guard url.user == nil, url.password == nil, url.port == nil,
                  url.query == nil, url.fragment == nil else { continue }
            guard ["list", "open", "terminal", "control", "page"].contains(url.host ?? "") else { continue }
            openedURL = true
            let parts = url.pathComponents.filter { $0 != "/" }
            switch (url.host, parts.count) {
            case ("open", 1), ("control", 1), ("terminal", 1), ("rdp", 1):
                guard let node = store.catalog.nodes.first(where: { $0.id == UUID(uuidString: parts[0]) }) else {
                    store.error = "This computer is no longer in the launcher."; showList(); continue
                }
                switch url.host {
                case "terminal": openTerminal(node)
                case "control": connect(node)
                default: openPreferred(node)
                }
            case ("page", 1):
                guard let page = Int(parts[0]), (0..<store.catalog.pages).contains(page) else { continue }
                var catalog = store.catalog; catalog.page = page
                do { try store.publish(catalog) } catch { store.error = error.localizedDescription; showList() }
            case ("list", 0): showList()
            default: continue
            }
        }
    }
    private func present(_ w: NSWindow) {
        if w.isMiniaturized { w.deminiaturize(nil) }
        w.makeKeyAndOrderFront(nil)
        NSApp.activate()
    }
    private func makeWindow(_ title: String, size: NSSize) -> NSWindow {
        let w = NSWindow(contentRect: NSRect(origin: .zero,size: size),styleMask: [.titled,.closable,.resizable,.miniaturizable],backing: .buffered,defer: false)
        w.title = title; w.isReleasedWhenClosed = false; w.center(); return w
    }
    func openPreferred(_ node: Node) {
        switch node.primaryAction {
        case .desktop: connect(node)
        case .terminal: openTerminal(node)
        }
    }


    private func createSession(_ node: Node, kind: SessionKind, title: String) -> (SessionKey, SessionWindow)? {
        let key = SessionKey(nodeID: node.id, kind: kind)
        if let current = sessions[key] {
            let destination = kind.destination(for: node)
            guard current.tailnetPin == node.tailnetPin, current.sshBackup == node.sshBackup else {
                store.error = "The Tailscale setting changed. Close the existing session before connecting with the new routing policy."
                showList()
                return nil
            }
            guard current.destination == destination else {
                store.error = "The open session uses \(current.destination). The saved destination is \(destination). To switch, select “\(current.window.title)” in the Window menu, close it, then open this session again."
                showList()
                return nil
            }
            nodeViews.show(current.window)
            return nil
        }
        let window = SessionWindow.make(title: title)
        return (key, window)
    }

    private func showSession<Content: View>(_ content: Content, node: Node, key: SessionKey, window: SessionWindow,
                                             terminal: TerminalSession? = nil, close: @escaping () -> Void) {
        let host = NSHostingView(rootView: content)
        host.sizingOptions = []
        window.contentView = host
        window.contentMinSize = NSSize(width: key.kind == .terminal ? 520 : 500, height: 340)
        sessions[key] = OpenSession(window: window, destination: key.kind.destination(for: node),
                                    tailnetPin: node.tailnetPin, sshBackup: node.sshBackup, terminal: terminal, close: close)
        nodeViews.insert(window, nodeID: key.nodeID, kind: key.placementName)
    }

    func connect(_ node: Node) {
        guard validHost(node.endpoint) else { store.error = "Edit \(node.displayName) to set its address."; showList(); return }
        guard let (key, w) = createSession(node, kind: .desktop, title: node.displayName) else { return }
        let model = Viewer(node: node)
        model.sessionWindow = w
        w.presentationChanged = { [weak model] in model?.showingFullDisplay = $0 }
        showSession(ViewerPane(viewer: model), node: node, key: key, window: w, close: model.close)
        if node.effectiveProfile == .accelerated {
            model.session.updateRemoteDisplaySize(viewSize: w.contentLayoutRect.size, displayScale: w.backingScaleFactor)
        }
        model.restore()
    }

    func openTerminal(_ node: Node) {
        guard validHost(node.sshEndpoint) else { store.error = "Enter a valid SSH host for \(node.displayName)."; showList(); return }
        guard let (key, w) = createSession(node, kind: .terminal, title: node.displayName + " · Terminal") else { return }
        let model = TerminalSession(node: node)
        model.sessionWindow = w
        w.presentationChanged = { [weak model] in model?.showingFullDisplay = $0 }
        showSession(TerminalPane(session: model), node: node, key: key, window: w, terminal: model, close: model.close)
    }


    private func confirmShellExit(_ windows: [OpenSession], quitting: Bool) -> Bool {
        let names = windows.compactMap { session -> String? in
            guard let terminal = session.terminal, terminal.hasTemporaryConnection else { return nil }
            return terminal.node.displayName
        }.sorted()
        guard !names.isEmpty else { return true }
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = names.count == 1 ? "Close the temporary SSH shell?" : "Close \(names.count) temporary SSH shells?"
        alert.informativeText = "Disconnecting may end foreground jobs on \(names.joined(separator: ", "))."
        alert.addButton(withTitle: "Cancel")
        alert.addButton(withTitle: quitting ? "Disconnect and Quit" : "Disconnect")
        return alert.runModal() == .alertSecondButtonReturn
    }
    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        confirmShellExit(Array(sessions.values), quitting: true) ? .terminateNow : .terminateCancel
    }
    func applicationDidChangeScreenParameters(_ notification: Notification) { nodeViews.displaysChanged() }
    func applicationWillTerminate(_ notification: Notification) {
        nodeViews.saveAll()
        for session in sessions.values { session.close() }
    }
    @objc func showList() {
        if window == nil {
            let w = makeWindow("All Computers", size: NSSize(width: 740,height: 490))
            w.tabbingMode = .disallowed
            w.contentMinSize = NSSize(width: 425, height: 310)
            w.toolbarStyle = .unified
            w.setFrameAutosaveName("RemoteNodes.Computers")
            installToolbar(on: w)
            w.contentView = NSHostingView(rootView: Launcher(store: store, open: openPreferred, desktop: connect, terminal: openTerminal))
            window = w
        }
        if let window { present(window) }
    }

    @objc func groupSessionWindows(_ sender: Any?) { nodeViews.regroup() }

    @objc func moveSessionTab(_ sender: NSMenuItem) {
        guard let window = NSApp.keyWindow as? SessionWindow,
              let screen = sender.representedObject as? NSScreen, screen != window.screen else { return }
        nodeViews.move(window, to: screen)
    }
}
