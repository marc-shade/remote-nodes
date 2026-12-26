# Remote Nodes software design

**Two sandboxed macOS projects share the client code.** Local uses one app target. Direct embeds a widget and can use profile-backed Keychain storage. Each edition has its own bundle identifier, launch scheme and computer list.

## Build targets

| Property | Local | Direct |
| --- | --- | --- |
| Project | `RemoteNodesLocal.xcodeproj` | `RemoteNodesDirect.xcodeproj` |
| App ID | `com.2acrestudios.RemoteNodes.Local` | `com.2acrestudios.RemoteNodes.Direct` |
| Launch scheme | `remotenodes-local` | `remotenodes-direct` |
| Data | App container. No widget or saved passwords | Team-prefixed app and widget group. Saving requires matching provisioning |
| Signing | Xcode Sign to Run Locally | Apple Development for source installs. Developer ID for a separate download |

`Sources` holds the launcher, editor, viewer and widget. `Client/Sources` supplies the in-process session components and guide. `Client/Shell` builds the SSH library. `Vendor/rootshell-vnc` contains the VNC client and rendering code. The `RN_LOCAL_INSTALL` compilation condition selects the standalone catalog and hides actions that require a widget.

The installer invokes Xcode with pinned packages. It verifies the product, copies it to a private temporary directory in the destination and verifies that copy. An exclusive rename installs the product only if its destination is still free. It then verifies the installed copy. The installer requires a directory within the current user's home and rejects symbolic links in the path.

## Catalog and routing

`Sources/Catalog.swift` defines each node's stable UUID, destination, display preferences, optional artwork and launch URLs. `Sources/App.swift` owns `NodeStore` and the session windows. Catalog reads distinguish a missing file from an unreadable file. Publication writes an atomic JSON file, updates the in-memory catalog, and requests only the affected widget timelines in Direct. macOS controls when a requested timeline appears.

`DisplayOrder.swift` reconciles membership and saved order with current IDs. `ComputerOrder.swift` applies moves at the drop destination. Search filters a projection. It does not change stored order. The menu and widget can use the unfiltered order. The widget keeps its own custom order even while following the app. Both widgets resolve IDs against the catalog. The launcher refuses URL-supplied credentials, ports, queries and fragments. Incoming links select an existing card, list or page.

## Network path selection

Smart Routing runs on a background worker at connection time. A 500 ms budget covers ordinary lookups. The kernel source is read without sending a datagram. Only a single, unambiguous private IPv4 address on an active physical subnet is eligible. Loopback, Internet, VPN, link-local and ambiguous destinations stay with macOS. A path change invalidates cached local link information. The first path notification initializes the monitor.

Local and Direct rank directly connected Thunderbolt Bridge, Ethernet and Wi-Fi without running external probes. Concurrent lookups for one address share a survey. Reuse valid results for 12 seconds. Move a source behind other choices for 20 seconds after a failed initial TCP dial. Pass the selected source into Network.framework or SwiftNIO. Keep the old session on its original connection. A new route never replays a password, keystroke or command.

