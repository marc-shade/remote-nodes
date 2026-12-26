# Remote Nodes functional specification

**Test the app from the same revision that people will download.** Apply the shared cases to both editions. The widget, saved login and device key cases apply to Direct only. Use a provisioned Direct build for saved login and device key checks. See the [product requirements](PRD.md) and [design](SDD.md).

## Acceptance criteria

| ID | Exercise | Required outcome |
| --- | --- | --- |
| TAB-1 | Open two desktops and a terminal on one display | One Node View contains three tabs. All Computers stays separate. Closing one tab preserves its siblings |
| TAB-2 | Open an existing connection from its card, menu or Direct widget while minimized or full screen | Restore the correct display, select the requested tab and keep its original connection |
| TAB-3 | Move a tab between monitors, then close and reopen it | Leave the other tabs on their display. Restore the moved session to its destination. Track desktop and terminal placement separately |
| CAT-1 | Start with an empty container, add a computer, save and reopen | A clear first action appears. No developer computers appear. The user sees the same card with its original ID after relaunch |
| CAT-2 | Change a name, category or portrait, then cancel | Neither the saved catalog nor the widget changes. Saving once commits the edit |
| CAT-3 | Move cards across rows, create and reorder categories, then hide categories and freely reorder | Changes survive relaunch. Searching does not overwrite either saved order. Dragging never starts a connection |
| CAT-4 | Narrow and shorten the window, then expand it | Rows adapt to the available space. No inaccessible controls or clipped names without a way to read them |
| WID-1 | Switch between Follow App Order and Custom Order, add and remove computers, and page through the widget | Following uses the complete app order. Custom placement survives mode changes. Each saved ID opens the intended computer after an accepted timeline refresh |
| WID-2 | Use an invalid shortcut or a shortcut to a removed card | Do not connect. An incoming URL cannot supply an address, credentials or connection options |
| IMG-1 | Choose an image file, save the card, edit the file independently and relaunch | The app and, in Direct, the widget show the saved 256 × 256 sRGB PNG. The source path, EXIF and GPS metadata are absent. The source file is unmodified |
| IMG-2 | Choose another picture, a damaged file, an oversized file and Use Initials | A valid replacement invalidates the previous thumbnail. A rejected image gives an error without changing the saved card. Reset returns to initials |
| IMG-3 | Select Generate Image, supply a description, preview, cancel or use the result | Image Playground appears only where supported. A completed image is previewed before Use Image. Save commits it. Text handoff requires an explicit copy or paste |
| SSH-1 | Use a new SSH host, decline, verify independently, then approve | Declining sends no login. An approved fingerprint applies to its host and port. A mismatch or concurrent conflicting decision ends authentication |
| SSH-2 | Open a terminal by password, exchange Unicode, resize, then close | The server sees a PTY, the requested dimensions, subsequent resize and exact bytes. Closing this session leaves independent channels usable |
| SSH-3 | Authorize a device public key independently, then open a forwarded desktop | The server accepts the correct device key. Only the requested remote loopback screen port is forwarded. A failed tunnel cannot downgrade to a direct connection |
| KEY-1 | Run without a provisioned app identifier, then with a matching profile | The unprovisioned app offers one-time sign-in. In the provisioned app, test opt-in saves, declined saves, rejected passwords, relaunch and account separation |
| KEY-2 | Change address, forget the host pin, forget one password, then remove a test card | Credentials wait for matching trust. Forgetting a login retains the device key. Card removal requires confirmation and reports storage failures. The widget has no access to private app login items |
| VNC-1 | Connect to a changing screen, move the viewer to the background, then resume | The initial picture fills the entire framebuffer. On return, fresh complete content arrives or the viewer explains recovery. Quiet desktops alone must not trigger login loops |
| VNC-2 | Check Mac, trusted TLS and SSH sessions independently | Verify the intended host and transport. Exercise wheel distance, text and pointer transitions, text input and opt-in clipboard in each direction. A locked remote machine never receives an automatic unlock |
| VNC-3 | Interrupt an established connection, restore it and explicitly disconnect | Show connection state without claiming a reboot from network loss. Stop retries on disconnect, a trust failure or a rejected login |
| VNC-4 | Hide a fully initialized viewer, show it again, then alternate between visible windows | Supported subscriptions slow only when hidden. A stale image triggers a single refresh. Input and decoder state survive |
| VNC-5 | Enable Adaptive motion, scroll and drag a changing Mac desktop, then pause | Request a settled refresh only on eligible Apple DCT sessions. Restore normal cadence. No virtual display, reconnect or change to an explicitly selected Lossless profile |
| VID-1 | Enable [Linux motion video](../Linux/VIDEO.md) and start a matching publisher | Show changing hardware-decoded frames. Preserve the VNC cursor and input. On idle, show VNC. Resume with a new keyframe |
| VID-2 | Deny the additional SSH channel, stop the helper or send a bad frame sequence | Keep the primary desktop usable. Show VNC status and allow explicit retry. Never open a second login or a PTY for video |
| NET-1 | Start without Tailscale and open an ordinary desktop and SSH terminal | No Tailscale prompt or dependency. Existing cards keep their destinations. Turning Smart Routing off leaves new connections with macOS |
| NET-2 | Use multiple interfaces and simulate a dial failure before authentication | Prefer an eligible wired interface. Cool down the failed source, expire the choice and invalidate it on a new path. Keep established connections untouched |
| NET-3 | Select a Tailscale peer and save. Disable Smart Routing. Try a missing device, an expired key, a reused address or an unavailable tunnel | Keep the saved host separate. Refuse the required connection before authentication. Do not change VPN settings or try LAN |
| NET-4 | Choose SSH Backup for a LAN IPv4 address and verify the same SSH key on both endpoints | Confirm both stored keys and the presented key on fallback. Deny a missing or changed key. Keep the account and port unchanged. Direct screen sharing remains on its saved endpoint |
| NET-5 | Inspect an active Tailscale peer, then an idle peer | Show the path reported by the client. Never infer a direct connection from an address or an idle peer’s relay region |

