"""Create a developer-only, separately identified copy of the sandboxed app target.
The only source edit in the copy is removing @main. There are no test switches
in the shipped application. Run after tools/direct.py check-source.
"""
import argparse
import hashlib
import os
import plistlib
from pathlib import Path

ROOT = Path(__file__).resolve().parents[2]
DIRECT_PROJECT = ROOT / "RemoteNodesDirect.xcodeproj"
NAME = "RemoteNodesChecks"
IDENTIFIER = "com.2acrestudios.RemoteNodes.DirectChecks"


def write(file, data):
    if file.is_symlink():
        raise RuntimeError("Refusing a symbolic link in the test directory")
    file.parent.mkdir(parents=True, exist_ok=True)
    if not file.is_file() or file.read_bytes() != data:
        file.write_bytes(data)


def generate(directory):
    if ROOT in directory.parents or directory == ROOT or not directory.is_relative_to(Path.home()):
        raise ValueError("Use a dedicated scratch directory in your home folder, outside the checkout")
    if directory.exists() and any(directory.iterdir()) and not (directory / "check-project-owner").is_file():
        raise ValueError("Use a new, empty check directory")
    write(directory / "check-project-owner", b"RemoteNodesChecks\n")
    project = directory / (NAME + ".xcodeproj")
    plist = plistlib.loads((DIRECT_PROJECT / "project.pbxproj").read_bytes())
    objects = plist["objects"]
    root = objects[plist["rootObject"]]
    group = objects[root["mainGroup"]]
    app_id, widget_id = root["targets"]
    app, widget = objects[app_id], objects[widget_id]
    if app["name"] != "Remote Nodes Direct" or widget["name"] != "RemoteNodesWidget":
        raise ValueError("Direct target layout changed")
    root["targets"] = [app_id]
    root.get("attributes", {}).get("TargetAttributes", {}).pop(widget_id, None)
    app.update(name=NAME, productName=NAME, dependencies=[])
    app["buildPhases"] = [phase for phase in app["buildPhases"] if objects[phase]["isa"] != "PBXCopyFilesBuildPhase"]
    objects[app["productReference"]]["path"] = NAME + ".app"
    for item in objects.values():
        if item["isa"] == "PBXGroup" and widget["productReference"] in item["children"]:
            item["children"].remove(widget["productReference"])
        if item["isa"] == "XCLocalSwiftPackageReference":
            item["relativePath"] = os.path.relpath(ROOT / item["relativePath"], directory)
        if item["isa"] != "PBXFileReference" or item["sourceTree"] != "<group>":
            continue
        source = ROOT / item["path"]
        if item["path"] == "Sources/App.swift":
            original = source.read_text()
            marker = "@main @MainActor final class App:"
            if original.count(marker) != 1:
                raise ValueError("Review application startup before running")
            source = directory / "App.swift"
            write(source, original.replace(marker, marker.removeprefix("@main ")).encode())
        item.update(path=str(source), sourceTree="<absolute>")

    settings = objects[objects[app["buildConfigurationList"]]["buildConfigurations"][0]]["buildSettings"]
    info = plistlib.loads((ROOT / settings["INFOPLIST_FILE"]).read_bytes())
    entitlements = plistlib.loads((ROOT / settings["CODE_SIGN_ENTITLEMENTS"]).read_bytes())
    app_group = "$(DEVELOPMENT_TEAM)." + IDENTIFIER + ".catalog"
    info.update(CFBundleExecutable=NAME, CFBundleName=NAME, CFBundleDisplayName=NAME, RNGroupIdentifier=app_group,
                LSBackgroundOnly=True)
    for key in ["CFBundleURLTypes", "UTExportedTypeDeclarations"]:
        info.pop(key, None)
    entitlements["com.apple.security.application-groups"] = [app_group]
    settings.update(PRODUCT_BUNDLE_IDENTIFIER=IDENTIFIER, EXECUTABLE_NAME=NAME, PRODUCT_NAME=NAME,
                    INFOPLIST_FILE="Checks.plist", CODE_SIGN_ENTITLEMENTS="Checks.entitlements")
    write(directory / "Checks.plist", plistlib.dumps(info))
    write(directory / "Checks.entitlements", plistlib.dumps(entitlements))
    ref, build = [hashlib.sha256((NAME + k).encode()).hexdigest()[:24].upper() for k in ["ref", "build"]]
    objects[ref] = dict(isa="PBXFileReference", sourceTree="<absolute>", lastKnownFileType="sourcecode.swift",
                        path=str(ROOT / "Client/Tests/SandboxCheck.swift"))
    objects[build] = dict(isa="PBXBuildFile", fileRef=ref)
    group["children"].append(ref)
    phase = next(objects[i] for i in app["buildPhases"] if objects[i]["isa"] == "PBXSourcesBuildPhase")
    phase["files"].append(build)

    referenced = set()
    def visit(obj):
        if isinstance(obj, dict):
            for value in obj.values():
                visit(value)
        elif isinstance(obj, list):
            for value in obj:
                visit(value)
        elif isinstance(obj, str) and obj in objects and obj not in referenced:
            referenced.add(obj)
            visit(objects[obj])
    visit(plist["rootObject"])
    plist["objects"] = {k: v for k, v in objects.items() if k in referenced}
    if widget_id in referenced:
        raise RuntimeError("Unexpected second target")
    write(project / "project.pbxproj", plistlib.dumps(plist, sort_keys=False))
    pin = Path("project.xcworkspace/xcshareddata/swiftpm/Package.resolved")
    write(project / pin, (DIRECT_PROJECT / pin).read_bytes())


if __name__ == "__main__":
    parser = argparse.ArgumentParser()
    parser.add_argument("directory", type=Path)
    generate(parser.parse_args().directory.resolve())
