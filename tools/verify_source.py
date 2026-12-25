"""Check both local build trees, pinned package metadata and bundled notices."""
import argparse
import hashlib
import json
from pathlib import Path
import plistlib
import re
import subprocess
import sys

sys.path.insert(0, str(Path(__file__).resolve().parent))
from direct import ROOT, PROJECT, LOCAL_PROJECT, Failure, check_source, need, read_plist, run

LOCK = "project.xcworkspace/xcshareddata/swiftpm/Package.resolved"
LICENSES = ROOT / "Resources/Licenses"
NOTICES = ROOT / "Client/Resources/SSHNotices"
TLS_REVISIONS = {
    "swift-nio-ssl": ("CNIOBoringSSL", "f4fa657fc07c4a3741fc0bfd03905d7c84d147af"),
    "swift-crypto": ("CCryptoBoringSSL", "d6467d0883ec51ec0a1f91736b0fb45c7ae7268f"),
}
TLS_LICENSE_SHA256 = "827c8d8fc207c2392794eef9e00fe246f9f61fdcc132556c275be3dd8c3cd97f"
EXTRA_LICENSES = {
    "swift-nio": ("Sources/CNIOLLHTTP/LICENSE", "llhttp"),
    "swift-system": ("Sources/CSystem/include/LICENSE-liburing.txt", "liburing"),
}


def regular(path):
    need(path.is_file() and not path.is_symlink() and path.stat().st_size > 0,
         f"Missing or invalid file: {path}")
    return path.read_bytes()


def pins(path):
    entries = json.loads(regular(path))["pins"]
    packages = {x["identity"]: x for x in entries}
    need(len(packages) == len(entries) > 0, f"Empty or duplicated package record in {path}")
    for name, entry in packages.items():
        need(entry["kind"] == "remoteSourceControl" and
             re.fullmatch(r"https://github\.com/[\w.-]+/[\w.-]+", entry["location"]) and
             re.fullmatch("[0-9a-f]{40}", entry["state"]["revision"]) and
             bool(entry["state"]["version"]), "Unexpected dependency record: " + name)
    return packages


def check_references(project):
    objects = read_plist(project / "project.pbxproj")["objects"]
    for obj in objects.values():
        if obj["isa"] == "PBXFileReference" and obj["sourceTree"] != "BUILT_PRODUCTS_DIR":
            source = ROOT / obj["path"]
        elif obj["isa"] == "XCLocalSwiftPackageReference":
            source = ROOT / obj["relativePath"] / "Package.swift"
        else:
            continue
        need(source.exists() and source.resolve() == source and source.is_relative_to(ROOT),
             f"Unexpected or missing project reference: {source}")


def check_notices(packages, checkouts):
    need(regular(ROOT / "LICENSE") == regular(LICENSES / "RemoteNodes/LICENSE"),
         "Application license differs from its bundled copy.")
    need(regular(ROOT / "Vendor/rootshell-vnc/LICENSE") == regular(LICENSES / "rootshell-vnc/LICENSE"),
         "Vendored license differs from its bundled copy.")
    tls_digest = hashlib.sha256(regular(LICENSES / "BoringSSL/LICENSE")).hexdigest()
    need(tls_digest == TLS_LICENSE_SHA256, "Recheck both upstream BoringSSL license files.")
    for _, folder in EXTRA_LICENSES.values():
        regular(LICENSES / folder / "LICENSE")

    lookup = {p.name.lower(): p for p in LICENSES.iterdir() if p.is_dir()}
    sources = {p.name.lower(): p for p in checkouts.iterdir() if p.is_dir()} if checkouts else {}
    guide = regular(ROOT / "THIRD_PARTY.md").decode()
    count = 0
    for name, entry in sorted(packages.items()):
        source_url = entry["location"].removesuffix(".git") + "/tree/" + entry["state"]["revision"]
        need(source_url in guide and entry["state"]["version"] in guide,
             "Refresh the dependency guide for " + name)
        if name in lookup:
            copies = {p.name: p for p in lookup[name].iterdir() if p.is_file()}
        else:
            copies = {p.name[len(name)+1:]: p for p in NOTICES.glob(name + "-*")
                      if p.name[len(name)+1:].upper().startswith(("LICENSE", "NOTICE", "COPYING"))}
        need(any(key.upper().startswith(("LICENSE", "COPYING")) for key in copies),
             "No license found for " + name)
        for target in copies.values():
            regular(target)
        count += len(copies)
        if checkouts is None:
            continue
        need(name in sources, "Missing dependency checkout: " + name)
        root = sources[name]
        rev = run("/usr/bin/git", "-C", root, "rev-parse", "HEAD").decode().strip()
        need(rev == entry["state"]["revision"], "Dependency revision mismatch: " + name)
        originals = {p.name: p for p in root.iterdir() if p.is_file() and
                     p.name.upper().startswith(("LICENSE", "NOTICE", "COPYING"))}
        need(set(originals) == set(copies), "Review changed notices in " + name)
        for filename, original in originals.items():
            need(regular(original) == regular(copies[filename]), "Notice mismatch: " + name + "/" + filename)
        if name in EXTRA_LICENSES:
            path, folder = EXTRA_LICENSES[name]
            need(regular(root / path) == regular(LICENSES / folder / "LICENSE"),
                 "Component license mismatch: " + name)
        if name in TLS_REVISIONS:
            folder, expected = TLS_REVISIONS[name]
            actual = regular(root / "Sources" / folder / "hash.txt").decode().split()[-1]
            need(actual == expected, "Recheck the BoringSSL revision in " + name)
    need(set(TLS_REVISIONS) | set(EXTRA_LICENSES) <= packages.keys(),
         "Reconcile the additional component list with the package graph.")
    action = "matched pinned checkouts" if checkouts else "present in the source"
    print(f"{count} dependency notices {action}. Application, VNC and component licenses checked.")


def main():
    cli = argparse.ArgumentParser(description=__doc__)
    cli.add_argument("--checkouts", type=Path, help="Compare to an Xcode SourcePackages/checkouts directory")
    args = cli.parse_args()
    check_source()
    for project in (PROJECT, LOCAL_PROJECT):
        check_references(project)
    packages = pins(PROJECT / LOCK)
    for other in (LOCAL_PROJECT / LOCK, ROOT / "Client/Shell/Package.resolved",
                  ROOT / "Vendor/rootshell-vnc/Package.resolved"):
        for name, item in pins(other).items():
            need(packages.get(name) == item, f"Pin mismatch for {name} in {other}")
    check_notices(packages, args.checkouts)
    print("Both projects resolve inside the checkout. All four dependency locks agree on shared entries.")


if __name__ == "__main__":
    try:
        main()
    except (Failure, OSError, ValueError, IndexError, KeyError, TypeError, UnicodeError,
            subprocess.SubprocessError, plistlib.InvalidFileException) as issue:
        sys.exit("Source verification stopped. " + str(issue))
