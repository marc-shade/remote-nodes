"""Build and check Remote Nodes Direct using local signing assets. Never uploads."""
import argparse
import base64
import ctypes
import hashlib
import json
import os
from pathlib import Path
import plistlib
import re
import subprocess
import sys
import tempfile

ROOT = Path(__file__).resolve().parent.parent
PROJECT = ROOT / "RemoteNodesDirect.xcodeproj"
PRODUCT = "Remote Nodes Direct"
LOCAL_PROJECT = ROOT / "RemoteNodesLocal.xcodeproj"
LOCAL_PRODUCT = "Remote Nodes Local"
LOCAL_ID = "com.2acrestudios.RemoteNodes.Local"
IDENTIFIER = "com.2acrestudios.RemoteNodes.Direct"
WIDGET = "RemoteNodesWidget.appex"
GROUP = IDENTIFIER + ".catalog"
ARCHS = ("arm64", "x86_64")
CACHE = Path.home() / "Library/Caches/RemoteNodesDirect"
DEVELOPER = os.environ.get("DEVELOPER_DIR") or "/Applications/Xcode.app/Contents/Developer"
ENV = {k: os.environ[k] for k in ("HOME", "TMPDIR", "USER", "LOGNAME") if k in os.environ}
ENV.update(LANG="en_US.UTF-8", DEVELOPER_DIR=DEVELOPER, PATH="/usr/bin:/bin:/usr/sbin:/sbin")
ROLES = (("App", IDENTIFIER), ("Widget", IDENTIFIER + ".Widget"))
TYPES = ("Apple Development", "Developer ID Application")


class Failure(Exception):
    """A requirement was not met. Leave existing installations intact."""


def need(condition, message):
    if not condition:
        raise Failure(message)


def run(*args, data=None, diagnostic=False, timeout=120):
    p = subprocess.run(args, input=data, capture_output=True, env=ENV, timeout=timeout, cwd=ROOT)
    if p.returncode:
        raise Failure(f"{Path(args[0]).name} exited {p.returncode}. " +
                      p.stderr.decode(errors="replace").strip()[-500:])
    return p.stderr if diagnostic else p.stdout


def read_plist(path):
    return plistlib.loads(path.read_bytes())


def signing_identity(kind):
    need(kind in TYPES, "Unknown signing mode.")
    valid = run("/usr/bin/security", "find-identity", "-v", "-p", "codesigning").decode()
    fingerprints = {s.upper() for s in re.findall(r'\b([0-9A-Fa-f]{40})\s+"' + re.escape(kind) + r': ', valid)}
    selected = os.environ.get("RN_SIGNER_SHA1")
    if selected is not None:
        need(re.fullmatch(r"[0-9a-fA-F]{40}", selected), "RN_SIGNER_SHA1 must be one full certificate fingerprint.")
        fingerprints.intersection_update([selected.upper()])
    need(fingerprints, "No valid " + kind + " identity on this Mac for the requested build. See INSTALL.md.")
    need(len(fingerprints) == 1, "Multiple " + kind + " identities. Select one with RN_SIGNER_SHA1 as in INSTALL.md.")
    # Only public certificates are read. Match the public fingerprint reported by Keychain,
    # then take the Team ID from the certificate OU, not the user ID in its display name.
    pem = run("/usr/bin/security", "find-certificate", "-a", "-c", kind + ":", "-p")
    fingerprint = next(iter(fingerprints))
    for encoded in re.findall(rb"-----BEGIN CERTIFICATE-----(.*?)-----END CERTIFICATE-----", pem, re.S):
        der = base64.b64decode(b"".join(encoded.split()), validate=True)
        if hashlib.sha1(der).hexdigest().upper() != fingerprint:
            continue
        subject = run("/usr/bin/openssl", "x509", "-inform", "DER", "-noout", "-subject",
                      "-nameopt", "RFC2253", data=der).decode()
        teams = re.findall(r"(?:^|,)OU=([A-Z0-9]{10})(?=,|$)", subject)
        need(len(teams) == 1, "Could not determine the certificate team.")
        return fingerprint, teams[0]
    raise Failure("The selected identity must have a matching public certificate.")


