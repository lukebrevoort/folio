#!/usr/bin/env python3
"""Run a verification plan and render local approval evidence."""

import argparse
import hashlib
import json
import os
import platform
import re
import shlex
import shutil
import subprocess
import sys
from pathlib import Path
from urllib.parse import quote, urlsplit

HERE = Path(__file__).resolve().parent
SHA = re.compile(r"[0-9a-f]{40}")
LANES = ("Portable", "iPad Simulator", "Real Pencil/iPad", "TestFlight signing/install")
OUTCOMES = ("passed", "failed", "blocked", "not run")


def execute(command, cwd, timeout=30, env=None):
    return subprocess.run(
        command, cwd=cwd, env=env, timeout=timeout, stdin=subprocess.DEVNULL,
        stdout=subprocess.PIPE, stderr=subprocess.STDOUT, text=True, errors="replace",
    )


def git(cwd, *args):
    completed = execute(["git", "-C", str(cwd), *args], cwd)
    if completed.returncode:
        raise ValueError(completed.stdout.strip() or "Git could not inspect the checkout.")
    return completed.stdout.strip()


def checkout_problem(path, expected, *, allow_ignored=False):
    head = git(path, "rev-parse", "--verify", "HEAD")
    if head != expected:
        return f"Checkout HEAD is {head}; expected {expected}."
    ignored = [] if allow_ignored else ["--ignored=matching"]
    if git(path, "status", "--porcelain", "--untracked-files=all", *ignored):
        return "Checkout contains local files or changes. Use a clean checkout."
    return None


def is_text(value):
    return isinstance(value, str) and bool(value.strip())


def validate_plan(plan):
    if not isinstance(plan, dict):
        raise ValueError("Plan must be a JSON object.")
    lanes = plan.get("lanes", LANES)
    if not isinstance(lanes, (list, tuple)) or not lanes or not all(map(is_text, lanes)) or len(lanes) != len(set(lanes)):
        raise ValueError("Plan lanes must be distinct names.")
    ids = set()
    for check in plan["checks"]:
        check_id = check["id"]
        if not is_text(check_id) or check_id in ids:
            raise ValueError("Plan check IDs must be distinct names.")
        ids.add(check_id)
        if check["lane"] not in lanes or check["required"] not in ("merge", "internal-release", "optional"):
            raise ValueError(f"{check_id}: invalid plan lane or decision requirement.")
        if "suite" in check and check["suite"] not in plan["suites"]:
            raise ValueError(f"{check_id}: unknown suite.")


def read_evidence(path, checks, target):
    if not path:
        return {}
    path = path.resolve(strict=True)
    data = json.loads(path.read_text())
    if not isinstance(data, dict) or set(data) != {"schema", "checks"} or data["schema"] != 1:
        raise ValueError("Evidence must contain schema 1 and a checks object.")
    entries = data["checks"]
    allowed = {check["id"] for check in checks if "suite" not in check}
    if not isinstance(entries, dict) or entries.keys() - allowed:
        raise ValueError("Evidence includes an unknown or automated check ID.")
    for check_id, entry in entries.items():
        required = {"sha", "status", "environment", "observed", "reason", "steps", "artifacts"}
        if not isinstance(entry, dict) or set(entry) != required:
            raise ValueError(f"{check_id}: evidence fields must be {', '.join(sorted(required))}.")
        if entry["status"] not in OUTCOMES or not isinstance(entry["reason"], str):
            raise ValueError(f"{check_id}: invalid status or reason.")
        if entry["status"] != "passed" and not is_text(entry["reason"]):
            raise ValueError(f"{check_id}: provide a reason for {entry['status']}.")
        if not isinstance(entry["steps"], list) or not all(map(is_text, entry["steps"])):
            raise ValueError(f"{check_id}: steps must be a list of text entries.")
        for field in ("environment", "observed"):
            if not isinstance(entry[field], str):
                raise ValueError(f"{check_id}: {field} must be text.")
        if not isinstance(entry["artifacts"], list):
            raise ValueError(f"{check_id}: artifacts must be a list.")
        for artifact in entry["artifacts"]:
            if (not isinstance(artifact, dict) or set(artifact) != {"label", "location"}
                    or not all(map(is_text, artifact.values()))):
                raise ValueError(f"{check_id}: each artifact needs a label and location.")
            location = artifact["location"]
            parsed = urlsplit(location)
            if parsed.scheme == "https" and parsed.netloc:
                continue
            if parsed.scheme or parsed.netloc:
                raise ValueError(f"{check_id}: artifacts must be local files or HTTPS links.")
            artifact["location"] = str((path.parent / location).resolve(strict=True))
            if not Path(artifact["location"]).is_file():
                raise ValueError(f"{check_id}: local artifacts must be files.")
        ran = entry["status"] in ("passed", "failed")
        sha = entry["sha"]
        if (sha is not None and (not isinstance(sha, str) or not SHA.fullmatch(sha))) or (ran and not sha):
            raise ValueError(f"{check_id}: observed evidence requires a full source SHA.")
        if ran and not (
            entry["steps"] and entry["artifacts"] and is_text(entry["environment"])
            and is_text(entry["observed"])
        ):
            raise ValueError(f"{check_id}: provide actual steps, environment, observation and an artifact.")
        if sha and sha != target:
            entry["reason"] = f"Evidence is for {sha}; the candidate is {target}."
            entry["status"] = "blocked"
    return entries


