"""Create a drag-install disk image, with a separate explicit notarization action."""
import argparse
import hashlib
import json
import os
from pathlib import Path
import plistlib
import subprocess
import sys
import tempfile

sys.path.insert(0, str(Path(__file__).resolve().parent))
from direct import (Failure, PRODUCT, TYPES, IDENTIFIER, build, build_config, check_source,
                    need, run, signing_identity, smoke, verify, version)


def make_disk(app, path, scratch):
    stage = scratch / "contents"
    stage.mkdir()
    run("/usr/bin/ditto", app, stage / app.name)
    (stage / "Applications").symlink_to("/Applications")
    run("/usr/bin/hdiutil", "create", "-quiet", "-format", "UDZO", "-volname", PRODUCT,
        "-srcfolder", stage, path, timeout=420)
    run("/usr/bin/hdiutil", "verify", "-quiet", path, timeout=240)


def inspect_disk(path, scratch, kind, signer, team, both):
    mount = scratch / "volume"
    mount.mkdir()
    run("/usr/bin/hdiutil", "attach", "-readonly", "-nobrowse", "-noautoopen", "-mountpoint", mount, path)
    try:
        names = {p.name for p in mount.iterdir() if not p.name.startswith(".")}
        need(names == {PRODUCT + ".app", "Applications"}, "Unexpected disk image layout.")
        need(os.readlink(mount / "Applications") == "/Applications", "Wrong Applications shortcut.")
        source = mount / (PRODUCT + ".app")
        verify(source, kind, signer, team)
        copy = scratch / "Applications" / source.name
        copy.parent.mkdir()
        run("/usr/bin/ditto", source, copy)
    finally:
        run("/usr/bin/hdiutil", "detach", "-quiet", mount)
    verify(copy, kind, signer, team)
    if kind == TYPES[1]:
        run("/usr/sbin/spctl", "--assess", "--type", "execute", copy)
    smoke(copy, both)
    print("Mounted read-only, copied, unmounted, verified and ran the copied executable.")


def notarize(path, profile, *, staple_to=None):
    receipt = json.loads(run("/usr/bin/xcrun", "notarytool", "submit", path,
                             "--keychain-profile", profile, "--wait", "--output-format", "json", timeout=3600))
    need(receipt.get("status") == "Accepted" and receipt.get("id"),
         "Apple did not accept the submission. Check notarytool history and log before continuing.")
    print("Apple accepted submission", receipt["id"])
    ticket = staple_to if staple_to is not None else path
    run("/usr/bin/xcrun", "stapler", "staple", ticket)
    run("/usr/bin/xcrun", "stapler", "validate", ticket)


def main():
    cli = argparse.ArgumentParser(description=__doc__)
    cli.add_argument("action", choices=["preflight", "preview", "notarize"])
    cli.add_argument("--output", type=Path, help="New directory for the disk image and its checksum")
    cli.add_argument("--app", type=Path, help="Existing Apple Development build, preview only")
    cli.add_argument("--both", action="store_true", help="Run checks on both architectures using Rosetta")
    cli.add_argument("--keychain-profile", help="Existing notarytool Keychain profile name, notarize only")
    args = cli.parse_args()
    if args.action != "preview" and args.app:
        cli.error("--app can only be used for a private preview")
    if (args.action == "notarize") != bool(args.keychain_profile):
        cli.error("Only notarize requires --keychain-profile")
    if (args.action == "preflight") == bool(args.output):
        cli.error("Specify --output only for preview or notarize")
    check_source()
    kind = TYPES[0] if args.action == "preview" else TYPES[1]
    signer, team = signing_identity(kind)
    build_config(kind, signer, team)
    if args.action == "preflight":
        print("Local Developer ID signer and profile selections found. Profile validity requires an actual build.")
        return
    output = args.output.absolute()
    need(not os.path.lexists(output), "Choose a new output directory. No files will be replaced.")
    if args.app:
        app = args.app.absolute()
        verify(app, kind, signer, team)
    else:
        app, signer, team = build(kind)
    output.mkdir(parents=True, mode=0o700)
    prefix = "Remote-Nodes-Direct-{}-{}".format(*version())
    if kind == TYPES[0]:
        prefix += "-LOCAL-ONLY"
    final = output / (prefix + ".dmg")
    # The working image stays out of the release file list until every gate passes.
    with tempfile.TemporaryDirectory(dir=output, prefix=".stage-") as folder:
        scratch = Path(folder)
        if kind == TYPES[1]:
            signed = scratch / app.name
            run("/usr/bin/ditto", app, signed)
            upload = scratch / "app.zip"
            run("/usr/bin/ditto", "-c", "-k", "--keepParent", signed, upload)
            notarize(upload, args.keychain_profile, staple_to=signed)
            verify(signed, kind, signer, team)
            app = signed
        image = scratch / final.name
        make_disk(app, image, scratch)
        if kind == TYPES[1]:
            run("/usr/bin/codesign", "--sign", signer, "--timestamp", "--identifier", IDENTIFIER + ".dmg", image)
            notarize(image, args.keychain_profile)
            run("/usr/bin/codesign", "--verify", "--strict", "-R=anchor apple generic and certificate leaf = H\"" +
                signer + "\"", image)
            run("/usr/sbin/spctl", "--assess", "--type", "open", "--context", "context:primary-signature", image)
        run("/usr/bin/hdiutil", "verify", "-quiet", image, timeout=240)
        inspect_disk(image, scratch, kind, signer, team, args.both)
        digest = hashlib.sha256(image.read_bytes()).hexdigest()
        os.link(image, final)
    with (output / "SHA256SUMS.txt").open("x") as stream:
        stream.write(digest + "  " + final.name + "\n")
    if kind == TYPES[0]:
        print("LOCAL PREVIEW ONLY. This is not a public download.")
    else:
        print("Developer ID disk image passed notarization and Gatekeeper checks. Verify on a clean Mac before publishing.")
    print(final)


if __name__ == "__main__":
    try:
        main()
    except (Failure, OSError, subprocess.SubprocessError, ValueError, KeyError, IndexError, plistlib.InvalidFileException) as exc:
        sys.exit("Packaging stopped. " + str(exc))
