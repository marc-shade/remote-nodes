"""Build an independent local AppKit test bundle. Run on an idle, unlocked Mac."""
import argparse
import os
from pathlib import Path
import platform
import plistlib
import subprocess
import tempfile

ROOT = Path(__file__).resolve().parents[2]
SOURCES = [ROOT / "Sources" / (name + ".swift") for name in
           ("SessionWindow", "NodeViewTabs", "WindowPlacement")]
SOURCES.append(ROOT / "Tests/Windows/NodeViewChecks.swift")


def run():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--arch", choices=("arm64", "x86_64"), default=platform.machine())
    args = parser.parse_args()
    env = {key: os.environ[key] for key in ("HOME", "USER", "LOGNAME", "DEVELOPER_DIR", "TMPDIR")
           if key in os.environ}
    env.update(PATH="/usr/bin:/bin:/usr/sbin:/sbin", LANG="en_US.UTF-8")
    with tempfile.TemporaryDirectory(prefix="remote-nodes-windows-") as tmp:
        bundle = Path(tmp) / "NodeViewChecks.app"
        binary = bundle / "Contents/MacOS/NodeViewChecks"
        binary.parent.mkdir(parents=True)
        info = {"CFBundleExecutable": binary.name, "CFBundleName": binary.name,
                "CFBundleIdentifier": "org.remotenodes.tests.view", "CFBundlePackageType": "APPL"}
        (bundle / "Contents/Info.plist").write_bytes(plistlib.dumps(info))
        subprocess.run(["/usr/bin/xcrun", "swiftc", "-swift-version", "5", "-warnings-as-errors",
                        "-parse-as-library", "-target", args.arch + "-apple-macos15.0", *SOURCES,
                        "-o", binary], env=env, check=True, timeout=180)
        subprocess.run(["/usr/bin/codesign", "--force", "-s", "-", bundle], env=env, check=True)
        subprocess.run(["/usr/bin/codesign", "--verify", "--strict", bundle], env=env, check=True)
        return subprocess.run([binary, "--launch"], stdin=subprocess.DEVNULL, env=env, timeout=115).returncode


if __name__ == "__main__":
    raise SystemExit(run())