def run_suite(name, suite, candidate, output, results):
    env = os.environ.copy()
    env["EXACT_FEEDBACK"] = "0"
    chrome = env.get("CHROME") or shutil.which("chromium") or shutil.which("google-chrome")
    if chrome:
        env["CHROME"] = chrome
    command = [part.replace("{harness}", str(HERE)) for part in suite["command"]]
    result = {"command": command, "environment": {}, "exit_code": None, "artifacts": []}

    def incomplete(status, reason):
        return dict(result, status=status, reason=reason), ""

    missing = [path for path in suite.get("paths", []) if not (candidate / path).is_file()]
    if missing:
        return incomplete("not run", f"Candidate lacks {', '.join(missing)}.")
    for tool, probe in suite.get("tools", {}).items():
        version_command = [part.replace("{chrome}", chrome or "") for part in probe["command"]]
        try:
            version = execute(version_command, candidate, env=env)
        except (OSError, subprocess.TimeoutExpired):
            return incomplete("blocked", f"Cannot run the {tool} version command.")
        observed = version.stdout.strip()
        result["environment"][tool] = observed
        prefix = probe.get("prefix")
        if version.returncode or (prefix and observed != prefix and not observed.startswith(prefix + " ")):
            return incomplete("blocked", f"{tool} is unavailable or does not match the plan pin.")
    if "checkout" in suite:
        pin = suite["checkout"]
        value = env.get(pin["variable"])
        if not value:
            return incomplete("blocked", f"Set {pin['variable']} to a clean checkout of {pin['sha']}.")
        try:
            dependency = Path(value).resolve(strict=True)
            problem = checkout_problem(dependency, pin["sha"], allow_ignored=True)
        except (ValueError, OSError, subprocess.TimeoutExpired) as error:
            return incomplete("blocked", f"Cannot verify {pin['variable']}: {error}")
        if problem:
            return incomplete("blocked", f"{pin['variable']}: {problem}")
        env[pin["variable"]] = str(dependency)
        result["environment"][pin["variable"]] = str(dependency)
        result["environment"][f"{pin['variable']} SHA"] = pin["sha"]
    dependency = suite.get("after")
    if dependency and results[dependency][0]["status"] != "passed":
        return incomplete("blocked", f"Needs the {dependency} suite to prepare its dependencies.")

    filename = f"{name}.log"
    try:
        completed = execute(command, candidate, timeout=1800, env=env)
        log = completed.stdout
        result["exit_code"] = completed.returncode
        status = "passed" if completed.returncode == 0 else "failed"
        reason = "" if status == "passed" else f"Command returned {completed.returncode}; see the log."
    except OSError as error:
        return incomplete("blocked", f"Cannot start the check: {error}")
    except subprocess.TimeoutExpired as error:
        log = (error.stdout or b"").decode(errors="replace")
        status, reason = "blocked", "Command exceeded the 30-minute limit."
    (output / filename).write_text(log)
    result["artifacts"] = [{"label": "Command log", "location": filename}]
    return dict(result, status=status, reason=reason), log