def version():
    info = read_plist(ROOT / "Client/Resources/App.plist")
    return info["CFBundleShortVersionString"], info["CFBundleVersion"]


def check_source():
    project = read_plist(PROJECT / "project.pbxproj")
    objects = project["objects"]
    root = objects[project["rootObject"]]
    targets = [objects[k] for k in root["targets"]]
    need([t["name"] for t in targets] == [PRODUCT, "RemoteNodesWidget"], "Unexpected target list.")
    for item in objects.values():
        need(item["isa"] != "PBXShellScriptBuildPhase", "Unexpected build script.")
        if item["isa"] == "PBXFileReference" and item.get("sourceTree") == "<group>":
            file = ROOT / item["path"]
            need(file.resolve() == file and file.is_relative_to(ROOT) and file.exists(), "Invalid project file " + file.name)
    for target, (role, identifier) in zip(targets, ROLES):
        configurations = objects[target["buildConfigurationList"]]["buildConfigurations"]
        need(len(configurations) == 1, "Expected the Release configuration.")
        config = objects[configurations[0]]["buildSettings"]
        need(config["PRODUCT_BUNDLE_IDENTIFIER"] == identifier, "Unexpected target identifier.")
        info = read_plist(ROOT / config["INFOPLIST_FILE"])
        need((info["CFBundleShortVersionString"], info["CFBundleVersion"]) == version(), "Version mismatch.")
        group = "$(DEVELOPMENT_TEAM)." + GROUP
        need(info["RNGroupIdentifier"] == group, "Unexpected catalog.")
        ent = read_plist(ROOT / config["CODE_SIGN_ENTITLEMENTS"])
        need(ent == permissions(role, group), "Unexpected permissions in " + role)
        if role == "App":
            need(info["CFBundleURLTypes"][0]["CFBundleURLSchemes"] == ["remotenodes-direct"], "Wrong URL scheme.")
    lock = PROJECT / "project.xcworkspace/xcshareddata/swiftpm/Package.resolved"
    pins = json.loads(lock.read_bytes())["pins"]
    need(pins and all(re.fullmatch(r"[0-9a-f]{40}", p["state"]["revision"]) and
                      p["location"].startswith("https://github.com/") for p in pins), "Review Swift package lock.")
    local_source()
    print(f"Source check passed. Direct, widget, Local and {len(pins)} pinned packages.", flush=True)


def permissions(role, group):
    result = {"com.apple.security.app-sandbox": True, "com.apple.security.application-groups": [group]}
    if role == "App":
        result.update({"com.apple.security.network.client": True, "com.apple.security.files.user-selected.read-only": True})
    return result


def build_config(kind, signer, team):
    settings = ["ARCHS=arm64 x86_64", "ONLY_ACTIVE_ARCH=NO", "DEVELOPMENT_TEAM=" + team,
                "RN_APP_SIGNER=" + signer]
    for variable in ("OTHER_CFLAGS", "OTHER_CPLUSPLUSFLAGS"):
        settings.append(variable + '=$(inherited) "-fmacro-prefix-map=' + str(Path.home()) + '=Developer"')
    profiles = [os.environ.get(k) for k in ("RN_APP_PROFILE", "RN_WIDGET_PROFILE")]
    if any(profiles) or kind == TYPES[1]:
        need(all(profiles), "Provide both matching profiles for this build. See INSTALL.md.")
        for (role, _), profile in zip(ROLES, profiles):
            need(re.fullmatch(r"[a-zA-Z0-9][a-zA-Z0-9 ._-]{0,127}", profile), "Invalid profile name.")
            settings.append(f"RN_{role.upper()}_PROFILE=" + profile)
        settings.append("CODE_SIGN_INJECT_BASE_ENTITLEMENTS=YES")
    if kind == TYPES[1]:
        settings.append("OTHER_CODE_SIGN_FLAGS=--timestamp")
    return settings