**Tailscale Only** has priority over the Smart Routing switch. A card stores the selected peer ID and IPv4 address separately from the saved host. Check the signed app in Applications and read local [Tailscale status](https://tailscale.com/docs/reference/tailscale-cli?tab=macos). Reads can share an in-flight request. No subsequent dial can rely on cached status. Reject malformed data, missing or ambiguous peers, expired keys and offline devices. Require a matching Tailscale network extension, source address and kernel route. A required source has no fallback. The viewer uses standard streaming to avoid a separate Apple media path. SSH and screen credentials retain their own validation.

**SSH Backup** applies only to new SSH transports. The original address must be a saved private IPv4 address. When the LAN is absent or all its eligible sources recently failed, recheck the selected Tailscale device and require the same SSH fingerprint at both addresses and the same port. Verify the presented fingerprint again before authentication. Keep the original account. The widget and launch URLs select the saved card, so they cannot inject a peer or weaken its policy.

The Tailscale client controls path negotiation and access policy. A reported direct path, peer relay or DERP relay describes the active peer connection. Idle peers have no asserted live path. Remote Nodes never changes system routes, VPN configuration or access rules.

## Session and transport

`Sources/NodeViewTabs.swift` groups session windows by the display of each native tab group's selected window. The launcher stays separate. A widget, card or menu request selects the existing window for the node ID and session kind. Selection waits for full-screen and minimize transitions to settle. Each tab keeps its own content view, first responder and close action. `WindowPlacement.swift` saves the group's windowed geometry separately for each node and kind. The display canvas treats inactive tabs as hidden even when AppKit lists their windows as visible.

1. A user chooses Desktop or Terminal. The app looks up a session by card and kind. A changed destination requires reopening the old session. Each window owns its input focus and connection lifetime.
2. For screen sharing, `Sources/Viewer.swift` selects Mac authentication, trusted TLS or a custom SSH transport. The app creates `ShellTunnel` for the selected card only. It opens a direct TCP/IP channel to the remote computer's loopback screen port. No local listener or external SSH process is required. A tunnel failure never switches to a direct VNC session.
3. `Client/Sources/ShellAccess.swift` checks the presented public fingerprint against a host-and-port pin. A new host needs explicit confirmation. Recheck the pin after awaiting the sheet so a concurrent window cannot silently replace it. A rejected or changed key stops authentication. The screen and shell logins have independent storage and pin checks.
4. `Client/Shell/Sources/NodeSSH/SSHConnection.swift` owns an authenticated connection and its primary channel. A desktop may also open one optional video channel on the same connection. It uses bounded input buffering with demand-driven reads. Incoming byte-buffer slices are consumed by advancing their read indices. The client caps queued data at 8 MiB and 4,096 fragments. Disconnect closes outstanding work and resolves waiting reads.
5. `ShellTerminal.swift` requests an SSH pseudo-terminal, feeds received bytes to SwiftTerm, handles resize and serializes outgoing data. The terminal never starts a local shell. Remote HTTP and HTTPS links require local confirmation. Closing a temporary shell can terminate foreground jobs.
6. `RemoteCanvas.swift` drives focus, pointer and viewport visibility. Background recovery preserves transport and decoder state. The recovery screen describes an interruption and the next attempt. Remote lock screens still belong to the remote computer.

## Motion and visibility

Existing catalogs decode with both motion options off. A Mac account uses Adaptive motion only with Balanced compression. The existing Apple DCT negotiation stays in place. The viewer targets 60 Hz while scrolling or dragging, coalesces a short tail of updates, then restores the previous target. A quiet, changed screen can receive a full request at most once per eight seconds. The server still chooses the encoding. This request does not start failure recovery.

After 350 ms hidden, the client requests one update per second on adaptive conventional VNC and slows supported Apple lossless subscriptions. It leaves Apple media and DCT subscription timing unchanged. On return it restores normal demand, checks picture age and avoids duplicating a pending repair. Decoding remains ordered and the control channel stays live. Zlib can retain one uniquely owned, same-sized output buffer up to 32 MiB per decoder.

[Linux motion video](../Linux/VIDEO.md) requires an explicitly enabled Linux SSH card with adaptive updates and Balanced compression. Only the verified desktop transport can open a noninteractive video channel. The helper runs a fixed command and accepts the matching VNC port and dimensions. The human sharing the display must select the same desktop. Visible video reduces VNC polling to a 250 ms interval. Input and the cursor remain on VNC. A missing frame, idle marker or decoder failure restores the VNC layer. Hiding, resizing or disconnecting closes the child. A failed helper can be retried in Stream statistics.

The RNV1 greeting contains the four ASCII bytes followed by unsigned 16-bit port, width and height in network byte order. The publisher echoes the greeting before its first frame. Each packet starts with two big-endian 32-bit values, byte length then sequence, followed by one Annex B H.264 access unit of at most 4 MiB. Sequences start at one. A zero length and sequence indicate idle and leave the count unchanged. A new stream or a return from idle requires SPS, PPS and IDR. The viewer acknowledges each accepted sequence, including zero, with four bytes. The host can discard superseded raw captures before encoding. Encoded frames must remain in order.

## Credential and data boundaries

The Direct app and widget share `$(DEVELOPMENT_TEAM).com.2acrestudios.RemoteNodes.Direct.catalog`. The catalog contains display and routing data, including addresses and normalized portrait bytes. When provisioned, Direct uses its signed `com.apple.application-identifier` entitlement as the explicit access group for data-protection Keychain items. The widget receives its own application identifier and no shared login group. An unprovisioned development build offers one-time login only.

Viewer and SSH account records incorporate the card and destination. Device keys belong to the card. Credentials are saved only on successful connection when the user requests it. Forgetting an SSH or viewer login leaves the device key intact. A confirmed card removal attempts credential and device-key removal before publishing the updated list. File writes and Keychain operations do not form a single transaction. A reported storage failure requires verifying the remaining records before retrying.

## Image processing

`PortraitEditor.swift` owns file selection, consent, preview and cancellation. `PortraitArtwork.swift` uses ImageIO to check type, dimensions and input size, normalize orientation, center-crop, and produce a 256-pixel square PNG. A bounded drawing parser accepts numeric paths and colors and rasterizes them with Core Graphics. Instructions or executable model output are never run. `PortraitPNG` derives a cache key once per import or decode, stores only PNG data in JSON and lets `NodeIcon` reuse thumbnails across redraws.

On supported Macs the system image sheet receives the typed description. Manual handoff copies a bounded drawing brief and reads text only after Paste Drawing. The user selects the external tool and decides what to send. The app never runs generated code.

## Renderer

The vendored `FramebufferSurfacePool` tracks modified rectangles per presentation surface. It considers the newest rectangles first so tiles can complete one row, limits extra copied area when merging touching updates and expands the least costly existing region at the 16-rectangle limit. The framebuffer remains authoritative. A presented surface cannot be reused while a consumer holds it.

The macOS brightness presenter loads the optional extended-range effect from the signed SwiftPM resource bundle. Its source lives in `Vendor/rootshell-vnc/Metal`. Compile it offline with `/bin/bash Vendor/rootshell-vnc/Metal/build.sh "$work/metal-review"` using a new output directory. The script supplies the Metal source on standard input so the binary omits the builder’s home path. Compare the result to `Vendor/rootshell-vnc/Sources/rootshellVNC/Resources/VNCBrightness.metallib` before updating that file. Recheck pixel output after compiler changes. Both installers compare the packaged library with this resource. A missing or unreadable effect reports a diagnostic and leaves the regular display layer visible.

## Verification

`tools/verify_source.py` checks project paths, package locks and license records. `tools/checks.py` derives a signed test target with its own identity, group and entry point. That target runs a loopback SSH terminal and a tunneled test desktop. The production app does not start those services. The [test specification](SPEC.md) describes the gates and manual checks.

## Gaps / not covered

This document describes the implementation. It cannot establish live server compatibility, how quickly macOS refreshes a widget or how a particular account grants Keychain access. Test each release on the target systems.
