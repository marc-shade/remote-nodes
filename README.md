<img src="Resources/AppIcon.icon/Assets/Corgi.png" align="right" width="94" alt="Remote Nodes app icon">

# Remote Nodes for macOS

Open a Mac or Linux desktop, start an SSH terminal and organize your computers in one place. The list starts empty. Each card can have a picture, a preferred connection and a category.

**Install from source on your Mac.** This private repository contains two local build options for version 2.6.0 (35). Neither replaces an existing installation. A prebuilt public download is not available yet.

## Quick install

Use macOS 15 or later and full Xcode with the macOS SDK and Icon Composer support. Open Xcode once to complete setup. The first build needs internet access for pinned Swift packages. You need read access to this repository.

```sh
gh repo clone marc-shade/remote-nodes
cd remote-nodes
./Install.command --local
```

Open **Remote Nodes Local** in your home folder’s **Applications** directory. The installer checks the app before and after copying it. It never launches a session, requests admin privileges or changes system trust.

If you already have an Apple Development identity and want the desktop widget, run `./Install.command` in the same checkout. That builds **Remote Nodes Direct**. The two editions use separate computer lists.

| Feature | Local | Direct |
| --- | --- | --- |
| Screen sharing, trusted TLS, VNC over SSH | Yes | Yes |
| SSH terminal, portraits and categories | Yes | Yes |
| Developer certificate required to build | No | Apple Development |
| Desktop widget | No | Included |
| Sign-in | One time per session | One time by default. Saving requires matching provisioning profiles |
| Install location | `~/Applications/Remote Nodes Local.app` | `~/Applications/Remote Nodes Direct.app` |

[Full installation, updates and troubleshooting](INSTALL.md) also covers downloading the source ZIP without the GitHub CLI. [Packaging and release checks](RELEASE.md) explains what a maintainer must verify before offering a signed disk image.

## Connect a computer

1. Choose **File → Add Computer**. Enter an address you have permission to use.
2. Choose **Desktop** or **Terminal**. For a Mac, enable Screen Sharing on the host. For a tunnel, the SSH service must permit forwarding to the screen-sharing port on that host.
3. Choose an image file, use initials or generate an illustration. Image Playground appears on supported systems. The manual drawing option involves an explicit copy and paste. Save the card.
4. Open the card. Compare a new SSH fingerprint with one obtained independently from the computer’s administrator before approving it. A changed fingerprint requires confirmation with the administrator.
5. Drag cards, use **File → New Category** or turn off **View → Show Categories** for a flat grid. In Direct, use **View → Widget Layout** to follow the app order or arrange widget favorites independently.

## How data is handled

The app talks to computers you select. It uses no developer-operated account or relay. Text clipboard sharing starts off. Your chosen pictures are stored as normalized square copies. Consider who can see your desktop before adding a widget. See **Remote Nodes → Privacy Policy** in the app.

The sandboxed build uses Swift, SwiftUI, AppKit, SwiftTerm, SwiftNIO SSH and the included VNC client. Its [dependency licenses](Resources/Licenses), [additional notices](Store/Resources/SSHNotices) and [VNC license](Vendor/rootshell-vnc/LICENSE) travel with the source. The private repository does not grant a general redistribution license for the application.

## Gaps / not covered

The two source builds are for local use. No App Store product, notarized download, bundled credentials, hosted desktop, background administration service or automatic updater is supplied. A physical Intel Mac, every supported OS version and every remote server configuration have not been tested.