def compile_project(project, scheme, cache, settings):
    need((Path(DEVELOPER) / "usr/bin/xcodebuild").is_file(), "Install and open Xcode or set DEVELOPER_DIR.")
    cache.mkdir(mode=0o700, exist_ok=True, parents=True)
    need(cache.resolve() == cache and cache.is_relative_to(Path.home()), "Use a private build directory.")
    command = ["/usr/bin/xcodebuild", "-project", project, "-scheme", scheme, "-configuration", "Release",
               "-destination", "generic/platform=macOS", "-derivedDataPath", cache,
               "-onlyUsePackageVersionsFromResolvedFile", "-jobs", "6", *settings, "build"]
    with tempfile.NamedTemporaryFile(prefix="build-", suffix=".log", dir=cache, delete=False) as log:
        print(f"Building {scheme}. Xcode log at {log.name}", flush=True)
        status = subprocess.run(command, cwd=ROOT, env=ENV, stdout=log, stderr=subprocess.STDOUT).returncode
        need(status == 0, f"Build exited {status}. Review the Xcode log above.")
    return cache / "Build/Products/Release"


def build(kind):
    check_source()
    signer, team = signing_identity(kind)
    settings = build_config(kind, signer, team)
    cache = CACHE / ("Distribution" if kind == TYPES[1] else "Development") / team
    products = compile_project(PROJECT, PRODUCT, cache, settings)
    app = products / (PRODUCT + ".app")
    verify(app, kind, signer, team)
    return app, signer, team

def verify_profile(bundle, signer, team, app_id, kind):
    from datetime import datetime, timezone
    profile = bundle / "Contents/embedded.provisionprofile"
    if not profile.exists():
        need(not app_id and kind == TYPES[0] and not os.environ.get("RN_APP_PROFILE"),
             "A provisioning profile is missing from " + bundle.name)
        return
    record = plistlib.loads(run("/usr/bin/security", "cms", "-D", "-i", profile))
    grants = record["Entitlements"]
    need(app_id and grants["com.apple.application-identifier"] == app_id and team in record["TeamIdentifier"],
         "The profile does not cover this bundle and team.")
    need(record["ExpirationDate"].replace(tzinfo=timezone.utc) > datetime.now(timezone.utc), "Expired profile.")
    need(any(hashlib.sha1(cert).hexdigest().upper() == signer for cert in record["DeveloperCertificates"]),
         "This profile does not include the signing certificate.")
    if kind == TYPES[1]:
        need(not record.get("ProvisionedDevices") and record.get("ProvisionsAllDevices") and
             not grants.get("com.apple.security.get-task-allow") and not grants.get("get-task-allow"),
             "Expected a non-debug Developer ID profile.")


