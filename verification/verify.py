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
import signal
import subprocess
import sys
from pathlib import Path
from urllib.parse import quote

# Keep the tool checkout clean when the CLI imports its local modules.
sys.dont_write_bytecode = True
from ci_evidence import GITHUB_REPO
from manual_evidence import ENVIRONMENTS, OUTCOMES, SHA, is_text, load_json, read_evidence
from suite_results import test_count
from independent_review import validate_review

HERE = Path(__file__).resolve().parent
LANES = ("Portable", "iPad Simulator", "Real Pencil/iPad", "TestFlight signing/install")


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


def validate_plan(plan):
    if not isinstance(plan, dict):
        raise ValueError("Plan must be a JSON object.")
    lanes = plan.get("lanes", LANES)
    if not isinstance(lanes, (list, tuple)) or not lanes or not all(map(is_text, lanes)) or len(lanes) != len(set(lanes)):
        raise ValueError("Plan lanes must be distinct names.")
    if "github_repository" in plan and not GITHUB_REPO.fullmatch(plan["github_repository"]):
        raise ValueError("Use an owner/repository GitHub identifier in the plan.")
    for suite in plan["suites"].values():
        if "test_summary" in suite:
            summary = suite["test_summary"]
            if (summary["format"] not in ("bun", "exact-web") or type(summary["minimum"]) is not int
                    or summary["minimum"] < 1):
                raise ValueError("Use a recognized suite summary and positive minimum pass count.")
            if "names" in summary:
                names = summary["names"]
                if (not isinstance(names, list) or len(names) < summary["minimum"]
                        or not all(map(is_text, names)) or len(set(names)) != len(names)):
                    raise ValueError("Expected test names must be distinct and meet the minimum pass count.")
    ids = set()
    for check in plan["checks"]:
        check_id = check["id"]
        if not is_text(check_id) or check_id in ids:
            raise ValueError("Plan check IDs must be distinct names.")
        ids.add(check_id)
        if check["lane"] not in lanes or check["required"] not in ("merge", "internal-release", "optional"):
            raise ValueError(f"{check_id}: invalid plan lane or decision requirement.")
        if "suite" in check:
            if check["suite"] not in plan["suites"]:
                raise ValueError(f"{check_id}: unknown suite.")
            continue
        evidence = check["evidence"]
        assertions = evidence["assertions"]
        if (evidence["environment"] not in ENVIRONMENTS or not isinstance(assertions, list)
                or not assertions or not all(map(is_text, assertions)) or len(assertions) != len(set(assertions))):
            raise ValueError(f"{check_id}: supply a recognized evidence profile and distinct assertions.")
        if "build_group" in evidence and evidence["build_group"] not in plan["build_groups"]:
            raise ValueError(f"{check_id}: unknown build group.")
        if "ci" in evidence:
            ci = evidence["ci"]
            if (not plan.get("github_repository") or not isinstance(ci, dict)
                    or ci.keys() != {"workflow", "job", "step", "runner_label"} or not all(map(is_text, ci.values()))):
                raise ValueError(f"{check_id}: supply the CI workflow, job, step, and runner label in the plan.")


