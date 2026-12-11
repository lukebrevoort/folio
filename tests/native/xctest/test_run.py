import hashlib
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

    def check_simulator_failure(self, failure):
        runtime = "com.apple.CoreSimulator.SimRuntime.iOS-27-0"
        iPad = "com.apple.CoreSimulator.SimDeviceType.iPad-Pro-11-inch-M5"
        udid = "01234567-89AB-CDEF-0123-456789ABCDEF"
        calls = []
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

        def fake_command(args, **_):
            args = tuple(args)
            calls.append(args)
            operation = args[2] if args[:2] == ("xcrun", "simctl") else None
            if operation == failure:
                return subprocess.CompletedProcess(args, 1, b"")
            if args not in responses and operation not in ("boot", "bootstatus", "shutdown", "delete"):
                self.fail(f"Unexpected command after failing prerequisite: {args}")
            return subprocess.CompletedProcess(args, 0, responses.get(args, "").encode())

        with patch.object(run.platform, "system", return_value="Darwin"), patch.object(
            run.platform, "machine", return_value="arm64"
        ), patch.dict(run.os.environ, {"PATH": "/mock/bin"}, clear=True), patch.object(
            run.subprocess, "run", side_effect=fake_command
        ):
            self.assertEqual(run.run(self.root, runtime, iPad), 1)

        self.assertFalse(any("hermes-lean-sys-installer" in arg for call in calls for arg in call))
        self.assertFalse(any(arg.endswith("run-ios.sh") for call in calls for arg in call))
        self.assertEqual(
            [call[2] for call in calls if call[:2] == ("xcrun", "simctl") and call[2] != "list"],
            {"runtime": [], "create": ["create"], "boot": ["create", "boot", "shutdown", "delete"],
             "bootstatus": ["create", "boot", "bootstatus", "shutdown", "delete"]}[failure],
        )
        if failure in ("boot", "bootstatus"):
            self.assertEqual(calls[-2:], [("xcrun", "simctl", "shutdown", udid), ("xcrun", "simctl", "delete", udid)])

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
        self.assertIn("FAIL: prerequisites.", outcome.stderr)
        self.assertEqual(list(self.root.iterdir()), [])


if __name__ == "__main__":
    unittest.main()
