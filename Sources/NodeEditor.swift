import SwiftUI

struct NodeEditor: View {
    @State var node: Node
    @State private var validation: String?
    @State private var port = ""
    @State private var sshPort = ""
    let isNew: Bool
    let inventoryAddress: String?
    let save: (Node) throws -> Void
    @Environment(\.dismiss) private var dismiss
    func text(_ field: WritableKeyPath<Node,String?>) -> Binding<String> {
        Binding(get: { node[keyPath: field] ?? "" }, set: { node[keyPath: field] = $0 })
    }
    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 12) {
                NodeIcon(node: node, side: 44)
                Text(isNew ? "Add Computer" : "Edit Computer").font(.title2.weight(.semibold))
                Spacer()
            }.padding(20)
            Divider()
            Form {
                Section("Computer") {
                    TextField("Name", text: text(\.label))
                    Picker("Operating system", selection: Binding(get: { node.nodeSystem }, set: { node.system = $0; node.linuxMotionVideo = nil })) {
                        ForEach(NodeSystem.allCases) { Text($0.rawValue).tag($0) }
                    }
                    PortraitControls(node: $node)
                }
                Section("Connection") {
                    Picker("Open portrait with", selection: Binding(get: { node.primaryAction }, set: { node.preferredAction = $0 })) {
                        ForEach(NodeAction.allCases) { Text($0.rawValue).tag($0) }
                    }
                    TailnetControls(node: $node) { peer in
                        guard let port = UInt16(sshPort), port > 0 else { return false }
                        return Tailnet.matchingTrust(HostKeys.stored(host: node.endpoint, port: port),
                                                      HostKeys.stored(host: peer.address, port: port))
                    }
                    if node.tailnetPin == nil {
                        TextField("Host or IP address", text: text(\.host))
                            .disabled(node.followsFleetAddress == true)
                    }
                    TextField("Screen sharing port", text: $port)
                    Picker("Authentication", selection: Binding(get: { node.viewerMode }, set: {
                        node.mode = $0
                        node.linuxMotionVideo = nil
                        node.macMotion = nil
                    })) {
                        ForEach(ViewerMode.allCases) { Text($0.rawValue).tag($0) }
                    }
                    TextField("SSH port", text: $sshPort)
                    if node.viewerMode == .ssh {
                        Text("The SSH tunnel connects to this computer’s own screen sharing port. You’ll sign in to SSH and screen sharing separately.")
                            .font(.caption).foregroundStyle(.secondary)
                    }
                    if !isNew { HostTrustControls(host: node.endpoint, port: UInt16(sshPort)) }
                }
                Section {
                    Picker("Streaming", selection: Binding(get: { node.effectiveProfile }, set: {
                        node.streamProfile = $0
                        if $0 != .balanced { node.macMotion = nil; node.linuxMotionVideo = nil }
                    })) {
                        ForEach(StreamProfile.allCases.filter { $0 != .accelerated || (node.viewerMode == .apple && node.tailnetPin == nil) }) { Text($0.rawValue).tag($0) }
                    }
                    if node.viewerMode == .apple {
                        Toggle("Adaptive motion", isOn: Binding(
                            get: { node.usesMacMotion },
                            set: { enabled in
                                if enabled { node.streamProfile = .balanced }
                                node.macMotion = enabled
                            }))
                            .help("Uses Balanced compression on the existing desktop. Reconnect to apply.")
                    }
                    if node.viewerMode != .apple {
                        Toggle("Adaptive screen updates", isOn: Binding(
                            get: { node.usesAdaptiveUpdates }, set: {
                                node.adaptiveUpdates = $0
                                if !$0 { node.linuxMotionVideo = nil }
                            }))
                            .help("Request updates ahead during motion and prioritize clicks and typing. Faster motion can use more data. Turn off for older servers or metered links. Reconnect to apply.")
                    }
                    if node.viewerMode == .ssh && node.nodeSystem == .linux {
                        Toggle("Linux motion video", isOn: Binding(
                            get: { node.usesLinuxVideo },
                            set: { enabled in
                                if enabled { node.streamProfile = .balanced; node.adaptiveUpdates = true }
                                node.linuxMotionVideo = enabled
                            }))
                            .help("Requires the optional Remote Nodes video helper on this computer and a matching shared display. Uses Balanced compression and adaptive updates. Reconnect to apply.")
                    }
                } footer: {
                    if node.usesLinuxVideo {
                        Text("Share the same screen with the Linux helper. Reconnect to use video over SSH with VNC fallback. Check Stream statistics for status.")
                    } else if node.usesMacMotion {
                        Text("Scroll and drag at up to 60 frames per second. Refresh details as movement settles. This uses Balanced compression on the existing display.")
                    } else if node.effectiveProfile == .accelerated {
                        Text("A compatible Apple silicon Mac creates a virtual display sized to this window over UDP. Signing in as the current console user can blank the physical display.")
                    } else if node.effectiveProfile == .bandwidth {
                        Text("Uses 15-bit color to reduce traffic. Gradients and photos may show banding.")
                    }
                }
            }.formStyle(.grouped)
            if let validation { Text(validation).foregroundStyle(.red).padding(.horizontal) }
            Divider()
            HStack {
                Spacer()
                Button("Cancel", role: .cancel) { dismiss() }.keyboardShortcut(.cancelAction)
                Button(isNew ? "Add Computer" : "Save", action: commit)
                    .keyboardShortcut(.defaultAction)
            }.padding(14)
        }.frame(width: 465, height: 540)
        .onAppear {
            port = String(node.viewerPort)
            sshPort = String(node.sshPort ?? 22)
            node.label = node.displayName
            if node.tailnetPin == nil { node.host = node.endpoint }
        }
    }
    private func commit() {
        let name = node.displayName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty, validHost(node.endpoint), let number = UInt16(port), number > 0,
              node.sshHost?.isEmpty != false || validHost(node.sshEndpoint) else {
            validation = "Enter a name, a valid host and a port from 1 to 65535."
            return
        }
        guard let ssh = UInt16(sshPort), ssh > 0 else {
            validation = "Enter an SSH port from 1 to 65535."
            return
        }
        node.sshPort = ssh
        node.sshHost = nil
        node.label = name
        node.port = number
        if node.sshHost == "" { node.sshHost = nil }
        if node.avatar == "" { node.avatar = nil }
        node = node.named(name)
        do { try save(node); dismiss() } catch { validation = error.localizedDescription }
    }

}
extension Node {
    func named(_ name: String) -> Node {
        var copy = self
        copy.name = name
        copy.badge = String(name.prefix(2)).uppercased()
        return copy
    }
}
