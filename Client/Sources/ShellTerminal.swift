import AppKit
import NodeSSH
import SwiftTerm
import SwiftUI

@MainActor final class TerminalSession: ObservableObject {
    let node: Node
    let access: ShellAccess
    weak var sessionWindow: SessionWindow? { didSet { access.window = sessionWindow } }
    @Published private(set) var display: ShellDisplay?
    @Published private(set) var busy = false
    @Published private(set) var message: String?
    @Published var showingFullDisplay = false
    private var task: Task<Void, Never>?
    private var channel: SSHConnection?
    private var started = false
    private var ended = false
    var hasTemporaryConnection: Bool { display != nil }

    init(node: Node) {
        self.node = node
        self.access = ShellAccess(node: node)
    }

    func restore() async {
        guard !started, !ended else { return }
        started = true
        busy = true
        await access.loadRemembered()
        busy = false
        if access.hasRestoredLogin, !Task.isCancelled, !ended { connect() }
    }

    func connect() {
        guard !busy, channel == nil, !ended else { return }
        do { try access.prepare() }
        catch { message = error.localizedDescription; return }
        let ssh = SSHConnection()
        channel = ssh
        busy = true
        message = nil
        task = Task { @MainActor [weak self, ssh] in
            guard let self else { return }
            let frame = sessionWindow?.contentLayoutRect.size ?? CGSize(width: 800, height: 480)
            let surface = ShellDisplay(frame: NSRect(origin: .zero, size: frame))
            let term = surface.getTerminal()
            do {
                try await access.connect(ssh, purpose: .shell(columns: term.cols, rows: term.rows))
                guard !ended, !Task.isCancelled, channel === ssh else { ssh.close(); return }
                busy = false
                surface.attach(ssh) { [weak self, weak ssh] issue in
                    guard let self, let ssh, self.channel === ssh else { return }
                    self.disconnect(reason: issue)
                }
                display = surface
                message = access.note
                while !Task.isCancelled, channel === ssh {
                    let bytes = try await ssh.read(upTo: 65536)
                    guard !Task.isCancelled, channel === ssh else { return }
                    surface.feed(byteArray: ArraySlice(bytes))
                }
            } catch {
                guard channel === ssh, !ended else { return }
                disconnect(reason: error.localizedDescription)
            }
        }
    }

    func disconnect(reason: String? = nil) {
        task?.cancel()
        task = nil
        channel?.close()
        channel = nil
        access.cancelConnection()
        display?.detach()
        display = nil
        message = reason
        busy = false
    }

    func close() {
        ended = true
        disconnect()
        access.clear()
    }
}

/// No LocalProcess, user's SSH configuration or command line is involved.
/// Coalesce outgoing UI events in order, with one write in flight and a hard limit.
@MainActor final class ShellDisplay: TerminalView, @preconcurrency TerminalViewDelegate {
    private var connection: SSHConnection?
    private var outgoing = Data()
    private var writer: Task<Void, Never>?
    private var failed: ((String) -> Void)?
    private var visibleRange = 0...0
    private var relativePosition = 1.0
    private var remoteDirectory: String?
    private var remoteTitle = ""

    override init(frame: NSRect) {
        super.init(frame: frame)
        font = .monospacedSystemFont(ofSize: 14, weight: .regular)
        terminalDelegate = self
        setAccessibilityLabel("SSH terminal")
    }

    required init?(coder: NSCoder) { nil }

    func attach(_ channel: SSHConnection, failure: @escaping (String) -> Void) {
        connection = channel
        failed = failure
    }

    func detach() {
        writer?.cancel()
        writer = nil
        connection = nil
        failed = nil
        outgoing.removeAll()
    }

    func send(source: TerminalView, data: ArraySlice<UInt8>) {
        guard let channel = connection, !data.isEmpty else { return }
        guard data.count <= 1_048_576 - outgoing.count else {
            failed?("The terminal input queue is full. Reconnect and send a smaller amount of text.")
            return
        }
        outgoing.append(contentsOf: data)
        guard writer == nil else { return }
        writer = Task { @MainActor [weak self] in
            guard let self else { return }
            defer { writer = nil }
            while !Task.isCancelled, connection === channel, !outgoing.isEmpty {
                let packet = outgoing
                outgoing = Data()
                do { try await channel.send(packet) }
                catch {
                    if !Task.isCancelled, connection === channel { failed?(error.localizedDescription) }
                    return
                }
            }
        }
    }

    func sizeChanged(source: TerminalView, newCols: Int, newRows: Int) {
        connection?.resize(columns: newCols, rows: newRows)
    }

