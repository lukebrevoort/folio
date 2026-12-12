"""Exercise the CLI with invented events only."""
import json
import subprocess
import sys
import tempfile
import unittest
from pathlib import Path

HERE = Path(__file__).resolve().parent
INK = "ab" * 32


def pair():
    raw = json.loads((HERE / "synthetic.json").read_text())
    writer, reader = raw["sessions"][1], raw["sessions"][3]
    raw["sessions"] = [writer, reader]
    writer["events"] = [e for e in writer["events"] if e.get("id") == "save-B"]
    writer["events"][-1]["archive_sha256"] = INK
    writer["disk_read"] = dict(page="B", revision=2, archive_sha256=INK, at_ns=310000000)
    reader["previous_process_exited"] = writer["id"]
    reader["events"][-1]["archive_sha256"] = INK
    return raw


class ReopenProof(unittest.TestCase):
    def run_report(self, raw):
        with tempfile.TemporaryDirectory() as tmp:
            path = Path(tmp) / "pair.json"
            path.write_text(json.dumps(raw))
            cli = subprocess.run([sys.executable, str(HERE / "report.py"), str(path)],
                                 capture_output=True, text=True)
        self.assertEqual(cli.returncode, 0, cli.stderr)
        report = json.loads(cli.stdout)
        self.assertEqual(report["raw"], raw)
        return report

    def withheld(self, raw):
        report = self.run_report(raw)
        row = report["summary"]["reopen"]
        self.assertEqual(row["n"], 0)
        self.assertIsNone(row["median"])
        self.assertIsNone(row["p95"])
        self.assertEqual(row["counts"]["not_measured"], 1)
        trial = next(t for t in report["trials"] if t["metric"] == "reopen")
        self.assertTrue(trial["reason"])
        self.assertNotIn("value_ns", trial)

    def test_legacy_self_consistent_stale_reopen(self):
        raw = pair()
        writer, reader = raw["sessions"]
        del writer["disk_read"], reader["previous_process_exited"]
        for session in (writer, reader):
            del session["events"][-1]["archive_sha256"]
        for event in reader["events"]:
            event["revision"] = 1
        self.withheld(raw)

    def test_latest_ack_disk_and_new_process_agree(self):
        raw = pair()
        writer = raw["sessions"][0]
        earlier = [dict(e, id="prior", at_ns=e["at_ns"] - 100000000) for e in writer["events"]]
        earlier[1]["revision"] = earlier[2]["revision"] = 1
        earlier[2]["archive_sha256"] = "cd" * 32
        writer["events"][:0] = earlier
        report = self.run_report(raw)
        self.assertEqual(report["classification"], "synthetic-fixture")
        self.assertEqual(report["summary"]["stroke_save"]["n"], 2)
        self.assertEqual(report["summary"]["reopen"]["n"], 1)
        self.assertEqual(report["summary"]["reopen"]["median"], 180)

    def test_evidence_must_be_complete_and_bound(self):
        for part, key, value in [
            ("writer", "disk_read", None), ("reader", "previous_process_exited", None),
            ("reader", "previous_process_exited", "unrelated"),
            ("disk", "revision", 1), ("disk", "revision", 2.0), ("disk", "page", "A"),
            ("disk", "at_ns", 300000000), ("disk", "archive_sha256", "cd" * 32),
            ("ack", "archive_sha256", None), ("restored", "archive_sha256", None),
            ("ack", "archive_sha256", "cd" * 32), ("restored", "archive_sha256", "cd" * 32),
            ("ack", "signal", "queued"), ("ack", "revision", 1),
            ("restored", "at_ns", 90000000),
        ]:
            with self.subTest(part=part, key=key, value=value):
                raw = pair()
                writer, reader = raw["sessions"]
                row = dict(writer=writer, reader=reader, disk=writer["disk_read"],
                           ack=writer["events"][-1], restored=reader["events"][-1])[part]
                if value is None:
                    del row[key]
                else:
                    row[key] = value
                self.withheld(raw)

    def test_later_write_prevents_using_earlier_ack(self):
        for status in ("completed", "failed", "superseded", "unfinished"):
            with self.subTest(status=status):
                raw = pair()
                writer = raw["sessions"][0]
                events = writer["events"]
                events.append(dict(events[0], id="later", at_ns=301000000))
                events.append(dict(events[1], id="later", at_ns=302000000, revision=3))
                if status == "completed":
                    events.append(dict(events[2], id="later", at_ns=303000000, revision=3))
                elif status != "unfinished":
                    events.append(dict(event="end", id="later", at_ns=303000000,
                                       status=status, reason="fixture"))
                self.withheld(raw)

    def test_consistent_rollback_to_older_ticket(self):
        raw = pair()
        writer, reader = raw["sessions"]
        events = writer["events"]
        events.extend([dict(e, id="newer", at_ns=e["at_ns"] + 100000000) for e in events])
        events[-2]["revision"] = events[-1]["revision"] = 3
        writer["disk_read"]["at_ns"] = 410000000
        self.withheld(raw)
        for e in events[:3]:
            if "revision" in e:
                e["revision"] = 4
        for e in reader["events"]:
            e["revision"] = 3
        writer["disk_read"]["revision"] = 3
        self.withheld(raw)

    def test_equal_placeholder_digests_are_insufficient(self):
        raw = pair()
        writer, reader = raw["sessions"]
        for e in (writer["events"][-1], writer["disk_read"], reader["events"][-1]):
            e["archive_sha256"] = "placeholder"
        self.withheld(raw)

    def test_later_save_relevance_uses_every_observed_page(self):
        # P revision 7 is independently confirmed on disk and on cold reopen.
        # Only the subsequent save's begin, ticket and acknowledgement vary.
        for pages in ("QPP", "QQP", "QPQ", "PPP", "PQQ", "PPQ", "PQP",
                      "P", "PQ", "QP", "PP", "QQQ", "Q", "QQ"):
            with self.subTest(pages=pages):
                raw = pair()
                writer, reader = raw["sessions"]
                events = writer["events"]
                for event in [*events, writer["disk_read"], *reader["events"]]:
                    event["page"] = "P"
                    if "revision" in event:
                        event["revision"] = 7
                for index, page in enumerate(pages):
                    later = dict(events[index], id="later", page=page,
                                 at_ns=301000000 + index * 1000000)
                    if "revision" in later:
                        later["revision"] = 8
                    if later["event"] == "end":
                        later["archive_sha256"] = "cd" * 32
                    events.append(later)
                if "P" in pages:
                    self.withheld(raw)
                else:
                    self.assertEqual(self.run_report(raw)["summary"]["reopen"]["n"], 1)

    def test_conflicting_ticket_or_ack_without_a_full_save(self):
        for status in ("failed", "superseded", "completed"):
            with self.subTest(status=status):
                raw = pair()
                events = raw["sessions"][0]["events"]
                events.append(dict(events[0], id="later", page="Q", at_ns=301000000))
                if status == "completed":
                    # A claimed acknowledgement for B without a target.
                    events.append(dict(events[2], id="later", revision=3, at_ns=303000000))
                else:
                    events.append(dict(events[1], id="later", revision=3, at_ns=302000000))
                    events.append(dict(event="end", id="later", at_ns=303000000,
                                       status=status, reason="fixture"))
                self.withheld(raw)
