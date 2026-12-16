"""Bind a portable Exact receipt to the nine authored Folio Demo inputs. No device access."""

import argparse
import hashlib
import json
import os
import stat
from pathlib import Path
import subprocess
import sys

HERE = Path(__file__).resolve().parent
ROOT = HERE.parents[1]
sys.path[:0] = [str(HERE), str(HERE.parent)]
from inventory import inspect
from manual_evidence import SHA, load_json
from staged_launch import Blocked, manifest

# Independently check the public run-ios.sh copy list and ipad.py demo rewrite.
INPUTS = ("app.contract", "app.ts", "app.json", "toolbar.contract", "assets/folio-app-icon.png",
          "modules/apple/FolioInk.swift", "modules/apple/InkNotebook.swift", "modules/apple/InkPages.swift",
          "Storage/Sources/FolioStorage/PageStore.swift")
DEMO = "com.lukebrevoort.folio.ipaddemo"


def git(candidate, *args):
    return subprocess.check_output(
        ["git", "--no-replace-objects", *args], cwd=candidate, stderr=subprocess.DEVNULL, timeout=15,
        env=dict(os.environ, GIT_NO_LAZY_FETCH="1", GIT_OPTIONAL_LOCKS="0"))


def demo_config(data):
    config = load_json(data)
    if config["host"]["ios"]["deviceFamily"] != ["ipad"] or config["deploy"]["store"]["ios"] != "0":
        raise ValueError("wrong target")
    for entry in (config, config["app"]):
        if entry["id"] != "com.lukebrevoort.folio":
            raise ValueError("wrong source identity")
        entry.update(id=DEMO, name="Folio Demo")
    return json.dumps(config).encode()


def capture(candidate, stage, pins):
    commit = pins["commit"]
    identity = git(candidate, "rev-parse", "--show-toplevel", "HEAD", "HEAD^{tree}").decode().splitlines()
    if identity != [str(candidate), commit, pins["tree"]]:
        raise ValueError("checkout does not match the independently pinned commit and tree")
    if git(candidate, "status", "--porcelain", "--untracked-files=all"):
        raise ValueError("use a clean checkout")
    expected = {".": None, "assets": None, "modules": None, "modules/apple": None}
    for source in INPUTS:
        data = git(candidate, "cat-file", "blob", commit + ":" + source)
        path = candidate / source
        if not stat.S_ISREG(path.lstat().st_mode) or path.read_bytes() != data:
            raise ValueError("checkout input drift")
        if source == "app.json":
            data = demo_config(data)
        dest = "modules/apple/PageStore.swift" if source.startswith("Storage/") else source
        expected[dest] = (False, hashlib.sha256(data).digest())
    if manifest(stage) != expected:
        raise ValueError("staged roster, modes or bytes differ from the pinned demo")
    hashes = {path: item[1].hex() for path, item in expected.items() if item is not None}
    return dict(pins, sha256=hashes)


def review(directory, pins, actual):
    for name in ("inputs.json", "exact.json", "exact.log"):
        info = (directory / name).lstat()
        if not stat.S_ISREG(info.st_mode) or info.st_nlink != 1:
            raise ValueError("evidence must be regular files with a single link")
    exact = load_json((directory / "exact.json").read_bytes())
    if not isinstance(exact, dict) or exact.keys() != pins.keys() | {"exit", "sha256"}:
        raise ValueError("invalid portable Exact row")
    result = inspect(directory, "exact", exact, pins)
    if result["issues"]:
        raise ValueError(", ".join(result["issues"]))
    saved = load_json((directory / "inputs.json").read_bytes())
    if saved != actual:
        raise ValueError("stale or mismatched staged-input receipt")
    return result["sha256"]


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("mode", choices=("record", "check"))
    parser.add_argument("directory", type=Path)
    parser.add_argument("--candidate", type=Path, default=ROOT)
    parser.add_argument("--stage", type=Path, required=True)
    parser.add_argument("--commit", required=True)
    parser.add_argument("--tree", required=True)
    parser.add_argument("--run", required=True)
    args = parser.parse_args()
    if not SHA.fullmatch(args.commit) or not SHA.fullmatch(args.tree) or not args.run.strip():
        parser.error("use full Git IDs and a nonblank run ID")
    pins = dict(commit=args.commit, tree=args.tree, run=args.run)
    report = dict(pins, status="refused", native_verified=False, ipad_verified=False)
    try:
        candidate = args.candidate.resolve(strict=True)
        output = args.directory.resolve(strict=True)
        if output.is_relative_to(candidate) or output.is_relative_to(args.stage.resolve(strict=True)):
            raise ValueError("keep evidence outside the checkout and stage")
        inputs = capture(candidate, args.stage, pins)
        if args.mode == "record":
            with (args.directory / "inputs.json").open("x") as output:
                json.dump(inputs, output, sort_keys=True)
            report["status"] = "inputs-recorded"
        else:
            report["exact_sha256"] = review(args.directory, pins, inputs)
            report["status"] = "portable-exact-and-inputs-match"
        report["stage_sha256"] = hashlib.sha256(json.dumps(inputs["sha256"], sort_keys=True).encode()).hexdigest()
    except (ValueError, Blocked) as exc:
        report["error"] = str(exc)
    except (OSError, KeyError, TypeError, subprocess.SubprocessError):
        report["error"] = "missing, unreadable or invalid inputs, Git checkout or receipt"
    print(json.dumps(report, sort_keys=True))
    return int(report["status"] == "refused")


if __name__ == "__main__":
    sys.exit(main())
