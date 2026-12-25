# Linux motion video

For scrolling or animation, Remote Nodes can display a hardware-encoded H.264 stream from a Linux desktop over SSH. VNC stays connected for input, cursor updates and the still picture. If video stops or cannot start, the viewer uses VNC.

This is optional. Enable it on **both** the Linux computer and its card on the Mac. Keep it off for untrusted accounts, metered connections or work that needs exact color and fine text during motion.

## Check the Linux computer

Use an existing **VNC over SSH** connection that already displays the intended desktop. Run the publisher as the same non-root user that Remote Nodes signs in as over SSH. That account and other processes running under its user ID can receive the selected display while sharing is active. Stop sharing before leaving that account unattended.

The Linux host needs `/usr/bin/python3` with PyGObject and GStreamer 1.20 or later, the GstApp bindings, a capture source and a working hardware encoder. Check the common components in a Linux terminal.

```sh
/usr/bin/python3 -I -c 'import gi; gi.require_version("Gst", "1.0"); gi.require_version("GstApp", "1.0"); from gi.repository import Gst, GstApp; Gst.init(None); print(Gst.version_string())'
for element in appsrc appsink videoconvert h264parse; do
    gst-inspect-1.0 "$element" >/dev/null || echo "Missing $element"
done
```

Check the capture source and encoder you intend to use with `gst-inspect-1.0`. The default `--encoder auto` selects [nvh264enc](https://gstreamer.freedesktop.org/documentation/nvcodec/nvh264enc.html) first if registered, otherwise [vah264enc](https://gstreamer.freedesktop.org/documentation/va/vah264enc.html). If both are registered and the first driver fails to initialize, restart the publisher with `--encoder va`. Use `--encoder nvenc` for NVIDIA. There is no software encoder fallback.

## Install and start sharing

From the repository root on Linux, install the script for the current user. This command leaves an existing copy in place. For an update, stop sharing first and review the replacement.

```sh
mkdir -p "$HOME/.local/bin"
test ! -e "$HOME/.local/bin/remote-nodes-video" &&
    install -m 700 Linux/remote-nodes-video "$HOME/.local/bin/remote-nodes-video"
```

Choose **one** source in the graphical session. Use the remote VNC port and the full framebuffer dimensions in pixels. The examples assume a 1280 × 720 desktop on VNC port 5900. Adjust those values to your setup. The helper checks the request and capture dimensions without scaling. Two different desktops can have the same size, so confirm the source yourself before sending input.

**X11** requires `ximagesrc`. Run this in the X11 desktop being shared. Only local display names such as `:1` or `:1.0` are accepted. XWayland may show only X11 applications.

```sh
"$HOME/.local/bin/remote-nodes-video" share --x-display "$DISPLAY" \
    --port 5900 --width 1280 --height 720
```

**PipeWire** requires `pw-cli` and a [pipewiresrc](https://github.com/PipeWire/pipewire/blob/master/src/gst/gstpipewiresrc.c) with the `target-object` property. Use an already authorized screencast node accessible to the current session. Inspect `pw-cli ls Node` and `pw-cli info` for the chosen ID. Confirm it is the intended monitor. The helper records its object serial in memory and checks it again on every connection. A portal-only source requiring a private file descriptor will need a different capture route.

```sh
printf 'Authorized monitor node ID? '
read -r node_id
"$HOME/.local/bin/remote-nodes-video" share --node "$node_id" \
    --port 5900 --width 1280 --height 720
```

Keep that terminal open. **Ctrl+C** stops the publisher. No startup service or TCP listener is installed. The helper listens on a private Unix socket and starts capture only for a matching request. It accepts one viewer at a time.

## Connect from the Mac

1. Edit the Linux computer, select VNC over SSH and enable **Linux motion video**. This also selects Balanced compression and adaptive updates. Save and reconnect.
2. Open **Stream statistics** and scroll a page. Look for **Hardware H.264 over SSH** and a rising decoded frame count. When motion stops, **VNC · Video ready** indicates that VNC is displaying the still picture.
3. If video is unavailable, check the Linux terminal, the VNC port and the display size. Restart sharing after a resolution change. Choose **Retry Linux video** in Stream statistics. To return to VNC only, turn off the option and reconnect.

The app runs `exec "$HOME/.local/bin/remote-nodes-video"` on a separate, noninteractive SSH channel. The no-argument relay expects binary input. Keep shell startup messages off standard output. The relay and publisher must resolve the same private `XDG_RUNTIME_DIR` (owned by the user, mode 0700). Without that variable the helper checks `/run/user/<uid>`. The socket has mode 0600 and both ends check the peer's Linux user ID.

## Limits and pacing

- Use even dimensions through 5120 × 2880, subject to hardware limits. `--fps` accepts 1 through 60, default 60. A slower capture source limits the effective rate.
- `--bitrate` sets the encoder target ceiling in kbit/s, default 8000, range 500 through 100000. Acknowledgment delays lower the target and sustained recovery lets it rise. VNC and SSH overhead use additional bandwidth.
- The raw queue retains the newest waiting picture. Identical captures are skipped before encoding. The sender allows up to six unacknowledged pictures and preserves coded frame order. An idle marker returns the viewer to VNC. The next picture includes fresh H.264 parameter sets and an IDR frame.

## Gaps / not covered

The helper does not create a VNC desktop, grant screen capture permissions or choose a monitor automatically. The port and dimensions alone cannot prove which monitor a VNC server shares. The Linux checks used private X11 displays at 1280 × 720 with NVENC and VA. An isolated PipeWire test used a generated source, matched its serial and linked the video ports explicitly. Live monitor capture, automatic portal linking, higher resolutions, other drivers and desktop lock transitions remain unverified. Capture comparison and color conversion still use host memory.