def observations(plan, candidate, sha, output, evidence, problem, skip_portable):
    suite_results = {}
    rows = []
    for check in plan["checks"]:
        row = {key: check[key] for key in ("id", "lane", "required", "expected")}
        row.update(
            status="not run", reason="No evidence was provided for this check.",
            observed="", sha=None, environment={}, steps=check.get("steps", []), artifacts=[],
        )
        if problem:
            row.update(status="blocked", reason=problem)
        elif "suite" in check and check["lane"] == "Portable" and skip_portable:
            row["reason"] = "Portable checks were explicitly skipped."
        elif "suite" in check:
            name = check["suite"]
            if name not in suite_results:
                suite_results[name] = run_suite(name, plan["suites"][name], candidate, output, suite_results)
            result, log = suite_results[name]
            row.update(result)
            if result["exit_code"] is not None:
                row["sha"] = sha
                row["observed"] = f"Suite exited {result['exit_code']}."
            if result["status"] == "passed":
                if "marker" not in check or check["marker"] in log:
                    row["observed"] = check["observed"]
                else:
                    row.update(status="failed", reason="The suite exited 0 but its expected evidence was absent.")
            elif result["status"] == "failed" and check.get("failure_marker") in log.splitlines():
                row["observed"] = check["failure_marker"]
        elif check["id"] in evidence:
            submitted = evidence[check["id"]]
            if submitted["steps"]:
                row["steps"] = submitted["steps"]
            row.update({key: value for key, value in submitted.items() if key != "steps"})
        rows.append(row)
    return rows


def evaluate(rows, sha, target, problem, builder, reviewer, synthetic):
    mandatory = [row for row in rows if row["required"] in ("merge", target)]
    reasons = [
        f"{row['id']}: {row['status']}" + (" (different source SHA)" if row["status"] == "passed" else "")
        for row in mandatory if row["status"] != "passed" or row["sha"] != sha
    ]
    if problem:
        reasons.insert(0, problem)
    if not any(row["required"] == target for row in mandatory):
        reasons.insert(0, "The plan has no mandatory checks for this decision.")
    if synthetic:
        reasons.insert(0, "Synthetic demonstration evidence cannot qualify a candidate.")
    if not reviewer:
        reasons.insert(0, "Independent review is pending.")
    state = "Awaiting Approval" if not reasons else "Independent review" if reviewer else "Implementation"
    exit_code = 1 if any(row["status"] == "failed" for row in mandatory) else 2 if reasons else 0
    return {
        "target": target, "state": state, "ready_for_owner_decision": not reasons,
        "owner_decision": "pending", "builder": builder, "independent_reviewer": reviewer,
        "reasons": reasons, "exit_code": exit_code,
    }


def md(value):
    # Treat observations and operator-supplied text as plain Markdown text.
    flat = " ".join(str(value).split())
    return re.sub(r"([\\`*_{}\[\]()<>|#&])", r"\\\1", flat)


