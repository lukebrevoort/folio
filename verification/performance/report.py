#!/usr/bin/env python3
"""Summarize a Folio performance capture and preserve its raw events."""

import argparse
import json
import re
import statistics
import sys
from math import isfinite
from pathlib import Path

LATENCIES = {
    "cold_launch": "input-ready",
    "open_page": "input-ready",
    "new_page": "input-ready",
    "stroke_save": "atomic-write-ack",
    "reopen": "input-ready-and-archive-matched",
    "first_visible_ink": "visible-frame",
}
TERMINAL = ("completed", "failed", "superseded")
OUTCOMES = (*TERMINAL, "unfinished")
IDENTITY = {"page", "revision"}


def require(condition, message):
    if not condition:
        raise ValueError(message)


def fields(value, required, optional=()):
    require(isinstance(value, dict), "Expected an object.")
    require(set(required) <= value.keys() <= set(required) | set(optional),
            f"Expected fields {', '.join(sorted(required))}. Optional fields: {', '.join(sorted(optional)) or 'none'}.")


def text(value):
    return isinstance(value, str) and bool(value.strip())


def integer(value):
    return type(value) is int and 0 <= value < 2**64


def unique_object(pairs):
    result = {}
    for key, value in pairs:
        require(key not in result, f"Duplicate JSON field {key!r}.")
        result[key] = value
    return result


def reject_constant(token):
    raise ValueError(f"Nonfinite JSON number {token!r}.")


def finite_float(token):
    value = float(token)
    require(isfinite(value), f"JSON number {token!r} is outside the finite floating-point range.")
    return value


def validate_identity(event):
    if "page" in event:
        require(text(event["page"]), "Page ID must be nonempty.")
    if "revision" in event:
        require(integer(event["revision"]), "Revision must be an unsigned 64-bit integer.")


def validate_capture(capture):
    fields(capture, {"source", "folio_sha", "exact_sha", "device", "os", "build", "workload"}, {"memory"})
    require(capture["source"] in ("synthetic", "simulator", "physical"), "Unknown capture source.")
    for key in ("folio_sha", "exact_sha"):
        require(isinstance(capture[key], str) and re.fullmatch(r"[a-f0-9]{40}", capture[key]),
                f"{key} must be a full 40-character SHA.")
    for key in ("device", "os", "workload"):
        require(text(capture[key]), f"{key} must be nonempty.")
    fields(capture["build"], {"identifier", "configuration"})
    require(all(map(text, capture["build"].values())), "Build identifier and configuration are required.")
    if "memory" in capture:
        memory = capture["memory"]
        fields(memory, {"basis", "sample_interval_ms", "settle_ms"})
        require(text(memory["basis"]), "Memory accounting basis is required.")
        require(all(integer(memory[key]) and memory[key] > 0 for key in ("sample_interval_ms", "settle_ms")),
                "Memory sample and settle intervals must be positive integer milliseconds.")


def begin_trial(event, context, clock, source):
    metric = event["metric"]
    require(metric in LATENCIES, "Unknown latency metric.")
    base = {"event", "id", "at_ns", "metric"}
    identity = set()
    if metric != "cold_launch":
        identity.add("page")
    if metric == "reopen":
        identity.add("revision")
    fields(event, base | identity)
    validate_identity(event)
    if metric == "first_visible_ink":
        require((source, clock) in (("synthetic", "synthetic"), ("physical", "video")),
                "First visible ink requires a physical video trace or an explicitly synthetic fixture.")
    else:
        require(clock != "video", "App timings require the app monotonic clock.")
    require(event["id"] not in context, "Duplicate trial ID.")
    context[event["id"]] = {"begin": event}


def target_trial(event, trial):
    fields(event, {"event", "id", "at_ns"} | IDENTITY)
    validate_identity(event)
    require(trial["begin"]["metric"] != "first_visible_ink" and "target" not in trial,
            "Unexpected or duplicate trial target.")
    trial["target"] = event


def end_trial(event, trial):
    status = event["status"]
    require(status in TERMINAL, "Unknown completion status.")
    base = {"event", "id", "at_ns", "status"}
    metric = trial["begin"]["metric"]
    if status == "completed":
        identity = {"page"} if metric == "first_visible_ink" else IDENTITY
        fields(event, base | identity | {"signal"})
    else:
        fields(event, base | {"reason"})
        require(text(event["reason"]), "An unsuccessful trial needs a reason.")
    validate_identity(event)
    trial["end"] = event


def latency_trial(session_id, trial_id, trial):
    begin = trial["begin"]
    metric = begin["metric"]
    result = {"session": session_id, "id": trial_id, "metric": metric, "status": "unfinished",
              "reason": "No terminal event was recorded."}
    end = trial.get("end")
    if end is None:
        return result
    result.update(status=end["status"], reason=end.get("reason"))
    if result["status"] != "completed":
        return result

    target = trial.get("target")
    if end["signal"] != LATENCIES[metric]:
        problem = "Completion signal does not establish the metric endpoint."
    elif metric == "first_visible_ink":
        problem = None if end["page"] == begin["page"] else "Visible frame is for another page."
    elif not target or any(end[key] != target[key] for key in IDENTITY):
        problem = "Completion does not match the bound page and revision."
    elif metric == "new_page" and (target["page"] == begin["page"] or target["revision"] != 0):
        problem = "Creation did not bind a new blank page."
    elif metric in ("open_page", "stroke_save", "reopen") and target["page"] != begin["page"]:
        problem = "Target page does not match the initiating event."
    elif metric == "reopen" and target["revision"] != begin["revision"]:
        problem = "Reopen did not restore the expected saved revision."
    elif metric == "stroke_save" and target["revision"] == 0:
        problem = "Save acknowledgement is for an initial revision, rather than an edit."
    else:
        problem = None
    if problem:
        result.update(status="failed", reason=problem)
    else:
        result["value_ns"] = end["at_ns"] - begin["at_ns"]
    return result


