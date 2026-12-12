"""Run the unmodified entry point with a synthetic clock, Darwin readings and simctl."""
import fcntl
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
# Do not advance the sample clock for subprocess.wait polling backoff.
from types import SimpleNamespace
time = SimpleNamespace(sleep=wait, monotonic=lambda: clock)
sys.modules["__main__"].time = time

def observe():
    global index, clock
    if index == 2:
        clock += 10  # bootstatus returned ten seconds after the preboot pair
    i = index
    index += 1
    with open("trace","a") as f:
        print("sample",clock,file=f)
    load = [2.89,2.89,4.67,3,3,3,3,3][i]
    if cfg in ("spike","delete-fail","delete-noop") and i == 3: load = 14.47
    if cfg == "late" and i == 5: load = 12
    if cfg == "install-spike" and i == 6: load = 22.52
    if cfg == "bad" and i == 4: load = float("nan")
    if cfg == "missing" and i == 3: raise OSError()
    if cfg == "pre" and i == 1: load = 12
    if cfg == "plist" and i == 5:
        import plistlib
        path = Path("Folio.app/Info.plist")
        info = plistlib.loads(path.read_bytes())
        info["CFBundleIdentifier"] = "com.lukebrevoort.folio.syntheticdemo"
        path.write_bytes(plistlib.dumps(info))
    if cfg == "payload" and i == 5:
        Path("Folio.app/payload").write_bytes(b"changed")
    if cfg in ("staged-edit", "writable") and i == 5:
        staged = next(Path.cwd().glob("folio-copy-*/Folio.app/payload"))
        staged.chmod(0o600)
        if cfg == "staged-edit": staged.write_bytes(b"changed")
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
    if cfg != "missing-anchor":
        data.mkdir(parents=True)
    print(uid if cfg != "bad-id" else "booted")
elif op == "list":
    assert args == ["devices","--json"]
    count = Path("trace").read_text().count("list folio-")
    if cfg == "bad-list" and count == 3:
        print("{}")
        sys.exit()
    ops = [line.split()[0] for line in Path("trace").read_text().splitlines()]
    if cfg == "delete-unknown" and "delete" in ops:
        print('{"devices":{}}')
        sys.exit()
    if "delete" in ops and cfg != "delete-noop":
        print(json.dumps({"devices":{os.environ["RUNTIME"]:[]}}))
        sys.exit()
    state = "Booted" if ("boot" in ops and "shutdown" not in ops) or cfg == "already" else "Shutdown"
    if cfg == "reboot" and count == 4: state = "Booting"
    row = dict(state=state, udid=uid, dataPath=str(data), isAvailable=True,
               name="Folio verification", deviceTypeIdentifier=os.environ["TYPE"])
    if count == 1:
        if cfg == "first-data":
            data.rename(root / "old")
            data.mkdir()
        if cfg == "first-swap":
            other = data.parent / "other"
            other.mkdir()
            data.rename(root / "old")
            other.rename(data)
        if cfg == "first-device":
            data.parent.rename(root / "old")
            data.mkdir(parents=True)
        if cfg == "first-recreate":
            data.rmdir()
            data.mkdir()
        if cfg == "first-set":
            root.rename(root.parent / "old")
            data.mkdir(parents=True)
        if cfg == "first-device-only":
            data.parent.rename(root / "old")
            data.parent.mkdir()
            (root / "old" / "data").rename(data)
    if cfg == "alias" and count == 1:
        data.rename(data.parent / "real")
        data.symlink_to(data.parent / "real")
    if cfg == "replaced" and count == 3:
        data.rename(data.parent / "prior")
        data.mkdir()
    if cfg == "wrong-name" and count == 1: row["name"] = "Other"
    if cfg == "wrong-path" and count == 1: row["dataPath"] = str(Path.cwd())
    if cfg == "lost" and count == 3: row["udid"] = "Other"
    if cfg == "after-shutdown" and "shutdown" in ops: row["name"] = "Other"
    if cfg == "after-install" and "install" in ops: row["dataPath"] = str(Path.cwd())
    if cfg == "after-launch" and "launch" in ops: row["deviceTypeIdentifier"] = "Other"
    print(json.dumps({"devices":{os.environ["RUNTIME"]:[row]}}))
else:
    assert args[0] == uid
    if op == "bootstatus":
        if cfg == "terminate":
            os.kill(os.getppid(),signal.SIGTERM)
            time.sleep(30)
        if cfg == "timeout": time.sleep(30)
        if cfg == "empty-status": sys.exit(0)
        sys.stdout.write(os.environ["BOOT_OUTPUT"])
        sys.exit(int(os.environ["BOOT_EXIT"]))
    if op == "install":
        staged = Path(args[1])
        assert staged.parent.name.startswith("folio-copy-")
        assert staged.parent.stat().st_mode & 0o077 == 0
        assert not staged.stat().st_mode & 0o222
        assert not (staged/"payload").stat().st_mode & 0o222
        if cfg == "caller-write":
            Path("Folio.app/payload").write_bytes(b"changed at install")
        assert (staged/"payload").read_bytes() == b"trusted"
        if cfg == "denied": sys.exit(1)
    if op == "launch":
        assert args[1] == "com.lukebrevoort.folio"
        print("unknown" if cfg == "bad-launch" else args[1]+": 123")
    if op == "shutdown" and cfg == "shutdown-denied": sys.exit(1)
    if op == "delete":
        if cfg == "delete-fail": sys.exit(1)
        if cfg == "delete-noop": sys.exit(0)
        data.rmdir()
        data.parent.rmdir()
