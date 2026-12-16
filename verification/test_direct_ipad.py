"""Exercise the public wrapper with a closed command path and synthetic device records."""
import json
import os
from pathlib import Path
import shutil
import subprocess
import sys
import tempfile
import unittest

ROOT = Path(__file__).resolve().parents[1]
UDID = "00000000-1111222233334444"
DEMO = "com.lukebrevoort.folio.ipaddemo"
PIN = "26396c4acb2ac22328b0f72f84af28f460e73c75"
COMMON = ("app.contract", "toolbar.contract", "library.contract", "pages-organizer.contract",
          "app.json", "app.ts", "assets/folio-app-icon.png", "Storage/Sources/FolioStorage/PageStore.swift")
LEGACY = COMMON + ("modules/apple/FolioInk.swift", "modules/apple/InkNotebook.swift", "modules/apple/InkPages.swift")
FILES = COMMON + ("FolioLibrary/Sources/FolioLibrary/LibraryStore.swift",
                  "FolioLibrary/Sources/FolioLibrary/LibraryPlacement.swift",
                  "NotebookPages/Sources/NotebookPages/NotebookPages.swift",
                  "NotebookPages/Sources/NotebookPages/CatalogReceiver.swift",
                  "NotebookPages/Apple/CatalogAdapter.swift", "NotebookPages/Apple/CatalogModule.swift")


def staged_name(rel):
    return "modules/apple/" + Path(rel).name if rel.endswith(".swift") else rel


def ipad(udid=UDID, name="Test tablet", *, kind="physical", model="iPad Air", paired="paired", tunnel="connected"):
    return dict(identifier="fixture-"+udid, deviceProperties=dict(name=name),
                hardwareProperties=dict(udid=udid, marketingName=model, reality=kind),
                connectionProperties=dict(pairingState=paired, tunnelState=tunnel))


# Only these executable doubles and basic file utilities are on PATH.
COMMAND = r"""
import json, os, plistlib, subprocess, sys
from pathlib import Path
cmd, args = Path(sys.argv[0]).name, sys.argv[1:]
env = os.environ
def mark(msg):
    with open(env["TRACE"],"a") as f:
        print(msg, file=f)
def call(*argv):
    subprocess.run(["xcrun", *argv],check=True)
if cmd == "git":
    if "rev-parse" in args: print(env["PIN"])
    elif "status" in args: print(env.get("DIRTY",""),end="")
    else: sys.exit(95)
elif cmd == "uname":
    print("Darwin")
elif cmd == "xcrun":
    mark("xcrun "+" ".join(args[:4]))
    if args[:3] == ["devicectl","list","devices"]:
        Path(args[-1]).write_text(env["INVENTORY"])
    elif args[:3] == ["devicectl","device","install"]:
        if env.get("FAULT") == "install": sys.exit(27)
    elif args[:3] != ["devicectl","device","process"]:
        sys.exit(96)
elif cmd == "bun":
    if args == ["--version"]:
        print("1.4.2")
        sys.exit()
    stage = Path.cwd()
    fault = env.get("FAULT")
    mark("bun "+" ".join(args[1:-1]))
    assert args[0] == env["EXACT_ROOT"]+"/host/apple/build.mjs"
    assert stage == Path(env["EXACT_APP_DIR"]) == Path(args[-1])
    if args[1] == "--ios": sys.exit(42)
    assert args[1:-1] == ["--device","--phone",env["ID"],"--run","--no-live"]
    assert env["EXACT_FEEDBACK"] == "0"
    # The pinned selector itself requests this list before resolving profiles.
    call("devicectl","list","devices","--json-output",str(stage.parent/"list.json"))
    mark("selected")
    if fault == "build": sys.exit(19)
    if fault == "no-install": sys.exit()
    if fault == "simulator":
        # Exact can absorb a failed probe. The later install must still fail.
        subprocess.run(["xcrun","simctl","list","-j"])
    if fault == "sim-sdk":
        subprocess.run(["xcrun","--sdk","iphonesimulator","--show-sdk-path"])
    if fault == "factory":
        print("warning: host/apple iOS: the roster (app.json modules) names folio-ink",file=sys.stderr,flush=True)
    if fault == "warning":
        print("host/apple: cannot qualify fixture's iOS native-module roster.",file=sys.stderr,flush=True)
    target = env["ID"] if fault != "switched" else "11111111-5555666677778888"
    app = Path(env["EXACT_APPLE_OUTPUT"])/"Folio.app"
    app.mkdir(parents=True)
    bundle = json.loads((stage/"app.json").read_text())["app"]["id"]
    plist = dict(CFBundleIdentifier="com.lukebrevoort.folio" if fault=="beta" else bundle,
                 CFBundleSupportedPlatforms=["iPhoneSimulator" if fault=="sim-bundle" else "iPhoneOS"],
                 UIDeviceFamily=[2])
    (app/"Info.plist").write_bytes(plistlib.dumps(plist))
    call("devicectl","device","install","app","--device",target,str(app))
    call("devicectl","device","process","launch","--terminate-existing","--device",target,
         "com.lukebrevoort.folio" if fault=="wrong-launch" else bundle)
else:
    sys.exit(97)
"""


