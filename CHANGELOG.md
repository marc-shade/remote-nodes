# Remote Nodes changelog

**2.6.0 (35) is the current source build.** Install from a checkout or source ZIP using [the installation guide](INSTALL.md). There is no prebuilt binary associated with this entry.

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
