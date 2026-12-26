# Remote Nodes product requirements

**A Mac user can add a computer, recognize it by its picture and connect to a desktop or terminal without a hosted account.** A contributor can inspect, build and test the software from a GitHub checkout.

| Decision | Product scope |
| --- | --- |
| Users | People authorized to connect to a Mac or Linux computer |
| Platform | macOS 15 or later, with Apple silicon and Intel executables |
| First launch | An empty list with a clear way to add a computer. No bundled accounts or saved destinations |
| Connections | Mac screen sharing, VNC with trusted TLS, VNC over SSH and a standalone SSH terminal |
| Organization | Drag cards, create categories, search and switch to a flat grid |
| Node View | Group sessions into one tabbed window per display, including full screen. Select the matching session on repeated opens. Move an individual tab between displays |
| Artwork | Initials, a file, Image Playground where supported or an explicit copy and paste of a drawing |
| Local | No signing account required. Session logins and a private list |
| Direct | Desktop widget. Saved passwords and device keys available with matching provisioning |

## What a user needs to do

1. **Connect for the first time.** Enter a name, address, operating system, ports and preferred action. Choose the desktop transport explicitly. Verify any new SSH host and sign in with a password or, when Direct is provisioned, an authorized device key. A terminal connection must work independently of screen sharing.
2. **Recognize and organize computers.** Change a picture without changing the connection. Drag cards between categories or move them with menu actions. Reorder cards freely with categories hidden. Search must leave the saved order intact.
3. **Open a favorite quickly.** Direct’s widget should follow the app by default. Switching to a custom order should retain previous choices. New computers should appear and removed computers should disappear on the next refresh. A favorite must keep targeting the same ID after reordering.
4. **Use several desktops safely.** Keep keyboard, pointer and clipboard activity tied to the intended viewer. Keep clipboard sharing off by default. A background viewer must resume with fresh content or indicate that recovery is needed.
5. **Handle interruption.** Keep the connected host visible, distinguish a lost connection from a confirmed restart, offer recovery without a repeated login loop, and stop retries when a user disconnects or trust fails. Never issue an automatic reboot, unlock, service reset or credential change.
6. **Control saved information.** When Direct is provisioned, save only with permission after authentication. Separate SSH and screen sharing logins. Forgetting a login must preserve a device key. Explain the consequences of removing a card that owns a key. Keep widget data separate from the app's login storage.
7. **Create a portrait privately.** Offer initials and file import independently of AI. Require a user action for each generation. Preview artwork before applying it. Save the card to publish it. Do not silently submit computer details, credentials, clipboard contents or remote screens.
8. **Choose how to stream.** Preserve existing Lossless settings. Offer motion control for the existing Mac screen and optional hardware video for an explicitly shared Linux desktop. A helper failure must leave the VNC controls and picture usable. Reduce work for hidden windows and refresh stale content on return.

9. **Choose how to reach each computer.** Prefer a reliable local connection when multiple interfaces reach the same host. Leave the operating system’s VPN and indirect routes intact. Offer a switch for normal system routing. Never migrate a healthy live session or replay an action on another route.
10. **Use Tailscale optionally.** Provide local peer selection with no administrator credentials. Let a user require the selected device or choose an SSH backup after verifying both host keys. An unavailable client must leave ordinary computers usable. Existing cards must keep their destinations until the user chooses a policy.

## Distribution

The source release on [GitHub](https://github.com/marc-shade/remote-nodes) is the primary distribution. A clone and an extracted ZIP must build without a developer’s home directory, a private package or a signing certificate in Local mode. Installation must preserve existing apps and leave security settings alone.

Contributors can review code, licenses, tests and build instructions before they install. If a binary is published separately, its release must identify the source revision, provide a checksum and pass the Direct signing and notarization checks in `RELEASE.md`.

## What counts as successful

- Smart Routing, the desktop, terminal and launcher work without Tailscale. A required peer mismatch blocks the connection. An SSH backup never changes a direct screen login, and disabling Smart Routing leaves a required peer in force.

- A new user can install Local from source, add a computer and open the intended session.
- A user can decline an unrecognized SSH key without sending a password. A changed key blocks unattended reuse.
- A user can move a card or change its image without opening a connection. Direct's widget reflects the saved layout after macOS refreshes it.
- A contributor can run connection tests on loopback with disposable credentials. No live fleet, paid service or AI client is required.
- A release preserves the upstream license texts and excludes personal machine records, account files, debug logs and development builds.

See the [functional specification](SPEC.md) for acceptance criteria and the [software design](SDD.md) for implementation details.

## Gaps / not covered

These requirements describe intended behavior. A specific host may need local configuration, a separate desktop password or an unlock after restart. Automatic discovery, remote service setup, unattended unlocks and automatic software updates are outside this product.
