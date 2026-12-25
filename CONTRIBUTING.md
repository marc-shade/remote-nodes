# Contributing to Remote Nodes

**Start with a Local build.** It exercises the same desktop and terminal code as Direct without a signing account. See [installation](INSTALL.md) and [the test plan](Docs/SPEC.md).

## Pick a change

- For a defect, check existing issues first. Include the macOS version, app version, architecture, edition, connection type, steps, expected result and actual result. Use a generic host description.
- For a feature, explain the workflow and which edition it affects. Discuss changes to stored data, permissions, network behavior or dependencies before implementing them.
- For confidential reports, follow [the security policy](SECURITY.md). Keep personal host details, credentials and desktop content out of issues and pull requests.

## Work on a branch

1. Start from a current checkout. Keep the change focused. Describe the user-visible behavior and add a test that fails without the correction.
2. Run `/usr/bin/python3 -I -B tools/verify_source.py`. For SSH changes run the NodeSSH tests. For shared UI, display or tunnel changes, run the relevant sandbox checks. Record any checks you could not run.
3. Build Local. Build Direct and check the widget when affected and signing is available. Use a new `--to` directory for test installs. A separate install directory does not isolate the data of apps with the same bundle ID.
4. Review `git diff --check` and the staged files. Exclude Xcode user state, app packages, credentials, provisioning profiles, real computer addresses, personal images, screenshots and unredacted logs.
5. Open a pull request with the reason for the change, test commands and results, limitations and a rollback or migration note where relevant. Include only screenshots from a nonpersonal environment that you are free to share.

## Code and dependency changes

Use the existing Swift, AppKit and SwiftUI conventions. Keep network and rendering work off the UI thread. Preserve cancellation, explicit host verification and separation between terminal and desktop credentials. Never weaken a trust check to recover a connection.

Keep both project lockfiles aligned. When dependencies change, update the [third-party inventory](THIRD_PARTY.md) and verify their notices. For changes to the vendored VNC package, identify the upstream material and distinguish local changes. Include source for any regenerated Metal resource.

Only contribute code and artwork you have the right to distribute under the [project license](LICENSE). Keep existing third-party notices intact.

## Gaps / not covered

The local checks do not cover every remote server, network condition or physical Intel Mac. Describe missing coverage in the pull request. Maintainers should use the [release checklist](RELEASE.md) before distributing a build.
