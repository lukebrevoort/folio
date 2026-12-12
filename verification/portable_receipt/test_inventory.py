"""Offline CLI tests and example rendering. All logs except the reporter are invented."""

import hashlib
import json
from pathlib import Path
import subprocess
import sys
import tempfile
import unittest

HERE = Path(__file__).resolve().parent
sys.path.insert(0, str(HERE))
import inventory as inv

EXPECTED = {"commit": "1bd8d4360f9fa5d94f2d55b1d3efb65686e95fd9",
            "tree": "e1e4863dd112d2072f5f99e6a74d30c9d15da318", "run": "sample-only"}


def sample(directory):
    names = json.loads((inv.ROOT / "folio.json").read_text())["suites"]["exact"]["test_summary"]["names"]
    exact = ["Folio diagnostics: []", "0" * 64 + "  /tmp/folio.plan",
             "Malformed Contract exit status: 1", '{"id":"syntax-expected-name"}',
             "Parsed native test: ink.test.contract", "Parsed native test: mount.test.contract",
             "bun test v1.4.2", "tests/bridge.test.mjs:",
             *["(pass) " + name for name in names], "4 pass", "0 fail", "Ran 4 tests across 1 file."]
    performance = subprocess.check_output([
        sys.executable, "-I", "-B", inv.ROOT / "performance/report.py",
        inv.ROOT / "performance/synthetic.json"])
    rows = {}
    for name, data in {"exact": "\n".join(exact).encode(), "ink": "\n".join(inv.INK).encode(),
                       "performance": performance}.items():
        (directory / inv.FILES[name]).write_bytes(data)
        rows[name] = dict(EXPECTED, exit=0, sha256=hashlib.sha256(data).hexdigest())
    return {"schema": 1, "apple": inv.APPLE.copy(), "portable": rows}


def run_cli(directory, manifest):
    if manifest is not None:
        (directory / "manifest.json").write_text(json.dumps(manifest))
    return json.loads(subprocess.check_output([
        sys.executable, "-I", "-B", HERE / "inventory.py", directory,
        "--commit", EXPECTED["commit"], "--tree", EXPECTED["tree"], "--run", EXPECTED["run"]]))


class Inventory(unittest.TestCase):
    def setUp(self):
        temp = tempfile.TemporaryDirectory()
        self.addCleanup(temp.cleanup)
        self.directory = Path(temp.name)
        self.manifest = sample(self.directory)
        self.rows = self.manifest["portable"]

    def review(self):
        result = run_cli(self.directory, self.manifest)
        self.assertIs(result["native_verified"], False)
        self.assertEqual(result["apple"], inv.APPLE)
        return result

    def test_complete(self):
        result = self.review()
        self.assertEqual(result["issues"], [])
        for row in result["portable"].values():
            self.assertEqual(row["issues"], [])

    def test_missing_manifest(self):
        self.manifest = None
        self.assertIn("missing or malformed manifest", self.review()["issues"])

    def test_identity(self):
        self.rows["exact"]["run"] = "old"
        self.rows["ink"]["tree"] = "a" * 40
        self.rows["performance"]["commit"] = "b" * 40
        rows = self.review()["portable"]
        for name, error in zip(inv.FILES, ("stale run", "wrong tree", "wrong commit")):
            self.assertIn(error, rows[name]["issues"])

    def test_producer_error_even_without_log(self):
        self.rows["ink"]["exit"] = 17
        (self.directory / "ink.log").unlink()
        row = self.review()["portable"]["ink"]
        self.assertEqual(row["exit"], 17)
        self.assertEqual(row["issues"], ["producer error", "missing or nonregular output"])

    def test_incomplete_even_with_matching_digest(self):
        for name, filename in inv.FILES.items():
            path = self.directory / filename
            data = b"{}" if name == "performance" else path.read_bytes().rsplit(b"\n", 1)[0]
            path.write_bytes(data)
            self.rows[name]["sha256"] = hashlib.sha256(data).hexdigest()
        for row in self.review()["portable"].values():
            self.assertEqual(row["issues"], ["incomplete output"])

    def test_tamper_and_boolean_exit(self):
        self.rows["exact"].update(exit=False, sha256="0" * 64)
        self.assertEqual(self.review()["portable"]["exact"]["issues"],
                         ["invalid exit", "digest mismatch"])

    def test_apple(self):
        for value in (False, None, 0, "pass", {"status": "not-run"}):
            self.manifest["apple"]["xcode_build"] = value
            self.assertIn("invalid Apple declaration", self.review()["issues"])
        del self.manifest["apple"]["xcode_build"]
        self.assertIn("invalid Apple declaration", self.review()["issues"])


if __name__ == "__main__":
    suite = unittest.defaultTestLoader.loadTestsFromTestCase(Inventory)
    if not unittest.TextTestRunner(verbosity=2).run(suite).wasSuccessful():
        sys.exit(1)
    with tempfile.TemporaryDirectory() as tmp:
        print(json.dumps({"synthetic_example_only": run_cli(Path(tmp), sample(Path(tmp)))}, indent=2))