def render(report):
    gate = report["decision"]
    statuses = [row["status"] for row in report["checks"]]
    counts = " · ".join(f"{statuses.count(outcome)} {outcome}" for outcome in OUTCOMES)
    lines = [
        "# Verification approval brief", "",
        f"**{md(report['plan'])}**", "",
        f"- Candidate SHA `{report['candidate_sha']}`",
        f"- Decision **{md(gate['target'])}** · **{md(gate['state'])}**",
        f"- Ready for owner decision **{'yes' if gate['ready_for_owner_decision'] else 'no'}**",
        f"- Owner decision **{gate['owner_decision']}**",
        f"- Checks {counts}",
        f"- Runner {md(report['environment'])}",
    ]
    if report["synthetic"]:
        lines.append("- **Synthetic demonstration**")
    else:
        lines.append(f"- Checkout {md(report['checkout'])}")
    if gate["builder"]:
        lines.append(f"- Builder {md(gate['builder'])}")
    if gate["independent_reviewer"]:
        lines.append(f"- Independent reviewer {md(gate['independent_reviewer'])}")
    if gate["reasons"]:
        lines.extend(["", "### Open gates", ""] + [f"- {md(reason)}" for reason in gate["reasons"]])
    for lane in report["lanes"]:
        lines.extend(["", f"## {md(lane)}", ""])
        lane_rows = [row for row in report["checks"] if row["lane"] == lane]
        if not lane_rows:
            lines.append("No checks in this plan.")
        for row in lane_rows:
            lines.extend([
                f"### {md(row['id'])} · {row['status']}", "",
                f"- Expected {md(row['expected'])}",
                f"- Observed {md(row['observed'] or 'No observation recorded.')}",
            ])
            if row["reason"]:
                lines.append(f"- Reason {md(row['reason'])}")
            if row["sha"]:
                lines.append(f"- Evidence SHA `{row['sha']}`")
            environment = row["environment"]
            if environment:
                text = environment
                if isinstance(environment, dict):
                    text = ", ".join(f"{key} {value}" for key, value in environment.items())
                lines.append(f"- Check environment {md(text)}")
            if "command" in row:
                command = shlex.join(row["command"])
                lines.append(f"- Command {md(command)}")
            if row["steps"]:
                lines.append("- Steps")
                lines.extend(f"  - {md(step)}" for step in row["steps"])
            for item in row["artifacts"]:
                source = item["location"]
                location = quote(source, safe=":/?#%+=&@" if source.startswith("https://") else "/")
                lines.append(f"- [{md(item['label'])}]({location})")
            lines.append("")
    return "\n".join(lines).rstrip() + "\n"


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    modes = parser.add_subparsers(dest="mode", required=True)
    run = modes.add_parser("run", help="Verify an exact SHA from a clean, separate checkout.")
    run.add_argument("--checkout", type=Path, required=True)
    run.add_argument("--sha", required=True)
    run.add_argument("--target", choices=("merge", "internal-release"), default="merge")
    run.add_argument("--evidence", type=Path)
    run.add_argument("--builder")
    run.add_argument("--independent-reviewer")
    run.add_argument("--skip-portable", action="store_true")
    modes.add_parser("sample", help="Run the synthetic demonstration with a known failure.")
    for mode in modes.choices.values():
        mode.add_argument("--output", type=Path, required=True, help="New directory outside the checkouts.")
    try:
        args = parser.parse_args()
    except SystemExit as error:
        return 3 if error.code else 0

    try:
        synthetic = args.mode == "sample"
        plan_file = HERE / ("sample.json" if synthetic else "folio.json")
        raw_plan = plan_file.read_bytes()
        plan = json.loads(raw_plan)
        validate_plan(plan)
        candidate = HERE if synthetic else args.checkout.resolve(strict=True)
        if not candidate.is_dir():
            raise ValueError("--checkout must be a Git checkout directory.")
        sha = "0" * 40 if synthetic else args.sha
        target = "merge" if synthetic else args.target
        builder = None if synthetic else args.builder
        reviewer = None if synthetic else args.independent_reviewer
        if not SHA.fullmatch(sha):
            raise ValueError("--sha must be a full lowercase 40-character Git SHA.")
        if reviewer is not None and (not is_text(reviewer) or not is_text(builder)
                                     or reviewer.strip().casefold() == builder.strip().casefold()):
            raise ValueError("Independent review requires distinct builder and reviewer names.")
        if not synthetic:
            if Path(git(candidate, "rev-parse", "--show-toplevel")).resolve() != candidate:
                raise ValueError("--checkout must point to the root of a separate Git checkout.")
            if candidate == HERE.parent:
                raise ValueError("--checkout must be separate from the verification tool checkout.")
        output = args.output.resolve()
        if output.is_relative_to(candidate) or output.is_relative_to(HERE.parent) or not output.parent.is_dir():
            raise ValueError("--output must be outside the checkouts, under an existing private directory.")

        evidence_path = HERE / "sample-evidence.json" if synthetic else args.evidence
        evidence = read_evidence(evidence_path, plan["checks"], sha)
        problem = None if synthetic else checkout_problem(candidate, sha)
        os.umask(0o077)
        output.mkdir(mode=0o700)
        rows = observations(
            plan, candidate, sha, output, evidence, problem, not synthetic and args.skip_portable
        )
        if not synthetic and not problem:
            problem = checkout_problem(candidate, sha)
            if problem:
                for row in rows:
                    if "command" in row and row["status"] == "passed":
                        row.update(status="blocked", reason="The candidate checkout changed during verification.")
        report = {
            "schema": 1, "plan": plan["name"], "plan_sha256": hashlib.sha256(raw_plan).hexdigest(),
            "runner_sha256": hashlib.sha256(Path(__file__).read_bytes()).hexdigest(),
            "checkout": None if synthetic else str(candidate),
            "synthetic": synthetic, "candidate_sha": sha, "checkout_head": None if synthetic else git(candidate, "rev-parse", "HEAD"),
            "environment": f"{platform.system()} {platform.release()} {platform.machine()} / Python {platform.python_version()}",
            "lanes": plan.get("lanes", LANES),
            "decision": evaluate(rows, sha, target, problem, builder, reviewer, synthetic),
            "checks": rows,
        }
        (output / "evidence.json").write_text(json.dumps(report, sort_keys=True, indent=2) + "\n")
        (output / "approval.md").write_text(render(report))
    except (KeyError, OSError, TypeError, ValueError, subprocess.TimeoutExpired) as error:
        print(f"Verification could not produce a report: {error}", file=sys.stderr)
        return 3
    print(f"{report['decision']['state']} · {output / 'approval.md'}")
    return report["decision"]["exit_code"]


if __name__ == "__main__":
    sys.exit(main())
