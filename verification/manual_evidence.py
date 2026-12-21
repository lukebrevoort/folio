"""Validate reviewer-supplied native observations and release identity."""

import hashlib
import json
import re
from pathlib import Path
from urllib.parse import urlsplit

from ci_evidence import verify_source

SHA = re.compile(r"[0-9a-f]{40}")
OUTCOMES = ("passed", "failed", "canceled", "blocked", "skipped", "not run")
EXECUTED = ("passed", "failed")
VERSION = re.compile(r"[0-9]+(?:\.[0-9]+){0,2}")
BUNDLE_ID = re.compile(r"[A-Za-z0-9-]+(?:\.[A-Za-z0-9-]+)+")
ENVIRONMENTS = {
    "linux-independent": {"platform":"linux", "distribution": re.compile(r".+"), "browser":re.compile(r".+")},
    "ipad-simulator": {"platform": "macos", "macos_version": VERSION, "xcode_version": VERSION,
                       "ipados_version": VERSION, "device_model": re.compile(r"iPad\b.*")},
    "pencil-ipad": {"platform": "ipados", "ipados_version": VERSION,
                    "device_model": re.compile(r"iPad\b.*"), "pencil_model": re.compile(r"Apple Pencil\b.*")},
    "macos-archive": {"platform": "macos", "macos_version": VERSION, "xcode_version": VERSION},
    "testflight-ipad": {"platform": "ipados", "ipados_version": VERSION,
                       "device_model": re.compile(r"iPad\b.*")},
}


def is_text(value):
    return isinstance(value, str) and bool(value.strip())


def load_json(raw):
    def unique_object(pairs):
        result = {}
        for key, value in pairs:
            if key in result:
                raise ValueError(f"Duplicate JSON key {key!r}.")
            result[key] = value
        return result

    def reject_constant(value):
        raise ValueError(f"Invalid JSON value {value!r}.")

    return json.loads(raw, object_pairs_hook=unique_object, parse_constant=reject_constant)


def valid_environment(environment, profile):
    if not isinstance(environment, dict) or environment.get("kind") != profile:
        return False
    fields = ENVIRONMENTS[profile]
    if environment.keys() != fields.keys() | {"kind"}:
        return False
    return all(
        is_text(environment[key]) and (
            expected == environment[key] if isinstance(expected, str)
            else expected.fullmatch(environment[key]) is not None
        )
        for key, expected in fields.items()
    )


def artifact_identity(artifact, directory):
    location = artifact["location"]
    parsed = urlsplit(location)
    if parsed.scheme == "https" and parsed.hostname and parsed.username is None:
        # Fragments are client-side. The path and query can select distinct bytes.
        host = parsed.hostname.lower()
        if ":" in host:
            host = f"[{host}]"
        if parsed.port not in (None, 443):
            host = f"{host}:{parsed.port}"
        query = f"?{parsed.query}" if "?" in location.partition("#")[0] else ""
        artifact["canonical_url"] = f"https://{host}{parsed.path or '/'}{query}"
        return ("https", artifact["canonical_url"])
    if parsed.scheme or parsed.netloc:
        raise ValueError("Artifacts must be local files or HTTPS links.")
    local = (directory / location).resolve(strict=True)
    if not local.is_file() or local.stat().st_size == 0:
        raise ValueError("Local artifacts must be nonempty files.")
    artifact["location"] = str(local)
    digest = hashlib.sha256()
    with local.open("rb") as capture:
        for chunk in iter(lambda: capture.read(1024 * 1024), b""):
            digest.update(chunk)
    artifact["sha256"] = digest.hexdigest()
    return ("file", artifact["sha256"])


def validate_artifacts(artifacts, assertions, directory, scope, sources):
    if not isinstance(artifacts, list) or not artifacts:
        raise ValueError("Supply supporting artifacts.")
    executed = {key for key, status in assertions.items() if status in EXECUTED}
    covered = set()
    for artifact in artifacts:
        if (not isinstance(artifact, dict) or artifact.keys() != {"label", "location", "covers"}
                or not is_text(artifact["label"]) or not is_text(artifact["location"])):
            raise ValueError("Each artifact needs a label, location, and covered assertions.")
        covers = artifact["covers"]
        if (not isinstance(covers, list) or not covers or not all(map(is_text, covers))
                or len(set(covers)) != len(covers) or set(covers) - executed):
            raise ValueError("Artifact coverage must identify distinct executed assertions.")
        identity = artifact_identity(artifact, directory)
        if sources.setdefault(identity, scope) != scope:
            raise ValueError("A capture cannot support claims across verification lanes or host profiles.")
        covered.update(covers)
    if covered != executed:
        raise ValueError("Every executed assertion needs an artifact reference.")


