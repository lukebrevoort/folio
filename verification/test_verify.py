import json
import shutil
import subprocess
import sys
import tempfile
import unittest
from pathlib import Path

HERE = Path(__file__).resolve().parent


class VerificationCLI(unittest.TestCase):
    def setUp(self):
        scratch = tempfile.TemporaryDirectory()
        self.addCleanup(scratch.cleanup)
        self.root = Path(scratch.name)
        self.candidate = self.root / "candidate"
        self.candidate.mkdir()
        self.git("init", "--quiet")
        self.script = self.candidate / "check.py"
        self.script.write_text("print('verified fixture')\n")
        self.commit()
        self.sha = self.git("rev-parse", "HEAD")
        self.runner = self.root / "harness" / "verification"
        self.runner.mkdir(parents=True)
        shutil.copyfile(HERE / "verify.py", self.runner / "verify.py")
        self.plan = {
            "name": "Gate fixture",
            "suites": {"portable": {"command": [sys.executable, "check.py"], "paths": ["check.py"]}},
            "checks": [
                {
                    "id": "portable", "lane": "Portable", "required": "merge", "suite": "portable",
                    "expected": "Fixture prints its marker.", "marker": "verified fixture",
                    "observed": "Fixture printed its marker.",
                },
                {"id": "sim", "lane": "iPad Simulator", "required": "merge", "expected": "Simulated review."},
                {"id": "install", "lane": "TestFlight signing/install", "required": "internal-release",
                 "expected": "Simulated installation review."},
            ],
        }
        (self.runner / "folio.json").write_text(json.dumps(self.plan))
        (self.root / "fixture.log").write_text("Synthetic unit test evidence.\n")

    def git(self, *args):
        return subprocess.check_output(["git", *args], cwd=self.candidate, text=True).strip()

    def commit(self):
        self.git("add", "--all")
        self.git("-c", "user.name=Test Fixture", "-c", "user.email=fixture@example.invalid",
                 "commit", "--quiet", "-m", "Synthetic test checkout")

    def entry(self, name, *, evidence=True, stale=False, review=True, sha=None, flags=()):
        output = self.root / name
        command = [
            sys.executable, "-B", str(self.runner / "verify.py"), "run",
            "--checkout", str(self.candidate), "--sha", sha or self.sha, "--output", str(output),
        ]
        if review:
            command.extend(["--builder", "Fixture Builder", "--independent-reviewer", "Fixture Reviewer"])
        if evidence:
            manual = self.root / "native.json"
            entry = {
                "sha": "1" * 40 if stale else self.sha, "status": "passed",
                "environment": "Test fixture", "observed": "Synthetic observation for the gate test.",
                "reason": "", "steps": ["Perform a synthetic step."],
                "artifacts": [{"label": "Fixture log", "location": "fixture.log"}],
            }
            manual.write_text(json.dumps({"schema": 1, "checks": {"sim": entry}}))
            command.extend(["--evidence", str(manual)])
        completed = subprocess.run(command + list(flags), capture_output=True, text=True)
        report_file = output / "evidence.json"
        self.assertTrue(report_file.exists(), completed.stderr)
        report = json.loads(report_file.read_text())
        self.assertEqual(completed.returncode, report["decision"]["exit_code"], completed.stderr)
        return report, {check["id"]: check for check in report["checks"]}

    def assert_incomplete(self, report):
        decision = report["decision"]
        self.assertEqual(decision["exit_code"], 2)
        self.assertFalse(decision["ready_for_owner_decision"])

    def test_exact_complete_evidence_reaches_owner_decision(self):
        report, rows = self.entry("complete")
        self.assertEqual(report["decision"]["exit_code"], 0)
        self.assertTrue(report["decision"]["ready_for_owner_decision"])
        self.assertEqual(report["decision"]["state"], "Awaiting Approval")
        self.assertEqual(report["decision"]["owner_decision"], "pending")
        self.assertEqual(rows["portable"]["sha"], self.sha)
        self.assertEqual(rows["sim"]["sha"], self.sha)
        self.assertEqual(rows["install"]["status"], "not run")
        self.assertTrue((self.root / "complete" / "portable.log").is_file())

    def test_internal_release_requires_additional_evidence(self):
        report, rows = self.entry("release", flags=("--target", "internal-release"))
        self.assert_incomplete(report)
        self.assertEqual(rows["install"]["status"], "not run")

    def test_skip_missing_and_stale_mandatory_evidence(self):
        report, rows = self.entry("skipped", flags=("--skip-portable",))
        self.assert_incomplete(report)
        self.assertEqual(rows["portable"]["status"], "not run")

        report, rows = self.entry("missing", evidence=False)
        self.assert_incomplete(report)
        self.assertEqual(rows["sim"]["status"], "not run")

        report, rows = self.entry("stale", stale=True)
        self.assert_incomplete(report)
        self.assertEqual(rows["sim"]["status"], "blocked")
        self.assertIn("1" * 40, rows["sim"]["reason"])

    def test_review_and_checkout_provenance_are_required(self):
        report, _ = self.entry("builder", review=False)
        self.assert_incomplete(report)
        self.assertEqual(report["decision"]["state"], "Implementation")

        report, rows = self.entry("wrong-head", sha="1" * 40)
        self.assert_incomplete(report)
        self.assertEqual(report["checkout_head"], self.sha)
        self.assertEqual(rows["portable"]["status"], "blocked")

        self.script.write_text("print('worktree change')\n")
        report, rows = self.entry("dirty")
        self.assert_incomplete(report)
        self.assertEqual(rows["portable"]["status"], "blocked")

    def test_checkout_change_during_check_blocks_readiness(self):
        self.script.write_text("from pathlib import Path\nPath('new').touch()\nprint('verified fixture')\n")
        self.commit()
        self.sha = self.git("rev-parse", "HEAD")
        report, rows = self.entry("mutating")
        self.assert_incomplete(report)
        self.assertEqual(rows["portable"]["status"], "blocked")

    def test_zero_exit_without_required_marker_fails(self):
        self.script.write_text("print('unexpected result')\n")
        self.commit()
        self.sha = self.git("rev-parse", "HEAD")
        report, rows = self.entry("missing-marker")
        self.assertEqual(report["decision"]["exit_code"], 1)
        self.assertFalse(report["decision"]["ready_for_owner_decision"])
        self.assertEqual(rows["portable"]["status"], "failed")
        self.assertEqual(rows["portable"]["exit_code"], 0)

    def test_synthetic_failure_has_deterministic_report(self):
        for name in ("sample-a", "sample-b"):
            output = self.root / name
            completed = subprocess.run(
                [sys.executable, "-B", str(HERE / "verify.py"), "sample", "--output", str(output)],
                capture_output=True, text=True,
            )
            self.assertEqual(completed.returncode, 1, completed.stderr)
        first = self.root / "sample-a"
        self.assertEqual(
            (first / "evidence.json").read_bytes(),
            (self.root / "sample-b" / "evidence.json").read_bytes(),
        )
        report = json.loads((first / "evidence.json").read_text())
        self.assertTrue(report["synthetic"])
        self.assertFalse(report["decision"]["ready_for_owner_decision"])
        self.assertEqual({check["status"] for check in report["checks"]},
                         {"passed", "failed", "blocked", "not run"})
        self.assertIn("Recovered revision 4; expected revision 5", (first / "approval.md").read_text())


if __name__ == "__main__":
    unittest.main()