'''


class Staged(unittest.TestCase):
    def cli(self, case, output="Finished\n", status=0):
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
            (d/"Folio.app/payload").write_bytes(b"trusted")
            if case == "external":
                (d/"Folio.app/link").symlink_to(script)
            (d/"trace").touch()
            cmd = [sys.executable, "-I", "-B", str(script), "--app", "Folio.app",
                   "--runtime", RUNTIME, "--device-type", TYPE]
            if case == "dry":
                cmd.append("--dry-run")
            env = dict(PATH=str(d), TMPDIR=str(d), CASE=json.dumps(case),
                       TYPE=TYPE, RUNTIME=RUNTIME, EXACT_SIM="foreign",
                       BOOT_OUTPUT=output, BOOT_EXIT=str(status))
            with script.open("rb") as lease:
                if case == "busy":
                    fcntl.flock(lease, fcntl.LOCK_EX | fcntl.LOCK_NB)
                p = subprocess.run(cmd, cwd=d, timeout=10, text=True, capture_output=True, env=env)
            rows = [line.split() for line in (d/"trace").read_text().splitlines()]
            self.assertLessEqual(len({row[1] for row in rows if row[0] != "sample"}), 1)
            for row in rows:
                if row[0] not in ("sample", "list", "create"):
                    self.assertEqual(row[2], ID)
            if case == "spike":
                self.assertEqual([int(row[1]) for row in rows if row[0] == "sample"], [0, 5, 15, 20])
            self.assertEqual(list(d.glob("folio-copy-*")), [])
            return p, [row[0] for row in rows]

    def test_terminal_marker(self):
        terminal = "Status=4294967295, isTerminal=YES, Elapsed=00:04."
        for output in (terminal + "\n\tFinished\n", "\tFinished", terminal + "\r\n   Finished\r\n",
                       terminal + "\n\tFinished  \n \n\n"):
            with self.subTest(output=output):
                p, calls = self.cli("healthy", output)
                self.assertEqual(p.returncode, 0, p.stderr)
                self.assertIn("BOOT_READY", p.stdout)
                self.assertEqual(calls.count("install"), 1)
                self.assertEqual(calls.count("launch"), 1)
                self.assertIn("CLEANUP_CONFIRMED", p.stdout)

    def test_refused_marker(self):
        for output, status in [("Finished", 1), ("not Finished", 0), ("Finished later", 0),
                               ("Waiting", 0), ("Finished\nWaiting", 0)]:
            with self.subTest(output=output, status=status):
                p, calls = self.cli("healthy", output, status)
                self.assertEqual(p.returncode, 75, p.stderr)
                reason = "simctl-bootstatus" if status else "unconfirmed-boot"
                self.assertIn("HOST_BLOCKED " + reason, p.stderr)
                self.assertNotIn("BOOT_READY", p.stdout)
                self.assertNotIn("install", calls)
                self.assertNotIn("launch", calls)
                self.assertIn("CLEANUP_CONFIRMED", p.stdout)

    def test_indented_marker_preserves_admission(self):
        p, calls = self.cli("spike", "Status=4294967295, isTerminal=YES, Elapsed=00:04.\n\tFinished")
        self.assertEqual(p.returncode, 75, p.stderr)
        self.assertIn("BOOT_READY", p.stdout)
        self.assertIn("HOST_BLOCKED high-load", p.stderr)
        self.assertNotIn("install", calls)
        self.assertNotIn("launch", calls)
        self.assertIn("CLEANUP_CONFIRMED", p.stdout)

    def test_busy_lease(self):
        p, calls = self.cli("busy")
        self.assertEqual(p.returncode, 75, p.stderr)
        self.assertIn("HOST_BLOCKED", p.stderr)
        self.assertEqual(calls, [])

    def test_healthy(self):
        p, calls = self.cli("healthy")
        self.assertEqual(p.returncode, 0, p.stderr)
        self.assertIn(BUNDLE + " verified-private-copy", p.stdout)
        self.assertIn("LAUNCH_ACKNOWLEDGED", p.stdout)
        self.assertIn("CLEANUP_CONFIRMED", p.stdout)
        self.assertEqual([x for x in calls if x != "list"], [
            "sample","sample","create","boot","bootstatus",
            "sample","sample","sample","sample","install","sample","sample",
            "launch","shutdown","delete"])

    def test_postboot(self):
        for case in ("spike","late","bad","missing","pressure","gap","remount",
                     "timeout","empty-status","install-spike"):
            with self.subTest(case=case):
                p, calls = self.cli(case)
                self.assertEqual(p.returncode, 75, p.stderr)
                self.assertIn("HOST_BLOCKED", p.stderr)
                self.assertNotIn("launch", calls)
                self.assertEqual("install" in calls, case == "install-spike")
                self.assertEqual(calls[-4:], ["shutdown","list","delete","list"])
                if case == "spike":
                    self.assertIn("BOOT_READY", p.stdout)
                    self.assertEqual(calls.count("sample"), 4)
                    self.assertIn("high-load", p.stderr)

    def test_no_adoption(self):
        for case in ("pre","already","bad-id","dry","wrong-name","wrong-path","alias","external"):
            with self.subTest(case=case):
                p, calls = self.cli(case)
                self.assertEqual(p.returncode, 0 if case == "dry" else 75, p.stderr)
                self.assertFalse(set(calls) & {"boot","install","launch","shutdown","delete"})
                if case == "dry":
                    self.assertEqual(calls, [])
                if case == "pre":
                    self.assertNotIn("create", calls)

    def test_interrupted(self):
        p, calls = self.cli("terminate")
        self.assertEqual(p.returncode, 1)
        self.assertIn("JOB_INTERRUPTED", p.stderr)
        self.assertEqual(calls[-4:], ["shutdown","list","delete","list"])
        self.assertNotIn("install", calls)

    def test_bad_launch_is_not_host_refusal(self):
        p, calls = self.cli("bad-launch")
        self.assertEqual(p.returncode, 1)
        self.assertIn("LAUNCH_UNCONFIRMED", p.stderr)
        self.assertNotIn("HOST_BLOCKED", p.stderr)
        self.assertEqual(calls.count("launch"), 1)

    def test_identity_loss_is_terminal(self):
        for case in ("bad-list", "lost", "reboot", "replaced", "after-install",
                     "after-launch", "after-shutdown"):
            with self.subTest(case=case):
                p, calls = self.cli(case)
                self.assertEqual(p.returncode, 1, p.stderr)
                self.assertIn("CLEANUP_UNCONFIRMED", p.stderr)
                self.assertNotIn("HOST_BLOCKED", p.stderr)
                self.assertNotIn("delete", calls)
                self.assertEqual("shutdown" in calls, case == "after-shutdown")
                self.assertEqual("launch" in calls, case in ("after-launch", "after-shutdown"))
                self.assertEqual("install" in calls, case.startswith("after-"))

    def test_app_contents(self):
        for case, reason in (("plist", "source-changed"), ("payload", "source-changed"),
                             ("staged-edit", "staged-app-changed"), ("writable", "mutable-copy")):
            with self.subTest(case=case):
                p, calls = self.cli(case)
                self.assertEqual(p.returncode, 75, p.stderr)
                self.assertIn("HOST_BLOCKED " + reason, p.stderr)
                self.assertNotIn("install", calls)
                self.assertNotIn("launch", calls)
                self.assertIn("CLEANUP_CONFIRMED", p.stdout)
        p, calls = self.cli("caller-write")
        self.assertEqual(p.returncode, 0, p.stderr)
        self.assertEqual(calls.count("launch"), 1)
        p, calls = self.cli("denied")
        self.assertEqual(p.returncode, 1, p.stderr)
        self.assertNotIn("launch", calls)
        self.assertIn("INSTALL_UNCONFIRMED", p.stderr)
        self.assertIn("CLEANUP_CONFIRMED", p.stdout)

    def test_cleanup_after_launch(self):
        for case in ("shutdown-denied", "delete-unknown"):
            with self.subTest(case=case):
                p, calls = self.cli(case)
                self.assertEqual(p.returncode, 1, p.stderr)
                self.assertIn("LAUNCH_ACKNOWLEDGED", p.stdout)
                self.assertIn("CLEANUP_UNCONFIRMED", p.stderr)
                self.assertNotIn("HOST_BLOCKED", p.stderr)
                self.assertEqual("delete" in calls, case == "delete-unknown")

    def test_delete_failure_overrides_refusal(self):
        for case in ("delete-fail", "delete-noop"):
            with self.subTest(case=case):
                p, calls = self.cli(case)
                self.assertEqual(p.returncode, 1, p.stderr)
                self.assertIn("CLEANUP_UNCONFIRMED delete", p.stderr)
                self.assertNotIn("HOST_BLOCKED", p.stderr)
                self.assertEqual(calls.count("delete"), 1)
                self.assertNotIn("install", calls)
                self.assertNotIn("launch", calls)

    def test_anchor_before_first_roster(self):
        for case in ("first-data", "first-swap", "first-device", "first-recreate",
                     "first-set", "first-device-only", "missing-anchor"):
            with self.subTest(case=case):
                p, calls = self.cli(case)
                self.assertEqual(p.returncode, 75, p.stderr)
                expected = ["sample", "sample", "create"]
                if case != "missing-anchor":
                    expected.append("list")
                self.assertEqual(calls, expected)
                reason = ("missing-anchor" if case == "missing-anchor" else
                          "set-changed" if case == "first-set" else "device-replaced")
                self.assertIn("HOST_BLOCKED " + reason, p.stderr)
                self.assertNotIn("CLEANUP_CONFIRMED", p.stdout)
