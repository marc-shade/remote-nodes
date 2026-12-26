import SwiftUI

/// This guide is part of the application. It works without network access and
/// never needs to know the user's computer list or connection settings.
struct AppGuide: View {
    enum Topic: String, CaseIterable, Identifiable {
        case help = "Getting Started"
        case privacy = "Privacy Policy"
        var id: String { rawValue }
    }

    @State var topic: Topic
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 12) {
                Image(systemName: "display.2").font(.title).foregroundStyle(.tint)
                Text("Remote Nodes").font(.title2.weight(.semibold))
                Spacer()
                Picker("Topic", selection: $topic) {
                    ForEach(Topic.allCases) { choice in Text(choice.rawValue).tag(choice) }
                }.pickerStyle(.segmented).labelsHidden().fixedSize()
            }.padding(20)
            Divider()
            ScrollView {
                VStack(alignment: .leading, spacing: 20) {
                    if topic == .privacy { privacy } else { help }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .textSelection(.enabled).padding(22)
            }.id(topic)
            Divider()
            HStack {
                if let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String {
                    Text("Version \(version)").font(.caption).foregroundStyle(.secondary)
                }
                Spacer()
                Button("Done") { dismiss() }.keyboardShortcut(.defaultAction)
            }.padding(14)
        }.frame(width: 602, height: 520)
    }

    private func section(_ title: String, _ text: String) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            Text(title).font(.headline).accessibilityAddTraits(.isHeader)
            Text(text).lineSpacing(2).fixedSize(horizontal: false, vertical: true)
        }
    }

    @ViewBuilder private var help: some View {
        section("Add your first computer", "Choose File › Add Computer. Enter a name and the address of a computer you’re authorized to use. Choose Desktop or Terminal as the action for its portrait. Save the card, then open it to sign in.")
        section("Choose a network path", "Remote Nodes › Smart Routing prefers a direct cable on a local network and remembers initial connection failures briefly. Turn it off to follow macOS for new connections. Stream statistics shows the connected address. Existing sessions stay on their original connections.")
        section("Use Tailscale", "Tailscale is optional. With the Tailscale app in Applications, choose Add Computer or Edit Computer, then Choose Peer. Select Tailscale Only to require that device and its tunnel. SSH Backup keeps a private LAN address first. Verify the SSH fingerprint at both addresses separately before selecting a backup. Direct screen sharing always uses the selected address.")
        section("Check a Tailscale connection", "Look in Stream statistics for Direct, Peer relay or DERP relay. Relays can add delay. For limited bandwidth, try Lower bandwidth and reconnect. If a trusted device changes, confirm the new address independently before choosing it again. Turning off Smart Routing keeps Tailscale Only in effect.")
        section("Choose a desktop connection", "For a Mac, enable Screen Sharing on the host and select Mac account. For a server with a trusted certificate, choose VNC with trusted TLS. For VNC over SSH, the SSH server must allow forwarding to its own screen sharing port. The SSH and screen sharing logins can differ.")
        section("Tune a desktop", "Edit a computer and reconnect after saving. On a Mac, Adaptive motion uses Balanced compression and requests a fresh picture after scrolling or dragging. Choose Lossless for exact pixels. Hidden viewers reduce updates on supported connections and refresh on return.")
        section("Use Linux video", "On an authorized Linux desktop, start the optional helper described in Linux/VIDEO.md. Match the screen, VNC port and dimensions. Enable Linux motion video on a VNC over SSH card. Stream statistics shows whether the decoder is active. Retry there if the viewer fell back to VNC.")
        section("Open a terminal", "The remote computer needs an SSH server and an account that can open a shell. Enter the SSH port on the card. Verify the first fingerprint against a trusted source before connecting. If the key changes, confirm the replacement with the administrator before using Forget Host Key in Edit Computer.")
        if Vault.canRemember {
            section("Sign in with a device key", "Select Device Key, then Create SSH Key. Authorize the displayed public key on your remote account before connecting. Removing the card deletes its private key from this Mac. Keep another way to sign in.")
        }
        #if RN_LOCAL_INSTALL
        section("Personalize your list", "Edit a computer to choose a picture, use initials or generate an illustration. Drag cards to reorder them. File › New Category creates a group.")
        #else
        section("Personalize your list", "Edit a computer to choose a picture, use initials or generate an illustration. Drag cards to reorder them. File › New Category creates a group. Under View › Widget Layout, follow the app order or keep a separate order. macOS schedules widget refreshes.")
        #endif
        section("If the desktop is unavailable", "Check that the computer is awake, its sharing service is running and the address and ports are correct. Check Local Network permission in System Settings. After a restart, the computer may require somebody to unlock it there. A lost connection alone cannot confirm a reboot.")
    }

    @ViewBuilder private var privacy: some View {
        section("Connections you choose", "Remote Nodes connects to computers you add. Your login, terminal input, screen interactions and any shared text go to the computer you select. Its administrator may log activity. Remote Nodes has no developer-operated relay, advertising or analytics service.")
        section("Optional Tailscale integration", "The signed Tailscale app provides local status for peer selection, route checks and connection details. Only the chosen device ID and address are added to the card. Remote Nodes does not request Tailscale administrator access, change your VPN settings or keep a copy of the peer list.")
        #if RN_LOCAL_INSTALL
        section("Your computers", "Your list, portraits and categories stay in this app’s private storage on this Mac. Remove a computer to clear its card and picture.")
        #else
        section("Your computers and widget", "Names, addresses, ports, connection choices, portraits, category order and widget layout stay in the app’s shared storage on this Mac. The widget reads that list and may show names and pictures to anyone who can see it. It does not receive saved passwords or private keys.")
        #endif
        #if RN_LOCAL_INSTALL
        section("Sign-in", "This local build uses one-time logins. It does not save passwords or create device keys. SSH host fingerprints are stored separately by address and port.")
        #else
        section("Logins and SSH identity", "Saved logins and device keys use this app’s private Keychain access on this Mac. SSH host fingerprints are stored separately by address and port. Close active sessions before clearing saved credentials. Forget Saved Login removes a selected login. Removing a computer removes its card, portrait, saved logins and any device key made for the card. Remove the matching public key on the server separately.")
        #endif
        section("Video sharing", "Linux motion video opens a separate channel on the verified SSH connection to run the remote-nodes-video helper. The remote account controls which screen it shares. Stop the publisher on Linux to end sharing with that account, even after closing a viewer.")
        section("What stays after removal", "An approved SSH fingerprint can apply to other cards. Use Edit Computer › Forget Host Key before removing the last matching card if you want to clear it. Window and display preferences can remain on this Mac. Backups, remote records and clipboard history are controlled separately.")
        section("Clipboard", "Desktop clipboard sharing starts off. Turn it on only for a desktop you trust. Turn it off to stop automatic sharing. Copying drawing instructions and pasting a drawing are separate clipboard actions you choose.")
        section("Images and AI", "Choosing a picture saves a cropped copy. The original file stays in place. Image Playground receives the description you enter when you open it. If you copy instructions to another AI client, that client handles your text under its own privacy and history settings. Remote Nodes does not include addresses, passwords or screen content in drawing instructions. Choose Use Initials and save to clear a picture.")
    }
}
