"""Exercise the sandbox with a separate app ID and local test services only."""
import argparse
import os
from pathlib import Path
import shutil
import subprocess
import sys

sys.path.insert(0, str(Path(__file__).resolve().parent))
from direct import ARCHS, CACHE, ENV, ROOT, TYPES, Failure, check_source, compile_project, need, signing_identity


def main():
    cli = argparse.ArgumentParser(description=__doc__)
    cli.add_argument("--both", action="store_true", help="Run both Apple silicon and Intel binaries on this Mac")
    args = cli.parse_args()
    check_source()
    signer, team = signing_identity(TYPES[0])
    env = dict(ENV)
    env.update(PATH="/opt/homebrew/bin:/usr/local/bin:" + str(Path.home() / ".local/bin") + ":" + ENV["PATH"],
               PYTHONDONTWRITEBYTECODE="1")
    for tool in ("cmake", "ninja", "uv"):
        need(shutil.which(tool, path=env["PATH"]), "Install " + tool + " to run the loopback checks.")
    work = CACHE / "Checks" / team
    work.mkdir(parents=True, exist_ok=True, mode=0o700)
    need(work.resolve() == work, "Use a local cache directory without symbolic links.")
    control = work / "CheckProject"
    subprocess.run(["/usr/bin/python3", "-I", "-B", "Client/Tests/check_project.py", control],
                   check=True, cwd=ROOT, env=env)
    compile_project(control / "RemoteNodesChecks.xcodeproj", "RemoteNodesChecks", work / "ProbeBuild",
                    ["ARCHS=arm64 x86_64", "ONLY_ACTIVE_ARCH=NO", "DEVELOPMENT_TEAM=" + team,
                     "RN_APP_SIGNER=" + signer])
    subprocess.run(["/bin/bash", "Client/Tests/build-display.sh", work], check=True, cwd=ROOT, env=env)
    for arch in (ARCHS if args.both else [os.uname().machine]):
        subprocess.run(["uv", "run", "--no-config", "--no-project", "--python", "3.13",
                        "--script", "Client/Tests/sandbox.py", work, "Tests/Portraits/GeneratedOwl.png", arch],
                       check=True, cwd=ROOT, env=env, timeout=180)


if __name__ == "__main__":
    try:
        main()
    except (OSError, Failure, ValueError, subprocess.SubprocessError) as exc:
        sys.exit("Checks stopped. " + str(exc))
