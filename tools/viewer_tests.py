"""Build and run the offline viewer regression selection for a single CPU."""
import argparse
import json
import os
from pathlib import Path
import re
import subprocess
import sys
import tempfile

sys.path.insert(0, str(Path(__file__).resolve().parent))
from direct import ARCHS, CACHE, DEVELOPER, ENV, ROOT, Failure, need, run

MODULES = ("RFBProtocolTests", "RFBTransportTests", "rootshellVNCTests")


def selection():
    data = json.loads((ROOT / "Tests/Display/ViewerTests.json").read_bytes())
    selectors, cases = data["selectors"], data["cases"]
    for items in (selectors, cases):
        need(items and len(items) == len(set(items)), "Empty or duplicated test selection.")
        need(all(re.fullmatch(r"\w+\.\w+(?:/\w+)?", item) and
                 item.partition(".")[0] in MODULES for item in items), "Invalid test selection.")
    need(all(case in selectors or case.partition("/")[0] in selectors for case in cases),
         "A required case is not selected.")
    need(all(any(s == case or s == case.partition("/")[0] for case in cases) for s in selectors),
         "Missing baseline for a selected test.")
    return selectors, set(cases)


def execute(command, log, env):
    with log.open("xb") as output:
        status = subprocess.run(command, env=env, cwd=ROOT, stdout=output, stderr=subprocess.STDOUT,
                                timeout=1800).returncode
    need(status == 0, f"Exit {status}. Inspect {log} for details.")


def check(products, cpu, logs):
    selectors, required = selection()
    test_env = dict(ENV, VNC_DCT_BENCHMARK="1")
    runner = Path(DEVELOPER) / "usr/bin/xctest"
    passed = set()
    for module in MODULES:
        suite = products / (module + ".xctest")
        binary = suite / "Contents/MacOS" / module
        need(cpu in run("/usr/bin/lipo", "-archs", binary).decode().split(),
             "Incorrect architecture for " + module)
        subset = ",".join(k for k in selectors if k.startswith(module + "."))
        need(subset, "Missing selectors for " + module)
        log = logs / (module + ".log")
        execute(["/usr/bin/arch", "-" + cpu, runner, "-XCTest", subset, suite], log, test_env)
        report = log.read_text(errors="replace")
        found = re.findall(r"Test Case '-\[(\w+\.\w+) (\w+)\]' passed", report)
        names = {cls + "/" + method for cls, method in found}
        need(names and len(names) == len(found) and all(n.startswith(module + ".") for n in names),
             "Review result format or repeated test names in " + str(log))
        need(not re.search(r"Test Case .+ (failed|skipped) ", report),
             "Review nonpassing tests in " + str(log))
        missing = sorted(n for n in required - names if n.startswith(module + "."))
        need(not missing, f"{len(missing)} required tests missing in {log}. First entries {missing[:3]}")
        passed.update(names)
        print(cpu, module, len(names), "passed", flush=True)
    need(required <= passed, "Incomplete regression run.")
    print(cpu, len(passed), "individual tests passed,", len(required), "required cases accounted for.")


def main():
    cli = argparse.ArgumentParser(description=__doc__)
    cli.add_argument("--arch", choices=ARCHS, default=os.uname().machine)
    args = cli.parse_args()
    selection()
    root = CACHE / "ViewerTests"
    need(root.resolve() == root and root.is_relative_to(Path.home()), "Choose a local cache without symlinks.")
    root.mkdir(exist_ok=True, mode=0o700, parents=True)
    work = Path(tempfile.mkdtemp(prefix=args.arch + "-", dir=root))
    print("Test logs and build products:", work, flush=True)
    scratch = work / "build"
    execute(["/usr/bin/xcrun", "swift", "build", "-c", "release", "--build-tests",
             "-Xswiftc", "-enable-testing", "--package-path", "Vendor/rootshell-vnc",
             "--scratch-path", scratch, "-j", "5", "--arch", args.arch,
             "--disable-automatic-resolution"], work / "build.log", ENV)
    dirs = {p.parent for p in scratch.rglob("RFBProtocolTests.xctest") if p.is_dir()
            and p.parent.name.lower() == "release"}
    need(len(dirs) == 1, f"Expected one set of release XCTest bundles. Inspect {work}.")
    check(dirs.pop(), args.arch, work)


if __name__ == "__main__":
    try:
        main()
    except (Failure, OSError, KeyError, ValueError, TypeError, subprocess.SubprocessError) as issue:
        sys.exit("Viewer tests stopped. " + str(issue))