def verify(app, kind, signer, team):
    need(app.is_dir() and app.name == PRODUCT + ".app" and not app.is_symlink(), "Expected the Direct app.")
    run("/usr/bin/codesign", "--verify", "--all-architectures", "--deep", "--strict", app)
    plugins = app / "Contents/PlugIns"
    need(list(plugins.iterdir()) == [plugins / WIDGET], "Unexpected extension list.")
    group = team + "." + GROUP
    for (role, identifier), bundle in zip(ROLES, (app, plugins / WIDGET)):
        info = read_plist(bundle / "Contents/Info.plist")
        template = read_plist(ROOT / f"Client/Resources/{role}.plist")
        need(info["CFBundleIdentifier"] == identifier and info["RNGroupIdentifier"] == group, "Wrong edition.")
        for key in ("CFBundleShortVersionString", "CFBundleVersion", "CFBundleExecutable", "LSMinimumSystemVersion"):
            need(info[key] == template[key], role + " has an unexpected " + key)
        if role == "App":
            need(info["CFBundleURLTypes"] == template["CFBundleURLTypes"], "Wrong launch scheme.")
        manifest = read_plist(bundle / "Contents/Resources/PrivacyInfo.xcprivacy")
        need(manifest == read_plist(ROOT / f"Client/Resources/{role}/PrivacyInfo.xcprivacy"), "Privacy manifest mismatch.")
        requirement = f'identifier "{identifier}" and anchor apple generic and certificate leaf = H"{signer}"'
        run("/usr/bin/codesign", "--verify", "--all-architectures", "--strict", "-R=" + requirement, bundle)
        binary = bundle / "Contents/MacOS" / info["CFBundleExecutable"]
        need(set(run("/usr/bin/lipo", "-archs", binary).decode().split()) == set(ARCHS), "App and widget must be universal.")
        previous = None
        for cpu in ARCHS:
            report = run("/usr/bin/codesign", "-d", "--arch", cpu, "--verbose=4", bundle, diagnostic=True).decode()
            need("TeamIdentifier=" + team in report and "Authority=" + kind + ":" in report and "(runtime)" in report,
                 "Unexpected signing team, certificate kind or runtime setting.")
            if kind == TYPES[1]:
                need("Timestamp=" in report, "Missing secure signature timestamp.")
            signed = plistlib.loads(run("/usr/bin/codesign", "-d", "--arch", cpu, "--entitlements", "-", "--xml", bundle))
            need(previous is None or signed == previous, "Entitlements differ by architecture.")
            previous = signed
            required = permissions(role, group)
            need(all(signed.get(k) == v for k, v in required.items()), "Unexpected sandbox permissions.")
            extra = set(signed) - set(required)
            need(extra <= {"com.apple.application-identifier", "com.apple.developer.team-identifier",
                           "com.apple.security.get-task-allow", "keychain-access-groups"}, "Unexpected entitlement.")
            app_id = signed.get("com.apple.application-identifier")
            need(not app_id or re.fullmatch(r"[A-Z0-9]{10}\." + re.escape(identifier), app_id), "Wrong app ID.")
            need(signed.get("com.apple.developer.team-identifier", team) == team, "Wrong entitlement team.")
            groups = signed.get("keychain-access-groups", [])
            need(not groups or (app_id and groups == [app_id]), "Unexpected Keychain scope.")
            if kind == TYPES[1]:
                need(app_id and not signed.get("com.apple.security.get-task-allow"), "Invalid distribution permissions.")
        verify_profile(bundle, signer, team, app_id, kind)
    verify_resources(app)
    print(f"{kind} verification passed for app and widget on both architectures.", flush=True)


def verify_resources(app):
    resources = app / "Contents/Resources"
    need((resources / "Licenses/RemoteNodes/LICENSE").read_bytes() == (ROOT / "LICENSE").read_bytes(),
         "The application license differs from the source.")
    for folder in (ROOT / "Resources/Licenses", ROOT / "Client/Resources/SSHNotices"):
        for src in folder.rglob("*"):
            if src.is_file():
                need((resources / folder.name / src.relative_to(folder)).read_bytes() == src.read_bytes(),
                     "Third-party notice differs from the source.")
    metal = "VNCBrightness.metallib"
    need((resources / "rootshellVNC_rootshellVNC.bundle/Contents/Resources" / metal).read_bytes() ==
         (ROOT / "Vendor/rootshell-vnc/Sources/rootshellVNC/Resources" / metal).read_bytes(), "Metal library mismatch.")
    for item in app.rglob("*"):
        need(not item.is_symlink() and item.name.lower() not in {"avatars", "catalog.json", "avatars.json"} and
             item.suffix.lower() not in {".command", ".py", ".sh", ".pem", ".key"}, "Unexpected file in app.")


def smoke(app, both=False):
    expected = "Remote Nodes {} ({}) | Widget {} | VNC + SSH".format(*version(), version()[1])
    for cpu in (ARCHS if both else [os.uname().machine]):
        actual = run("/usr/bin/arch", "-" + cpu, app / "Contents/MacOS/RemoteNodes",
                     "--check-installation", timeout=45).decode().strip()
        need(actual == expected, "Installation check returned an unexpected result.")
        print(cpu, actual, flush=True)