    func requestOpenLink(source: TerminalView, link: String, params: [String: String]) {
        guard link.utf8.count <= 4096, let url = URL(string: link),
              ["https", "http"].contains(url.scheme?.lowercased()), url.host != nil,
              url.user == nil, url.password == nil, let window, window.attachedSheet == nil else { return }
        let question = NSAlert()
        question.messageText = "Open this link from the remote terminal?"
        question.informativeText = url.absoluteString
        question.addButton(withTitle: "Cancel")
        question.addButton(withTitle: "Open Link")
        question.beginSheetModal(for: window) { result in
            if result == .alertSecondButtonReturn { NSWorkspace.shared.open(url) }
        }
    }

    // Keep the actual host in the window title. Remote strings are only UI hints.
    func setTerminalTitle(source: TerminalView, title: String) {
        remoteTitle = String(title.filter { !$0.isNewline && !$0.isControlCharacter }.prefix(120))
        updateHint()
    }
    func hostCurrentDirectoryUpdate(source: TerminalView, directory: String?) {
        remoteDirectory = directory.flatMap { URL(string: $0)?.lastPathComponent }
        updateHint()
    }
    func scrolled(source: TerminalView, position: Double) {
        relativePosition = min(1, max(0, position))
        updateHint()
    }
    func rangeChanged(source: TerminalView, startY: Int, endY: Int) {
        let next = min(startY, endY)...max(startY, endY)
        guard next != visibleRange else { return }
        visibleRange = next
        updateHint()
    }
    private func updateHint() {
        let info = [remoteTitle, remoteDirectory, "Rows \(visibleRange.lowerBound + 1) to \(visibleRange.upperBound + 1)",
                    relativePosition.formatted(.percent.precision(.fractionLength(0)))]
            .compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: " • ")
        setAccessibilityHelp(info)
    }
}

private extension Character {
    var isControlCharacter: Bool { unicodeScalars.contains { CharacterSet.controlCharacters.contains($0) } }
}

private struct ShellSurface: NSViewRepresentable {
    let display: ShellDisplay

    func makeNSView(context: Context) -> ShellDisplay { display }
    func updateNSView(_ view: ShellDisplay, context: Context) {
        guard let window = view.window, window.isKeyWindow, window.firstResponder === window else { return }
        window.makeFirstResponder(view)
    }
}

struct TerminalPane: View {
    @ObservedObject var session: TerminalSession
    @State private var confirmDisconnect = false

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Label(session.node.shellAddress, systemImage: "terminal")
                    .font(.callout).lineLimit(1).truncationMode(.middle)
                if let peer = session.access.connectedPeer {
                    TailnetPathLabel(address: peer, source: session.access.connectedSource)
                }
                Color.clear.frame(minWidth: 20, maxWidth: .infinity, minHeight: 30).overlay { SessionDragArea() }
                if session.showingFullDisplay {
                    Button("Exit Full Screen", systemImage: "arrow.down.right.and.arrow.up.left") {
                        session.sessionWindow?.toggleFullScreen(nil)
                    }
                }
                if session.display != nil { Button("Disconnect") { confirmDisconnect = true } }
            }.frame(height: 38).padding(.horizontal, 12)
            Divider()
            if let message = session.message { Text(message).textSelection(.enabled).font(.callout).padding(8) }
            if let surface = session.display {
                ShellSurface(display: surface).id(ObjectIdentifier(surface))
                    .onAppear { [weak surface] in
                        DispatchQueue.main.async { [weak surface] in
                            guard let surface, let window = surface.window, window.isKeyWindow else { return }
                            window.makeFirstResponder(surface)
                        }
                    }
            } else if session.busy {
                Spacer()
                ProgressView("Opening SSH…")
                Button("Cancel") { session.disconnect() }.padding()
                Spacer()
            } else {
                ScrollView {
                    VStack(spacing: 12) {
                        NodeIcon(node: session.node, side: 60)
                        Text(session.node.displayName).font(.title2.weight(.semibold))
                        ShellSignIn(access: session.access)
                        Button("Connect") { session.connect() }.keyboardShortcut(.defaultAction)
                            .buttonStyle(.borderedProminent).controlSize(.large)
                    }.padding(20).frame(maxWidth: 390).frame(maxWidth: .infinity)
                }
            }
        }
        .alert("Disconnect this SSH shell?", isPresented: $confirmDisconnect) {
            Button("Disconnect", role: .destructive) { session.disconnect() }
            Button("Cancel", role: .cancel) {}
        } message: { Text("Foreground jobs may end when this terminal closes.") }
        .task { await session.restore() }
    }
}
