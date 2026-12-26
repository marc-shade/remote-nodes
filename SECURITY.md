# Security and privacy

**Keep sensitive reports private.** If you believe you found a security problem, use [GitHub private reporting](https://github.com/marc-shade/remote-nodes/security/advisories/new) when it is available. If GitHub does not offer that form, request a private contact channel from the maintainer without disclosing the issue publicly.

Include the affected version or commit, macOS version, edition, connection type, observed impact and steps using a system you are authorized to test. Use a disposable setup. Never send passwords, private keys, session data, production computer lists, terminal history, personal images or full environment dumps.

## Using the client

- Connect only to computers you are authorized to use. Compare the first SSH host fingerprint through an independent channel. Verify a changed fingerprint with the system owner before clearing a saved pin.
- Choose the transport appropriate for the remote service. Mac screen sharing, trusted TLS and SSH tunneling use different authentication and protection mechanisms. A login prompt alone does not establish that the whole session is encrypted.
- The Local build uses session credentials. Direct can save credentials with matching provisioning and explicit permission. Maintain another sign-in method before removing a card with a device key.
- Protect the macOS account and backups. A computer list can contain addresses, account names, ports and pictures. The Direct widget can make machine names and portraits visible to people nearby.
- Clipboard sharing is optional. Enabling it lets text move between your Mac and the chosen desktop. Remote applications and clipboard managers can retain copies.
- A photo import creates a normalized local copy. Image Playground is subject to system availability. When using the manual drawing workflow, review the instructions and choose where to send them. The other service’s policies apply to anything you share.

## Network selection

Tailscale is optional. The client verifies the installed Tailscale application before requesting local status. Selecting a peer stores its device ID and IPv4 address on the card. Remote Nodes does not collect administrator tokens, change access rules or start the VPN. Review your own [tailnet access policy](https://tailscale.com/docs/features/access-control/grants) and the permissions on the remote service separately.

**Tailscale Only** requires a matching device, route and local tunnel source on each new connection. An ordinary saved IP in the Tailscale range does not enable that policy. A screen-sharing service still needs its own authentication. Apple high performance streaming uses an additional path, so a pinned computer uses standard streaming.

**SSH Backup** requires prior matching trust at the original LAN address and the selected Tailscale address. The app rechecks the key received from the backup before sending authentication. It never learns a replacement key during failover. Removing a trusted fingerprint prevents that backup from authenticating.

## Software distribution

Build from a revision you trust. Preserve macOS protections and investigate unexpected signing prompts. Only use a prebuilt disk image when the maintainer has published a signed, notarized release and matching checksum. Never share an application signed for local execution as a general download.

## Gaps / not covered

The project makes no guarantee of a response deadline or a fixed maintenance period for older versions. A client's checks cannot establish the security of the remote computer, remote service or another user's account.
