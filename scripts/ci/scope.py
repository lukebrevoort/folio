"""Classify NUL-delimited paths from a Git diff. Unknown paths require checks."""

import sys


def docs_only(paths: bytes) -> bool:
    files = paths.rstrip(b"\0").split(b"\0")
    return bool(paths) and all(
        path == b"README.md" or (path.startswith(b"docs/") and path.endswith(b".md"))
        for path in files
    )


if __name__ == "__main__":
    print("docs" if docs_only(sys.stdin.buffer.read()) else "full")