def read_evidence(path, plan, candidate_sha, *, verify_ci):
    if not path:
        return {}
    path = path.resolve(strict=True)
    data = load_json(path.read_bytes())
    if (not isinstance(data, dict) or data.keys() != {"schema", "checks"}
            or type(data["schema"]) is not int or data["schema"] != 2):
        raise ValueError("Native evidence must contain schema 2 and a checks object.")
    entries = data["checks"]
    allowed = {check["id"]: check for check in plan["checks"] if "suite" not in check}
    if not isinstance(entries, dict) or entries.keys() - allowed.keys():
        raise ValueError("Evidence includes an unknown or automated check ID.")
    sources = {}
    builds = {}
    for check_id, entry in entries.items():
        try:
            validate_entry(entry, allowed[check_id], path.parent, sources, builds, plan, candidate_sha)
        except (OSError, ValueError) as error:
            raise ValueError(f"{check_id}: {error}") from error
    for check_id, entry in entries.items():
        if entry["status"] != "passed" or not verify_ci:
            continue
        if allowed[check_id]["evidence"]["environment"] == "linux-independent":
            continue  # Explicit human review authority is checked by the CLI, not CI.
        problem = verify_source(entry, allowed[check_id], plan.get("github_repository"), load_json)
        entry["ci_verified"] = problem is None
        if problem:
            entry.update(status="blocked", reason=problem)
    return entries


def validate_entry(entry, check, directory, sources, builds, plan, candidate_sha):
    if not isinstance(entry, dict) or entry.get("status") not in OUTCOMES:
        raise ValueError("Supply a valid status.")
    status = entry["status"]
    if status not in EXECUTED:
        if entry.keys() != {"status", "reason"} or not is_text(entry["reason"]):
            raise ValueError("Canceled, blocked, skipped, and not-run records need only their status and reason.")
        return

    profile = check["evidence"]
    group = profile.get("build_group")
    fields = {"sha", "status", "reason", "environment", "assertions", "steps", "artifacts"}
    if profile["environment"] == "linux-independent":
        fields.add("review")
    if group:
        fields.add("build")
    if entry.keys() - {"ci"} != fields:
        raise ValueError(f"Executed evidence fields must be {', '.join(sorted(fields))}, with optional CI provenance.")
    if not isinstance(entry["sha"], str) or not SHA.fullmatch(entry["sha"]):
        raise ValueError("Supply the full tested source SHA.")
    if (not isinstance(entry["reason"], str)
            or (is_text(entry["reason"]) != (status == "failed"))):
        raise ValueError("Failed evidence needs a reason. Passed evidence needs an empty reason.")
    if not valid_environment(entry["environment"], profile["environment"]):
        raise ValueError(f"Supply the structured {profile['environment']} environment.")
    if (not isinstance(entry["steps"], list) or not entry["steps"]
            or not all(map(is_text, entry["steps"]))):
        raise ValueError("Supply the actual steps performed.")

    assertions = entry["assertions"]
    expected = profile["assertions"]
    if (not isinstance(assertions, dict) or assertions.keys() != set(expected)
            or any(assertion not in OUTCOMES for assertion in assertions.values())):
        raise ValueError("Supply an outcome for each planned assertion.")
    valid_status = (
        all(outcome == "passed" for outcome in assertions.values()) if status == "passed"
        else "failed" in assertions.values()
    )
    if not valid_status:
        raise ValueError("Check status contradicts its assertion outcomes.")

    stale = entry["sha"] != candidate_sha
    scope = (check["lane"], profile["environment"])
    validate_artifacts(entry["artifacts"], assertions, directory, scope, {} if stale else sources)

    if group:
        build = entry["build"]
        if build is not None or status == "passed":
            if (not isinstance(build, dict) or build.keys() != {"bundle_id", "build_number"}
                    or not isinstance(build["bundle_id"], str) or not BUNDLE_ID.fullmatch(build["bundle_id"])
                    or not isinstance(build["build_number"], str) or not VERSION.fullmatch(build["build_number"])):
                raise ValueError("Supply a bundle ID and a numeric build number string.")
        if status == "passed":
            if build["bundle_id"] != plan["build_groups"][group]:
                raise ValueError("Supply the configured bundle ID for passing evidence.")
            if not stale and builds.setdefault(group, build) != build:
                raise ValueError(f"Passing {group} evidence must agree on bundle ID and build number.")

    entry["observed"] = ", ".join(f"{name} [{assertions[name]}]" for name in expected)
    if stale:
        entry["reason"] = f"Evidence is for {entry['sha']}; the candidate is {candidate_sha}."
        entry["status"] = "blocked"
