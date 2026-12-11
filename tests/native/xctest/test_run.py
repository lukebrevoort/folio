import hashlib
from pathlib import Path
import plistlib
import subprocess
import sys
import tempfile
import unittest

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
