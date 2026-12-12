"""Run the unmodified entry point with a synthetic clock, Darwin readings and simctl."""
import json
import os
from pathlib import Path
import plistlib
import shutil
import subprocess
import sys
import tempfile
import unittest

HERE = Path(__file__).resolve().parent
TYPE = "com.apple.CoreSimulator.SimDeviceType.iPad-Pro-11-inch-M4"
RUNTIME = "com.apple.CoreSimulator.SimRuntime.iOS-27-0"
ID = "12345678-1234-1234-1234-123456789ABC"
BUNDLE = "com.lukebrevoort.folio"
# The shim is installed only inside this disposable test checkout.
PROBES = '''
import json
sys.platform = "darwin"
free_bytes = lambda path: 10 * GIB
cfg = json.loads(os.environ["CASE"])
clock = 0
index = 0
def wait(delay):
    global clock
    clock += delay + (3 if cfg == "gap" and index == 3 else 0)
time.sleep = wait
time.monotonic = lambda: clock

def observe():
    global index, clock
    if index == 2:
        clock += 10  # bootstatus returned ten seconds after the preboot pair
    i = index
    index += 1
    with open("trace","a") as f:
        print("sample",clock,file=f)
    load = [2.89,2.89,4.67,3,3,3,3,3][i]
    if cfg == "spike" and i == 3: load = 14.47
    if cfg == "late" and i == 5: load = 12
    if cfg == "install-spike" and i == 6: load = 22.52
    if cfg == "bad" and i == 4: load = float("nan")
    if cfg == "missing" and i == 3: raise OSError()
    if cfg == "pre" and i == 1: load = 12
    if cfg == "remount" and i == 3:
        Path("Folio.app").rename("old.app")
        Path("Folio.app").mkdir()
    return Sample(clock,8,load,2 if cfg == "pressure" and i == 3 else 1,0,0,10*GIB)
if cfg == "timeout":
    import subprocess
    communicate = subprocess.Popen.communicate
    def short_timeout(proc, *args, **kwargs):
        if "bootstatus" in proc.args:
            kwargs["timeout"] = 0.5
        return communicate(proc, *args, **kwargs)
    subprocess.Popen.communicate = short_timeout
if cfg == "dry":
    import fcntl
    fcntl.flock = lambda *args: sys.exit(88)
'''

SIMCTL = '''
import json, os, sys, signal, time
from pathlib import Path
_, simctl, flag, path, op, *args = sys.argv
root = Path(path)
cfg = json.loads(os.environ["CASE"])
assert simctl == "simctl" and flag == "--set" and root.name.startswith("folio-set-")
assert root.parent == Path.cwd()
with open("trace","a") as f:
    print(op, root.name, *args, file=f)
uid = "12345678-1234-1234-1234-123456789ABC"
data = root/uid/"data"
if op == "create":
    assert args == ["Folio verification", os.environ["TYPE"], os.environ["RUNTIME"]]
    data.mkdir(parents=True)
    print(uid if cfg != "bad-id" else "booted")
elif op == "list":
    assert args == ["devices","--json"]
    count = Path("trace").read_text().count("list folio-")
    if cfg == "bad-list" and count == 3:
        print("{}")
        sys.exit()
    state = "Booted" if count > 1 or cfg == "already" else "Shutdown"
    if cfg == "reboot" and count == 4: state = "Booting"
    row = dict(state=state, udid=uid, dataPath=str(data), isAvailable=True,
               name="Folio verification", deviceTypeIdentifier=os.environ["TYPE"])
    print(json.dumps({"devices":{os.environ["RUNTIME"]:[row]}}))
else:
    assert args[0] == uid
    if op == "bootstatus":
        if cfg == "terminate":
            os.kill(os.getppid(),signal.SIGTERM)
            time.sleep(30)
        if cfg == "timeout": time.sleep(30)
        if cfg == "empty-status": sys.exit(0)
        print("Finished")
    if op == "install":
        assert Path(args[1]) == Path.cwd()/"Folio.app"
    if op == "launch":
        assert args[1] == "com.lukebrevoort.folio"
        print("unknown" if cfg == "bad-launch" else args[1]+": 123")
    if op == "delete":
        data.rmdir()
        data.parent.rmdir()
'''