## Input and resource limits

- Accept file-selected PNG, JPEG, HEIC, HEIF, WebP, GIF, BMP and TIFF images. Use the first image, honor orientation and crop the center. Reject files larger than 32 MiB, dimensions above 16,384 pixels, more than 64 million pixels or output above 280,000 bytes.
- The text drawing brief permits 1 to 280 trimmed characters, at most 1,120 UTF-8 bytes, without control characters. Accept drawings up to 96 KiB with 3 to 96 layers and a total command budget of 1,536. Treat geometry as data only.
- Keep SSH data in bounded buffers. Do not accept more than 8 MiB or 4,096 queued fragments. Closing must release a waiting reader.
- Compare the same image, payload and pixel contents in both benchmark orders. Report the per-workload median and the second run separately. A cache measurement cannot be used as an end-to-end frame rate.

## Source and installation checks

| ID | Exercise | Required outcome |
| --- | --- | --- |
| SRC-1 | Use `tools/verify_source.py` in a fresh checkout and on the source archive | Only reviewed files, matching modes, version, sandbox permissions and pinned dependencies |
| SRC-2 | Run `./Install.command --local` in the checkout and an extracted source ZIP | Local installs without an Apple developer account. It opens its own catalog, omits the widget and uses session-only sign-in |
| SRC-3 | Run `./Install.command` with an Apple Development identity | Direct and its widget share their catalog. Both signatures verify. No profile means session-only login |
| SRC-4 | Run both installs a second time to the same destination | Each stops before replacing the installed application. Its signature still verifies |
| SRC-5 | Run `tools/checks.py --both` on Apple silicon with Rosetta and the test tools | Both architectures complete the catalog, trust, terminal and tunneled display checks on loopback |
| SRC-6 | Create a development preview and verify the mounted copy and its checksum | Copied executable passes both architecture checks after detach. Keep this image private |

## Run the checks

Run the route, cache, policy and catalog checks without signing in or changing networks.

~~~sh
python3 -B Tests/Routing/run.py --arch arm64
python3 -B Tests/Routing/run.py --arch x86_64
~~~

The second command requires Intel execution support. These checks use the production selector and local kernel queries. Real-device checks need a controlled network, two separately trusted SSH endpoints on the same computer and an authorized Tailscale peer. Verify the actual socket addresses at both ends. Keep test traffic on specifically authorized destinations. A path label alone cannot establish improved performance.

Run `python3 -B Tests/Windows/run.py` on an unlocked Mac after 15 seconds of idle time. The private AppKit windows briefly take focus and use local controls only. The runner stops on input and reports exit 75 if interrupted. Use a second display for the transfer checks and `--arch x86_64` to exercise the Intel slice on a Mac with Rosetta. The test covers tab handling independently of real network login and WidgetKit delivery.

