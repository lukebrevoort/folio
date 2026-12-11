"""Check native evidence provenance against a plan-approved GitHub Actions job."""

import hashlib
import re
import subprocess
from datetime import datetime

RECEIPT = "folio-verification-result "
RECORD = re.compile(r"^(\d{4}-\d\d-\d\dT\d\d:\d\d:\d\d(?:\.\d+)?Z) (.+)$")
GITHUB_REPO = re.compile(r"[A-Za-z0-9-]+/[A-Za-z0-9_.-]+")
DIGEST = re.compile(r"[0-9a-f]{64}")


def get(endpoint):
    # Pin the host and keep signed redirect URLs and credentials out of the brief.
    result = subprocess.run(
        ["gh", "api", "--hostname", "github.com", "--method", "GET", endpoint],
        stdin=subprocess.DEVNULL, stdout=subprocess.PIPE, stderr=subprocess.DEVNULL, timeout=30,
    )
    if result.returncode:
        raise ValueError("GitHub Actions evidence could not be read.")
    return result.stdout


def parse_time(value):
    # GitHub step metadata has second precision while logs include fractions.
    if not isinstance(value, str) or not value.endswith("Z"):
        raise ValueError("Expected a GitHub UTC timestamp.")
    return datetime.fromisoformat(value.replace("Z", "+00:00")).replace(microsecond=0)


def matching_receipt(log, expected, step, parse_json):
    start = parse_time(step["started_at"])
    end = parse_time(step["completed_at"])
    matches = []
    for line in log.decode().splitlines():
        record = RECORD.fullmatch(line)
        if not record:
            continue
        timestamp, data = record.groups()
        if not data.startswith(RECEIPT) or not start <= parse_time(timestamp) <= end:
            continue
        receipt = parse_json(data[len(RECEIPT):])
        if isinstance(receipt, dict) and receipt.get("check") == expected["check"]:
            matches.append(receipt)
    return matches == [expected]


def verify_source(entry, check, repository, parse_json):
    """Return a blocking reason or None for a corroborated same-head observation."""
    rule = check["evidence"].get("ci")
    source = entry.get("ci")
    if not source:
        return "Manual observations require independent CI evidence for readiness."
    if not rule or not repository:
        return "This plan does not designate a CI producer for this check."
    if not isinstance(source, dict) or source.keys() != {
        "run_id", "run_attempt", "job_id", "runner_id", "url", "log_sha256",
    }:
        return "Supply the CI run, attempt, job, runner, canonical job URL, and log SHA-256."
    if any(type(source[key]) is not int or source[key] < 1 for key in ("run_id", "run_attempt", "job_id", "runner_id")):
        return "CI run, attempt, job, and runner IDs must be positive integers."
    if not isinstance(source["log_sha256"], str) or not DIGEST.fullmatch(source["log_sha256"]):
        return "Supply the SHA-256 of the exact GitHub job log bytes."

    run_id, attempt, job_id = (source[key] for key in ("run_id", "run_attempt", "job_id"))
    job_url = f"https://github.com/{repository}/actions/runs/{run_id}/job/{job_id}"
    if source["url"] != job_url:
        return "CI job URL must be canonical and match the configured repository and IDs."
    root = f"repos/{repository}/actions"
    job_endpoint = f"{root}/jobs/{job_id}"
    try:
        run = parse_json(get(f"{root}/runs/{run_id}/attempts/{attempt}"))
        job = parse_json(get(job_endpoint))
        if (run["repository"]["full_name"] != repository or run["path"].split("@", 1)[0] != rule["workflow"]
                or run["id"] != run_id or run["run_attempt"] != attempt or run["head_sha"] != entry["sha"]
                or run["status"] != "completed"):
            return "Verified CI run does not match the required repository, workflow, attempt, or candidate SHA."
        if (job["id"] != job_id or job["run_id"] != run_id or job["run_attempt"] != attempt
                or job["runner_id"] != source["runner_id"] or job["head_sha"] != entry["sha"]
                or job["html_url"] != job_url or job["name"] != rule["job"]
                or rule["runner_label"] not in job["labels"]
                or job["status"] != "completed" or job["conclusion"] != "success"):
            return "Verified CI job does not match the required runner, attempt, candidate SHA, or successful job."
        steps = [step for step in job["steps"] if step["name"] == rule["step"]]
        if len(steps) != 1 or steps[0]["status"] != "completed" or steps[0]["conclusion"] != "success":
            return "The designated behavior step did not complete successfully."
        log = get(f"{job_endpoint}/logs")
        if hashlib.sha256(log).hexdigest() != source["log_sha256"]:
            return "The GitHub job log SHA-256 does not match the submitted evidence."
        expected = {key: entry[key] for key in ("sha", "assertions", "environment")}
        expected.update(check=check["id"], build=entry.get("build"))
        if not matching_receipt(log, expected, steps[0], parse_json):
            return "The designated step has no unique matching checkout and assertion record."
    except (KeyError, OSError, TypeError, ValueError, subprocess.TimeoutExpired):
        return "GitHub Actions metadata or logs could not be verified."
    return None