class Staged(unittest.TestCase):
    def cli(self, case):
        with tempfile.TemporaryDirectory() as tmp:
            d = Path(tmp).resolve()
            (d/"verification").mkdir()
            script = d/"verification/staged_launch.py"
            shutil.copyfile(HERE/script.name, script)
            (script.parent/"simulator_host.py").write_text(
                (HERE/"simulator_host.py").read_text() + PROBES)
            stub = d/"xcrun"
            stub.write_text("#!" + sys.executable + "\n" + SIMCTL)
            stub.chmod(0o700)
            (d/"Folio.app").mkdir()
            (d/"Folio.app/Info.plist").write_bytes(plistlib.dumps({
                "CFBundleIdentifier": BUNDLE, "CFBundleSupportedPlatforms": ["iPhoneSimulator"]}))
            (d/"trace").touch()
            cmd = [sys.executable, "-I", "-B", str(script), "--app", "Folio.app",
                   "--runtime", RUNTIME, "--device-type", TYPE]
            if case == "dry":
                cmd.append("--dry-run")
            p = subprocess.run(cmd, cwd=d, timeout=10, text=True, capture_output=True,
                               env=dict(PATH=str(d), TMPDIR=str(d), CASE=json.dumps(case),
                                        TYPE=TYPE, RUNTIME=RUNTIME, EXACT_SIM="foreign"))
            rows = [line.split() for line in (d/"trace").read_text().splitlines()]
            self.assertLessEqual(len({row[1] for row in rows if row[0] != "sample"}), 1)
            for row in rows:
                if row[0] not in ("sample", "list", "create"):
                    self.assertEqual(row[2], ID)
            if case == "spike":
                self.assertEqual([int(row[1]) for row in rows if row[0] == "sample"], [0, 5, 15, 20])
            return p, [row[0] for row in rows]

    def test_healthy(self):
        p, calls = self.cli("healthy")
        self.assertEqual(p.returncode, 0, p.stderr)
        self.assertIn("LAUNCH_ACKNOWLEDGED", p.stdout)
        self.assertEqual([x for x in calls if x != "list"], [
            "sample","sample","create","boot","bootstatus",
            "sample","sample","sample","sample","install","sample","sample",
            "launch","shutdown","delete"])

    def test_postboot(self):
        for case in ("spike","late","bad","missing","pressure","gap","remount",
                     "bad-list","reboot","timeout","empty-status","install-spike"):
            with self.subTest(case=case):
                p, calls = self.cli(case)
                self.assertEqual(p.returncode, 75, p.stderr)
                self.assertIn("HOST_BLOCKED", p.stderr)
                self.assertNotIn("launch", calls)
                self.assertEqual("install" in calls, case == "install-spike")
                self.assertEqual(calls[-2:], ["shutdown","delete"])
                if case == "spike":
                    self.assertIn("BOOT_READY", p.stdout)
                    self.assertEqual(calls.count("sample"), 4)
                    self.assertIn("high-load", p.stderr)

    def test_no_adoption(self):
        for case in ("pre","already","bad-id","dry"):
            with self.subTest(case=case):
                p, calls = self.cli(case)
                self.assertEqual(p.returncode, 0 if case == "dry" else 75, p.stderr)
                self.assertFalse(set(calls) & {"boot","install","launch","shutdown"})
                if case == "dry":
                    self.assertEqual(calls, [])
                if case == "pre":
                    self.assertNotIn("create", calls)

    def test_interrupted(self):
        p, calls = self.cli("terminate")
        self.assertEqual(p.returncode, 1)
        self.assertIn("JOB_INTERRUPTED", p.stderr)
        self.assertEqual(calls[-2:], ["shutdown","delete"])
        self.assertNotIn("install", calls)

    def test_bad_launch_is_not_host_refusal(self):
        p, calls = self.cli("bad-launch")
        self.assertEqual(p.returncode, 1)
        self.assertIn("LAUNCH_UNCONFIRMED", p.stderr)
        self.assertNotIn("HOST_BLOCKED", p.stderr)
        self.assertEqual(calls.count("launch"), 1)
