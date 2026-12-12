"""Synthetic-only checks of the performance reporter CLI."""

import json
import subprocess
import sys
import tempfile
import unittest
from pathlib import Path

HERE = Path(__file__).resolve().parent
FIXTURE = HERE / "synthetic.json"


class SyntheticPerformanceReporter(unittest.TestCase):
    def fixture(self):
        return json.loads(FIXTURE.read_text())

    def run_trace(self, trace):
        return self.run_raw_trace(json.dumps(trace))

    def run_raw_trace(self, raw):
        with tempfile.TemporaryDirectory() as directory:
            path = Path(directory) / "synthetic.json"
            path.write_text(raw)
            return subprocess.run([sys.executable, str(HERE / "report.py"), str(path)],
                                  capture_output=True, text=True)

    def reported(self, trace):
        completed = self.run_trace(trace)
        self.assertEqual(completed.returncode, 0, completed.stderr)
        return json.loads(completed.stdout)

    def test_fixture_summarizes_completed_trials_and_keeps_raw_data(self):
        fixture = self.fixture()
        report = self.reported(fixture)
        self.assertEqual(report, self.reported(fixture))
        self.assertEqual(report["classification"], "synthetic-fixture")
        self.assertEqual(report["raw"], fixture)
        summary = report["summary"]
        expected = {
            "cold_launch": (3, 160, 240), "open_page": (2, 45, 55), "new_page": (1, 45, 45),
            "stroke_save": (3, 40, 60), "reopen": (0, None, None), "first_visible_ink": (1, 18, 18),
            "memory_sampled_peak": (2, 58 * 2**20, 60 * 2**20),
            "memory_retained_delta": (2, 3 * 2**20, 5 * 2**20),
        }
        for metric, values in expected.items():
            with self.subTest(metric=metric):
                row = summary[metric]
                self.assertEqual((row["n"], row["median"], row["p95"]), values)
        self.assertEqual(summary["stroke_save"]["counts"],
                         {"completed": 3, "failed": 1, "superseded": 1, "unfinished": 1})

    def test_wrong_acknowledgement_does_not_enter_save_latency(self):
        for patch in ({"page": "A"}, {"revision": 99}, {"signal": "input-ready"}):
            with self.subTest(patch=patch):
                fixture = self.fixture()
                events = fixture["sessions"][0]["events"]
                ack = next(event for event in events if event.get("id") == "save-B" and event["event"] == "end")
                ack.update(patch)
                row = self.reported(fixture)["summary"]["stroke_save"]
                self.assertEqual(row["n"], 2)
                self.assertEqual(row["counts"]["failed"], 2)
                self.assertEqual(row["median"], 50)

    def test_nonfinite_json_has_no_report(self):
        placeholder = "NONFINITE_NUMBER"
        for token in ("NaN", "Infinity", "-Infinity", "1e999", "-1e999"):
            for signal in (placeholder, {"observations": [0.5, {"value": placeholder}]}):
                with self.subTest(token=token, nested=isinstance(signal, dict)):
                    fixture = self.fixture()
                    fixture["sessions"][0]["events"][2]["signal"] = signal
                    raw = json.dumps(fixture).replace(json.dumps(placeholder), token)
                    result = self.run_raw_trace(raw)
                    self.assertEqual(result.returncode, 2, result.stderr)
                    self.assertEqual(result.stdout, "")
                    self.assertIn("Invalid performance trace", result.stderr)

    def test_finite_json_doubles_remain_in_raw_events(self):
        for signal in (1.25, {"observations": [0.5, {"value": -0.125}]}):
            with self.subTest(signal=signal):
                fixture = self.fixture()
                fixture["sessions"][0]["events"][2]["signal"] = signal
                report = self.reported(fixture)
                self.assertEqual(report["raw"], fixture)
                launch = report["summary"]["cold_launch"]
                self.assertEqual(launch["counts"]["failed"], 1)
                self.assertEqual(launch["median"], 200.0)

    def test_reopen_requires_the_revision_recorded_before_relaunch(self):
        fixture = self.fixture()
        events = fixture["sessions"][3]["events"]
        for event in events[1:]:
            event["revision"] = 1
        rows = self.reported(fixture)["summary"]
        self.assertEqual(rows["reopen"]["n"], 0)
        self.assertEqual(rows["reopen"]["counts"]["not_measured"], 1)
        self.assertEqual(rows["reopen"]["counts"]["failed"], 1)

    def test_save_ticket_binds_to_only_one_trial_per_session(self):
        fixture = self.fixture()
        events = fixture["sessions"][1]["events"]
        ticket = next(event for event in events
                      if event.get("id") == "refused-write" and event["event"] == "target")
        ticket["revision"] = 2
        result = self.run_trace(fixture)
        self.assertEqual(result.returncode, 2)
        self.assertIn("reused a save ticket", result.stderr)

    def test_memory_needs_the_recorded_quiet_interval(self):
        fixture = self.fixture()
        samples = fixture["sessions"][0]["events"]
        samples[-1]["at_ns"] -= 1
        row = self.reported(fixture)["summary"]["memory_retained_delta"]
        self.assertEqual(row["n"], 1)
        self.assertEqual(row["counts"]["unfinished"], 1)

    def test_simulator_cannot_supply_physical_first_ink(self):
        fixture = self.fixture()
        fixture["capture"]["source"] = "simulator"
        for session in fixture["sessions"]:
            session["clock"] = "monotonic"
        completed = self.run_trace(fixture)
        self.assertEqual(completed.returncode, 2)
        self.assertIn("First visible ink requires", completed.stderr)
        self.assertEqual(completed.stdout, "")

    def test_reversed_clock_is_an_input_error(self):
        fixture = self.fixture()
        fixture["sessions"][0]["events"][2]["at_ns"] = 1
        completed = self.run_trace(fixture)
        self.assertEqual(completed.returncode, 2)
        self.assertIn("nondecreasing", completed.stderr)
        self.assertEqual(completed.stdout, "")


if __name__ == "__main__":
    unittest.main()
