# /// script
# requires-python = "==3.13.*"
# dependencies = ["asyncssh==2.25.0"]
# ///
"""Use local test services only. Pipe ephemeral credentials to a private app."""
import argparse
import asyncio
import base64
import hmac
import json
from pathlib import Path
import plistlib
import subprocess
import uuid

import asyncssh
from loopback import LOOPBACK, PTY


def validate(bundle, arch):
    if bundle.name != "RemoteNodesChecks.app":
        raise ValueError("Use the separate signed test bundle")
    subprocess.run(["/usr/bin/codesign", "--verify", "--deep", "--strict", "--all-architectures",
                    bundle], check=True)
    signed = subprocess.run(["/usr/bin/codesign", "--display", "--arch", arch, "--entitlements",
                             "-", "--xml", bundle], check=True, capture_output=True)
    rights = plistlib.loads(signed.stdout)
    info = plistlib.loads((bundle / "Contents/Info.plist").read_bytes())
    expected = "com.2acrestudios.RemoteNodes.DirectChecks"
    group = info["RNGroupIdentifier"]
    if not (info["CFBundleIdentifier"] == expected and group.endswith("." + expected + ".catalog")
            and rights["com.apple.security.app-sandbox"] is True
            and rights["com.apple.security.network.client"] is True
            and rights["com.apple.security.application-groups"] == [group]
            and not rights.get("com.apple.security.network.server")):
        raise ValueError("Unexpected test entitlements")


async def run(work, portrait, arch):
    bundle = work / "ProbeBuild/Build/Products/Release/RemoteNodesChecks.app"
    validate(bundle, arch)
    generated = portrait.read_bytes()
    if len(generated) > 280_000 or not generated.startswith(b"\x89PNG\r\n\x1a\n"):
        raise ValueError("Use a bounded, generic test portrait")
    test_session = str(uuid.uuid4())
    host = asyncssh.generate_private_key("ssh-ed25519")
    counters = dict(logins=0, pty=0, forward=0, rejected=0)
    display = await asyncio.create_subprocess_exec(work / "DisplayServer", stdout=asyncio.subprocess.PIPE,
                                                   stdin=asyncio.subprocess.DEVNULL)
    listener = None
    probe = None
    try:
        port = int(await asyncio.wait_for(display.stdout.readline(), 5))

        class Server(asyncssh.SSHServer):
            def password_auth_supported(self):
                return True

            def validate_password(self, username, supplied):
                if username == "test" and hmac.compare_digest(test_session, supplied):
                    counters["logins"] += 1
                    return True
                counters["rejected"] += 1
                return False

            def session_requested(self):
                counters["pty"] += 1
                return PTY()

            def connection_requested(self, dest_host, dest_port, orig_host, orig_port):
                if (dest_host, dest_port) != (LOOPBACK, port) or counters["forward"]:
                    counters["rejected"] += 1
                    return False
                counters["forward"] += 1
                return True

        listener = await asyncssh.listen(LOOPBACK, 0, server_factory=Server, server_host_keys=[host],
                                         encoding=None, line_editor=False)
        fixture = dict(session=test_session, ssh=listener.get_port(), port=port,
                       fingerprint=host.get_fingerprint(), portrait=base64.b64encode(generated).decode("ascii"),
                       secondFingerprint=asyncssh.generate_private_key("ssh-ed25519").get_fingerprint())
        probe = await asyncio.create_subprocess_exec("/usr/bin/arch", "-" + arch,
                    bundle / "Contents/MacOS/RemoteNodesChecks", stdin=asyncio.subprocess.PIPE,
                    stdout=asyncio.subprocess.PIPE, stderr=asyncio.subprocess.PIPE)
        output, diagnostic = await asyncio.wait_for(probe.communicate(json.dumps(fixture).encode()), 80)
        print(arch, counters)
        for line in output.decode(errors="replace").splitlines():
            if line.startswith(("GROUP ", "TERMINAL ", "TRUST ", "DISPLAY ", "CHECK")):
                print(line.replace(test_session, "[redacted]")[:200])
        if probe.returncode or b"CHECKS COMPLETE" not in output:
            print("Test app exit", probe.returncode, "provider exit", display.returncode,
                  "diagnostic bytes", len(diagnostic))
            raise SystemExit(1)
        if (await asyncio.wait_for(display.wait(), 5) != 0 or
                counters != dict(logins=2, pty=1, forward=1, rejected=0)):
            raise SystemExit("Unexpected server counters or termination")
    finally:
        if listener:
            listener.close()
            await listener.wait_closed()
        for proc in (probe, display):
            if proc is not None and proc.returncode is None:
                try:
                    proc.terminate()
                except ProcessLookupError:
                    await proc.wait()
                else:
                    await asyncio.wait_for(proc.wait(), 5)


if __name__ == "__main__":
    parser = argparse.ArgumentParser()
    parser.add_argument("work", type=Path)
    parser.add_argument("portrait", type=Path)
    parser.add_argument("arch", choices=["arm64", "x86_64"])
    args = parser.parse_args()
    asyncio.run(run(args.work.resolve(), args.portrait, args.arch))
