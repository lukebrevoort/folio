"""Guard the unmodified Exact device command. Enter through scripts/run-ios.sh."""
import json
import os
from pathlib import Path
import plistlib
import shutil
import subprocess
import sys

DEMO = "com.lukebrevoort.folio.ipaddemo"
STAGE = Path(os.environ.get("EXACT_APP_DIR", "")).resolve()
WORK = STAGE.parent
if STAGE.name != "folio-ipad" or not WORK.name.startswith("folio-ipad.") or (STAGE/"app.json").is_symlink():
    sys.exit("Use the fresh device stage from scripts/run-ios.sh.")


def selected(devices, target):
    # Exact accepts a name or identifier in place of a UDID. Refuse collisions
    # on the same list it consumes, even if one entry is a simulator.
    matches = []
    for d in devices:
        hw = d.get("hardwareProperties", {})
        names = (hw.get("udid"), d.get("identifier"), d.get("deviceProperties", {}).get("name"))
        if any(isinstance(v, str) and v.lower() == target.lower() for v in names):
            matches.append((hw, d.get("connectionProperties", {})))
    if len(matches) != 1:
        return False
    hw, link = matches[0]
    return (hw.get("udid") == target and hw.get("reality") == "physical"
            and hw.get("marketingName", "").split()[:1] == ["iPad"]
            and link.get("pairingState") == "paired" and link.get("tunnelState") == "connected")


def guarded_xcrun(args):
    real = os.environ["FOLIO_XCRUN"]
    target = os.environ["FOLIO_IPAD"]
    state = WORK/"state"
    prior = state.read_text()
    # Fail closed if Exact catches a refused Simulator roster fallback and continues.
    state.write_text("refused")
    if args[:4] == ["devicectl", "list", "devices", "--json-output"] and len(args) == 5 and prior == "initial":
        subprocess.run([real, *args], check=True)
        report = Path(args[-1])
        if not selected(json.loads(report.read_bytes())["result"]["devices"], target):
            sys.exit("A unique, connected, paired physical iPad is required.")
        state.write_text("selected")
    elif args[:6] == ["devicectl", "device", "install", "app", "--device", target] and len(args) == 7 and prior == "selected":
        # Development Exact can warn and continue after an unqualified roster.
        with (WORK/"build.log").open("rb") as log:
            if any(b"cannot qualify " in line or b"the roster (app.json modules) names" in line for line in log):
                sys.exit("Native module qualification failed.")
        app = Path(args[-1]).resolve()
        if (WORK/"products") not in app.parents or app.suffix != ".app":
            sys.exit("Unexpected build output.")
        info = plistlib.loads((app/"Info.plist").read_bytes())
        if (info.get("CFBundleIdentifier") != DEMO or info.get("UIDeviceFamily") != [2]
                or info.get("CFBundleSupportedPlatforms") != ["iPhoneOS"]):
            sys.exit("Unexpected device bundle.")
        subprocess.run([real, *args], check=True)
        state.write_text("installed")
    elif args == ["devicectl", "device", "process", "launch", "--terminate-existing",
                  "--device", target, DEMO] and prior == "installed":
        subprocess.run([real, *args], check=True)
        state.write_text("launched")
    else:
        sys.exit("Unexpected device command or Simulator fallback refused.")


def launch(target):
    if any(os.environ.get(key) for key in (
            "EXACT_PHONE", "EXACT_SIM", "EXACT_VARIANT", "EXACT_DEV_PLAN", "EXACT_NATIVE_ROSTERS",
            "EXACT_STORE", "EXACT_AGENT", "EXACT_AGENT_STORAGE_FRESH", "EXACT_JS_ENGINE",
            "FOLIO_CAPTURE_DIR", "EXACT_UPDATE_TRUST", "SIMCTL_CHILD_EXACT_AGENT_STORAGE_FRESH")):
        sys.exit("Use a clean standalone device environment.")
    path = STAGE/"app.json"
    manifest = json.loads(path.read_bytes())
    if manifest["host"]["ios"]["deviceFamily"] != ["ipad"] or manifest["deploy"]["store"]["ios"] != "0":
        sys.exit("Expected an iPad-only embedded app.")
    for entry in (manifest, manifest["app"]):
        if entry["id"] != "com.lukebrevoort.folio":
            sys.exit("Unexpected source identity.")
        entry.update(id=DEMO, name="Folio Demo")
    path.write_text(json.dumps(manifest))

    real = shutil.which("xcrun")
    if not real:
        sys.exit("Xcode tools unavailable.")
    tools = WORK/"tools"
    tools.mkdir()
    guard = tools/"xcrun"
    guard.write_text("""#!/bin/bash
case "$1" in
  simctl|devicectl|--sdk)
    if [[ $1 != --sdk || $2 == iphonesimulator* ]]; then
      exec "$FOLIO_PY" -I -B "$FOLIO_GUARD" --guard "$@"
    fi ;;
esac
exec "$FOLIO_XCRUN" "$@"
""")
    guard.chmod(0o700)
    state = WORK/"state"
    state.write_text("initial")
    env = dict(os.environ, FOLIO_IPAD=target, FOLIO_GUARD=__file__, FOLIO_PY=sys.executable,
               FOLIO_XCRUN=real, PATH=str(tools)+os.pathsep+os.environ["PATH"],
               EXACT_APPLE_OUTPUT=str(WORK/"products"))
    build = Path(env["EXACT_ROOT"])/"host/apple/build.mjs"
    print("Private demo build directory", WORK, flush=True)
    with (WORK/"build.log").open("xb") as log:
        result = subprocess.run(["bun", str(build), "--device", "--phone", target, "--run", "--no-live", str(STAGE)],
                                cwd=STAGE, env=env, stdout=log, stderr=subprocess.STDOUT)
    if result.returncode or state.read_text() != "launched":
        sys.exit("Device run incomplete. Check the private build log before any further action.")
    print("Folio Demo launch command completed. Verify the writing flow on the iPad.")


if __name__ == "__main__":
    if sys.argv[1] == "--guard":
        guarded_xcrun(sys.argv[2:])
    else:
        launch(sys.argv[1])
