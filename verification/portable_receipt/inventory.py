"""Render a private Linux evidence inventory for human review."""

import argparse
import hashlib
import json
from pathlib import Path
import re
import sys

ROOT = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(ROOT))
from performance.report import build_report, unique_object
from suite_results import test_count

APPLE = dict.fromkeys(("xcode_build", "pencilkit_archive", "simulator_reopen"), "not-run")
FILES = {"exact": "exact.log", "ink": "ink.log", "performance": "performance.json"}
INK = [
    "PASS local reopen preserves both page identities, revisions, and archives",
    "PASS failed page publication has no ghost page on retry or reopen",
    "PASS Exact state payload preserves ordered pages, selection, and pen settings",
    "PASS late callback bytes block navigation until saved",
    "PASS A/B isolation and page-local undo",
    "PASS failed latest write stays pending, rejects stale work, and recovers on retry",
]


def decode(data):
    return json.loads(data, object_pairs_hook=unique_object)


def complete(name, data):
    if name == "performance":
        fixture = decode((ROOT / "performance/synthetic.json").read_bytes())
        return json.dumps(decode(data), sort_keys=True) == json.dumps(build_report(fixture), sort_keys=True)
    log = data.decode()
    if name == "ink":
        return log.splitlines() == INK
    summary = decode((ROOT / "folio.json").read_bytes())["suites"]["exact"]["test_summary"]
    return (test_count(log, summary) is not None
            and "Folio diagnostics: []" in log.splitlines()
            and re.search(r"^[a-f0-9]{64}  .*/folio\.plan$", log, re.M)
            and "Malformed Contract exit status: 1" in log.splitlines()
            and '"id":"syntax-expected-name"' in log
            and '"id":"analyze-ambient-api"' not in log
            and all("Parsed native test: " + path.name in log.splitlines()
                    for path in (ROOT.parent / "tests/native").glob("*.test.contract")))


def inspect(directory, name, row, expected):
    result = {"file": FILES[name], "issues": []}
    issues = result["issues"]
    if not isinstance(row, dict):
        issues.append("missing or invalid record")
        return result
    for key, value in expected.items():
        if row.get(key) != value:
            issues.append("stale run" if key == "run" else "wrong " + key)
    code = row.get("exit")
    if type(code) is not int or not 0 <= code <= 255:
        issues.append("invalid exit")
    else:
        result["exit"] = code
        if code:
            issues.append("producer error")
    path = directory / FILES[name]
    if path.is_symlink() or not path.is_file():
        issues.append("missing or nonregular output")
        return result
    try:
        data = path.read_bytes()
        result["sha256"] = hashlib.sha256(data).hexdigest()
        if result["sha256"] != row.get("sha256"):
            issues.append("digest mismatch")
        if not complete(name, data):
            issues.append("incomplete output")
    except (OSError, ValueError):
        issues.append("unreadable or malformed output")
    return result


def render(directory, expected):
    issues = []
    try:
        manifest = decode((directory / "manifest.json").read_bytes())
    except (OSError, ValueError):
        manifest = None
    if not isinstance(manifest, dict):
        issues.append("missing or malformed manifest")
        manifest = {}
    if type(manifest.get("schema")) is not int or manifest["schema"] != 1:
        issues.append("invalid schema")
    if manifest.get("apple") != APPLE:
        issues.append("invalid Apple declaration")
    rows = manifest.get("portable")
    if not isinstance(rows, dict) or set(rows) != set(FILES):
        issues.append("unexpected or missing portable records")
    if not isinstance(rows, dict):
        rows = {}
    portable = {name: inspect(directory, name, rows.get(name), expected) for name in FILES}
    return {"purpose": "human review only", "expected": expected, "issues": issues,
            "portable": portable, "apple": APPLE, "native_verified": False}


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("directory", type=Path)
    parser.add_argument("--commit", required=True)
    parser.add_argument("--tree", required=True)
    parser.add_argument("--run", required=True)
    args = parser.parse_args()
    if not all(re.fullmatch("[0-9a-f]{40}", sha) for sha in (args.commit, args.tree)):
        parser.error("use full Git object IDs")
    if not args.run.strip():
        parser.error("supply the expected run ID")
    expected = {"commit": args.commit, "tree": args.tree, "run": args.run}
    print(json.dumps(render(args.directory, expected), indent=2, sort_keys=True))


if __name__ == "__main__":
    main()
