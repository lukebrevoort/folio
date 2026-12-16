"""Run the pinned catalog bind on Linux. View geometry, ink bytes and pixels are synthetic."""
import argparse
from base64 import b64decode
import json
from pathlib import Path
import subprocess
import sys
import tempfile

HERE = Path(__file__).resolve().parent
sys.path[:0] = [str(HERE), str(HERE.parent / "portable_receipt")]
from catalog_frames import Frame, Reading, Visit, classify
from ipad_inputs import CATALOG_COMMIT, CATALOG_INPUTS, CATALOG_TREE, git
from test_catalog_frames import crop


def compile_probe(repo, dest, mode):
    identity = git(repo, "rev-parse", "--show-toplevel", "HEAD", "HEAD^{tree}").decode().splitlines()
    if identity != [str(repo), CATALOG_COMMIT, CATALOG_TREE] or git(repo, "status", "--porcelain"):
        raise ValueError("expected the clean public 7399ad2 catalog checkout")
    files = []
    for path in CATALOG_INPUTS:
        if not path.endswith(".swift"):
            continue
        text = git(repo, "cat-file", "blob", CATALOG_COMMIT + ":" + path).decode()
        if path.endswith("/CatalogModule.swift"):
            # Compile the actual view class, omitting Apple imports and Exact host registration.
            begin = text.index("@MainActor private final class CatalogCanvas:")
            view = text[begin:text.index("#elseif os(macOS)", begin)]
            text = (HERE / "CatalogBind.swift").read_text() + "\n" + view
        if path.endswith("/PageStore.swift"):
            text = text.replace("import Darwin\n", "import Glibc\n")
        local = dest / Path(path).name
        local.write_text(text)
        files.append(local)
    assert len(set(files)) == len(files) == 7
    subprocess.run(["swiftc", "-swift-version", mode, "-Onone" if mode == "5" else "-O",
                    "-module-name", "ExactAppModules", "-module-cache-path", "cache",
                    "-parse-as-library", "-warnings-as-errors", *files, "-o", "probe"],
                   cwd=dest, timeout=120, check=True)


def replay(repo, mode):
    with tempfile.TemporaryDirectory() as tmp:
        compile_probe(repo, Path(tmp), mode)
        trace = json.loads(subprocess.check_output(["./probe"], cwd=tmp, timeout=15))
    samples = [Reading(row["state"], b64decode(row["page"], validate=True)) for row in trace["samples"]]
    # Stale projection, missing window, zero bounds and hidden paper.
    assert len(samples) == 8
    pending, mounted = samples[:4], samples[4:]
    assert all(s.writing["canvasMounted"] is False and s.writing["visibleStrokeCount"] == 0 for s in pending)
    assert all(s.stored_page == samples[0].stored_page for s in samples)
    owner = Visit(trace["book"], trace["page"], trace["visit"], 0, b"synthetic red triangle")

    # Pair synthetic images with the same four real reads. No actual presentation timing.
    def frames(kind):
        return [Frame(1, 1, 2, mounted[0], crop(kind), mounted[1]),
                Frame(2, 3, 4, mounted[2], crop(kind), mounted[3])]

    assert all(s.writing["canvasMounted"] and s.writing["visibleStrokeCount"] == 1 for s in mounted)
    assert classify(owner, frames("blank")) == "repeated-blank"
    assert classify(owner, frames("neighbor")) == "wrong-mark"
    assert classify(owner, frames("root")) == "visible-pair"
    print("SYNTHETIC: 4 unmounted and 4 mounted reads. Stored page unchanged.")
    print("Count alone accepts blank paper. Pixel checks reject blank and wrong marks.")
    print("Visible pair accepted. No Apple render or device proof.")


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("catalog", type=Path)
    parser.add_argument("--swift-version", choices=["5", "6"], default="6")
    args = parser.parse_args()
    if not __debug__ or sys.platform != "linux":
        parser.error("use Linux with assertions enabled")
    replay(args.catalog.resolve(strict=True), args.swift_version)