class DirectIPad(unittest.TestCase):
    def invoke(self, *args, devices=None, missing=None, alias=None, **overrides):
        tmp = tempfile.TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        d = Path(tmp.name) / "folder with spaces"
        tools = d/"tools"
        for path in (tools, d/"scripts", d/"exact", d/"tmp",d/"verification"):
            path.mkdir(parents=True)
        for rel in (*dict.fromkeys(FILES + LEGACY), "scripts/run-ios.sh"):
            if rel == missing:
                continue
            (d/rel).parent.mkdir(exist_ok=True, parents=True)
            if alias == rel:
                (d/rel).symlink_to(ROOT/rel)
            else:
                shutil.copy(ROOT/rel,d/rel)
        if (ROOT/"scripts/ipad.py").exists():
            shutil.copy(ROOT/"scripts/ipad.py",d/"scripts")
        for cmd in ("mkdir","cp","mktemp"):
            (tools/cmd).symlink_to(shutil.which(cmd))
        def stub(name,source):
            path=tools/name
            path.write_text(source)
            path.chmod(0o700)
        for cmd in ("git","uname","bun","xcrun"):
            stub(cmd,"#!"+sys.executable+"\n"+COMMAND)
        stub("python3",'''#!/bin/bash
if [[ $3 == */verification/simulator_host.py ]]; then
  echo health >> "$TRACE"
  exit "${HEALTH:-0}"
fi
exec "$PY" "$@"
''')
        trace=d/"trace"
        trace.touch()
        env=dict(PATH=str(tools),PY=sys.executable,EXACT_ROOT=str(d/"exact"),TRACE=str(trace),
                 TMPDIR=str(d/"tmp"),ID=UDID,PIN=PIN,
                 INVENTORY=json.dumps({"result":{"devices":devices if devices is not None else [ipad()]}}))
        env.update(overrides)
        p=subprocess.run(["/bin/bash","scripts/run-ios.sh",*args],cwd=d,env=env,
                         text=True,capture_output=True,timeout=10)
        self.assertNotIn(UDID,p.stdout+p.stderr)
        self.assertNotIn("Test tablet",p.stdout+p.stderr)
        return d,p,trace.read_text().splitlines()

    def test_missing_library_or_pages_stops_both_stages(self):
        for args in [("--ipad", UDID), ("--build-only",)]:
            for name in ("library.contract", "pages-organizer.contract"):
                with self.subTest(args=args, name=name):
                    _, result, calls = self.invoke(*args, missing=name)
                    self.assertEqual((result.returncode, calls), (1, []))
                    self.assertIn(name, result.stderr)

    def test_direct_missing_or_aliased_module_stops_before_admission(self):
        for rel in FILES:
            if not rel.endswith(".swift"):
                continue
            for problem in ("missing", "alias"):
                with self.subTest(rel=rel, problem=problem):
                    _, result, calls = self.invoke("--ipad", UDID, **{problem: rel})
                    self.assertEqual((result.returncode, calls), (1, []))
                    self.assertIn(rel, result.stderr)

    def check_files(self, stage, files):
        self.assertEqual({str(p.relative_to(stage)) for p in stage.rglob("*") if p.is_file()},
                         {staged_name(rel) for rel in files})
        for rel in files:
            if rel != "app.json":
                path = stage / staged_name(rel)
                self.assertFalse(path.is_symlink())
                self.assertEqual(path.read_bytes(), (ROOT / rel).read_bytes())

    def test_physical_target_and_isolated_staging(self):
        d,p,calls=self.invoke("--ipad",UDID,devices=[ipad("11111111-5555666677778888"),ipad()])
        self.assertEqual(p.returncode,0,p.stderr)
        self.assertEqual(calls,["health","bun --device --phone "+UDID+" --run --no-live",
            "xcrun devicectl list devices --json-output","selected",
            "xcrun devicectl device install app","xcrun devicectl device process launch"])
        self.assertFalse((d/".exact").exists())
        [config]=(d/"tmp").rglob("app.json")
        stage=config.parent
        expected=json.loads((ROOT/"app.json").read_text())
        expected["app"]["id"]=expected["id"]=DEMO
        expected["app"]["name"]=expected["name"]="Folio Demo"
        self.assertEqual(json.loads(config.read_text()),expected)
        self.assertEqual((d/"app.json").read_bytes(),(ROOT/"app.json").read_bytes())
        self.check_files(stage, FILES)

    def test_helper_refuses_the_repository_as_a_device_stage(self):
        with tempfile.TemporaryDirectory() as tmp:
            # Even an accidental invocation pointing at a real-shaped source root must leave it untouched.
            copy = Path(tmp)/"app.json"
            shutil.copy(ROOT/"app.json", copy)
            original = copy.read_bytes()
            p = subprocess.run([sys.executable, "-I", "-B", str(ROOT/"scripts/ipad.py"), UDID],
                               env={"EXACT_APP_DIR":tmp, "PATH":tmp}, capture_output=True, text=True, timeout=3)
            self.assertNotEqual(p.returncode, 0)
            self.assertIn("fresh device stage", p.stderr)
            self.assertEqual(copy.read_bytes(), original)

    def test_explicit_arguments_only(self):
        for args in [("--ipad",),("--ipad",""),("--ipad","Test tablet"),("--ipad","--demo"),
                     ("--ipad","00000000-0000-0000-0000-000000000000"),("--ipad",UDID,"--smoke")]:
            with self.subTest(args=args):
                _,p,calls=self.invoke(*args)
                self.assertEqual((p.returncode,calls),(2,[]))

    def test_refuse_missing_or_ambiguous_selection(self):
        for devices in [[],[ipad("11111111-5555666677778888")],[ipad(),ipad()],
                        [ipad(),ipad("11111111-5555666677778888",UDID)],
                        [ipad(),dict(ipad("11111111-5555666677778888"),identifier=UDID)],
                        [ipad(kind="simulated")],[ipad(kind=None)],[ipad(model="iPhone")],
                        [ipad(paired="unpaired")],[ipad(tunnel="unavailable")],[ipad(tunnel=None)]]:
            with self.subTest(devices=devices):
                _,p,calls=self.invoke("--ipad",UDID,devices=devices)
                self.assertNotEqual(p.returncode,0)
                self.assertIn("xcrun devicectl list devices --json-output",calls)
                self.assertNotIn("selected",calls)
                self.assertFalse(any("install" in c or "launch" in c for c in calls))

    def test_signing_and_storage_overrides_refused_without_disclosure(self):
        for key in ("EXACT_PROFILE", "EXACT_IDENTITY", "EXACT_AGENT_STORAGE",
                    "SIMCTL_CHILD_EXACT_AGENT_STORAGE"):
            for value in ("", "SYNTHETIC_OVERRIDE"):
                with self.subTest(key=key, present=bool(value)):
                    _, p, calls = self.invoke("--ipad", UDID, **{key: value})
                    self.assertEqual((p.returncode, calls), (2, []))
                    self.assertNotIn("SYNTHETIC_OVERRIDE", p.stdout + p.stderr)

    def test_crossed_modes_and_invalid_inputs_stop_before_build(self):
        for key in ("EXACT_SIM","EXACT_PHONE","EXACT_DEV_PLAN","EXACT_VARIANT","EXACT_STORE",
                    "FOLIO_CAPTURE_DIR","EXACT_AGENT_STORAGE_FRESH","EXACT_NATIVE_ROSTERS",
                    "EXACT_JS_ENGINE","EXACT_AGENT","SIMCTL_CHILD_EXACT_AGENT_STORAGE_FRESH","EXACT_UPDATE_TRUST","DIRTY","PIN"):
            with self.subTest(key=key):
                _,p,calls=self.invoke("--ipad",UDID,**{key:"unexpected"})
                self.assertNotEqual(p.returncode,0)
                self.assertTrue(set(calls)<= {"health"})

    def test_wrong_bundle_target_or_swallowed_probe_cannot_install(self):
        for fault in ("beta","sim-bundle","switched","simulator","sim-sdk","warning","factory","no-install","build"):
            with self.subTest(fault=fault):
                _,p,calls=self.invoke("--ipad",UDID,FAULT=fault)
                self.assertNotEqual(p.returncode,0)
                self.assertIn("selected",calls)
                self.assertFalse(any("install" in c or "launch" in c or "simctl" in c or "iphonesimulator" in c for c in calls))

    def test_wrong_launch_and_install_failure_stop(self):
        for fault in ("install","wrong-launch"):
            with self.subTest(fault=fault):
                _,p,calls=self.invoke("--ipad",UDID,FAULT=fault)
                self.assertNotEqual(p.returncode,0)
                self.assertEqual(calls.count("xcrun devicectl device install app"),1)
                self.assertFalse(any("launch" in c for c in calls))

    def test_unchanged_host_guard_and_simulator_build(self):
        _,p,calls=self.invoke("--ipad",UDID,HEALTH="75")
        self.assertEqual((p.returncode,calls),(75,["health"]))
        d,p,calls=self.invoke("--build-only")
        self.assertEqual((p.returncode,calls),(42,["health","bun --ios --no-install --json"]))
        self.assertEqual((d/".exact/folio-ios/app.json").read_bytes(),(ROOT/"app.json").read_bytes())
        self.check_files(d/".exact/folio-ios", LEGACY)


if __name__=="__main__":
    unittest.main()
