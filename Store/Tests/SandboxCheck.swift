// Separate test application only. The parent never sends production credentials,
// files, or network destinations. Nothing here is in the product target.
import AppKit
import CoreVideo
import Foundation
import NodeSSH
import SwiftUI
import SwiftTerm
import rootshellVNC

private struct CheckInput: Decodable {
    let ssh, port: UInt16
    let fingerprint, secondFingerprint, session: String
    let portrait: Data
}

private struct CheckFailure: Error {
    let stage: String
    init(_ stage: String) { self.stage = stage }
}

@main @MainActor
struct SandboxCheck {
    static func main() async {
        let app = NSApplication.shared
        app.setActivationPolicy(.prohibited)
        do {
            guard Bundle.main.bundleIdentifier == "com.2acrestudios.RemoteNodes.DirectChecks",
                  !FileHandle.standardInput.isEqual(FileHandle.nullDevice),
                  isatty(STDIN_FILENO) == 0 else { throw CheckFailure("test bundle or pipe") }
            let bytes = FileHandle.standardInput.readDataToEndOfFile()
            let args = CommandLine.arguments
            if args.count == 3 && args[1] == "--layout" {
                try render(args[2], portrait: bytes)
                return
            }
            let example = try JSONDecoder().decode(CheckInput.self, from: bytes)
            guard example.port != 0, example.ssh != 0, example.port != example.ssh,
                  example.fingerprint != example.secondFingerprint, UUID(uuidString: example.session) != nil
            else { throw CheckFailure("private input") }
            var node = Node(id: UUID(), name: "Sandbox", model: "", badge: "SB",
                            host: "127.0.0.1", port: example.port, mode: .ssh,
                            system: .linux, sshPort: example.ssh)
            node.streamProfile = .lossless
            try catalog(node, image: example.portrait)
            try await trust(node, example)
            defer { HostKeys.forget(host: node.endpoint, port: example.ssh, matching: example.fingerprint) }
            try await terminal(node, example)
            try await desktop(node, example)
            print("CHECKS COMPLETE")
        } catch let error as CheckFailure {
            print("CHECK FAILED", error.stage)
            exit(1)
        } catch {
            let issue = error as NSError
            print("CHECK FAILED", issue.domain, issue.code)
            exit(1)
        }
    }

    // Render only the content of a new, unordered test window. No display
    // capture, pasteboard, real catalog, saved login, viewer, or UI events.
    private static func render(_ view: String, portrait: Data) throws {
        guard portrait.count <= 280_000, !Vault.canRemember else { throw CheckFailure("layout input") }
        var node = Node(id: UUID(), name: "Private Desktop", model: "", badge: "PD", host: "127.0.0.1",
                        port: 5900, mode: .ssh, system: .linux, sshPort: 22)
        node.portraitPNG = try PortraitArtwork.photo(portrait)
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".json")
        let store = NodeStore(catalogFile: url) { _ in fatalError("unexpected widget change") }
        guard store.catalog.nodes.isEmpty, store.error == nil else { throw CheckFailure("private layout catalog") }
        let screen: AnyView, size: CGSize
        let light = view.hasPrefix("light-")
        let topic = light ? String(view.dropFirst(6)) : view
        switch topic {
        case "editor":
            screen = AnyView(NodeEditor(node: node, isNew: false, inventoryAddress: nil, save: store.save))
            size = CGSize(width: 465, height: 540)
        case "composer":
            screen = AnyView(PortraitComposer { _ in fatalError("unexpected consent") })
            size = CGSize(width: 554, height: 408)
        case "privacy", "help":
            screen = AnyView(StoreGuide(topic: topic == "privacy" ? .privacy : .help))
            size = CGSize(width: 602, height: 520)
        case "empty":
            screen = AnyView(Launcher(store: store, open: { _ in fatalError("unexpected open") },
                            desktop: { _ in fatalError("unexpected desktop") },
                            terminal: { _ in fatalError("unexpected terminal") }))
            size = CGSize(width: 610, height: 360)
        default:
            throw CheckFailure("unknown layout")
        }
        let window = NSWindow(contentRect: CGRect(origin: .zero, size: size),
                              styleMask: [.titled, .closable], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.appearance = NSAppearance(named: light ? .aqua : .darkAqua)
        // Avoid transparent sheet backgrounds in the isolated bitmap.
        let host = NSHostingView(rootView: screen.background(Color(nsColor: .windowBackgroundColor)))
        window.contentView = host
        NSApp.finishLaunching()
        window.setContentSize(size)
        RunLoop.current.run(until: Date().addingTimeInterval(0.24))
        host.layoutSubtreeIfNeeded()
        window.displayIfNeeded()
        guard !window.isVisible, let bitmap = host.bitmapImageRepForCachingDisplay(in: host.bounds)
        else { throw CheckFailure("offscreen rendering") }
        host.cacheDisplay(in: host.bounds, to: bitmap)
        guard let png = bitmap.representation(using: .png, properties: [:])
        else { throw CheckFailure("offscreen PNG") }
        try FileHandle.standardOutput.write(contentsOf: png)
    }

