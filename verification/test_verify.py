import copy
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
        for name in ("verify.py", "manual_evidence.py", "suite_results.py"):
            shutil.copyfile(HERE / name, self.runner / name)
        self.plan = {
            "name": "Gate fixture",
            "build_groups": {"TestFlight": "com.example.fixture"},
            "suites": {"portable": {"command": [sys.executable, "check.py"], "paths": ["check.py"]}},
            "checks": [
                {
                    "id": "portable", "lane": "Portable", "required": "merge", "suite": "portable",
                    "expected": "Fixture prints its marker.", "marker": "verified fixture",
                    "observed": "Fixture printed its marker.",
                },
                {"id": "sim", "lane": "iPad Simulator", "required": "merge", "expected": "Simulated review.",
                 "evidence": {"environment": "ipad-simulator", "assertions": ["app launched", "toolbar mounted"]}},
                {"id": "pencil", "lane": "Real Pencil/iPad", "required": "internal-release",
                 "expected": "Simulated Pencil review.",
                 "evidence": {"environment": "pencil-ipad", "assertions": ["Pencil worked"]}},
                {"id": "sign", "lane": "TestFlight signing/install", "required": "internal-release",
                 "expected": "Simulated signing review.",
                 "evidence": {"environment": "macos-archive", "assertions": ["signing matched"],
                              "build_group": "TestFlight"}},
                {"id": "install", "lane": "TestFlight signing/install", "required": "internal-release",
                 "expected": "Simulated installation review.",
                 "evidence": {"environment": "testflight-ipad", "assertions": ["app installed"],
                              "build_group": "TestFlight"}},
            ],
        }
        self.write_plan()
        for name in ("sim", "pencil", "sign", "install"):
            (self.root / f"{name}.log").write_text(f"Synthetic {name} gate evidence.\n")

    def write_plan(self):
        (self.runner / "folio.json").write_text(json.dumps(self.plan))

    def native_entry(self, check_id):
        check = next(item for item in self.plan["checks"] if item["id"] == check_id)
        profile = check["evidence"]
        kind = profile["environment"]
        environment = {"kind": kind}
        if kind in ("ipad-simulator", "macos-archive"):
            environment.update(platform="macos", macos_version="26.6", xcode_version="27.1")
        else:
            environment["platform"] = "ipados"
        if kind != "macos-archive":
            environment.update(ipados_version="27.1", device_model="iPad Pro")
        if kind == "pencil-ipad":
            environment["pencil_model"] = "Apple Pencil Pro"
        assertions = {key: "passed" for key in profile["assertions"]}
        entry = {
            "sha": self.sha, "status": "passed", "reason": "", "environment": environment,
            "assertions": assertions, "steps": ["Perform a synthetic step."],
            "artifacts": [{"label": "Fixture log", "location": f"{check_id}.log", "covers": list(assertions)}],
        }
        if "build_group" in profile:
            entry["build"] = {"bundle_id": "com.example.fixture", "build_number": "42"}
        return entry

    def matching_release(self):
        return {name: self.native_entry(name) for name in ("sim", "pencil", "sign", "install")}

    def git(self, *args):
        return subprocess.check_output(["git", *args], cwd=self.candidate, text=True).strip()

    def commit(self):
        self.git("add", "--all")
        self.git("-c", "user.name=Test Fixture", "-c", "user.email=fixture@example.invalid",
                 "commit", "--quiet", "-m", "Synthetic test checkout")

    def invoke(self, name, *, evidence=None, raw=None, review=True, sha=None, flags=()):
        output = self.root / name
        command = [
            sys.executable, "-B", str(self.runner / "verify.py"), "run",
            "--checkout", str(self.candidate), "--sha", sha or self.sha, "--output", str(output),
        ]
        if review:
            command.extend(["--builder", "Fixture Builder", "--independent-reviewer", "Fixture Reviewer"])
        if evidence is not None or raw is not None:
            manual = self.root / "native.json"
            manual.write_text(raw if raw is not None else json.dumps({"schema": 2, "checks": evidence}))
            command.extend(["--evidence", str(manual)])
        return subprocess.run(command + list(flags), capture_output=True, text=True), output / "evidence.json"

    def entry(self, name, *, evidence=True, stale=False, review=True, sha=None, flags=()):
        records = None
        if evidence is True:
            records = {"sim": self.native_entry("sim")}
            if stale:
                records["sim"]["sha"] = "1" * 40
        elif evidence is not False:
            records = evidence
        completed, report_file = self.invoke(name, evidence=records, review=review, sha=sha, flags=flags)
        self.assertTrue(report_file.exists(), completed.stderr)
        report = json.loads(report_file.read_text())
        self.assertEqual(completed.returncode, report["decision"]["exit_code"], completed.stderr)
        return report, {check["id"]: check for check in report["checks"]}

    def assert_rejected(self, name, expected, **options):
        completed, report = self.invoke(name, **options)
        self.assertEqual(completed.returncode, 3, completed.stderr)
        self.assertIn(expected, completed.stderr)
        self.assertFalse(report.exists())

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
        self.assertEqual(rows["portable"]["status"], "skipped")

        report, rows = self.entry("missing", evidence=False)
        self.assert_incomplete(report)
        self.assertEqual(rows["sim"]["status"], "not run")

        report, rows = self.entry("stale", stale=True)
        self.assert_incomplete(report)
        self.assertEqual(rows["sim"]["status"], "blocked")
        self.assertIn("1" * 40, rows["sim"]["reason"])

    def test_canceled_checks_keep_their_outcome(self):
        self.script.write_text("raise SystemExit(143)\n")
        self.commit()
        self.sha = self.git("rev-parse", "HEAD")
        evidence = {"sim": {"status": "canceled", "reason": "The Simulator session ended early."}}
        report, rows = self.entry("canceled", evidence=evidence)
        self.assert_incomplete(report)
        self.assertEqual(rows["portable"]["status"], "canceled")
        self.assertEqual(rows["sim"]["status"], "canceled")
        self.assertEqual(rows["install"]["status"], "not run")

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

    def check_summary(self, format_name, valid_log, invalid_logs, expected_passes):
        folio = json.loads((HERE / "folio.json").read_text())
        suite = "exact" if format_name == "bun" else "toolbar"
        self.plan["suites"]["portable"]["test_summary"] = folio["suites"][suite]["test_summary"]
        self.write_plan()
        for name, log in [("valid", valid_log), *invalid_logs.items()]:
            with self.subTest(summary=format_name, case=name):
                self.script.write_text(f"print({log!r})\n")
                self.commit()
                self.sha = self.git("rev-parse", "HEAD")
                report, rows = self.entry(name)
                self.assertEqual(rows["portable"]["exit_code"], 0)
                if name == "valid":
                    self.assertEqual(report["decision"]["exit_code"], 0)
                    self.assertEqual(rows["portable"]["tests_passed"], expected_passes)
                else:
                    self.assertEqual(report["decision"]["exit_code"], 1)
                    self.assertFalse(report["decision"]["ready_for_owner_decision"])
                    self.assertIn("consistent results", rows["portable"]["reason"])

    def test_bun_requires_execution_and_consistent_counts(self):
        cases = "\n".join(f"(pass) case {i} [0.10ms]" for i in range(1, 5))
        header = "verified fixture\nbun test v1.4.2 (fixture)\n"
        valid = header + cases + "\n4 pass\n0 fail\nRan 4 tests across 1 file."
        invalid = {
            "ten-fail": valid.replace("0 fail", "10 fail"),
            "negative-pass": valid.replace("4 pass", "-4 pass"),
            "negative-fail": valid.replace("0 fail", "-1 fail"),
            "skipped": valid.replace("0 fail", "0 fail\n1 skip"),
            "all-skipped": header + "(skip) case 1\n0 pass\n0 fail\n4 skip\nRan 4 tests across 1 file.",
            "empty": header + "0 pass\n0 fail\nRan 0 tests across 0 files.",
            "duplicate-fail-first": valid.replace("0 fail", "1 fail\n0 fail"),
            "duplicate-fail-last": valid.replace("0 fail", "0 fail\n1 fail"),
            "duplicate-pass": valid.replace("4 pass", "4 pass\n4 pass"),
            "wrong-total": valid.replace("Ran 4", "Ran 5"),
            "wrong-files": valid.replace("1 file", "0 files"),
            "no-case-events": valid.replace(cases, ""),
            "duplicate-event": valid.replace("case 2", "case 1"),
            "failed-event": valid.replace("(pass) case 1", "(fail) case 1"),
            "duplicate-total": valid + "\nRan 4 tests across 1 file.",
            "too-few": valid.replace("(pass) case 1 [0.10ms]\n", "").replace("4 pass", "3 pass").replace("Ran 4", "Ran 3"),
        }
        self.check_summary("bun", valid, invalid, 4)

    def test_toolbar_requires_execution_and_consistent_counts(self):
        valid = 'verified fixture\ntest "one": ok\ntest "two": ok\ntest "three": ok\n3 passed, 0 failed'
        invalid = {
            "one-fail": valid.replace("0 failed", "1 failed"),
            "negative-fail": valid.replace("0 failed", "-1 failed"),
            "skipped-event": valid.replace('"one": ok', '"one": skipped'),
            "wrong-total": valid.replace("3 passed", "4 passed"),
            "duplicate-event": valid.replace('"one"', '"two"'),
            "contradictory-summary": valid + "\n0 passed, 3 failed",
        }
        self.check_summary("exact-web", valid, invalid, 3)

    def test_duplicate_json_fails_in_both_orders_and_at_nested_levels(self):
        passed = json.dumps(self.native_entry("sim"))
        failed = passed.replace('"status": "passed"', '"status": "failed"', 1)
        prefix = '{"schema": 2, "checks": {"sim": '
        cases = {
            "duplicate-check-failure-first": prefix + failed + ', "sim": ' + passed + '}}',
            "duplicate-check-failure-last": prefix + passed + ', "sim": ' + failed + '}}',
            "duplicate-status-failure-first": prefix + passed.replace('"status": "passed"', '"status": "failed", "status": "passed"') + '}}',
            "duplicate-status-failure-last": prefix + passed.replace('"status": "passed"', '"status": "passed", "status": "failed"') + '}}',
            "duplicate-assertion": prefix + passed.replace('"app launched": "passed"', '"app launched": "failed", "app launched": "passed"') + '}}',
            "duplicate-schema": '{"schema":1, "schema":2, "checks":{}}',
        }
        for name, raw in cases.items():
            with self.subTest(case=name):
                self.assert_rejected(name, "Duplicate JSON key", raw=raw)

    def test_matching_release_evidence_can_reach_owner_decision(self):
        report, rows = self.entry("release-complete", evidence=self.matching_release(),
                                  flags=("--target", "internal-release"))
        self.assertEqual(report["decision"]["exit_code"], 0)
        self.assertEqual(report["decision"]["owner_decision"], "pending")
        self.assertEqual(rows["sign"]["build"], rows["install"]["build"])

    def test_incoherent_native_claims_are_invalid(self):
        template = self.matching_release()
        cases = [
            ("linux-simulator", "sim", {"environment": dict(template["sim"]["environment"], platform="linux")}, "structured ipad-simulator"),
            ("linux-archive", "sign", {"environment": dict(template["sign"]["environment"], platform="linux")}, "structured macos-archive"),
            ("linux-pencil", "pencil", {"environment": dict(template["pencil"]["environment"], platform="linux")}, "structured pencil-ipad"),
            ("simulator-as-device", "install", {"environment": template["sim"]["environment"]}, "structured testflight-ipad"),
            ("legacy-nonlaunch", "sim", {"observed": "The app did not launch."}, "Executed evidence fields"),
            ("typed-nonlaunch", "sim", {"assertions": {"app launched": "failed", "toolbar mounted": "not run"}}, "contradicts"),
            ("unexecuted-launch", "sim", {"assertions": {"app launched": "not run", "toolbar mounted": "passed"}}, "contradicts"),
            ("failure-with-pass-assertions", "sim", {"status": "failed", "reason": "Launch failed."}, "contradicts"),
            ("pass-with-failure-reason", "sim", {"reason": "Launch failed."}, "empty reason"),
            ("release-build-mismatch", "install", {"build": {"bundle_id": "com.example.fixture", "build_number": "43"}}, "agree on bundle ID and build number"),
            ("release-bundle-mismatch", "install", {"build": {"bundle_id": "com.example.other", "build_number": "42"}}, "configured bundle ID"),
            ("no-artifacts", "sim", {"artifacts": []}, "supporting artifacts"),
            ("unrelated-assertion", "sim", {"artifacts": [{"label": "Log", "location": "sim.log", "covers": ["another assertion"]}]}, "executed assertions"),
            ("missing-artifact-coverage", "sim", {"artifacts": [{"label": "Log", "location": "sim.log", "covers": ["app launched"]}]}, "Every executed assertion"),
            ("cross-lane-artifact-reuse", "pencil", {"artifacts": [{"label": "Log", "location": "./sim.log", "covers": ["Pencil worked"]}]}, "across verification lanes"),
            ("cross-host-artifact-reuse", "install", {"artifacts": [{"label": "Log", "location": "./sign.log", "covers": ["app installed"]}]}, "across verification lanes"),
        ]
        for name, key, changes, message in cases:
            with self.subTest(case=name):
                evidence = copy.deepcopy(template)
                evidence[key].update(changes)
                self.assert_rejected(name, message, evidence=evidence, flags=("--target", "internal-release"))

    def test_report_retains_genuine_native_failure(self):
        evidence = self.native_entry("sim")
        evidence.update(status="failed", reason="App exited before mounting.")
        evidence["assertions"]["app launched"] = "failed"
        evidence["assertions"]["toolbar mounted"] = "not run"
        evidence["artifacts"][0]["covers"] = ["app launched"]
        report, rows = self.entry("observed-failure", evidence={"sim": evidence})
        self.assertEqual(report["decision"]["exit_code"], 1)
        self.assertFalse(report["decision"]["ready_for_owner_decision"])
        self.assertEqual(rows["sim"]["observed"], "app launched [failed], toolbar mounted [not run]")

    def test_failed_signing_can_report_observed_wrong_bundle(self):
        evidence = self.matching_release()
        evidence["sign"].update(
            status="failed", reason="The archive used another bundle identifier.",
            assertions={"signing matched": "failed"},
            build={"bundle_id": "com.example.other", "build_number": "42"},
        )
        report, rows = self.entry("wrong-signed-bundle", evidence=evidence,
                                  flags=("--target", "internal-release"))
        self.assertEqual(report["decision"]["exit_code"], 1)
        self.assertFalse(report["decision"]["ready_for_owner_decision"])
        self.assertEqual(rows["sign"]["build"]["bundle_id"], "com.example.other")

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