def memory_results(session_id, samples, metadata):
    metrics = ("memory_sampled_peak", "memory_retained_delta")
    if not samples:
        return []
    phases = [sample["phase"] for sample in samples]
    values = [sample["bytes"] for sample in samples]
    reason = None
    if len(phases) < 3 or phases != ["baseline", *(["active"] * (len(phases) - 2)), "settled"]:
        reason = "Need one baseline, active samples, and one settled sample in that order."
    elif samples[-1]["at_ns"] - samples[-2]["at_ns"] < metadata["settle_ms"] * 1_000_000:
        reason = "The settled sample was taken before the quiet interval elapsed."
    if reason:
        return [
            {"session": session_id, "metric": metric, "status": "unfinished", "reason": reason}
            for metric in metrics
        ]
    return [
        {"session": session_id, "metric": metric, "status": "completed", "value_bytes": value}
        for metric, value in zip(metrics, (max(values), values[-1] - values[0]))
    ]


def process_session(session, capture):
    fields(session, {"id", "clock", "events"})
    clock = session["clock"]
    clocks = {"synthetic": ("synthetic",), "simulator": ("monotonic",), "physical": ("monotonic", "video")}
    require(text(session["id"]) and clock in clocks[capture["source"]],
            "Session ID or clock is invalid for this capture source.")
    require(isinstance(session["events"], list), "A session needs an event list.")
    trials = {}
    samples = []
    previous = 0
    for number, event in enumerate(session["events"], start=1):
        try:
            at_ns = event["at_ns"]
            require(integer(at_ns) and at_ns >= previous, "Event time must be a nondecreasing integer in nanoseconds.")
            previous = at_ns
            kind = event["event"]
            if kind == "memory":
                fields(event, {"event", "at_ns", "phase", "bytes"})
                require(clock != "video" and "memory" in capture, "Memory sampling requires an app clock and capture metadata.")
                require(event["phase"] in ("baseline", "active", "settled") and integer(event["bytes"]),
                        "Memory samples need a recognized phase and byte count.")
                samples.append(event)
                continue
            require(kind in ("begin", "target", "end") and text(event["id"]), "Unknown event type or empty trial ID.")
            if kind == "begin":
                begin_trial(event, trials, clock, capture["source"])
            else:
                trial = trials.get(event["id"])
                require(trial is not None and "end" not in trial, "Event has no open trial.")
                if kind == "target":
                    target_trial(event, trial)
                else:
                    end_trial(event, trial)
        except (KeyError, TypeError, ValueError) as error:
            raise ValueError(f"Session {session['id']!r}, event {number}: {error}") from error
    save_tickets = [
        (trial["target"]["page"], trial["target"]["revision"])
        for trial in trials.values() if trial["begin"]["metric"] == "stroke_save" and "target" in trial
    ]
    require(len(save_tickets) == len(set(save_tickets)), f"Session {session['id']!r} reused a save ticket.")
    return [
        *(latency_trial(session["id"], trial_id, trial) for trial_id, trial in trials.items()),
        *memory_results(session["id"], samples, capture.get("memory")),
    ]


def summarize(trials):
    summary = {}
    for metric in (*LATENCIES, "memory_sampled_peak", "memory_retained_delta"):
        latency = metric in LATENCIES
        unit, field = ("ms", "value_ns") if latency else ("bytes", "value_bytes")
        rows = [row for row in trials if row["metric"] == metric]
        values = sorted(row[field] for row in rows if row["status"] == "completed")
        n = len(values)
        median = statistics.median(values) if n else None
        p95 = values[(95 * n + 99) // 100 - 1] if n else None
        if latency and n:
            median /= 1_000_000
            p95 /= 1_000_000
        summary[metric] = {
            "unit": unit,
            "counts": {status: sum(row["status"] == status for row in rows) for status in OUTCOMES},
            "n": n,
            "median": median,
            "p95": p95,
        }
    return summary


def build_report(raw):
    fields(raw, {"schema", "capture", "sessions"})
    require(type(raw["schema"]) is int and raw["schema"] == 1, "Expected performance trace schema 1.")
    capture = raw["capture"]
    validate_capture(capture)
    require(isinstance(raw["sessions"], list) and raw["sessions"], "At least one session is required.")
    trials = []
    session_ids = set()
    for session in raw["sessions"]:
        trials.extend(process_session(session, capture))
        require(session["id"] not in session_ids, "Duplicate session ID.")
        session_ids.add(session["id"])
    return {
        "schema": 1,
        "classification": "synthetic-fixture" if capture["source"] == "synthetic" else capture["source"],
        "summary": summarize(trials),
        "trials": trials,
        "raw": raw,
    }


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("trace", type=Path, help="JSON trace from one capture cohort.")
    args = parser.parse_args()
    try:
        raw = json.loads(args.trace.read_bytes(), object_pairs_hook=unique_object,
                         parse_constant=reject_constant, parse_float=finite_float)
        report_json = json.dumps(build_report(raw), sort_keys=True, indent=2, allow_nan=False)
    except (KeyError, OSError, TypeError, ValueError) as error:
        print(f"Invalid performance trace: {error}", file=sys.stderr)
        return 2
    print(report_json)
    return 0


if __name__ == "__main__":
    sys.exit(main())
