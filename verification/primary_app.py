"""Fail-closed primary-app observer boundary. No producer is approved yet."""
import re
import secrets
import subprocess
import sys

EXACT = "26396c4acb2ac22328b0f72f84af28f460e73c75"
ASSERTIONS = (
    "library-selection", "primary-mount", "writer-edit",
    "final-page-swipe", "neighbor-ink-preserved", "page-owned-history",
    "editable-cold-reopen", "failed-save-refusal", "permitted-retry",
)
# Registration requires a separately reviewed observer implementation.
# This module never executes a candidate-supplied command or reads a receipt.
PRODUCERS = ()


def validate_result(result, expected):
    """Validate an in-process observer reply; never authenticate external JSON.

    expected is constructed by the trusted observer supervisor, independently
    of the reply. Its fixtures/toolchain values must describe actual inputs.
    Nonce matching alone cannot prove fresh execution or honest observations.
    """
    fields = {"sha", "tree", "exact", "toolchain", "fixtures", "nonce"}
    if not isinstance(expected, dict) or set(expected) != fields:
        return "Invalid supervisor binding."
    for key in ("sha", "tree", "exact"):
        if not isinstance(expected[key], str) or not re.fullmatch("[0-9a-f]{40}", expected[key]):
            return "Invalid source binding."
    if expected["exact"] != EXACT:
        return "Unexpected Exact pin."
    if not isinstance(expected["nonce"], str) or not re.fullmatch("[0-9a-f]{64}", expected["nonce"]):
        return "Invalid run nonce."
    for key in ("toolchain", "fixtures"):
        if not isinstance(expected[key], dict) or not expected[key]:
            return "Missing observed " + key + "."
        if any(not isinstance(k, str) or not k or not isinstance(v, str) or not v
               for k, v in expected[key].items()):
            return "Invalid observed " + key + "."
    if not isinstance(result, dict) or set(result) != {"binding", "assertions", "captures"}:
        return "Invalid observer reply."
    if result["binding"] != expected:
        return "Observer binding mismatch."
    if not isinstance(result["assertions"], dict) or set(result["assertions"]) != set(ASSERTIONS):
        return "Missing or unexpected assertion."
    if any(type(v) is not str or v != "passed" for v in result["assertions"].values()):
        return "Primary-app assertion did not pass."
    # The observer supervisor must read these newly generated capture bytes
    # independently; identifiers in this internal result are not file receipts.
    captures = result["captures"]
    if not isinstance(captures, dict) or set(captures) != set(ASSERTIONS):
        return "Missing assertion capture."
    if any(not isinstance(v, bytes) or not v for v in captures.values()):
        return "Missing observed capture bytes."
    return None


def run_primary(candidate):
    result = {"command": [], "environment": {"Exact SHA": EXACT},
              "exit_code": None, "artifacts": [], "status": "blocked",
              "reason": "No reviewed Linux primary-app observer is registered."}
    if sys.platform != "linux":
        result["reason"] = "Primary-app observer requires Linux."
        return result, ""
    try:
        def git(*args):
            return subprocess.check_output(
                ["git", "-C", str(candidate), *args], text=True,
                stderr=subprocess.STDOUT, timeout=30).strip()
        head, tree = git("rev-parse", "HEAD"), git("rev-parse", "HEAD^{tree}")
        if not re.fullmatch("[0-9a-f]{40}", head) or not re.fullmatch("[0-9a-f]{40}", tree):
            raise ValueError("Invalid Git identity")
        if git("status", "--porcelain", "--untracked-files=all", "--ignored=matching"):
            result["reason"] = "Primary-app candidate is not clean."
            return result, ""
        result["environment"].update(candidate_sha=head, candidate_tree=tree,
                                     run_nonce=secrets.token_hex(32))
    except (OSError, ValueError, subprocess.SubprocessError):
        result["reason"] = "Cannot independently bind primary-app candidate."
        return result, ""
    if PRODUCERS:
        result["reason"] = "Producer registration requires an implemented, reviewed supervisor."
    return result, ""
