"""Compile the real pinned Exact attachment path in a disposable Linux fixture.

Production Exact and Folio sources are read only. Apple SDK objects, dynamic
loading and the presenter are replaced in Platform.swift. No Apple build runs.
"""
from pathlib import Path
import os
import subprocess
import sys

pin = "26396c4acb2ac22328b0f72f84af28f460e73c75"
root = Path(os.environ["EXACT_ROOT"])
scratch = Path(sys.argv[1])
reopen = Path(__file__).resolve().parents[1]


def git(*args):
    return subprocess.check_output(["git", "-C", root, *args])


if git("rev-parse", "HEAD").decode().strip() != pin:
    sys.exit("Wrong Exact revision")


def parts(name, *spans):
    # The line ranges belong only to this pinned tree. No host condition or
    # refusal path in create, attach, update, destroy or the ABI is rewritten.
    path = "host/apple/" + name
    source = git("show", pin + ":" + path)
    if (root / path).read_bytes() != source:
        sys.exit("Changed Exact source " + name)
    lines = source.decode().splitlines(keepends=True)
    return "".join("".join(lines[a - 1:b]) for a, b in spans)


def save(name, text):
    (scratch / name).write_text(text)


# Keep Folio's existing synthetic drawing and Exact context. Replace the
# always-mounted, nonzero UIView and hand-made factory with the fixture and ABI.
original = (reopen / "Host.swift").read_text()
host = (original[:original.index("@MainActor class UIView")]
        + original[original.index("@MainActor protocol PKCanvasViewDelegate"):original.index("struct ExactNativeRefusal")]
        + original[original.index("struct ExactReply"):original.index("typealias ExactNativeView")])
save("Host.swift", host.replace("class ExactModule {", "public class ExactModule {"))
save("Check.swift", (reopen / "Check.swift").read_text().replace("@main @MainActor", "@MainActor"))
save("Factory.swift", "import Foundation\n"
     + parts("modules/ExactNativeModule.swift", (66, 66), (69, 70), (79, 82))
     + parts("modules/ExactNativeViews.swift", (15, 89), (182, 293), (327, 332)) + "}\n")
source = "Sources/ExactNativeViews/NativeModule.swift"
save("Attachment.swift", "import Foundation\nimport CoreFoundation\n"
     + parts(source, (119, 138), (167, 173))
     + "extension NativeViews {\n"
     + parts(source, (331, 353), (702, 778), (837, 867), (977, 1004), (1054, 1080))
     + "}\n")
