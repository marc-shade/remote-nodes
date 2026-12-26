# Remote Nodes changelog

**2.7.0 (38) is the current source build.** Install from a checkout or source ZIP using [the installation guide](INSTALL.md). There is no prebuilt binary associated with this entry.

## 2.7.0 (38)

- Choose a source interface for new local desktop and SSH connections. Prefer a directly connected cable and temporarily avoid a source after a failed initial dial. Turn off Smart Routing to use the system route.
- Choose an optional Tailscale peer for a computer. Require that peer on every connection or set it as a backup for an existing SSH destination with matching trusted host keys.
- See the connected interface and Tailscale path in connection details where available. Existing computers retain their destinations. No Tailscale installation is required.

## 2.6.2 (37)

- Group desktops and terminals into one Node View per display. All Computers stays separate.
- Open an existing connection from a card, menu or widget to select its tab, including when the window is minimized or full screen.
- Use **Window → Move Tab to Display** to move a single session. Reopening that session uses its saved display.

## 2.6.1 (36)

- Reduce copies and allocations when decoding lossless Zlib rectangles. Preserve the existing picture if a rectangle fails validation.
- Slow supported subscriptions for hidden desktops and request a fresh image on return when stale. Focus changes alone do not throttle a visible window.
- Add **Adaptive motion** for Mac screen sharing. Use Balanced compression on the existing display and request a refresh when a burst settles.
- Add optional [Linux hardware video](Linux/VIDEO.md) over a second SSH channel. Keep VNC for controls, still images and recovery. Check **Stream statistics** for decoder status and manual retry.

## 2.6.0 (35)

### Connections

- Open Mac screen sharing, VNC with trusted TLS, VNC through an SSH tunnel or a separate interactive SSH terminal.
- Review new SSH host fingerprints before authentication. A changed fingerprint stops the connection.
- Resume a desktop after it returns to the foreground. A lost connection alone does not identify a remote reboot.
- Keep clipboard sharing off unless the user enables it for a desktop.

### Computer list

- Start with an empty list. Assign a picture, initials or an illustration to each computer.
- Drag cards to change their order. Create categories or hide them for a flat grid.
- Use the Direct widget to follow the app order or keep an independent layout.

### Building from source

- Local uses Xcode's local signing option. Direct uses an Apple Development identity and adds the widget.
- Both installers verify the app before and after installation. An existing copy is preserved.
- The [test suite](Docs/SPEC.md) covers SSH, a changing desktop over loopback, trust decisions and a selected set of VNC regressions.
- Pinned dependency details and license files are listed in [third-party notices](THIRD_PARTY.md).

## Gaps / not covered

The two editions use separate data. There is no automatic migration or update service. Direct requires matching provisioning for saved logins. Image Playground depends on the Mac and system settings. The regression selection excludes live host probes.
