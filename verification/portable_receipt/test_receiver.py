"""Offline source receipt exercise using the two public Paper #89 blobs."""

import hashlib
import json
from pathlib import Path
import subprocess
import sys
import unittest

HERE = Path(__file__).resolve().parent
sys.path.insert(0, str(HERE))
import inventory as inv

COMMIT = "2b8a590cc8f429e0392ccd7c0bd164a7ab8501e2"
TREE = "a8115ec1068ecd4578b5d8d169aceebe96c8966a"
DIGESTS = {
    "Paper/picker.contract": "f72c78540eb11151fbd1ed0a2c48e35744ab9c9cc5772d52f5bdc19dc77d2c27",
    "tests/page-paper/reopen/accept.py": "77b15629a00eb8f49557e366e1cf62f2cff6f8d373259fce5eebc063f73cefe9",
}


def git(*args):
    return subprocess.check_output(["git", "--no-replace-objects", *args], cwd=HERE)


class Receiver(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        cls.source = {path: git("cat-file", "blob", COMMIT + ":" + path) for path in DIGESTS}

    def setUp(self):
        self.expected = dict(commit=COMMIT, tree=TREE, run="synthetic-job-89", sha256=DIGESTS.copy())
        self.receipt = dict(self.expected, receiver="Homebase", synthetic=True)
        self.files = self.source.copy()

    def compare(self, origin="Homebase", raw=None):
        result = inv.synthetic_receiver(self.expected, origin, self.files,
                                        json.dumps(self.receipt) if raw is None else raw)
        self.assertIs(result["homebase_verified"], False)
        self.assertIs(result["simulator_scheduling_allowed"], False)
        return result["comparison"]

    def test_public_git_fixture(self):
        self.assertEqual(git("rev-parse", COMMIT + "^{tree}").decode().strip(), TREE)
        self.assertEqual(git("diff", "--name-only", COMMIT + "^1", COMMIT).decode().splitlines(),
                         sorted(DIGESTS))
        self.assertEqual({k: hashlib.sha256(v).hexdigest() for k, v in self.files.items()}, DIGESTS)

    def test_match_is_synthetic_only(self):
        self.assertEqual(self.compare(), "synthetic-match")

    def test_cloud_even_with_receiver_label(self):
        self.assertEqual(self.compare("cloud"), "wrong origin")
        self.assertEqual(self.compare("cloud", raw="{}"), "wrong origin")

    def test_wrong_receiver_identity_and_run(self):
        for key, value in (("receiver", "cloud"), ("commit", "a"*40), ("tree", "b"*40),
                           ("run", "previous-job"), ("sha256", dict.fromkeys(DIGESTS, "0"*64))):
            with self.subTest(key=key):
                self.assertEqual(self.compare(raw=json.dumps(dict(self.receipt, **{key: value}))),
                                 "wrong " + key)

    def test_byte_drift_even_if_receipt_rehashed(self):
        for path in DIGESTS:
            with self.subTest(path=path):
                self.files = self.source.copy()
                data = self.files[path]
                self.files[path] = bytes([data[0] ^ 1]) + data[1:]
                self.assertEqual(self.compare(), "source mismatch")
                revised = dict(DIGESTS, **{path: hashlib.sha256(self.files[path]).hexdigest()})
                self.assertEqual(self.compare(raw=json.dumps(dict(self.receipt, sha256=revised))),
                                 "wrong sha256")

    def test_incomplete_scope_and_injected_claim(self):
        self.assertEqual(self.compare(raw='{"run":"old","run":"new"}'), "malformed")
        self.receipt["simulator_scheduling_allowed"] = True
        self.assertEqual(self.compare(), "invalid fields")
        self.receipt.pop("simulator_scheduling_allowed")
        self.files.pop(next(iter(self.files)))
        self.assertEqual(self.compare(), "source mismatch")


if __name__ == "__main__":
    unittest.main(verbosity=2)
