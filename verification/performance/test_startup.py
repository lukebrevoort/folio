"""Falsify the isolated startup receipt. Nothing here measures a device."""
import copy
import json
import subprocess
import sys
import tempfile
import unittest
from pathlib import Path

if __package__:
    from . import startup
else:
    import startup

HERE = Path(__file__).resolve().parent
PLAN = json.loads((HERE / "startup_plan.json").read_text())
SAMPLE = json.loads((HERE / "startup_synthetic.json").read_text())


class StartupReceipt(unittest.TestCase):
    def check_bad(self, data, plan=PLAN):
        with self.assertRaises(ValueError):
            startup.validate(plan, data)

    def mutate(self, index, **changes):
        data = copy.deepcopy(SAMPLE)
        data["observations"][index].update(changes)
        self.check_bad(data)

    def run_cli(self, raw, code):
        with tempfile.TemporaryDirectory() as tmp:
            path = Path(tmp) / "sample.json"
            path.write_text(raw if isinstance(raw, str) else json.dumps(raw))
            proc = subprocess.run([sys.executable, "-B", str(HERE / "startup.py"),
                                   str(HERE / "startup_plan.json"), str(path)],
                                  capture_output=True, text=True)
        self.assertEqual(proc.returncode, code, proc.stderr)
        result = json.loads(proc.stdout)
        self.assertEqual(result["classification"], "synthetic-fixture")
        if code:
            self.assertEqual(result["status"], {2: "rejected", 3: "inconclusive"}[code])
            self.assertTrue(result["reason"])
            self.assertNotIn("intervals_ns", result)
            self.assertNotIn("entry_to_visible_ns", result)
        return result

    def test_exact_split_and_independent_clock_origins(self):
        result = self.run_cli(SAMPLE, 0)
        self.assertEqual(result["status"], "verified")
        self.assertEqual(result["intervals_ns"], {
            "process_entry_to_root_attached": 20000000,
            "root_attached_to_notebook_ready": 15000000,
            "notebook_ready_to_page_ready": 17000000,
            "page_ready_to_drawing_assigned": 13000000,
            "drawing_assigned_to_first_visible_render": 25000000,
        })
        self.assertEqual(result["entry_to_visible_ns"], 90000000)
        for session in SAMPLE["pair"]["sessions"]:
            data = copy.deepcopy(SAMPLE)
            name = session["id"]
            current = next(s for s in data["pair"]["sessions"] if s["id"] == name)
            marks = [m for m in data["observations"] if m["session"] == name]
            if "disk_read" in current:
                marks.append(current["disk_read"])
            for m in marks + current["events"]:
                m["at_ns"] += 2**63
            self.assertEqual(startup.validate(PLAN, data), result)
        data = copy.deepcopy(SAMPLE)
        data["observations"][6]["at_ns"] += 120
        self.assertEqual(startup.validate(PLAN, data)["entry_to_visible_ns"], 90000120)

    def test_every_mark_required_in_order_on_one_session_clock(self):
        for i, row in enumerate(SAMPLE["observations"]):
            with self.subTest(mark=row["event"]):
                self.mutate(i, clock="video")
                self.mutate(i, session="other-launch")
                for t in [True, 1.25, -1, 2**64, None]:
                    self.mutate(i, at_ns=t)
                data = copy.deepcopy(SAMPLE)
                rows = data["observations"]
                rows.pop(i)
                self.check_bad(data)
                rows.insert(i, row)
                rows.insert(i, row)
                self.check_bad(data)
                if i:
                    rows.pop(i)
                    rows[i-1], rows[i] = rows[i], rows[i-1]
                    self.check_bad(data)
                if i >= 2:
                    self.mutate(i, at_ns=SAMPLE["observations"][i-1]["at_ns"])

    def test_wrong_page_visit_revision_and_neighbor_at_each_step(self):
        impostors = dict(notebook=PLAN["neighbor"], page=PLAN["notebook"],
                         root="retired", activation="old", canvas="different", opened_revision=6,
                         archive_sha256="ac" * 32, file_sha256="bc" * 32)
        for i, mark in enumerate(SAMPLE["observations"]):
            for key in impostors.keys() & mark.keys():
                with self.subTest(mark=mark["event"], key=key):
                    self.mutate(i, **{key: impostors[key]})
        for key in ("reader", "writer", "folio_sha", "exact_sha", "build_id",
                    "page", "archive_sha256", "neighbor_file_sha256", "activation"):
            self.check_bad(SAMPLE, dict(PLAN, **{key: "wrong"}))
        self.check_bad(SAMPLE, dict(PLAN, neighbor=PLAN["page"]))

    def test_archive_ready_and_waiting_do_not_establish_ink(self):
        for i in (6, 9, 11):
            for mask in ("0000", "1000", "1111", None):
                self.mutate(i, ink_mask=mask)
            self.mutate(i, signal="timer-expired")
            self.mutate(i, input_enabled=1)
            self.mutate(i, input_enabled=False)
        self.mutate(6, event="wait")
        self.mutate(6, signal="input-ready-and-archive-matched")
        self.mutate(9, frame=6)
        self.mutate(9, ink_mask="1110")
        self.mutate(11, ink_mask="1010")
        self.mutate(11, frame=7)
        data = copy.deepcopy(SAMPLE)
        data["observations"][6].update(ink_mask="0000", at_ns=95000001)
        self.run_cli(data, 2)

    def test_startup_matches_exact_save_and_reopen(self):
        for who, key, value in [
            ("exit", "previous_process_exited", "different"), ("writer", "clock", "video"),
            ("disk", "at_ns", 900), ("disk", "revision", 6), ("disk", "page", PLAN["neighbor"]),
            ("ack", "archive_sha256", "21" * 32), ("ready", "archive_sha256", "df" * 32),
            ("ready", "at_ns", 60000000), ("ready", "at_ns", 99000000),
            ("begin", "at_ns", 1), ("target", "at_ns", 40000000),
            ("capture", "source", "simulator"),
        ]:
            with self.subTest(part=who, field=key):
                data = copy.deepcopy(SAMPLE)
                w, r = data["pair"]["sessions"]
                begin, target, ready = r["events"]
                part = dict(exit=r, writer=w, disk=w["disk_read"], ack=w["events"][-1],
                            ready=ready, begin=begin, target=target, capture=data["pair"]["capture"])
                part[who][key] = value
                self.check_bad(data)
        data = copy.deepcopy(SAMPLE)
        w, r = data["pair"]["sessions"]
        # Even a self-consistent older save cannot redefine the expected fixture.
        for row in [*w["events"], w["disk_read"], *r["events"], *data["observations"]]:
            for key in ("revision", "opened_revision"):
                if key in row:
                    row[key] -= 1
        self.check_bad(data)

    def test_earlier_save_digest_is_optional_but_must_be_well_formed(self):
        data = copy.deepcopy(SAMPLE)
        events = data["pair"]["sessions"][0]["events"]
        earlier = [dict(e, id="prior", at_ns=(1120 + 20 * i) * 1000000)
                   for i, e in enumerate(events)]
        earlier[1]["revision"] = earlier[2]["revision"] = 6
        del earlier[2]["archive_sha256"]
        events[:0] = earlier
        expected = startup.validate(PLAN, SAMPLE)
        self.assertEqual(startup.validate(PLAN, data), expected)
        earlier[2]["archive_sha256"] = "ab" * 32
        self.assertEqual(startup.validate(PLAN, data), expected)
        for digest in [True, [], None, "invalid", "AB" * 32, "0" * 64]:
            with self.subTest(digest=digest):
                earlier[2]["archive_sha256"] = digest
                self.check_bad(data)

    def test_explicit_unavailable_is_inconclusive_never_success(self):
        data = copy.deepcopy(SAMPLE)
        rows = data["observations"]
        marker = dict(event="unavailable", missing="first_visible_render",
                      reason="no-same-clock-pixels", session=PLAN["reader"],
                      at_ns=999999999999, clock="synthetic")
        data["observations"] = rows[:6] + [marker]
        self.run_cli(data, 3)
        marker["reason"] = "waited-long-enough"
        self.run_cli(data, 2)
        marker["reason"] = "no-same-clock-pixels"
        data["observations"] += rows[6:]
        self.check_bad(data)
        data["observations"] = rows[:6]
        self.run_cli(data, 2)

    def test_no_conflicting_lifetimes_or_aliased_visibility(self):
        data = copy.deepcopy(SAMPLE)
        writer, reader = data["pair"]["sessions"]
        reader["disk_read"] = dict(writer["disk_read"], page=PLAN["neighbor"])
        self.check_bad(data)
        del reader["disk_read"]
        writer["previous_process_exited"] = reader["id"]
        self.check_bad(data)
        self.mutate(6, at_ns=reader["events"][-1]["at_ns"])

    def test_wait_is_not_the_observation_and_proof_time_is_excluded(self):
        data = copy.deepcopy(SAMPLE)
        data["observations"] = data["observations"][:6] + [
            dict(event="wait", session=PLAN["reader"], clock="synthetic", at_ns=2**64 - 1)]
        self.run_cli(data, 2)
        data = copy.deepcopy(SAMPLE)
        for row in data["observations"][7:]:
            row["at_ns"] += 10**12
        self.assertEqual(startup.validate(PLAN, data), startup.validate(PLAN, SAMPLE))

    def test_do_not_coerce_or_accept_conflicting_observations(self):
        self.mutate(6, opened_revision=7.0)
        self.mutate(6, frame=True)
        self.mutate(6, elapsed_seconds=25)
        for raw in ['{"pair": {}, "pair": {}}', '[NaN]', 'null', '{']:
            self.run_cli(raw, 2)


if __name__ == "__main__":
    unittest.main()