Use full Xcode on macOS. Run the following from the repository root. The second source check compares the bundled notices to the exact package checkouts downloaded by the Local build. Use an empty destination for each install run.

```sh
set -eu
work=$(/usr/bin/mktemp -d "$HOME/Library/Caches/remote-nodes-tests.XXXXXXXX")
export DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer
/usr/bin/python3 -I -B tools/verify_source.py
./Install.command --local --to "$work/Apps"
/usr/bin/python3 -I -B tools/direct.py verify --local --to "$work/Apps"
/usr/bin/python3 -I -B tools/verify_source.py \
  --checkouts "$HOME/Library/Caches/RemoteNodesDirect/Local/SourcePackages/checkouts"
```

To run the NodeSSH tests, install uv in a path supported by `Client/Shell/Tests/NodeSSHTests/LoopbackTests.swift`. The server uses Python 3.13 with AsyncSSH on `127.0.0.1`. No account or real host is needed. Reuse the work directory from above.

```sh
/usr/bin/xcrun swift test --package-path Client/Shell \
  --scratch-path "$work/NodeSSH" -c release --disable-automatic-resolution -j 4
```

For the signed sandbox integration check, also install CMake and Ninja and use an Apple Development identity. The test harness fetches a checksum-pinned LibVNCServer archive. It opens a private terminal, changes its dimensions and checks changing frames from a local test display. Require `GROUP OK`, `TRUST OK`, `TERMINAL OK`, `DISPLAY OK` and `CHECKS COMPLETE`. On Apple silicon with Rosetta, add `--both` to the installer and the sandbox command to exercise both slices.

```sh
./Install.command --to "$work/Apps"
/usr/bin/python3 -I -B tools/direct.py verify --to "$work/Apps"
/usr/bin/python3 -I -B tools/checks.py
```

## Video checks

Run the NodeSSH tests with the loopback test dependencies installed. The video test covers command refusal, cancellation, delayed channel activation and continued desktop traffic. For an isolated stream check, build the receiver with the same decoder the app uses.

```sh
xcrun swift test --package-path Client/Shell --scratch-path "$work/NodeSSH" -c release --disable-automatic-resolution --filter VideoChannelTests
xcrun swiftc -swift-version 6 -O Sources/MotionDecoder.swift Tests/Display/MotionCheck.swift -o "$work/MotionCheck"
```

The receiver takes the port, width and height as three decimal arguments. Connect its stdin and stdout to the two directions of a disposable publisher’s SSH relay. Use a changing test display. Finish the stream on a packet boundary. Inspect stderr for accepted frames, images different from the first sample, idle markers and compressed bytes. A changed sample confirms motion, not pixel fidelity. This test requires hardware H.264 decode.

## Run offline VNC tests

Use the checked-in selection in `Tests/Display/ViewerTests.json`. It records 66 selectors and 776 required test names. The viewer runner builds the vendor package in Release mode with testing enabled. It uses a separate directory for each run, checks the architecture of each XCTest bundle and compares individual results with the recorded baseline. The selection excludes live desktop and clipboard probes.

```sh
/usr/bin/python3 -I -B tools/viewer_tests.py
```

On Apple silicon with Rosetta, run `/usr/bin/python3 -I -B tools/viewer_tests.py --arch x86_64` separately. The command prints the location of the local build products and test logs. Review them for sensitive paths before sharing any excerpt.

## Compare the brightness kernel

The [display test](../Tests/Display/BrightnessCheck.swift) compares the packaged Metal library with the reference output. With the Local app from the first block, run the following in the same Terminal session.

```sh
cpu=$(/usr/bin/uname -m)
resources="$work/Apps/Remote Nodes Local.app/Contents/Resources"
library="$resources/rootshellVNC_rootshellVNC.bundle/Contents/Resources/VNCBrightness.metallib"
/usr/bin/xcrun swiftc -parse-as-library -O -target "$cpu-apple-macos15.0" \
  Tests/Display/BrightnessCheck.swift -o "$work/compare-$cpu"
/usr/bin/arch -"$cpu" "$work/compare-$cpu" "$library"
```

Require all 21 complete images to match, including alpha. When checking another installed executable slice, set `cpu` to the corresponding architecture and repeat the compile and comparison steps.

## Gaps / not covered

These are acceptance criteria. The isolated suite does not measure WAN performance, physical sleep, remote lock screens, real clipboard conventions, Image Playground consent, a provisioned widget or physical Intel compatibility. Run those checks separately on authorized systems.
