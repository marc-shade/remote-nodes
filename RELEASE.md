# Check and package Remote Nodes Direct

**Only a verified Developer ID disk image is eligible for direct download.** Use source builds privately on the Mac that compiles them. The Mac App Store product has its own identifiers, profiles and submission process. Its archive and the personal edition are intentionally absent from this repository.

## Test the source

Run from a clean checkout. Check the version in both targets and confirm that any tag points to the exact revision you tested.

```sh
/usr/bin/python3 -I -B tools/direct.py check-source
/usr/bin/python3 -I -B tools/direct.py build --local
/usr/bin/python3 -I -B tools/direct.py build
```

Use the [installation guide](INSTALL.md) to inspect installations and test rollback on a dedicated account. Add `--both` to the build or install command to execute the second slice on Apple silicon with Rosetta. Each build includes both architectures even when only one can execute on the build Mac.

Run the independent loopback integration test with Xcode, an Apple Development identity, CMake, Ninja and uv available.

```sh
/usr/bin/python3 -I -B tools/checks.py
```

The test builds a separate signed sandbox client, fetches a checksum-pinned test server and uses Python 3.13 with AsyncSSH. It binds only to `127.0.0.1` and generates temporary credentials in memory. Require `GROUP OK`, `TRUST OK`, `TERMINAL OK`, `DISPLAY OK` and `CHECKS COMPLETE`, with two logins, one terminal, one forward and zero rejected requests. The check uses a generic owl illustration as an image input. It calls no AI provider. Add `--both` on a compatible Apple silicon Mac to repeat for Intel.

## Private packaging rehearsal

```sh
/usr/bin/python3 -I -B tools/release.py preview --output "$HOME/Downloads/Remote-Nodes-Preview"
```

Use a new output directory. To avoid rebuilding a local Direct app you just compiled, pass `--app` followed by its full path. The script verifies the development signature, creates the disk image with an Applications shortcut, mounts it read-only, copies the app into temporary storage, detaches and checks the copy. A filename containing `LOCAL-ONLY` identifies a private rehearsal. Do not upload that image. The preview makes no request to Apple's notary service.

## Developer ID release

1. Review the intended source revision, pinned dependency licenses, image rights, privacy text, signing team and the clean-install test plan. Verify no personal data, signing assets or developer build products are tracked. Keep an independently verified previous release for rollback.
2. Use a [Developer ID Application certificate](https://developer.apple.com/help/account/certificates/create-developer-id-certificates/) with its private key on the signing Mac. Confirm the team owns both explicit identifiers, `com.2acrestudios.RemoteNodes.Direct` and `com.2acrestudios.RemoteNodes.Direct.Widget`. Use existing matching Developer ID profiles for this release pipeline’s provisioned app and widget. Set `RN_APP_PROFILE` and `RN_WIDGET_PROFILE` in the shell to the exact profile names or UUIDs. The app and widget use `$(DEVELOPMENT_TEAM).com.2acrestudios.RemoteNodes.Direct.catalog`. Check [supported macOS capabilities](https://developer.apple.com/help/account/reference/supported-capabilities-macos/) for the chosen team.
3. Run `/usr/bin/python3 -I -B tools/release.py preflight`. It checks local identity availability and profile selections. The subsequent build validates the embedded profiles. Preflight alone cannot establish eligibility.
4. With authorization to send the build to Apple, set `RN_NOTARY_PROFILE` to the name of an existing notarytool Keychain profile. Never put a credential in the source, release notes or shell history. Only the following action sends the app and disk image to Apple's [notarization service](https://developer.apple.com/documentation/security/notarizing-macos-software-before-distribution/).

```sh
/usr/bin/python3 -I -B tools/release.py notarize \
  --keychain-profile "${RN_NOTARY_PROFILE:?Select an existing notarytool profile}" \
  --output "$HOME/Downloads/Remote-Nodes-Distribution"
```

The command creates a fresh build with hardened runtime and timestamped signatures. It first notarizes a ZIP of the app and staples the ticket to the app. It then [packages and signs the DMG](https://developer.apple.com/documentation/xcode/packaging-mac-software-for-distribution), requires a second accepted result, staples the image and checks Gatekeeper on the image and the copied app. It does not publish a GitHub release.

5. Check the new output directory and run `/usr/bin/shasum -a 256 -c SHA256SUMS.txt` inside it. Record the two Apple submission IDs separately. Test a real download on a clean Mac. Require ordinary Finder installation, startup without a security exception, a working widget after refresh, app-only Keychain access and authorized remote connections. Test an upgrade and rollback. Hold the release on any unexpected prompt, identity mismatch, missing resource, launch failure or data loss.
6. With separate publication approval, create a [GitHub release](https://docs.github.com/en/repositories/releasing-projects-on-github/managing-releases-in-a-repository) tied to the reviewed commit. Attach only the notarized DMG and its matching checksum file. Verify the downloaded bytes. Leave this repository private unless the owner explicitly changes its audience. A private repository's releases require read access. Never attach Xcode archives, test logs or development-signed builds.

If a released build fails a gate, pause distribution, preserve the affected version and notify the owner. Restore the last accepted download only after checking its original digest, notarization and data compatibility. Use a new version or build number for a corrected release.

## Gaps / not covered

The notarization path requires Apple Developer Program assets, valid profiles, an existing notarytool profile and approval to submit the artifacts to Apple. The local build and private disk-image checks do not establish a successful distribution run. Clean-account testing, physical Intel coverage and a real downloaded release remain separate checks.
