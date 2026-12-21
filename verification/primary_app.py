"""Primary-app boundary; fresh partial rehearsal cannot grant readiness."""
import re
from primary_observer import run_rehearsal

EXACT = "26396c4acb2ac22328b0f72f84af28f460e73c75"
ASSERTIONS = (
    "library-selection", "primary-mount", "writer-edit",
    "final-page-swipe", "neighbor-ink-preserved", "page-owned-history",
    "editable-cold-reopen", "failed-save-refusal", "permitted-retry",
)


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
    return run_rehearsal(candidate)