def local_source():
    project = read_plist(LOCAL_PROJECT / "project.pbxproj")
    objects = project["objects"]
    root = objects[project["rootObject"]]
    need(len(root["targets"]) == 1, "Expected a standalone app target.")
    target = objects[root["targets"][0]]
    need(target["name"] == LOCAL_PRODUCT and not target["dependencies"], "Unexpected standalone target.")
    need(all(o["isa"] not in ("PBXShellScriptBuildPhase", "PBXCopyFilesBuildPhase") for o in objects.values()),
         "Unexpected local build phase.")
    cfg = objects[objects[target["buildConfigurationList"]]["buildConfigurations"][0]]["buildSettings"]
    need(cfg["PRODUCT_BUNDLE_IDENTIFIER"] == LOCAL_ID, "Unexpected local app identity.")
    need(read_plist(ROOT / cfg["CODE_SIGN_ENTITLEMENTS"]) == local_rights(), "Unexpected local entitlements.")
    pin = "project.xcworkspace/xcshareddata/swiftpm/Package.resolved"
    need((LOCAL_PROJECT / pin).read_bytes() == (PROJECT / pin).read_bytes(), "Local package lock mismatch.")


def local_rights():
    return {"com.apple.security.app-sandbox": True, "com.apple.security.network.client": True,
            "com.apple.security.files.user-selected.read-only": True}


def check_local(app, both, *, execute):
    need(app.name == LOCAL_PRODUCT + ".app" and not app.is_symlink(), "Expected a local build.")
    run("/usr/bin/codesign", "--verify", "--deep", "--strict", "--all-architectures", app)
    contents = app / "Contents"
    info = read_plist(contents / "Info.plist")
    need(info["CFBundleIdentifier"] == LOCAL_ID and "RNGroupIdentifier" not in info and
         info["CFBundleExecutable"] == "RemoteNodes" and info["CFBundleURLTypes"][0]["CFBundleURLSchemes"] ==
         ["remotenodes-local"], "Wrong local application identity.")
    need(version() == (info["CFBundleShortVersionString"], info["CFBundleVersion"]), "Wrong local version.")
    need(not (contents / "PlugIns").exists() and not (contents / "embedded.provisionprofile").exists(),
         "Unexpected extension or profile.")
    binary = contents / "MacOS/RemoteNodes"
    need(set(run("/usr/bin/lipo", "-archs", binary).decode().split()) == set(ARCHS), "Expected a universal local build.")
    for arch in ARCHS:
        identity = run("/usr/bin/codesign", "-d", "--arch", arch, "--verbose=4", app, diagnostic=True).decode()
        need("Signature=adhoc" in identity.splitlines() and "runtime" in identity, "Expected Sign to Run Locally.")
        rights = plistlib.loads(run("/usr/bin/codesign", "-d", "--arch", arch, "--entitlements", "-", "--xml", app))
        need(rights == local_rights(), "Unexpected local sandbox permissions.")
    verify_resources(app)
    print("Local app integrity, identity, resources and sandbox permissions checked.", flush=True)
    if execute:
        expected = "Remote Nodes Local {} ({}) | VNC + SSH | One-time sign-in".format(*version())
        for arch in (ARCHS if both else [os.uname().machine]):
            actual = run("/usr/bin/arch", "-" + arch, binary, "--check-installation", timeout=45).decode().strip()
            need(expected == actual, "Local storage or installation check failed.")
            print(arch, actual, flush=True)