    private static func layout<Content: View>(_ content: Content, size: CGSize) throws {
        let host = NSHostingView(rootView: content)
        host.frame = CGRect(origin: .zero, size: size)
        host.layoutSubtreeIfNeeded()
        guard host.bounds.width > 0, host.bounds.height > 0 else { throw CheckFailure("view layout") }
    }

    private static func catalog(_ node: Node, image: Data) throws {
        guard let group = Bundle.main.object(forInfoDictionaryKey: "RNGroupIdentifier") as? String,
              group.hasSuffix(".com.2acrestudios.RemoteNodes.DirectChecks.catalog"), !Vault.canRemember else { throw CheckFailure("test group") }
        let directory = try Catalog.file().deletingLastPathComponent()
        guard directory.pathComponents.contains(group) else { throw CheckFailure("group path") }
        // This path is wholly owned by the unprovisioned check bundle.
        let fresh = directory.appendingPathComponent("checks.json")
        var requests = [String]()
        let store = NodeStore(catalogFile: fresh) { requests.append($0) }
        guard store.catalog.nodes.isEmpty, store.error == nil else { throw CheckFailure("first launch") }
        let launcher = Launcher(store: store, open: { _ in fatalError("unexpected open") },
                                desktop: { _ in fatalError("unexpected desktop") },
                                terminal: { _ in fatalError("unexpected terminal") })
        try layout(launcher, size: CGSize(width: 840, height: 480))
        for topic in StoreGuide.Topic.allCases {
            try layout(StoreGuide(topic: topic), size: CGSize(width: 602, height: 520))
        }
        var updated = node
        updated.portraitPNG = try PortraitArtwork.photo(image)
        try store.save(updated)
        try layout(NodeEditor(node: updated, isNew: false, inventoryAddress: nil, save: store.save),
                   size: CGSize(width: 560, height: 700))
        let other = Node(id: UUID(), name: "Second", model: "", badge: "S2", host: "127.0.0.1", system: .mac)
        try store.save(other)
        try store.changeArrangement { layout in
            let id = try layout.addCategory("Lab")
            layout.move(node.id, to: .end(id), nodes: store.catalog.nodes)
        }
        let saved = try Catalog.read(from: fresh)
        guard saved == store.catalog, saved.widgetNodes.map(\.id) == [other.id, node.id],
              let savedNode = saved.nodes.first(where: { $0.id == node.id }),
              savedNode.portraitPNG == updated.portraitPNG, NodeIcon(node: savedNode).portrait != nil,
              savedNode.launchURL.scheme == "remotenodes-direct",
              requests.contains("RemoteNodesFavorite"), requests.contains("RemoteNodes")
        else { throw CheckFailure("portrait and widget catalog") }
        try store.saveWidgetLayout(WidgetLayout(mode: .custom, customOrder: [node.id, other.id]))
        guard try Catalog.read(from: fresh).widgetNodes.map(\.id) == [node.id, other.id] else {
            throw CheckFailure("custom order")
        }
        try layout(launcher, size: CGSize(width: 500, height: 550))
        try store.save(node)
        guard try Catalog.read(from: fresh).nodes.first?.portraitPNG == nil else { throw CheckFailure("remove image") }
        try store.remove(other)
        try store.remove(node)
        guard try Catalog.read(from: fresh).nodes.isEmpty else { throw CheckFailure("record reset") }
        try Catalog(nodes: []).save(to: fresh)
        print("GROUP OK empty, image, launcher, editor, category, widget, removal")
    }

    private static func trust(_ node: Node, _ input: CheckInput) async throws {
        let host = node.endpoint, port = input.ssh
        guard HostKeys.stored(host: host, port: port) == nil else { throw CheckFailure("unexpected local pin") }
        do {
            try await HostKeys.verify(input.fingerprint, host: host, port: port) { false }
            throw CheckFailure("declined key accepted")
        } catch SSHFailure.untrusted {}
        do {
            try await HostKeys.verify(input.secondFingerprint, host: host, port: port) {
                try await HostKeys.verify(input.fingerprint, host: host, port: port) { true }
                return true
            }
            throw CheckFailure("competing key replaced original")
        } catch SSHFailure.keyChanged {}
        do {
            try await HostKeys.verify(input.secondFingerprint, host: host, port: port) {
                throw CheckFailure("changed key prompted")
            }
            throw CheckFailure("changed key accepted")
        } catch SSHFailure.keyChanged {}
        HostKeys.forget(host: host, port: port, matching: input.secondFingerprint)
        guard HostKeys.stored(host: host, port: port) == input.fingerprint else { throw CheckFailure("pin retention") }
        let access = ShellAccess(node: node)
        access.account = "test"
        access.phrase = input.session
        do {
            try access.prepare(screenFingerprint: input.secondFingerprint)
            throw CheckFailure("screen login prepared for a different pin")
        } catch SSHFailure.keyChanged {}
        guard access.phrase.isEmpty else { throw CheckFailure("stale login retained") }
        print("TRUST OK decline, concurrent approval, mismatch, pin retention, screen binding")
    }

