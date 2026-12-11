from contextlib import contextmanager, redirect_stderr, redirect_stdout
import hashlib
import io
import json
from pathlib import Path
import plistlib
import subprocess
import sys
import tempfile
import unittest
from unittest.mock import patch

import run

PAGE = "AAAAAAAA-BBBB-CCCC-DDDD-EEEEEEEEEEEE"
INK = b"synthetic archive fixture"
HASH = hashlib.sha256(INK).hexdigest()
MARKER = f"FOLIO-XCTEST-PROOF page={PAGE} revision=2 sha256={HASH} strokes=1 marked=100 restored=95".encode()


TIMEOUT_STDOUT = b"private-command-output-stdout\xff"
TIMEOUT_STDERR = b"private-command-output-stderr\xfe"
def timeout_fixture(directory):
    script = directory / "timeout-child.py"
    script.write_text(
        f"import os, time; os.write(1, {TIMEOUT_STDOUT!r}); os.write(2, {TIMEOUT_STDERR!r}); time.sleep(30)\n"
    )
    return [sys.executable, str(script)]


class HarnessFixtures(unittest.TestCase):
    def setUp(self):
        self.scratch = tempfile.TemporaryDirectory()
        self.addCleanup(self.scratch.cleanup)
        self.root = Path(self.scratch.name).resolve()

    def test_signature_allowlist_and_escaping_paths(self):
        app = self.root / "Folio.app"
        app.mkdir()
        self.assertTrue(run.allowed_sign(["--force", "--sign", "-", str(app)], self.root))
        for args in (
            ["--sign", "Apple Development", str(app)],
            ["--sign", "-", "--timestamp", str(app)],
            ["--sign", "-", "--sign", "-", str(app)],
            ["--sign", "-", str(self.root.parent)],
            ["--sign", "-", "--entitlements", str(self.root.parent), str(app)],
        ):
            with self.subTest(args=args):
                self.assertFalse(run.allowed_sign(args, self.root))

    def test_evidence_requires_one_valid_executed_proof(self):
        for data in (b"", MARKER.replace(b"restored=95", b"restored=0"), MARKER + b"private-data"):
            (self.root / "attachment").write_bytes(data)
            with self.assertRaises(RuntimeError):
                run.proof_in(self.root)
        (self.root / "attachment").write_bytes(MARKER)
        self.assertEqual(run.proof_in(self.root), MARKER)
        (self.root / "duplicate").write_bytes(MARKER)
        with self.assertRaises(RuntimeError):
            run.proof_in(self.root)

    def test_store_must_match_page_revision_and_archive(self):
        def write(path, payload):
            path.write_bytes(plistlib.dumps(payload))
        pages = self.root / "folio-pages"
        pages.mkdir()
        write(self.root / "folio-notebook.plist", {"active": PAGE, "order": [PAGE]})
        record = {"id": PAGE, "format": 1, "revision": 2, "ink": INK}
        page = pages / f"{PAGE}.folio-page"
        write(page, record)
        run.validate_store(self.root, MARKER)
        for difference in ({"revision": 3}, {"ink": b"changed"}, {"id": "wrong"}):
            write(page, record | difference)
            with self.assertRaises(RuntimeError):
                run.validate_store(self.root, MARKER)

    def test_runner_config_uses_original_bundle_and_private_store(self):
        paths = [self.root / name for name in ("runner", "test", "Folio.app", "data")]
        test = run.configuration(*paths)["FolioReopen"]
        self.assertEqual(test["UITargetAppPath"], str(paths[2]))
        self.assertEqual(test["TestingEnvironmentVariables"], {"FOLIO_XCTEST_STORE": str(paths[3])})

    def check_simulator_failure(self, failure, *, cleanup_error=False):
        runtime = "com.apple.CoreSimulator.SimRuntime.iOS-27-0"
        iPad = "com.apple.CoreSimulator.SimDeviceType.iPad-Pro-11-inch-M5"
        udid = "01234567-89AB-CDEF-0123-456789ABCDEF"
        calls = []
        public, stderr = io.StringIO(), io.StringIO()
        private = str(self.root / "private-fixture-secret")
        real_workspace = tempfile.TemporaryDirectory
        real_run = subprocess.run

        @contextmanager
        def workspace(**kwargs):
            with real_workspace(**kwargs) as directory:
                yield directory
            if cleanup_error:
                raise OSError("temporary cleanup failed for " + private)

        responses = {
            ("xcrun", "--sdk", "iphonesimulator", "--show-sdk-version"): "27.1",
            ("xcodebuild", "-version"): "Xcode 27.1",
            ("bun", "--version"): "1.4.2",
            ("cargo", "+1.100.1", "--version"): "cargo 1.100.1 fixture",
            ("xcrun", "swift", "--version"): "Swift version 6.4",
            ("xcrun", "--sdk", "iphonesimulator", "--show-sdk-platform-path"): "/fixture/iPhoneSimulator.platform",
            ("xcrun", "simctl", "list", "runtimes", "--json"): json.dumps({"runtimes": [{
                "identifier": runtime, "isAvailable": failure != "runtime",
                "supportedDeviceTypes": [{"identifier": iPad}],
            }]}),
            ("xcrun", "simctl", "list", "devicetypes", "--json"): json.dumps({"devicetypes": [
                {"identifier": iPad},
            ]}),
            ("xcrun", "simctl", "create", "Folio XCTest Disposable", iPad, runtime): udid,
        }

        def fake_command(args, **kwargs):
            args = tuple(args)
            calls.append(args)
            operation = args[2] if args[:2] == ("xcrun", "simctl") else None
            if failure == "hermes-timeout":
                if args[:3] == ("cargo", "+1.100.1", "run"):
                    self.assertTrue(public.getvalue().endswith("PHASE hermes started\n"))
                    return real_run(
                        [*timeout_fixture(self.root), private], **(kwargs | {"cwd": self.root, "timeout": 1})
                    )
                if args == ("git", "rev-parse", "HEAD"):
                    pin = run.FOLIO if kwargs["cwd"].name == "folio" else run.EXACT
                    return subprocess.CompletedProcess(args, 0, pin.encode())
                if args[0] in ("git", "bash", "rustup", "bun", "cargo") and args not in responses:
                    return subprocess.CompletedProcess(args, 0, b"")
            if operation == failure:
                return subprocess.CompletedProcess(args, 1, b"")
            if args not in responses and operation not in ("boot", "bootstatus", "ui", "shutdown", "delete"):
                self.fail(f"Unexpected command after failing prerequisite: {args}")
            return subprocess.CompletedProcess(args, 0, responses.get(args, "").encode())

        with patch.object(run.platform, "system", return_value="Darwin"), patch.object(
            run.platform, "machine", return_value="arm64"
        ), patch.dict(run.os.environ, {"PATH": "/mock/bin"}, clear=True), patch.object(
            run.subprocess, "run", side_effect=fake_command
        ), patch.object(run.tempfile, "TemporaryDirectory", side_effect=workspace), redirect_stdout(
            public
        ), redirect_stderr(stderr):
            self.assertEqual(run.run(self.root, runtime, iPad), 1)

        if failure != "hermes-timeout":
            self.assertFalse(any("hermes-lean-sys-installer" in arg for call in calls for arg in call))
        self.assertFalse(any(arg.endswith("run-ios.sh") for call in calls for arg in call))
        self.assertEqual(
            [call[2] for call in calls if call[:2] == ("xcrun", "simctl") and call[2] != "list"],
            {"runtime": [], "create": ["create"], "boot": ["create", "boot", "shutdown", "delete"],
             "bootstatus": ["create", "boot", "bootstatus", "shutdown", "delete"],
             "hermes-timeout": ["create", "boot", "bootstatus", "ui", "shutdown", "delete"]}[failure],
        )
        if failure in ("boot", "bootstatus", "hermes-timeout"):
            self.assertEqual(calls[-2:], [("xcrun", "simctl", "shutdown", udid), ("xcrun", "simctl", "delete", udid)])

        self.assertEqual(stderr.getvalue(), "")
        self.assertNotIn(str(self.root), public.getvalue())
        self.assertNotIn("private-command-output", public.getvalue())
        return public.getvalue(), next(self.root.glob("folio-xctest-*/failures.log")).read_text()

    def test_outer_temporary_cleanup_preserves_the_original_failure_phase(self):
        output, private = self.check_simulator_failure("bootstatus", cleanup_error=True)
        self.assertIn("FAILURE phase=simulator-readiness reason=command-failed "
                      "last-attempted=simulator-readiness last-completed=simulator-boot", output)
        self.assertIn("OUTER_FAILURE phase=workspace-cleanup reason=filesystem-or-os "
                      "last-attempted=simulator-readiness last-completed=simulator-boot", output)
        self.assertIn("private-fixture-secret", private)
        self.assertNotIn("PHASE workspace-cleanup completed", output)

    def test_hermes_timeout_emits_started_phase_before_command_and_keeps_private_output(self):
        output, private = self.check_simulator_failure("hermes-timeout")
        self.assertIn("FAILURE phase=hermes reason=command-timeout "
                      "last-attempted=hermes last-completed=dependencies", output)
        self.assertIn("private-fixture-secret", private)
        commands = next(self.root.glob("folio-xctest-*/commands.log")).read_bytes()
        self.assertEqual(commands.count(TIMEOUT_STDOUT), 1)
        self.assertEqual(commands.count(TIMEOUT_STDERR), 1)
        self.assertNotIn("private-command-output", private)
        self.assertIn("PHASE workspace-cleanup completed", output)
        self.assertNotIn("PHASE hermes completed", output)
        self.assertNotIn("PHASE folio-build started", output)

    def test_merged_timeout_retains_both_streams_once(self):
        path = self.root / "commands.log"
        with path.open("w+b") as log, self.assertRaises(subprocess.TimeoutExpired):
            run.run_command(timeout_fixture(self.root), cwd=self.root, env={}, log=log, seconds=1, merge=True)
        self.assertEqual(path.read_bytes(), TIMEOUT_STDOUT + TIMEOUT_STDERR)

    def test_live_build_markers_are_exact_and_raw_output_stays_private(self):
        path = self.root / "commands.log"
        acknowledged = self.root / "marker-observed"
        output = io.StringIO()
        original_print = print

        def observe(line, **kwargs):
            original_print(line, **kwargs)
            if "state=observed exact-step=cargo " in line:
                acknowledged.touch()

        child = r"""
import os, sys, time
from pathlib import Path

assert os.environ["EXACT_BUILD_STEPS"] == "1"
os.write(1, b"exact-step prepare\nexact-step cargo")
time.sleep(0.04)
os.write(1, b"\n")
os.write(2, b"private-source-path /example/secret\xff\n")
os.write(2, b"exact-step swift /private/token\n")
os.write(2, b"exact-step unlisted\n")
os.write(2, b"x" * 66000 + b"exact-step arms\n")
ack = Path(sys.argv[1])
until = time.monotonic() + 2
while not ack.exists() and time.monotonic() < until:
    time.sleep(0.02)
assert ack.exists()
os.write(1, b"exact-step swift\nexact-step package")
"""
        with path.open("w+b") as log, redirect_stdout(output), patch("builtins.print", side_effect=observe):
            log.write(b"exact-step modules\n")
            run.run_folio_build([sys.executable, "-c", child, str(acknowledged)],
                                cwd=self.root, env={}, log=log, seconds=3, poll_interval=0.01)
            log.write(b"after-build\n")
        lines = output.getvalue().splitlines()
        self.assertEqual([line.split()[2] for line in lines], [
            "exact-step=awaiting-exact", "exact-step=prepare", "exact-step=cargo",
            "exact-step=swift", "exact-step=swift",
        ])
        self.assertTrue(lines[-1].startswith("BUILD state=completed "))
        self.assertTrue(all(line.endswith(" budget-seconds=3") for line in lines))
        self.assertNotIn("secret", output.getvalue())
        private = path.read_bytes()
        self.assertIn(b"private-source-path /example/secret\xff", private)
        self.assertIn(b"exact-step swift /private/token", private)
        self.assertTrue(private.endswith(b"exact-step packageafter-build\n"))

    def test_build_timeout_keeps_last_exact_marker_and_private_partial_output(self):
        output = io.StringIO()
        path = self.root / "commands.log"
        script = self.root / "stalled-build.py"
        script.write_text(
            'import os, time; os.write(1, b"exact-step cargo\\n"); '
            'os.write(2, b"private-build-tail\\xff"); time.sleep(30)'
        )
        with path.open("w+b") as log, redirect_stdout(output), self.assertRaises(
            subprocess.TimeoutExpired
        ):
            run.run_folio_build([sys.executable, str(script)], cwd=self.root, env={}, log=log,
                                seconds=1, heartbeat=0.1, poll_interval=0.02)
        self.assertIn("BUILD state=heartbeat exact-step=cargo ", output.getvalue())
        self.assertIn("BUILD state=timed-out exact-step=cargo elapsed-seconds=1 budget-seconds=1", output.getvalue())
        self.assertNotIn("private-build-tail", output.getvalue())
        self.assertEqual(path.read_bytes(), b"exact-step cargo\nprivate-build-tail\xff")

    def test_outer_evidence_filesystem_error_does_not_expose_paths(self):
        out, stderr = io.StringIO(), io.StringIO()
        with patch.object(run.platform, "system", return_value="Darwin"), patch.object(
            run.platform, "machine", return_value="arm64"
        ), patch.dict(run.os.environ, {}, clear=True), patch.object(
            run.tempfile, "mkdtemp", side_effect=OSError(str(self.root / "private-secret"))
        ), redirect_stdout(out), redirect_stderr(stderr):
            self.assertEqual(run.run(self.root, "com.apple.CoreSimulator.SimRuntime.iOS-27-0",
                                     "com.apple.CoreSimulator.SimDeviceType.iPad-Pro-11-inch-M5"), 1)
        self.assertIn("OUTER_FAILURE phase=evidence-directory reason=filesystem-or-os "
                      "last-attempted=evidence-directory last-completed=configuration", out.getvalue())
        self.assertNotIn(str(self.root), out.getvalue())
        self.assertEqual(stderr.getvalue(), "")

    def test_unavailable_runtime_refuses_creation_and_build(self):
        self.check_simulator_failure("runtime")

    def test_failed_simulator_create_skips_hermes_and_build(self):
        self.check_simulator_failure("create")

    def test_failed_simulator_boot_reaps_owned_device_before_build(self):
        self.check_simulator_failure("boot")

    def test_failed_bootstatus_reaps_owned_device_before_build(self):
        self.check_simulator_failure("bootstatus")

    @unittest.skipUnless(sys.platform == "linux", "Linux-specific refusal test")
    def test_linux_refuses_native_execution_without_creating_evidence(self):
        outcome = subprocess.run([
            sys.executable, run.__file__, "--evidence-parent", str(self.root),
            "--runtime", "ignored", "--device-type", "ignored",
        ], capture_output=True, text=True, check=False)
        self.assertEqual(outcome.returncode, 1)
        self.assertIn("OUTER_FAILURE phase=configuration", outcome.stdout)
        self.assertNotIn(str(self.root), outcome.stdout)
        self.assertEqual(outcome.stderr, "")
        self.assertEqual(list(self.root.iterdir()), [])


if __name__ == "__main__":
    unittest.main()
