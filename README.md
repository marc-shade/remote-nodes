<img src="Resources/AppIcon.icon/Assets/Corgi.png" align="right" width="110" alt="Remote Nodes corgi icon">

# Remote Nodes

**Open a remote desktop or SSH terminal from a grid of computers on your Mac.** Give each computer a picture, arrange your cards into categories and connect to a machine you control. Remote Nodes runs locally. It needs no hosted account or developer-operated relay.

[Install](INSTALL.md) · [How it works](Docs/SDD.md) · [Contribute](CONTRIBUTING.md) · [Security](SECURITY.md) · [MIT license](LICENSE)

## Install from source

Use macOS 15 or later and full Xcode with the macOS SDK, Swift 6.1 or newer and Icon Composer support. Open Xcode once to finish setup. Run these commands in a directory without an existing `remote-nodes` folder.

```sh
git clone https://github.com/marc-shade/remote-nodes.git
cd remote-nodes
./Install.command --local
```

Open **Remote Nodes Local** in `~/Applications`. This build needs no Apple developer account. The first build downloads pinned Swift packages. The installer checks the app before and after copying and preserves any existing installation.

Prefer a ZIP? [Download the source](https://github.com/marc-shade/remote-nodes/archive/refs/heads/main.zip), expand it, open Terminal in the extracted folder and run `./Install.command --local`. See [installation, updates and troubleshooting](INSTALL.md).

## Choose an edition

| | Local | Direct |
| --- | --- | --- |
| Build and install | `./Install.command --local` | `./Install.command` |
| Requirements beyond Xcode | None | Apple Development signing identity |
| Remote desktops and SSH terminals | Yes | Yes |
| Computer pictures and categories | Yes | Yes |
| Smart Routing and optional Tailscale | Yes | Yes |
| Desktop widget | No | Yes |
| Sign-in | Once per session | Once per session by default. Saving requires matching provisioning |

Both editions start empty. They use separate app containers and do not import each other's computers. No prebuilt download is included in the source.

## Connect your first computer

1. Choose **File → Add Computer**. Enter a name and an address you have permission to use.
2. Choose **Desktop** for Mac screen sharing, VNC with trusted TLS or VNC over SSH. Choose **Terminal** for a shell without opening a desktop. The remote service must already be enabled.
3. Choose a photo, use initials or create a picture with Image Playground on a supported Mac. You can also copy drawing instructions and paste the result yourself. Save the card.
4. Open the card. When SSH presents a new host fingerprint, compare it with one obtained independently from the administrator. Stop if it differs.
5. Drag cards to reorder them. Choose **File → New Category** to group them or turn off **View → Show Categories** for a single grid. In Direct, **View → Widget Layout** controls the order on your desktop.

## Choose a network path

**Remote Nodes → Smart Routing** selects a path when a session starts or reconnects. For a single private IPv4 destination on an attached network, it prefers Thunderbolt Bridge, then Ethernet, then Wi-Fi. A failed initial connection temporarily moves that source to the back. The sandboxed editions use local interface information without sending ping probes. Turn the menu choice off for normal macOS routing. Existing connections keep their path.

Tailscale is optional. With the signed Tailscale app installed in Applications and connected, choose **Add Computer** or **Edit Computer → Choose Peer**. Match the device name and address before saving.

| Choice | When to use it | What happens |
| --- | --- | --- |
| Saved host | A LAN address, hostname or existing VPN route is enough | Use the saved destination. No Tailscale account is required |
| Tailscale Only | Require the selected Tailscale device for desktops and terminals | Check the device ID, address and tunnel before connecting. Stop if the peer changes or the tunnel is unavailable, even with Smart Routing off |
| SSH Backup | Keep a private LAN IPv4 address first and use the same computer over Tailscale if the LAN is unavailable | With Smart Routing on, use a verified alternate for new SSH connections, including VNC over SSH. Direct Mac and TLS screen sharing stay at the saved host |

For **SSH Backup**, first verify the SSH fingerprint independently on each address using the same port. You can use separate cards. A missing or mismatched fingerprint disables the backup. Close the computer’s open sessions before changing its policy. Changing the primary destination clears its previous saved login. Connecting by IP with trusted TLS requires a certificate valid for that IP.

**Stream statistics** shows an established route when available. Tailscale reports [direct and relayed connections](https://tailscale.com/docs/reference/connection-types). If a relay is slow, try **Lower bandwidth** and reconnect. Tailscale manages relay selection. A single stream uses one path at a time.

## Switch between sessions

Each display gets one **Node View**. Desktops and terminals open as tabs. Click a tab, press **Control-Tab** or **Control-Shift-Tab**, or open the same computer again to select its existing session. In Direct, the widget selects that tab too. **Command-W** closes the active tab.

Use **Window → Move Tab to Display** to send the active session to another monitor. You can also drag the session grip to that display. The other tabs stay put. **Command-L** brings up All Computers in a separate window.

## Tune scrolling and video

Edit the card, save and reconnect. Existing quality settings stay in place until you change them.

- **Mac account** offers **Adaptive motion** on the existing desktop. This selects Balanced compression and requests a fresh picture after scrolling or dragging settles. Choose **Lossless** for pixel accuracy.
- **VNC over SSH** on Linux offers [**Linux motion video**](Linux/VIDEO.md). Start the optional helper on the same screen. Check **Stream statistics** for hardware video, VNC fallback and retry. Normal VNC works without the helper.
- Fully hidden viewers request fewer updates on supported connections. A stale picture gets a refresh request on return. The server determines how quickly new content arrives.

## Data and trust

Connection details and normalized pictures stay in the app's local storage. Direct shares the computer list and artwork with its widget. Clipboard sharing starts off. Enabling it exchanges plain text with the selected desktop. Read **Remote Nodes → Privacy Policy** before connecting to a shared computer.

## Build and contribute

The macOS app uses SwiftUI and AppKit. In-process SSH uses SwiftNIO SSH and SwiftTerm. The VNC client, its source license and the Metal kernel source are included. Start with the [product requirements](Docs/PRD.md), [design](Docs/SDD.md) and [test specification](Docs/SPEC.md).

- [Contribution guide](CONTRIBUTING.md) and [release notes](CHANGELOG.md)
- [Maintainer release checks](RELEASE.md) and [third-party notices](THIRD_PARTY.md)
- [Report a bug](https://github.com/marc-shade/remote-nodes/issues) or [report a security concern privately](SECURITY.md)

## License

Copyright (c) 2026 Marc Shade. Remote Nodes code and artwork owned by the project are available under the [MIT license](LICENSE). You may use, modify, redistribute and sell copies while retaining the copyright and license notice. Third-party code and assets keep their [own licenses and notices](THIRD_PARTY.md).

## Gaps / not covered

Remote Nodes is a client. It does not install sharing services, unlock a machine after a restart or provide a hosted relay. A background or disconnected viewer may need a reconnect. The Intel build has been exercised under Rosetta. Coverage on physical Intel hardware and every supported macOS version is incomplete.
