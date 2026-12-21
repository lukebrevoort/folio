import base64
import copy
import hashlib
import json
import os
import shutil
import subprocess
import sys
import tempfile
import unittest
import zlib
from io import BytesIO
from pathlib import Path
from zipfile import ZIP_DEFLATED, ZipFile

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
        for name in ("verify.py", "manual_evidence.py", "ci_evidence.py", "suite_results.py", "independent_review.py"):
            shutil.copyfile(HERE / name, self.runner / name)
        self.plan = {
            "name": "Gate fixture",
            "github_repository": "example/verification-fixture",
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
        for check in self.plan["checks"]:
            if "evidence" in check:
                check["evidence"]["ci"] = {
                    "workflow": ".github/workflows/native.yml", "job": check["id"],
                    "step": "Verify behavior at checked-out SHA", "runner_label": "fixture-runner",
                }
        self.write_plan()
        self.fixture_bin = self.root / "bin"
        self.fixture_bin.mkdir()
        gh = self.fixture_bin / "gh"
        gh.write_text(f"""#!{sys.executable}
import base64
import json
import os
import sys

if sys.argv[1:6] != ["api", "--hostname", "github.com", "--method", "GET"]:
    sys.exit(1)
with open(os.environ["FOLIO_TEST_PROVIDER"]) as file:
    routes = json.load(file)
response = routes[sys.argv[6]]
if isinstance(response, dict):
    sys.stdout.buffer.write(base64.b64decode(response["zip"]))
else:
    sys.stdout.write(response)
""")
        gh.chmod(0o700)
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
        repository = self.plan["github_repository"]
        job_id = 20 + self.plan["checks"].index(check)
        entry["ci"] = {
            "run_id": 90, "run_attempt": 1, "job_id": job_id, "runner_id": 50 + job_id,
            "url": f"https://github.com/{repository}/actions/runs/90/job/{job_id}",
            "log_sha256": hashlib.sha256(self.fixture_job_log(check_id, entry).encode()).hexdigest(),
        }
        return entry

    @staticmethod
    def fixture_job_log(check_id, entry):
        receipt = {key: entry[key] for key in ("sha", "environment", "assertions")}
        receipt.update(check=check_id, build=entry.get("build"))
        return f"2026-12-11T12:00:01.1234567Z folio-verification-result {json.dumps(receipt)}\n"

    @staticmethod
    def fixture_log_archive(files):
        buffer = BytesIO()
        with ZipFile(buffer, "w") as archive:
            for name, contents in files.items():
                archive.writestr(name, contents)
        return {"zip": base64.b64encode(buffer.getvalue()).decode()}

    def provider(self):
        repository = self.plan["github_repository"]
        root = f"repos/{repository}/actions"
        routes = {
            f"{root}/runs/90/attempts/1": json.dumps({
                "id": 90, "run_attempt": 1, "head_sha": self.sha, "status": "completed",
                "repository": {"full_name": repository}, "path": ".github/workflows/native.yml",
            })
        }
        step_logs = {}
        for check_id, entry in self.matching_release().items():
            source = entry["ci"]
            job = f"{root}/jobs/{source['job_id']}"
            routes[job] = json.dumps({
                "id": source["job_id"], "run_id": 90, "run_attempt": 1, "runner_id": source["runner_id"],
                "head_sha": self.sha, "status": "completed", "conclusion": "success",
                "html_url": source["url"], "name": check_id, "labels": ["fixture-runner"],
                "steps": [{"name": "Verify behavior at checked-out SHA", "number": 2, "status": "completed",
                           "conclusion": "success", "started_at": "2026-12-11T12:00:00Z",
                           "completed_at": "2026-12-11T12:00:02Z"}],
            })
            routes[f"{job}/logs"] = self.fixture_job_log(check_id, entry)
            step_logs[f"{check_id}/2_Verify behavior at checked-out SHA.txt"] = routes[f"{job}/logs"]
        routes[f"{root}/runs/90/attempts/1/logs"] = self.fixture_log_archive(step_logs)
        return routes

    def matching_release(self):
        return {name: self.native_entry(name) for name in ("sim", "pencil", "sign", "install")}

    def git(self, *args):
        return subprocess.check_output(["git", *args], cwd=self.candidate, text=True).strip()

    def commit(self):
        self.git("add", "--all")
        self.git("-c", "user.name=Test Fixture", "-c", "user.email=fixture@example.invalid",
                 "commit", "--quiet", "-m", "Synthetic test checkout")

    def invoke(self, name, *, evidence=None, raw=None, review=True, sha=None, flags=(), provider=None):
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
        provider_path = self.root / "provider.json"
        provider_path.write_text(json.dumps(self.provider() if provider is None else provider))
        env = dict(os.environ, FOLIO_TEST_PROVIDER=str(provider_path), PATH=f"{self.fixture_bin}:{os.environ['PATH']}")
        return subprocess.run(command + list(flags), capture_output=True, text=True, env=env), output / "evidence.json"

    def entry(self, name, *, evidence=True, stale=False, review=True, sha=None, flags=(), provider=None):
        records = None
        if evidence is True:
            records = {"sim": self.native_entry("sim")}
            if stale:
                records["sim"]["sha"] = "1" * 40
        elif evidence is not False:
            records = evidence
        completed, report_file = self.invoke(name, evidence=records, review=review, sha=sha, flags=flags, provider=provider)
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


    def linux_fixture(self):
        base=self.sha
        self.script.write_text("print('verified fixture')\n# candidate\n")
        self.commit()
        self.sha=self.git("rev-parse","HEAD")
        self.git("update-ref","refs/remotes/origin/main",base)
        tree=self.git("rev-parse","HEAD^{tree}")
        preview=self.git("-c","user.name=Fixture","-c","user.email=fixture@example.invalid",
                         "commit-tree",tree,"-p",base,"-p",self.sha,"-m","Preview")
        self.plan["lanes"]=["Portable","iPad Simulator","Real Pencil/iPad","TestFlight signing/install","Linux primary app"]
        self.plan["checks"].append(dict(id="linux-primary-app",lane="Linux primary app",required="merge",
            expected="Linux check",evidence=dict(environment="linux-independent",assertions=["case"])))
        self.write_plan()
        data=b"independent capture"
        (self.root/"linux.log").write_bytes(data)
        digest=hashlib.sha256(data).hexdigest()
        review=dict(binding=dict(candidate_sha=self.sha,candidate_tree=tree,main_sha=base,merge_sha=preview,merge_tree=tree),
            builder="Fixture Builder",reviewer="Fixture Reviewer",designation="Luke record",
            mode="personally-ran",workspace="Approved Linux",
            tools={"Exact":"26396c4acb2ac22328b0f72f84af28f460e73c75",**{k:dict(version=v,sha256=digest) for k,v in {"Bun":"1.4.2","Node":"24.22.3","Swift":"6.2.3","Chrome":"151"}.items()}},
            fixtures={k:digest for k in ("harness","seed","adapter")},
            case_notes={"case":dict(expected="edited",actual="edited")},
            retention=[dict(uri="https://private.invalid/capture",version="v1",sha256=digest,readback_sha256=digest,private=True,readback_by="Fixture Reviewer")])
        entry=dict(sha=self.sha,status="passed",reason="",environment=dict(kind="linux-independent",platform="linux",distribution="fixture",browser="151"),
            assertions={"case":"passed"},steps=["Personally execute fixture"],
            artifacts=[dict(label="capture",location="linux.log",covers=["case"])],review=review)
        return entry,("--merge-preview",preview,"--reviewer-designation","Luke record")

    def test_linux_manual_composed_acceptance_and_conflicts(self):
        linux,flags=self.linux_fixture()
        evidence={"sim":self.native_entry("sim"),"linux-primary-app":linux}
        report,rows=self.entry("linux-positive",evidence=evidence,flags=flags)
        self.assertTrue(report["decision"]["ready_for_owner_decision"])
        self.assertTrue(rows["sim"]["ci_verified"])
        for key in ("candidate_sha","candidate_tree","main_sha","merge_sha","merge_tree"):
            stale=copy.deepcopy(evidence)
            stale["linux-primary-app"]["review"]["binding"][key]="0"*40
            report,_=self.entry("linux-stale-"+key,evidence=stale,flags=flags)
            self.assert_incomplete(report)
        bad=copy.deepcopy(evidence)
        bad["linux-primary-app"]["review"]["retention"][0]["readback_sha256"]="0"*64
        report,_=self.entry("linux-bad-readback",evidence=bad,flags=flags)
        self.assert_incomplete(report)
        report,_=self.entry("linux-portable-skipped",evidence=evidence,flags=flags+("--skip-portable",))
        self.assert_incomplete(report)
        report,_=self.entry("linux-no-reviewer",evidence=evidence,flags=flags,review=False)
        self.assert_incomplete(report)
        self.git("update-ref","refs/remotes/origin/main",self.sha)
        report,_=self.entry("linux-main-changed",evidence=evidence,flags=flags)
        self.assert_incomplete(report)

    def test_exact_complete_evidence_reaches_owner_decision(self):
        report, rows = self.entry("complete")
        self.assertEqual(report["decision"]["exit_code"], 0)
        self.assertTrue(report["decision"]["ready_for_owner_decision"])
        self.assertEqual(report["decision"]["state"], "Awaiting Approval")
        self.assertEqual(report["decision"]["owner_decision"], "pending")
        self.assertEqual(rows["portable"]["sha"], self.sha)
        self.assertEqual(rows["sim"]["sha"], self.sha)
        self.assertTrue(rows["sim"]["ci_verified"])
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
        reference = folio["suites"][suite]
        self.plan["suites"]["portable"]["test_summary"] = reference["test_summary"]
        self.plan["suites"]["portable"]["exact_no_cache"] = reference["exact_no_cache"]
        self.write_plan()
        for name, log in [("valid", valid_log), *invalid_logs.items()]:
            with self.subTest(summary=format_name, case=name):
                self.script.write_text(
                    f"import os\nassert os.environ.get('EXACT_NO_CACHE') == '1'\nprint({log!r})\n"
                )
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
        folio = json.loads((HERE / "folio.json").read_text())
        names = folio["suites"]["exact"]["test_summary"]["names"]
        cases = "\n".join(f"(pass) {name} [0.10ms]" for name in names)
        header = "verified fixture\nbun test v1.4.2 (fixture)\ntests/bridge.test.mjs:\n"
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
            "duplicate-event": valid.replace(names[1], names[0]),
            "failed-event": valid.replace(f"(pass) {names[0]}", f"(fail) {names[0]}"),
            "duplicate-total": valid + "\nRan 4 tests across 1 file.",
            "unrelated-name": valid.replace(names[0], "arbitrary passing test"),
            "wrong-bridge-file": valid.replace("tests/bridge.test.mjs:", "unrelated.test.mjs:"),
            "too-few": valid.replace(f"(pass) {names[0]} [0.10ms]\n", "").replace("4 pass", "3 pass").replace("Ran 4", "Ran 3"),
        }
        expanded = valid.replace("\n4 pass", "\n(pass) additional valid bridge test\n5 pass").replace("Ran 4", "Ran 5")
        self.check_summary("bun", expanded, invalid, 5)

    def test_toolbar_requires_execution_and_consistent_counts(self):
        valid = 'verified fixture\ntest "one": ok\ntest "two": ok\ntest "three": ok\n3 passed, 0 failed'
        invalid = {
            "one-fail": valid.replace("0 failed", "1 failed"),
            "negative-fail": valid.replace("0 failed", "-1 failed"),
            "skipped-event": valid.replace('"one": ok', '"one": skipped'),
            "wrong-total": valid.replace("3 passed", "4 passed"),
            "duplicate-event": valid.replace('"one"', '"two"'),
            "contradictory-summary": valid + "\n0 passed, 3 failed",
            "cached-all": valid + "\ntest cache: 3 passed (unchanged, skipped re-run; --no-cache forces a fresh run)",
            "cached-partial": valid + "\ntest cache (app.test.contract): 1 unchanged (skipped re-run), 2 ran (--no-cache forces a fresh run)",
            "skipped-summary": valid.replace("0 failed", "0 failed, 1 skipped"),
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

    def test_manual_observations_alone_cannot_qualify(self):
        records = self.matching_release()
        for entry in records.values():
            del entry["ci"]
        for target in ("merge", "internal-release"):
            with self.subTest(target=target):
                report, rows = self.entry(f"manual-{target}", evidence=records, flags=("--target", target))
                self.assert_incomplete(report)
                self.assertEqual(rows["sim"]["status"], "blocked")
                self.assertIn("require independent CI evidence", rows["sim"]["reason"])
        sim = self.plan["checks"][1]
        del sim["evidence"]["ci"]
        self.write_plan()
        report, rows = self.entry("unconfigured-ci", evidence={"sim": self.native_entry("sim")})
        self.assert_incomplete(report)
        self.assertIn("does not designate a CI producer", rows["sim"]["reason"])

    def test_local_capture_copy_cannot_support_another_lane(self):
        records = self.matching_release()
        shutil.copyfile(self.root / "sim.log", self.root / "pencil.log")
        self.assert_rejected("identical-copy", "across verification lanes",
                             evidence=records, flags=("--target", "internal-release"))

    def test_canonical_capture_url_detects_cross_lane_aliases(self):
        records = self.matching_release()
        records["sim"]["artifacts"][0]["location"] = "https://CAPTURES.example:443/logs/mount?item=1#step"
        records["pencil"]["artifacts"][0]["location"] = "https://captures.example/logs/mount?item=1#later"
        self.assert_rejected("url-alias", "across verification lanes",
                             evidence=records, flags=("--target", "internal-release"))

    def test_artifact_urls_keep_semantically_distinct_paths_and_queries(self):
        cases = [
            ("/logs/a%2Fb", "/logs/a/b"),
            ("/logs/a//b", "/logs/a/b"),
            ("/logs/mount/", "/logs/mount"),
            ("/capture?item=one", "/capture?item=two"),
        ]
        for index, (first, second) in enumerate(cases):
            with self.subTest(first=first, second=second):
                records = self.matching_release()
                host = "https://captures.example"
                for check_id, suffix in (("sim", first), ("pencil", second)):
                    records[check_id]["artifacts"][0]["location"] = host + suffix
                report, rows = self.entry(f"distinct-url-{index}", evidence=records,
                                          flags=("--target", "internal-release"))
                self.assertEqual(report["decision"]["exit_code"], 0)
                self.assertEqual(rows["sim"]["artifacts"][0]["canonical_url"], host + first)
                self.assertEqual(rows["pencil"]["artifacts"][0]["canonical_url"], host + second)

    def test_ci_metadata_identity_and_status_are_verified(self):
        entry = self.native_entry("sim")
        root = f"repos/{self.plan['github_repository']}/actions"
        run_key = f"{root}/runs/90/attempts/1"
        job_key = f"{root}/jobs/{entry['ci']['job_id']}"
        cases = [
            ("run-sha", run_key, {"head_sha": "1" * 40}, "Verified CI run"),
            ("run-attempt", run_key, {"run_attempt": 2}, "Verified CI run"),
            ("workflow", run_key, {"path": ".github/workflows/unrelated.yml"}, "Verified CI run"),
            ("run-status", run_key, {"status": "in_progress"}, "Verified CI run"),
            ("job-sha", job_key, {"head_sha": "1" * 40}, "Verified CI job"),
            ("job-id", job_key, {"id": 333}, "Verified CI job"),
            ("runner-id", job_key, {"runner_id": 333}, "Verified CI job"),
            ("runner-label", job_key, {"labels": ["unrelated"]}, "Verified CI job"),
            ("job-name", job_key, {"name": "storage"}, "Verified CI job"),
            ("job-failed", job_key, {"conclusion": "failure"}, "Verified CI job"),
            ("step-skipped", job_key, {"steps": [{"name": "Verify behavior at checked-out SHA",
                                                 "status": "completed", "conclusion": "skipped"}]}, "behavior step"),
        ]
        for name, endpoint, changes, reason in cases:
            with self.subTest(case=name):
                provider = self.provider()
                provider[endpoint] = json.dumps(dict(json.loads(provider[endpoint]), **changes))
                report, rows = self.entry(f"ci-{name}", evidence={"sim": entry}, provider=provider)
                self.assert_incomplete(report)
                self.assertEqual(rows["sim"]["status"], "blocked")
                self.assertIn(reason, rows["sim"]["reason"])

    def test_ci_requires_canonical_url_exact_log_and_matching_receipt(self):
        template = self.native_entry("sim")
        job = f"repos/{self.plan['github_repository']}/actions/jobs/{template['ci']['job_id']}"
        valid_log = self.fixture_job_log("sim", template)
        cases = [
            ("alias", {"url": template["ci"]["url"] + "?query=alias"}, valid_log, "canonical"),
            ("hash", {"log_sha256": "b" * 64}, valid_log, "log SHA-256"),
            ("missing", {}, "2026-12-11T12:00:01.0000000Z no receipt\n", "no unique matching"),
            ("duplicate", {}, valid_log + valid_log, "no unique matching"),
            ("different-sha", {}, valid_log.replace(self.sha, "2" * 40), "no unique matching"),
            ("contradictory-assertion", {}, valid_log.replace('"app launched": "passed"', '"app launched": "failed"'),
             "no unique matching"),
            ("outside-step", {}, valid_log.replace("12:00:01.", "12:00:05."), "no unique matching"),
            ("unreadable", {}, None, "could not be verified"),
        ]
        for name, changes, log, reason in cases:
            with self.subTest(case=name):
                entry = copy.deepcopy(template)
                provider = self.provider()
                if log is None:
                    del provider[f"{job}/logs"]
                else:
                    provider[f"{job}/logs"] = log
                    entry["ci"]["log_sha256"] = hashlib.sha256(log.encode()).hexdigest()
                entry["ci"].update(changes)
                report, rows = self.entry(f"ci-detail-{name}", evidence={"sim": entry}, provider=provider)
                self.assert_incomplete(report)
                self.assertEqual(rows["sim"]["status"], "blocked")
                self.assertIn(reason, rows["sim"]["reason"])

    def test_ci_receipts_are_attributed_by_step_archive_at_same_second_boundaries(self):
        template = self.native_entry("sim")
        root = f"repos/{self.plan['github_repository']}/actions"
        job = f"{root}/jobs/{template['ci']['job_id']}"
        archive = f"{root}/runs/90/attempts/1/logs"
        passed = self.fixture_job_log("sim", template)
        earlier = passed.replace("12:00:01.1234567Z", "12:00:00.1000000Z")
        later = passed.replace("12:00:01.1234567Z", "12:00:02.9500000Z")
        at_end = passed.replace("12:00:01.1234567Z", "12:00:02.4500000Z")
        failed = passed.replace('"app launched": "passed"', '"app launched": "failed"')
        preceding_failure = earlier.replace('"app launched": "passed"', '"app launched": "failed"')
        cases = [
            ("passing-before", earlier, "", "", False),
            ("passing-after", "", "", later, False),
            ("failing-before-passing-after", preceding_failure, "", later, False),
            ("designated-failure-passing-after", "", failed, later, False),
            ("designated-passes-with-adjacent-receipts", preceding_failure, at_end, later, True),
        ]
        for name, before, designated, after, ready in cases:
            with self.subTest(case=name):
                provider = self.provider()
                job_data = json.loads(provider[job])
                job_data["steps"].insert(0, {
                    "name": "Prepare", "number": 1, "status": "completed", "conclusion": "success",
                    "started_at": "2026-12-11T11:59:55Z", "completed_at": "2026-12-11T12:00:00Z",
                })
                job_data["steps"].append({
                    "name": "Follow up", "number": 3, "status": "completed", "conclusion": "success",
                    "started_at": "2026-12-11T12:00:02Z", "completed_at": "2026-12-11T12:00:04Z",
                })
                provider[job] = json.dumps(job_data)
                provider[archive] = self.fixture_log_archive({
                    "sim/1_Prepare.txt": before,
                    "sim/2_Verify behavior at checked-out SHA.txt": designated,
                    "sim/3_Follow up.txt": after,
                })
                entry = copy.deepcopy(template)
                job_log = before + designated + after
                provider[f"{job}/logs"] = job_log
                entry["ci"]["log_sha256"] = hashlib.sha256(job_log.encode()).hexdigest()
                report, rows = self.entry(f"boundary-{name}", evidence={"sim": entry}, provider=provider)
                if ready:
                    self.assertEqual(report["decision"]["exit_code"], 0)
                    self.assertTrue(rows["sim"]["ci_verified"])
                else:
                    self.assert_incomplete(report)
                    self.assertEqual(rows["sim"]["status"], "blocked")

    def test_ci_receipts_need_an_unambiguous_designated_step_log(self):
        entry = self.native_entry("sim")
        root = f"repos/{self.plan['github_repository']}/actions"
        job = f"{root}/jobs/{entry['ci']['job_id']}"
        archive = f"{root}/runs/90/attempts/1/logs"
        receipt = self.fixture_job_log("sim", entry)
        designated = "sim/2_Verify behavior at checked-out SHA.txt"
        cases = [
            ("archive-unavailable", None, "could not be verified"),
            ("only-flat-log", {"0_sim.txt": receipt}, "unique log"),
            ("different-job", {"other-sim/2_Verify behavior at checked-out SHA.txt": receipt}, "unique log"),
            ("ambiguous-step", {designated: receipt, "sim/2_Duplicate.txt": receipt}, "unique log"),
            ("receipt-in-two-steps", {designated: receipt, "sim/3_Follow up.txt": receipt}, "unique log"),
            ("uncorrelated", {designated: receipt.replace("12:00:01.123", "12:00:01.987")}, "no unique matching"),
        ]
        for name, members, reason in cases:
            with self.subTest(case=name):
                provider = self.provider()
                if members is None:
                    del provider[archive]
                else:
                    provider[archive] = self.fixture_log_archive(members)
                report, rows = self.entry(f"step-log-{name}", evidence={"sim": entry}, provider=provider)
                self.assert_incomplete(report)
                self.assertIn(reason, rows["sim"]["reason"])

        provider = self.provider()
        job_data = json.loads(provider[job])
        job_data["steps"].append(dict(job_data["steps"][0], name="Another step"))
        provider[job] = json.dumps(job_data)
        report, rows = self.entry("duplicate-step-number", evidence={"sim": entry}, provider=provider)
        self.assert_incomplete(report)
        self.assertIn("uniquely identify", rows["sim"]["reason"])

    def test_corrupt_deflate_step_log_produces_incomplete_reports(self):
        entry = self.native_entry("sim")
        provider = self.provider()
        member = "sim/2_Verify behavior at checked-out SHA.txt"
        buffer = BytesIO()
        with ZipFile(buffer, "w", compression=ZIP_DEFLATED) as archive:
            archive.writestr(member, self.fixture_job_log("sim", entry))

        corrupted = bytearray(buffer.getvalue())
        # The single local header has no extra fields. Corrupt the first block type.
        data_offset = 30 + len(member.encode())
        corrupted[data_offset] |= 0b110
        with ZipFile(BytesIO(corrupted)) as archive:
            self.assertEqual(archive.namelist(), [member])
            with self.assertRaises(zlib.error):
                archive.read(member)

        repository = self.plan["github_repository"]
        provider[f"repos/{repository}/actions/runs/90/attempts/1/logs"] = {
            "zip": base64.b64encode(corrupted).decode(),
        }
        report, rows = self.entry("corrupt-deflate", evidence={"sim": entry}, provider=provider)
        self.assert_incomplete(report)
        self.assertEqual(rows["sim"]["status"], "blocked")
        self.assertIn("could not be verified", rows["sim"]["reason"])
        brief = (self.root / "corrupt-deflate" / "approval.md").read_text()
        self.assertIn("### sim · blocked", brief)
        self.assertIn("GitHub Actions metadata or logs could not be verified.", brief)

    def test_release_build_identity_must_match_verified_receipt(self):
        records = self.matching_release()
        for check_id in ("sign", "install"):
            records[check_id]["build"]["build_number"] = "43"
        report, rows = self.entry("release-false-matched-build", evidence=records,
                                  flags=("--target", "internal-release"))
        self.assert_incomplete(report)
        self.assertEqual(rows["sign"]["status"], "blocked")
        self.assertEqual(rows["install"]["status"], "blocked")
        self.assertIn("matching checkout and assertion record", rows["install"]["reason"])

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