def run_suite(name, suite, candidate, output, results):
    env = os.environ.copy()
    env.update(EXACT_FEEDBACK="0", NO_COLOR="1")
    chrome = env.get("CHROME") or shutil.which("chromium") or shutil.which("google-chrome")
    if chrome:
        env["CHROME"] = chrome
    command = [part.replace("{harness}", str(HERE)) for part in suite["command"]]
    result = {"command": command, "environment": {}, "exit_code": None, "artifacts": []}
    if suite.get("exact_no_cache"):
        env["EXACT_NO_CACHE"] = "1"
        result["environment"]["EXACT_NO_CACHE"] = "1"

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
        interruptions = {-signal.SIGINT, -signal.SIGTERM, 128 + signal.SIGINT, 128 + signal.SIGTERM}
        status = "passed" if completed.returncode == 0 else "failed"
        if completed.returncode in interruptions:
            status = "canceled"
        reason = "" if status == "passed" else f"Command returned {completed.returncode}. See the log."
        if status == "passed" and "test_summary" in suite:
            summary = suite["test_summary"]
            passes = test_count(log, summary)
            if passes is None or passes < summary["minimum"]:
                status = "failed"
                reason = (f"Expected consistent results for at least {summary['minimum']} fresh passes "
                          "with the configured test names and zero failures or skips.")
            else:
                result["tests_passed"] = passes
    except OSError as error:
        return incomplete("blocked", f"Cannot start the check: {error}")
    except subprocess.TimeoutExpired as error:
        log = (error.stdout or b"").decode(errors="replace")
        status, reason = "canceled", "Command exceeded the 30-minute limit and was stopped."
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
            row.update(status="skipped", reason="Portable checks were explicitly skipped.")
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
                if "marker" not in check or check["marker"] in {line.strip() for line in log.splitlines()}:
                    row["observed"] = check["observed"]
                else:
                    row.update(status="failed", reason="The suite exited 0 but its expected evidence was absent.")
            elif result["status"] == "failed" and check.get("failure_marker") in log.splitlines():
                row["observed"] = check["failure_marker"]
        elif check["id"] in evidence:
            submitted = evidence[check["id"]]
            if submitted.get("steps"):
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
            if "tests_passed" in row:
                lines.append(f"- Executed tests **{row['tests_passed']} passed**")
            if row.get("build"):
                build = row["build"]
                lines.append(f"- Build {md(build['bundle_id'])} · {md(build['build_number'])}")
            if "command" in row:
                command = shlex.join(row["command"])
                lines.append(f"- Command {md(command)}")
            if row["steps"]:
                lines.append("- Steps")
                lines.extend(f"  - {md(step)}" for step in row["steps"])
            for item in row["artifacts"]:
                source = item["location"]
                location = quote(source, safe=":/?#%+=&@" if source.lower().startswith("https://") else "/")
                coverage = f" · {md(', '.join(item['covers']))}" if "covers" in item else ""
                lines.append(f"- [{md(item['label'])}]({location}){coverage}")
            if row.get("ci_verified"):
                source = row["ci"]
                lines.append(f"- [Verified GitHub Actions job]({source['url']}) · runner {source['runner_id']}")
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
    run.add_argument("--merge-preview")
    run.add_argument("--reviewer-designation")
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
        plan = load_json(raw_plan)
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
        problem = None if synthetic else checkout_problem(candidate, sha)
        evidence = read_evidence(evidence_path, plan, sha, verify_ci=not synthetic and not problem)
        expected = None
        linux = evidence.get("linux-primary-app")
        if not synthetic and linux and linux.get("status") in ("passed","failed"):
            try:
                preview = args.merge_preview
                if not preview or not SHA.fullmatch(preview):
                    raise ValueError("Exact merge-preview SHA required.")
                main_sha = git(candidate,"rev-parse","refs/remotes/origin/main")
                parents = git(candidate,"show","-s","--format=%P",preview).split()
                if parents != [main_sha,sha]:
                    raise ValueError("Preview must merge this candidate into current fetched main.")
                expected = dict(candidate_sha=sha,candidate_tree=git(candidate,"rev-parse","HEAD^{tree}"),
                                main_sha=main_sha,merge_sha=preview,
                                merge_tree=git(candidate,"rev-parse",preview+"^{tree}"))
                validate_review(linux,expected,builder,reviewer,args.reviewer_designation)
            except (ValueError,OSError) as error:
                linux.update(status="blocked",reason=str(error))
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
        if not synthetic and expected is not None and git(candidate,"rev-parse","refs/remotes/origin/main") != expected["main_sha"]:
            problem = "Main changed during review."
        report = {
            "schema": 1, "plan": plan["name"], "plan_sha256": hashlib.sha256(raw_plan).hexdigest(),
            "runner_sha256": hashlib.sha256(b"".join(
                name.encode() + b"\0" + (HERE / name).read_bytes()
                for name in ("verify.py", "manual_evidence.py", "ci_evidence.py", "suite_results.py", "independent_review.py")
            )).hexdigest(),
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