    private static func terminal(_ node: Node, _ input: CheckInput) async throws {
        let client = TerminalSession(node: node)
        defer { client.close() }
        try layout(ShellSignIn(access: client.access), size: CGSize(width: 380, height: 300))
        client.access.account = "test"
        client.access.phrase = input.session
        guard !client.access.remember else { throw CheckFailure("terminal storage") }
        client.connect()
        let deadline = ContinuousClock.now + .seconds(20)
        var sent = false
        while ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(20))
            if client.message != nil { throw CheckFailure("terminal session") }
            guard let view = client.display else { continue }
            let term = view.getTerminal()
            let lines = (0..<min(term.rows, 6)).map { row in
                String((0..<term.cols).compactMap { term.getCharacter(col: $0, row: row) })
            }.joined()
            if !sent && lines.contains("\(term.cols)x\(term.rows)") {
                sent = true
                view.send(source: view, data: ArraySlice("rn-echo".utf8))
                view.sizeChanged(source: view, newCols: 113, newRows: 37)
            }
            if sent && lines.contains("rn-echo") && lines.contains("113x37") {
                guard client.access.verifiedFingerprint == input.fingerprint else { throw CheckFailure("terminal pin") }
                print("TERMINAL OK PTY, size, echo, resize")
                return
            }
        }
        throw CheckFailure(sent ? "echo or resize timeout" : "terminal setup timeout")
    }

    // Read a retained snapshot. Check each pixel in each changing full frame.
    private static func picture(_ session: VNCSession) throws -> UInt8? {
        guard let buffer = session.standardFramebufferRenderer.latestPresentedSurface?.makeRetainedPixelBufferForReading()
        else { return nil }
        guard CVPixelBufferGetWidth(buffer) == 640, CVPixelBufferGetHeight(buffer) == 384,
              CVPixelBufferGetPixelFormatType(buffer) == kCVPixelFormatType_32BGRA,
              CVPixelBufferLockBaseAddress(buffer, .readOnly) == kCVReturnSuccess else {
            throw CheckFailure("frame format")
        }
        defer { CVPixelBufferUnlockBaseAddress(buffer, .readOnly) }
        guard let base = CVPixelBufferGetBaseAddress(buffer) else { throw CheckFailure("frame memory") }
        let bytes = base.assumingMemoryBound(to: UInt8.self)
        let stride = CVPixelBufferGetBytesPerRow(buffer)
        let blue = bytes[0]
        guard blue == 223 || blue == 74 else { throw CheckFailure("first pixel") }
        for y in 0..<384 {
            for x in 0..<640 {
                let i = y * stride + x * 4
                guard bytes[i] == blue, bytes[i+1] == UInt8(40 + (y / 24) * 10),
                      bytes[i+2] == UInt8(32 + (x / 32) * 8) else { throw CheckFailure("incomplete frame") }
            }
        }
        return blue
    }

    private static func desktop(_ node: Node, _ input: CheckInput) async throws {
        let viewer = Viewer(node: node)
        defer { viewer.close() }
        guard let access = viewer.shell, !access.remember, !viewer.shareClipboard, !viewer.remember else {
            throw CheckFailure("viewer storage or clipboard default")
        }
        access.account = "test"
        access.phrase = input.session
        viewer.session.setDisplayVisibility(true, focused: true)
        viewer.connect()
        let deadline = ContinuousClock.now + .seconds(25)
        var last: UInt8?, count = 0
        while ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(20))
            if let failure = viewer.connectionMessage {
                throw CheckFailure("viewer connection " + String(failure.prefix(140)))
            }
            guard viewer.session.connectionState.isConnected, viewer.session.hasPresentedStandardPicture,
                  let value = try picture(viewer.session), value != last else { continue }
            count += 1
            last = value
            if count == 3 {
                viewer.session.setDisplayVisibility(false, focused: false)
                try await Task.sleep(for: .milliseconds(650))
                viewer.session.setDisplayVisibility(true, focused: true)
            }
            if count == 6 {
                guard viewer.session.framebufferWidth == 640, viewer.session.framebufferHeight == 384,
                      access.verifiedFingerprint == input.fingerprint,
                      let transport = await viewer.session.currentStatistics()?.transport,
                      transport.framebufferUpdateCount >= 6, transport.framebufferBytesReceived > 0 else {
                    throw CheckFailure("frame statistics")
                }
                print("DISPLAY OK via SSH, 640x384, six changing complete frames, background and resume")
                return
            }
        }
        throw CheckFailure("display timeout after \(count) frames")
    }
}
