"""Synthetic replay of the public wrapper and portable log. No native operations."""

import hashlib
import json
import os
from pathlib import Path
import shutil
import subprocess
import sys
import tempfile
import unittest

HERE = Path(__file__).resolve().parent
sys.path[:0] = [str(HERE), str(HERE.parent)]
import inventory
import test_direct_ipad as wrapper


class InputReceipt(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        case = wrapper.DirectIPad()
        cls.addClassCleanup(case.doCleanups)
        directory, result, calls = case.invoke("--ipad", wrapper.UDID)
        case.assertEqual(result.returncode, 0, result.stderr)
        case.assertEqual(calls[-1], "xcrun devicectl device process launch")
        [config] = (directory / "tmp").rglob("app.json")
        cls.original = config.parent
        sha, tree = subprocess.check_output(
            ["git", "--no-replace-objects", "rev-parse", "HEAD", "HEAD^{tree}"],
            cwd=HERE, text=True).splitlines()
        cls.pins = dict(commit=sha, tree=tree, run="synthetic-wrapper-only")

    def setUp(self):
        temp = tempfile.TemporaryDirectory()
        self.addCleanup(temp.cleanup)
        self.directory = Path(temp.name)
        self.stage = shutil.copytree(self.original, self.directory / "demo stage")
        self.receipt = self.directory / "inputs.json"
        self.log = self.directory / "exact.log"
        self.log.write_bytes((HERE / "fixtures/exact.txt").read_bytes())
        self.exact = dict(self.pins, exit=0, sha256=hashlib.sha256(self.log.read_bytes()).hexdigest())
        self.write(self.directory / "exact.json", self.exact)
        self.recorded = self.invoke("record", 0)

    def write(self, path, value):
        path.write_text(json.dumps(value))

    def invoke(self, mode="check", code=1, **changes):
        cmd = [sys.executable, "-I", "-B", HERE / "ipad_inputs.py", mode, self.directory, "--stage", self.stage]
        for key, value in (self.pins | changes).items():
            cmd.extend(["--" + key, value])
        p = subprocess.run(cmd, capture_output=True, text=True, timeout=15)
        self.assertEqual(p.returncode, code, p.stdout + p.stderr)
        report = json.loads(p.stdout)
        self.assertIs(report["native_verified"], False)
        self.assertIs(report["ipad_verified"], False)
        if code:
            self.assertEqual(report["status"], "refused")
        return report

    def test_wrapper_matches_portable_only(self):
        result = self.invoke(code=0)
        self.assertEqual(result["status"], "portable-exact-and-inputs-match")
        self.assertEqual(result["stage_sha256"], self.recorded["stage_sha256"])
        self.assertEqual(result["exact_sha256"], self.exact["sha256"])
        saved = self.receipt.read_bytes()
        self.invoke("record")
        self.assertEqual(self.receipt.read_bytes(), saved)
        self.assertEqual(len(json.loads(saved)["sha256"]), len(wrapper.FILES))

    def test_byte_identical_stage_from_wrong_candidate(self):
        # A clean portable row alone says nothing about an independently captured stage.
        saved = json.loads(self.receipt.read_bytes())
        for key, other in (("commit", "a"*40), ("tree", "b"*40), ("run", "prior")):
            with self.subTest(key=key):
                stale = saved | {key: other}
                self.write(self.receipt, stale)
                self.assertEqual(inventory.inspect(self.directory, "exact", self.exact, self.pins)["issues"], [])
                self.assertIn("staged-input receipt", self.invoke()["error"])
                self.write(self.receipt, saved)
                self.write(self.directory / "exact.json", self.exact | {key: other})
                self.invoke()
                self.write(self.directory / "exact.json", self.exact)
                self.invoke(**{key: other})

    def test_unchanged_success_cannot_cover_one_byte_or_redigested_drift(self):
        path = self.stage / "modules/apple/PageStore.swift"
        path.write_bytes(path.read_bytes() + b" ")
        self.invoke()
        saved = json.loads(self.receipt.read_bytes())
        saved["sha256"]["modules/apple/PageStore.swift"] = hashlib.sha256(path.read_bytes()).hexdigest()
        self.write(self.receipt, saved)
        self.assertIn("pinned demo", self.invoke()["error"])

    def test_missing_extra_link_mode_and_beta(self):
        path = self.stage / "app.json"
        path.unlink()
        self.invoke()
        path.symlink_to(self.original / "app.json")
        self.invoke()
        path.unlink()
        os.link(self.original / "app.json", path)
        self.invoke()
        path.unlink()
        shutil.copy(self.original / "app.json", path)
        path.chmod(0o700)
        self.invoke()
        path.chmod(0o600)
        extra = self.stage / "modules/apple/Unexpected.swift"
        extra.write_text("")
        self.invoke()
        extra.unlink()
        self.invoke(code=0)
        shutil.copyfile(wrapper.ROOT / "app.json", path)
        self.invoke()

    def test_ambiguous_or_overclaimed_evidence(self):
        for path in (self.receipt, self.directory / "exact.json"):
            saved = path.read_bytes()
            path.unlink()
            self.invoke()
            path.write_bytes(b'{"run":"prior",' + saved[1:])
            self.invoke()
            self.write(path, json.loads(saved) | {"ipad_verified": True})
            self.invoke()
            path.write_bytes(saved)
        for code in (False, 1):
            self.write(self.directory / "exact.json", self.exact | {"exit": code})
            self.invoke()

    def test_receipt_or_log_cannot_be_a_link(self):
        for path in (self.receipt, self.log, self.directory / "exact.json"):
            with self.subTest(name=path.name):
                copy = path.rename(path.with_suffix(".other"))
                path.symlink_to(copy)
                self.invoke()
                path.unlink()
                copy.rename(path)
            with self.subTest(name=path.name, kind="hard link"):
                alias = self.directory / "alias"
                os.link(path, alias)
                try:
                    self.invoke()
                finally:
                    alias.unlink()
        self.invoke(code=0)

    def test_log_drift_or_truncation(self):
        self.log.write_bytes(self.log.read_bytes().split(b"Ran ")[0])
        self.assertIn("digest mismatch", self.invoke()["error"])
        self.exact["sha256"] = hashlib.sha256(self.log.read_bytes()).hexdigest()
        self.write(self.directory / "exact.json", self.exact)
        self.assertIn("incomplete output", self.invoke()["error"])


if __name__ == "__main__":
    unittest.main(verbosity=2)
