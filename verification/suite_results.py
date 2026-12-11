"""Read the test summaries emitted by the pinned Folio tools."""

import re

INTEGER = r"[0-9]+"
BUN_COUNTS = re.compile(r"(\S+)\s+(pass|fail|skip|todo)")
BUN_CASE = re.compile(r"\((pass|fail|skip|todo)\) (.+?)(?: \[[0-9.]+ms\])?")
BUN_TOTAL = re.compile(rf"Ran ({INTEGER}) tests? across ({INTEGER}) files?\.(?: \[[0-9.]+ms\])?")
WEB_COUNTS = re.compile(rf"({INTEGER}) passed, ({INTEGER}) failed")
WEB_CASE = re.compile(r'test "(.+)": (.+)')


def test_count(log, summary):
    """Return a positive corroborated pass count, or None for an invalid run."""
    lines = [line.strip() for line in log.splitlines()]
    if summary == "bun":
        banners = [index for index, line in enumerate(lines) if line.startswith("bun test v")]
        if len(banners) != 1:
            return None
        lines = lines[banners[0] + 1:]
        counts = {}
        for line in lines:
            match = BUN_COUNTS.fullmatch(line)
            if match:
                count, status = match.groups()
                if status in counts or not re.fullmatch(INTEGER, count):
                    return None
                counts[status] = int(count)
        totals = [BUN_TOTAL.fullmatch(line) for line in lines if line.startswith("Ran ")]
        if (len(totals) != 1 or totals[0] is None or counts.get("fail") != 0
                or counts.get("skip", 0) or counts.get("todo", 0)):
            return None
        total, files = map(int, totals[0].groups())
        passes = counts.get("pass")
        if files < 1 or total != passes:
            return None
        cases = [match.groups() for line in lines if (match := BUN_CASE.fullmatch(line))]
        cases = [(name, status) for status, name in cases]
        success = "pass"
    else:
        summaries = [WEB_COUNTS.fullmatch(line) for line in lines if " passed," in line and " failed" in line]
        if len(summaries) != 1 or summaries[0] is None:
            return None
        passes, failures = map(int, summaries[0].groups())
        if failures:
            return None
        cases = [match.groups() for line in lines if (match := WEB_CASE.fullmatch(line))]
        success = "ok"
    if not passes or len(cases) != passes or len({name for name, _ in cases}) != passes:
        return None
    if any(status != success for _, status in cases):
        return None
    return passes
