#!/usr/bin/env python3
"""Validate one synthetic startup receipt against an independent workload plan."""
import argparse
import json
import re
import sys
from pathlib import Path
from uuid import UUID

if __package__:
    from . import report
else:
    import report

check = report.require
LABEL = "synthetic-fixture"


def check_digest(value, key):
    check(isinstance(value, str) and re.fullmatch("[0-9a-f]{64}", value)
          and len(set(value)) > 1, f"Invalid {key}.")


def check_plan(plan):
    report.fields(plan, {"folio_sha", "exact_sha", "build_id", "writer", "reader", "notebook",
                         "page", "revision", "archive_sha256", "neighbor", "neighbor_file_sha256",
                         "root", "activation", "canvas"})
    for key, value in plan.items():
        if key != "revision":
            check(report.text(value) and value == value.strip(), f"Invalid plan {key}.")
    ids = [plan[k] for k in ("notebook", "page", "neighbor")]
    check(len(set(ids)) == 3 and all(str(UUID(s)) == s and UUID(s).int for s in ids),
          "Expected three distinct canonical UUIDs.")
    check(report.integer(plan["revision"]) and plan["revision"] > 0, "Invalid saved revision.")
    check(plan["writer"] != plan["reader"], "Expected distinct process instances.")
    for key in ("archive_sha256", "neighbor_file_sha256"):
        check_digest(plan[key], key)


def check_pair(plan, pair):
    # Retain the existing writer acknowledgement, independent disk read and cold-exit rules.
    result = report.build_report(pair)
    capture = pair["capture"]
    check(result["classification"] == LABEL and len(pair["sessions"]) == 2,
          "Expected a synthetic writer and reader.")
    writer, reader = pair["sessions"]
    report.fields(writer, {"id", "clock", "events", "disk_read"})
    report.fields(reader, {"id", "clock", "events", "previous_process_exited"})
    check(capture["folio_sha"] == plan["folio_sha"] and capture["exact_sha"] == plan["exact_sha"]
          and capture["build"] == {"identifier": plan["build_id"], "configuration": "fixture"}
          and capture["workload"] == "saved-page-selective-erase-undo", "Unexpected cohort.")
    check(writer["id"] == plan["writer"] and reader["id"] == plan["reader"]
          and len(reader["events"]) == 3 and result["summary"]["reopen"]["n"] == 1,
          "Need one complete, matched cold reopen in the planned reader.")
    check(all(t["metric"] == "stroke_save" and t["status"] == "completed"
              for t in result["trials"] if t["session"] == writer["id"])
          and all(e.get("page") == plan["page"] for e in writer["events"]),
          "Expected only completed target saves before exit.")
    for event in writer["events"]:
        if "archive_sha256" in event:
            check_digest(event["archive_sha256"], "save archive digest")
    check(all(writer["disk_read"][k] == plan[k] for k in ("page", "revision", "archive_sha256")),
          "Stored save differs from the independent plan.")
    return writer["events"][0]["at_ns"], [e["at_ns"] for e in reader["events"]]


def sequence(plan):
    book = {"notebook": plan["notebook"]}
    neighbor = dict(book, page=plan["neighbor"], file_sha256=plan["neighbor_file_sha256"])
    root = {"root": plan["root"]}
    page = dict(book, **root, page=plan["page"], opened_revision=plan["revision"],
                activation=plan["activation"])
    canvas = dict(page, canvas=plan["canvas"])
    pixels = dict(canvas, signal="presented-pixels", input_enabled=True)
    digest = plan["archive_sha256"]
    # Regions in this fixture: prior mark, new left mark, new right mark, clear paper.
    return [
        ("neighbor_before", neighbor),
        ("process_entry", {}),
        ("root_attached", root),
        ("notebook_ready", dict(book, **root)),
        ("page_ready", dict(page, archive_sha256=digest)),
        ("drawing_assigned", dict(canvas, archive_sha256=digest)),
        ("first_visible_render", dict(pixels, ink_mask="1110", archive_sha256=digest)),
        ("neighbor_at_reopen", neighbor),
        ("erase_left", canvas),
        ("erased_render", dict(pixels, ink_mask="1010")),
        ("undo", canvas),
        ("restored_render", dict(pixels, ink_mask="1110")),
        ("neighbor_after", neighbor),
    ]


def validate(plan, receipt):
    check_plan(plan)
    report.fields(receipt, {"pair", "observations"})
    before_save, (entry, target, ready) = check_pair(plan, receipt["pair"])
    rows = receipt["observations"]
    steps = sequence(plan)
    check(isinstance(rows, list) and len(rows) <= len(steps), "Unexpected observations.")
    times = {}
    previous, frame = -1, 0
    for i, (name, evidence) in enumerate(steps):
        check(i < len(rows) and isinstance(rows[i], dict), f"Missing {name}.")
        row = rows[i]
        at = row.get("at_ns")
        session = plan["writer"] if i == 0 else plan["reader"]
        check(report.integer(at) and row.get("clock") == "synthetic"
              and row.get("session") == session, f"Wrong time or clock at {name}.")
        if i == 0:
            check(at < before_save, "Need neighbor baseline before the save.")
        else:
            check(at > previous, f"Reordered time at {name}.")
            previous = at
        if name == "first_visible_render":
            check(times["process_entry"] == entry and times["page_ready"] == target
                  and times["drawing_assigned"] < ready < at,
                  "Startup does not match reopen begin, target and input readiness.")
            if row.get("event") == "unavailable":
                report.fields(row, {"event", "session", "clock", "at_ns", "missing", "reason"})
                check(i + 1 == len(rows) and row["missing"] == name
                      and row["reason"] == "no-same-clock-pixels", "Invalid evidence gap.")
                return dict(classification=LABEL, status="inconclusive", reason=row["reason"])
        expected = dict(evidence, event=name)
        if "ink_mask" in evidence:
            current = row.get("frame")
            check(report.integer(current) and current > frame, f"Stale frame at {name}.")
            frame = current
            expected["frame"] = current
        report.fields(row, set(expected) | {"session", "clock", "at_ns"})
        for key, value in expected.items():
            check(type(row[key]) is type(value) and row[key] == value,
                  f"Wrong {key} at {name}.")
        if i > 0 and "first_visible_render" not in times:
            times[name] = at

    # All selected points are from the same reader. Exclude post-render proof work.
    names = list(times)
    intervals = {f"{a}_to_{b}": times[b] - times[a] for a, b in zip(names, names[1:])}
    return dict(classification=LABEL, status="verified", reader=plan["reader"],
                notebook=plan["notebook"], page=plan["page"], revision=plan["revision"],
                intervals_ns=intervals, entry_to_visible_ns=times["first_visible_render"] - entry)


def read(path):
    return json.loads(path.read_bytes(), object_pairs_hook=report.unique_object,
                      parse_float=report.finite_float, parse_constant=report.reject_constant)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("plan", type=Path)
    parser.add_argument("receipt", type=Path)
    args = parser.parse_args()
    try:
        result = validate(read(args.plan), read(args.receipt))
    except (KeyError, OSError, TypeError, ValueError, RecursionError) as error:
        result = dict(classification=LABEL, status="rejected", reason=str(error))
    print(json.dumps(result, indent=2, allow_nan=False))
    return {"verified": 0, "rejected": 2, "inconclusive": 3}[result["status"]]


if __name__ == "__main__":
    sys.exit(main())
