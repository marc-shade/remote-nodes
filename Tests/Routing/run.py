"""Compile the shipping route policy. No peer, login, VPN change or active network probe required."""
import argparse
from pathlib import Path
import platform
import subprocess
import tempfile

HERE = Path(__file__).resolve().parent
ROOT = HERE.parents[1]
SRC = ROOT / "Sources"


def sources(work):
    files = [SRC / f"{name}.swift" for name in ("Catalog", "ComputerOrder", "DisplayOrder", "Fleet",
                                                "SmartRouting", "Tailnet")]
    error = work / "LauncherError.swift"
    source = (SRC / "App.swift").read_text()
    error.write_text(source[:source.index("@MainActor final class NodeStore")])
    files.append(error)
    return files


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument("--arch", choices=("arm64", "x86_64"), default=platform.machine())
    arch = parser.parse_args().arch
    with tempfile.TemporaryDirectory(dir=Path.home() / "Library/Caches", prefix="rn-routing-") as tmp:
        work = Path(tmp)
        binary = work / "RemoteNodesRoutingChecks"
        subprocess.run(["/usr/bin/xcrun", "swiftc", "-parse-as-library", "-swift-version", "5",
                        "-target", arch + "-apple-macos15.0", "-D", "REMOTE_NODES_SANDBOX",
                        *sources(work), HERE / "RouteChecks.swift", "-o", binary], check=True, timeout=200)
        subprocess.run(["/usr/bin/arch", "-" + arch, binary], check=True, timeout=30)


if __name__ == "__main__":
    main()
