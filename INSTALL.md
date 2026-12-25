# Install Remote Nodes on your Mac

**Use Local for a certificate-free install or Direct when you need the desktop widget.** Both build from the checked-out source and install into your own Applications folder. Each starts with its own empty computer list. They have separate bundle IDs, URL schemes and storage. A computer added to one will not automatically appear in another.

## 1. Get the source

Install full Xcode and complete its first launch. The app requires macOS 15 or later. The project uses Swift 6.1 or later for the SSH package and an Icon Composer app icon. Command Line Tools alone are insufficient. The build scripts use the system Python supplied with the developer tools.

Choose a directory that does not already contain a folder called `remote-nodes`. With Git installed, run the following.

```sh
git clone https://github.com/marc-shade/remote-nodes.git
cd remote-nodes
```

Alternatively, choose **Code → Download ZIP** on the [GitHub project](https://github.com/marc-shade/remote-nodes). Expand the archive and open Terminal in the extracted folder. GitHub CLI users can also run `gh repo clone marc-shade/remote-nodes` from a new parent directory.

Review the source before running the installer. The first build fetches pinned Swift dependencies. There is no install-time download of a prebuilt Remote Nodes executable. Keep macOS protections enabled. If the origin is unclear or macOS raises a security warning, stop and confirm the source with the maintainer.

## 2. Pick one build

### Local without a developer account

```sh
./Install.command --local
```

Use this option if you have no developer account. Xcode signs this app for local execution. It uses the macOS app sandbox and stores the list in this app’s container. No shared widget group is configured. Credentials are used for the current session only. This build is for the computer that compiled it. Do not send the resulting application to another user.

### Direct with a development certificate

```sh
./Install.command
```

Direct looks for one valid Apple Development identity in Keychain. It uses the certificate’s team to isolate the shared catalog. If multiple identities qualify, inspect `/usr/bin/security find-identity -v -p codesigning` locally and set `RN_SIGNER_SHA1` to the full 40-character fingerprint of the intended public certificate in your current shell. Avoid sharing the output.

By default the build supports one-time sign-in. To test opt-in Keychain storage using existing development profiles, set `RN_APP_PROFILE` and `RN_WIDGET_PROFILE` to their exact names or UUIDs before building. Both profiles must be valid for your team and match the app and widget. The accounts, profile names and private keys stay outside the repository.

### Find and open the app

From Finder, choose **Go → Go to Folder** and enter `~/Applications`. Open **Remote Nodes Local** or **Remote Nodes Direct**. The installer does not launch an interactive window. Private signing prompts, if any, belong in the system dialog only.

Direct includes the desktop widget. After the first launch, add **Remote Nodes Direct** from the macOS widget gallery. If the list changes, macOS chooses when to apply a refresh. Local has no widget.

## 3. Verify or change the destination

The following commands inspect an existing installation of this source version. A Local check verifies the app's structure, packaged licenses and signature without executing a user-supplied binary. The Direct check requires the selected Apple Development identity and runs the verified executable's startup check.

```sh
/usr/bin/python3 -I -B tools/direct.py verify --local
/usr/bin/python3 -I -B tools/direct.py verify
```

Run the command that corresponds to the installed edition. To choose another directory under your home folder, use the same `--to` option when installing and verifying. The installer rejects symlinks and preserves existing copies.

```sh
./Install.command --local --to "$HOME/Applications/Remote Nodes Testing"
/usr/bin/python3 -I -B tools/direct.py verify --local --to "$HOME/Applications/Remote Nodes Testing"
```

A different folder alone does not create a separate catalog. Copies with the same app identity can share data. Use a separate macOS account for a clean-room test.

## Update or roll back

1. Obtain the intended revision and review its release notes. Run `/usr/bin/python3 -I -B tools/direct.py build --local` or omit `--local` for Direct. Leave your current app in place until that succeeds.
2. Record the new path printed by the build. Close remote sessions, then quit the installed edition. Keep a backup of the previous app and its data before changing versions. Use the same edition and signing team for an update.
3. Move the previous application to a private backup folder, then rerun the corresponding installer. Verify it and check the computers you expect. If the new version fails, quit it, move it aside and restore your backup. A previous version may require its own matching data backup.
4. For a third-party download, use only a published, notarized disk image. Keep the build for local execution on the Mac that compiled it.

## Troubleshooting

- **Xcode was not found.** The default developer directory is `/Applications/Xcode.app/Contents/Developer`. Set `DEVELOPER_DIR` in your current shell when using another Xcode installation.
- **Signing stopped.** Use `--local` if you do not need the widget. Direct never silently falls back to another identity or a different edition. An existing build stays in place when a new build fails.
- **A dependency cannot resolve.** Check connectivity and Xcode compatibility. Preserve the committed package locks. Build logs stay under `~/Library/Caches/RemoteNodesDirect`. Review logs for personal paths and signing details before sharing.
- **Connection refused or locked screen.** Check the host, selected service, port and Local Network permission. A remote restart may require somebody at that machine to unlock it. Never approve an unexpected host fingerprint.

## Gaps / not covered

These instructions cover source builds. Updates are manual. The installer does not enroll an account, create a signing identity or migrate passwords. Identity changes between locally signed builds can trigger a new macOS data-access confirmation.
