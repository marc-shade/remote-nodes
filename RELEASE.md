# Releasing Remote Nodes on GitHub

**The primary release is source.** A public checkout must build in Local mode with Xcode and no signing account. A signed, notarized Direct disk image is a separate option. It is never a prerequisite for sharing source.

## Release the source

1. Review the changes since the last accepted revision. Check the version in both app projects and the widget. Update [the changelog](CHANGELOG.md) and document changes to the computer list, sign-in behavior or minimum macOS release.
2. Check all files and the intended history for private data, credentials, personal artwork and generated development products. Run an independent secret scan and review every match. Keep receipts, local paths and signing metadata outside the published tree.
3. Review [dependency notices](THIRD_PARTY.md) and compare them against the pinned checkouts. Inspect any change to the sandbox permissions, executable build phases or dependency URLs. Check the application and component licenses inside both apps.
4. Follow the [test specification](Docs/SPEC.md) in a clean clone. Require the source check, Local install, SSH tests, both architecture checks where available and the signed Direct integration results. Test the documented source ZIP path independently. Confirm reinstall does not overwrite a previous installation.
5. For a release tag, use the exact tested commit and an unused version. Verify the tag resolves to that commit, publish release notes with the compatibility limits and link to the source. Do not attach a developer build, signing profile, test log, catalog or archive containing debug symbols.
6. From a separate checkout, confirm GitHub shows the intended license and release notes. Download the source archive, compare paths, content and executable bits to the tag, then run the Local installation instructions. Check that the published links work for the intended audience.

The app installer and verification scripts never push, tag, publish or contact a notarization service. The explicit `notarize` action in `tools/release.py` is the only exception for notarization.

## Optional disk image rehearsal

```sh
/usr/bin/python3 -I -B tools/release.py preview --output "$HOME/Downloads/Remote-Nodes-Preview"
```

Use a new output directory. To avoid rebuilding a local Direct app you just compiled, pass `--app` followed by its full path. The script verifies the development signature, creates the disk image with an Applications shortcut, mounts it read-only, copies the app into temporary storage, detaches and checks the copy. A filename containing `LOCAL-ONLY` identifies a private rehearsal. Do not upload that image. The preview makes no request to Apple's notary service.

## Optional signed binary release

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

6. Only after these checks succeed, attach the notarized DMG and its checksum file to the corresponding [GitHub release](https://docs.github.com/en/repositories/releasing-projects-on-github/managing-releases-in-a-repository). Download both assets independently and verify the checksum, Gatekeeper result and first launch on a different Mac. Record the exact version and revision.

## Rollback

Pause distribution on a broken fresh install, data loss, unexpected login prompt, signature mismatch, incorrect artifact or incompatible migration. Notify users of the affected release. Do not reuse a published version or move a release tag. Preserve the failing build privately for diagnosis. Point users to the last accepted release only after checking its integrity and data compatibility. See [local rollback steps](INSTALL.md#update-or-roll-back).

## Gaps / not covered

These are release instructions. They do not certify that a particular binary was notarized or tested on every operating system. The binary path needs separate signing and notarization credentials and an independent download test. Users can build Local without those credentials.
