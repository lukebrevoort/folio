"""Synthetic Darwin readings. The real Bash entry point never reaches a real build."""
import json
from pathlib import Path
import shutil
import subprocess
import sys
import tempfile
import unittest
from dataclasses import replace

import simulator_host as host

ROOT = Path(__file__).resolve().parents[1]
GOOD = host.Sample(0, 8, 3, 1, 0, 0, 8 * host.GIB)


class Classification(unittest.TestCase):
    def test_incident_and_transient(self):
        def loads(*values):
            return host.classify([replace(GOOD, at=i*5, load=n) for i, n in enumerate(values)],
                                 (len(values)-1)*5)
        self.assertEqual(loads(254.53, 254.53), "high-load")
        self.assertEqual(loads(61.14, 44.79), "high-load")
        self.assertEqual(loads(3, 12), "high-load")
        self.assertEqual(loads(14, 3), "confirm-recovery")
        self.assertEqual(loads(14, 3, 4), "admitted")
        self.assertEqual(loads(14, 3, 16), "high-load")

    def test_missing_stale_and_invalid(self):
        second = replace(GOOD, at=5)
        for rows, now in [([], 5), ([GOOD], 5), ([GOOD, None], 5), ([GOOD, second], 8),
                          ([GOOD, second], 4), ([second, GOOD], 0), ([GOOD, GOOD], 0),
                          ([GOOD, replace(second, at=9)], 9)]:
            self.assertNotEqual(host.classify(rows, now), "admitted")
        for change in (dict(cpus=0), dict(cpus=4), dict(load=float("nan")), dict(load=-1),
                       dict(used=100, total=90), dict(at=float("inf"))):
            self.assertEqual(host.classify([GOOD, replace(second, **change)], 5), "invalid-sample")

    def test_pathological_numeric_fields(self):
        for field in ("at", "load", "pressure", "cpus", "used", "total", "free_disk"):
            for value in (True, False, float("inf"), float("-inf"), float("nan"),
                          None, "1", [], -1, 2**64, 10**400):
                with self.subTest(field=field, value=value):
                    bad = replace(GOOD, **{field: value})
                    self.assertEqual(host.classify([bad, replace(GOOD, at=5)], 5), "invalid-sample")
        for field in ("pressure", "cpus", "used", "total", "free_disk"):
            bad = replace(GOOD, **{field: float(getattr(GOOD, field))})
            self.assertEqual(host.classify([bad, replace(GOOD, at=5)], 5), "invalid-sample")

    def test_resource_edges(self):
        for change, expected in [
            (dict(used=89, total=100), "admitted"), (dict(used=90, total=100), "swap-budget"),
            (dict(free_disk=8*host.GIB-1), "disk-budget"), (dict(pressure=2), "memory-pressure"),
            (dict(pressure=4), "memory-pressure"), (dict(load=11.99), "admitted"),
        ]:
            self.assertEqual(host.classify([replace(GOOD, **change), replace(GOOD, at=5)], 5), expected)


# A private copy of the runner uses this test-only Python launcher. Exercise the
# actual sysctl decoder, sleep loop and exit code without any live system probes.
PROBE = """
import ctypes, json, os, runpy, shutil, struct, sys, time
from types import SimpleNamespace
cfg = json.loads(os.environ["OBS"])
sys.platform = cfg.get("platform", "darwin")
if cfg.get("no_probe"):
    raise AssertionError("invalid usage reached preflight")
os.cpu_count = lambda: 8
loads = iter(cfg["loads"])
os.getloadavg = lambda: (next(loads), 0, 0)
clock = [0]
time.monotonic = lambda: clock[0]
def sleep(n):
    clock[0] += cfg.get("gap", n)
time.sleep = sleep
def disk_usage(path):
    free = cfg.get("disk", 10 * 1024**3)
    if isinstance(path, str):
        free = cfg.get("temp_disk", free)
    return SimpleNamespace(free=free, total=cfg.get("capacity", 50 * 1024**3))
shutil.disk_usage = disk_usage
def read(key, buf, size, new, length):
    if cfg.get("missing"):
        raise OSError("private fixture path")
    if key == b"vm.swapusage":
        total, used = cfg.get("swap", [0, 0])
        buf.raw = struct.pack("=QQQII", total, cfg.get("avail", total-used), used, 16384, 0)
    else:
        assert key == b"kern.memorystatus_vm_pressure_level"
        buf.raw = struct.pack("=I", cfg.get("pressure", 1))
    if cfg.get("short"):
        size._obj.value -= 1
    return 0
ctypes.CDLL = lambda lib: SimpleNamespace(sysctlbyname=read)
def audit(event, args):
    if event in ("subprocess.Popen", "os.system", "os.fork", "os.posix_spawn", "os.exec"):
        raise AssertionError(event)
sys.addaudithook(audit)
sys.argv = sys.argv[1:]
runpy.run_path(sys.argv[0], run_name="__main__")
"""


