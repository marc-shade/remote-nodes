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

## Session and transport

1. A user chooses Desktop or Terminal. The app looks up a session by card and kind. A changed destination requires reopening the old session. Each window owns its input focus and connection lifetime.
2. For screen sharing, `Sources/Viewer.swift` selects Mac authentication, trusted TLS or a custom SSH transport. The app creates `ShellTunnel` for the selected card only. It opens a direct TCP/IP channel to the remote computer's loopback screen port. No local listener or external SSH process is required. A tunnel failure never switches to a direct VNC session.
3. `Client/Sources/ShellAccess.swift` checks the presented public fingerprint against a host-and-port pin. A new host needs explicit confirmation. Recheck the pin after awaiting the sheet so a concurrent window cannot silently replace it. A rejected or changed key stops authentication. The screen and shell logins have independent storage and pin checks.
4. `Client/Shell/Sources/NodeSSH/SSHConnection.swift` owns a single connection and channel. It uses bounded input buffering with demand-driven reads. Incoming byte-buffer slices are consumed by advancing their read indices. The client caps queued data at 8 MiB and 4,096 fragments. Disconnect closes outstanding work and resolves waiting reads.
5. `ShellTerminal.swift` requests an SSH pseudo-terminal, feeds received bytes to SwiftTerm, handles resize and serializes outgoing data. The terminal never starts a local shell. Remote HTTP and HTTPS links require local confirmation. Closing a temporary shell can terminate foreground jobs.
6. `RemoteCanvas.swift` drives focus, pointer and viewport visibility. Background recovery preserves transport and decoder state. The recovery screen describes an interruption and the next attempt. Remote lock screens still belong to the remote computer.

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