def build_local(directory, args):
    check_source()
    if args.action == "preflight":
        need((Path(DEVELOPER) / "usr/bin/xcodebuild").is_file(), "Install and open Xcode or set DEVELOPER_DIR.")
        print("Xcode found. Local mode does not need a signing certificate.")
        return
    name = LOCAL_PRODUCT + ".app"
    if args.action == "verify":
        # Run no code from an externally supplied app with a local-only signature.
        check_local(directory / name, args.both, execute=False)
        return
    if args.action == "install":
        need(not os.path.lexists(directory / name), "Existing local installation preserved. See INSTALL.md.")
    products = compile_project(LOCAL_PROJECT, LOCAL_PRODUCT, CACHE / "Local",
                               ["ARCHS=arm64 x86_64", "ONLY_ACTIVE_ARCH=NO"])
    app = products / name

    def inspect(candidate):
        check_local(candidate, args.both, execute=True)

    inspect(app)
    if args.action == "install":
        install(app, directory, inspect)
    else:
        print("Sign to Run Locally. For this Mac only.", app)


def install(app, directory, inspect):
    # Verify a separate copy on the destination file system, then rename without
    # ever replacing an existing item. No sudo, launch, or modification of trust.
    need(not directory.is_symlink(), "Choose a regular directory.")
    directory = directory.absolute()
    need(directory == directory.resolve() and directory.is_relative_to(Path.home()),
         "Install in your own home folder. Symbolic links are not accepted.")
    directory.mkdir(exist_ok=True, parents=True)
    destination = directory / app.name
    need(not os.path.lexists(destination), "Existing installation preserved. Follow the update instructions in INSTALL.md.")
    with tempfile.TemporaryDirectory(prefix=".remote-nodes-", dir=directory) as work:
        candidate = Path(work) / app.name
        run("/usr/bin/ditto", app, candidate)
        inspect(candidate)
        # macOS sys/stdio.h defines RENAME_EXCL as 4. This atomic rename never
        # descends into or replaces a conflicting application or symbolic link.
        move = ctypes.CDLL(None, use_errno=True).renamex_np
        move.argtypes = [ctypes.c_char_p, ctypes.c_char_p, ctypes.c_uint]
        move.restype = ctypes.c_int
        if move(os.fsencode(candidate), os.fsencode(destination), 0x00000004) != 0:
            number = ctypes.get_errno()
            raise OSError(number, os.strerror(number), destination)
    inspect(destination)
    print(f"Installed {destination}. Open it in Finder when ready.")


def main():
    cli = argparse.ArgumentParser(description=__doc__)
    cli.add_argument("action", choices=["check-source", "preflight", "build", "install", "verify"])
    cli.add_argument("--to", type=Path, help="Existing or new folder in your home directory for install")
    cli.add_argument("--both", action="store_true", help="Also run the Intel installation check on Apple silicon with Rosetta")
    cli.add_argument("--local", action="store_true", help="Build the standalone application for this Mac with Xcode Sign to Run Locally")
    args = cli.parse_args()
    if args.to is not None and args.action not in ("install", "verify"):
        cli.error("--to applies to install or verify only")
    directory = args.to or Path.home() / "Applications"
    if args.action == "check-source":
        check_source()
    elif args.local:
        build_local(directory, args)
    elif args.action == "preflight":
        check_source()
        signing_identity(TYPES[0])
        print("A local Apple Development identity and team were found.")
    elif args.action == "verify":
        signer, team = signing_identity(TYPES[0])
        app = directory / (PRODUCT + ".app")
        verify(app, TYPES[0], signer, team)
        smoke(app, args.both)
    else:
        if args.action == "install":
            need(not os.path.lexists(directory / (PRODUCT + ".app")), "Existing installation preserved. See INSTALL.md for updates.")
        app, signer, team = build(TYPES[0])
        smoke(app, args.both)
        if args.action == "install":
            def inspect(candidate):
                verify(candidate, TYPES[0], signer, team)
                smoke(candidate, args.both)
            install(app, directory, inspect)
        else:
            print("Development build for this Mac only.", app)


if __name__ == "__main__":
    try:
        main()
    except (Failure, OSError, subprocess.SubprocessError, ValueError, KeyError, IndexError, plistlib.InvalidFileException) as issue:
        sys.exit("Direct build stopped. " + str(issue))