class Runner(unittest.TestCase):
    def run_cli(self, mode, **cfg):
        with tempfile.TemporaryDirectory() as tmp:
            d = Path(tmp)
            for folder in ("bin", "scripts", "verification", "exact"):
                (d/folder).mkdir()
            import runpy
            INPUTS = runpy.run_path(str(ROOT/"scripts/ios_inputs.py"))["INPUTS"]
            for rel in ("scripts/run-ios.sh", "scripts/ios_inputs.py", "verification/simulator_host.py", *INPUTS):
                (d/rel).parent.mkdir(exist_ok=True, parents=True)
                shutil.copy(ROOT/rel, d/rel)
            (d/"probe.py").write_text(PROBE)
            trace = d/"calls"
            trace.touch()
            def stub(name, code):
                p = d/"bin"/name
                p.write_text("#!/bin/bash\n" + code + "\n")
                p.chmod(0o700)
            stub("python3", '[[ $1 == -I && $2 == -B ]] || exit 99\n[[ $3 != */scripts/ios_inputs.py ]] || exec "$PY" "$@"\nexec "$PY" -I -B probe.py "$3"')
            # Never put a general shell on the closed PATH. Trace even refused calls.
            stub("bash", """
echo bash >> "$TRACE"
root=$(pwd -P)
[[ $# == 2 && $1 == "$root/scripts/stage-viewport.sh" &&
   $2 == "$root/.exact/folio-ios" ]] || exit 99
""")
            for cmd, body in {
                "git": "echo 26396c4acb2ac22328b0f72f84af28f460e73c75", "uname": "echo Darwin",
                "bun": 'if [[ $1 == --version ]]; then echo 1.4.2; else exit 42; fi',
                "mkdir": "exit 0", "cp": "exit 0", "xcrun": "exit 99", "simctl": "exit 99",
                "xcodebuild": "exit 99", "cargo": "exit 99",
            }.items():
                stub(cmd, 'echo "' + cmd + ' $*" >> "$TRACE"\n' + body)
            (d/".exact/folio-ios").mkdir(parents=True)
            env = dict(PATH=str(d/"bin"), PY=sys.executable, TRACE=str(trace), OBS=json.dumps(cfg),
                       EXACT_ROOT=str(d/"exact"))
            p = subprocess.run(["/bin/bash", "scripts/run-ios.sh", *mode], cwd=d, env=env,
                               capture_output=True, text=True, timeout=5)
            return p, trace.read_text().splitlines()

    def test_blocked_before_any_work(self):
        for cfg, reason in [
            (dict(loads=[254.53, 254.53]), "high-load"),
            (dict(loads=[61.14, 44.79]), "high-load"),
            # Normal memory pressure is deliberately favorable. A reported 68%
            # free does not cancel saturation, and isn't a pressure reading.
            (dict(loads=[61.14, 44.79], swap=[4100, 3740]), "high-load+swap-budget"),
            (dict(loads=[2, 3], swap=[4100, 3740]), "swap-budget"),
            (dict(loads=[14, 3, 15]), "high-load"),
            (dict(loads=[2, 3], gap=10), "stale-sample"),
            (dict(loads=[], missing=True), "missing-sample"),
            (dict(loads=[1, 2], disk=100), "disk-budget"),
            (dict(loads=[1, 2], pressure=2), "memory-pressure"),
        ]:
            for mode in ([], ["--smoke"], ["--demo"], ["--build-only"]):
                with self.subTest(cfg=cfg, mode=mode):
                    p, calls = self.run_cli(mode, **cfg)
                    self.assertEqual(calls, [])
                    self.assertEqual(p.returncode, 75, p.stderr)
                    self.assertEqual(p.stderr, f"HOST_BLOCKED {reason} (Simulator and app not run)\n")
                    self.assertEqual(p.stdout, "")

    def test_healthy_and_recovered_propagate_downstream_failure(self):
        for loads in ([3, 2], [14, 3, 2]):
            p, calls = self.run_cli(["--smoke"], loads=loads)
            self.assertEqual(p.returncode, 42, p.stderr)
            expected = 1 if (ROOT/"scripts/stage-viewport.sh").is_file() else 0
            self.assertEqual(calls.count("bash"), expected)
            self.assertIn("build.mjs --ios --run", calls[-1])
            self.assertNotIn("HOST_BLOCKED", p.stderr)


    def test_nonfinite_disk_never_reaches_exact(self):
        for mode in ([], ["--smoke"], ["--demo"], ["--build-only"]):
            for disk in (float("inf"), float("nan")):
                with self.subTest(mode=mode, disk=disk):
                    p, calls = self.run_cli(mode, loads=[1, 2], disk=disk)
                    self.assertEqual((p.returncode, calls), (75, []))
                    self.assertIn("HOST_BLOCKED", p.stderr)

    def test_malformed_observations(self):
        for cfg in [dict(temp_disk=float("nan")), dict(temp_disk=float("inf")),
                    dict(capacity=1), dict(disk=2**65), dict(disk=True), dict(disk="100"),
                    dict(short=True), dict(swap=[100, 101], avail=0), dict(swap=[100, 2], avail=101),
                    dict(pressure=-1), dict(pressure=2**32), dict(swap=[2**64, 0])]:
            with self.subTest(cfg=cfg):
                p, calls = self.run_cli(["--smoke"], loads=[1, 2], **cfg)
                self.assertEqual((p.returncode, calls), (75, []))
                self.assertIn("HOST_BLOCKED", p.stderr)

    def test_usage_precedes_sampling(self):
        for loads in ([1, 2], [61.14, 44.79]):
            for mode in (["--bad"], [""], ["--smoke", "extra"], ["--build-only", "--demo"]):
                with self.subTest(mode=mode, loads=loads):
                    p, calls = self.run_cli(mode, loads=loads, no_probe=True)
                    self.assertEqual((p.returncode, calls), (2, []))
                    self.assertTrue(p.stderr.startswith("Usage: bash scripts/run-ios.sh"))

    def test_unsupported_platform_and_standalone_usage(self):
        p, calls = self.run_cli([], loads=[], platform="linux")
        self.assertEqual((p.returncode, calls), (75, []))
        self.assertIn("HOST_BLOCKED unsupported-host", p.stderr)
        p = subprocess.run([sys.executable, "-I", "-B", str(ROOT/"verification/simulator_host.py"),
                            "extra"], capture_output=True, text=True, timeout=3)
        self.assertEqual(p.returncode, 2)
        self.assertTrue(p.stderr.startswith("Usage:"))
