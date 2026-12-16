"""Replay the staged Folio entry on Linux. No native APIs or simulator commands."""
import argparse
import hashlib
import json
import os
from pathlib import Path
import shutil
import signal
import socket
import subprocess
import sys
import tempfile
import time

HERE = Path(__file__).resolve().parent
ROOT = HERE.parents[1]
sys.path[:0] = [str(HERE), str(ROOT / "verification")]
from flow import run
from test_direct_ipad import DEMO, DirectIPad, FILES, PIN, UDID, staged_name


def stage(tmp, output):
    # Command doubles from the existing wrapper tests are the only iPad-shaped calls.
    case = DirectIPad()
    try:
        directory, result, _ = case.invoke("--ipad", UDID)
        assert result.returncode == 0, result.stderr
        [config] = (directory / "tmp").rglob("app.json")
        app = shutil.copytree(config.parent, tmp / "app")
    finally:
        case.doCleanups()
    expected = json.loads((ROOT / "app.json").read_text())
    expected["app"]["id"] = expected["id"] = DEMO
    expected["app"]["name"] = expected["name"] = "Folio Demo"
    assert json.loads((app / "app.json").read_text()) == expected
    roster = {}
    for source in FILES:
        dest = staged_name(source)
        data = (app / dest).read_bytes()
        assert source == "app.json" or data == (ROOT / source).read_bytes(), source
        roster[dest] = hashlib.sha256(data).hexdigest()
    assert set(roster) == {str(p.relative_to(app)) for p in app.rglob("*") if p.is_file()}

    # Stage Swift packages next to the app, outside Exact's flat native module.
    # Track the flat receiver sources and the package-only inventory separately.
    packages = {}
    for name, module, required in (
        ("NotebookPages", "NotebookPages", ["NotebookPages", "CatalogReceiver"]),
        ("FolioLibrary", "FolioLibrary", ["LibraryStore", "LibraryPlacement", "LibraryFind", "LibrarySearch"]),
        ("Storage", "FolioStorage", ["PageStore"]),
    ):
        folder = ROOT / name
        sources = [folder / "Sources" / module / (unit + ".swift") for unit in required]
        assert set(sources) == set((folder / "Sources").rglob("*.swift")), name
        for src in [folder / "Package.swift", *sources]:
            assert src.is_file() and not src.is_symlink()
            rel = src.relative_to(ROOT)
            to = tmp / "packages" / rel
            to.parent.mkdir(parents=True, exist_ok=True)
            shutil.copyfile(src, to)
            packages[str(rel)] = hashlib.sha256(to.read_bytes()).hexdigest()
    linked = {name: digest for name, digest in packages.items() if name in FILES}
    assert len(linked) == 5 and all(roster[staged_name(src)] == digest for src, digest in linked.items())
    receipt = dict(exact=PIN, scope="Linux Exact staging", wrapper=roster,
                   stagedCatalogSources=linked, packageOnly={k: v for k, v in packages.items() if k not in linked},
                   nativeEvidence=False)
    (output / "inputs.json").write_text(json.dumps(receipt, indent=2, sort_keys=True) + "\n")
    print(f"PASS {len(roster)} direct inputs, {len(linked)} flat catalog sources, no Apple build", flush=True)
    return app


def preview(app, out, video):
    with socket.socket() as sock:
        sock.bind(("127.0.0.1", 0))
        port = str(sock.getsockname()[1])
    # Keep every authored Contract and the TS dispatch intact. Only supply a test NativeModule.
    (app / "app.ts").rename(app / "bridge.ts")
    (app / "app.ts").write_text((HERE / "host.ts").read_text().replace("__PORT__", port))
    env = dict(os.environ, EXACT_APP_DIR=str(app), EXACT_FEEDBACK="0", FOLIO_PORT=port)
    cmd = """const {run} = await import(process.env.EXACT_ROOT+"/scripts/app-cli.mjs");
    process.exit(await run({dir:process.cwd(),name:"folio",exact2:process.env.EXACT_ROOT,
      args:["dev","--port",process.env.FOLIO_PORT]}));"""
    log = out / "exact.log"
    with log.open("w") as stream:
        child = subprocess.Popen(["bun", "--no-install", "-e", cmd], cwd=app, env=env,
                                 start_new_session=True, stdout=stream, stderr=subprocess.STDOUT)
        try:
            deadline = time.monotonic() + 90
            while "plan ready" not in log.read_text():
                if child.poll() is not None or time.monotonic() > deadline:
                    raise RuntimeError(log.read_text()[-1200:])
                time.sleep(.15)
            assert (app / "bridge.ts").read_bytes() == (ROOT / "app.ts").read_bytes()
            for source in FILES:
                if source.endswith(".contract"):
                    assert (app / source).read_bytes() == (ROOT / source).read_bytes()
            run(port, out, video)
        finally:
            if child.poll() is None:
                os.killpg(child.pid, signal.SIGTERM)
                child.wait(timeout=10)


if __name__ == "__main__":
    cli = argparse.ArgumentParser(description=__doc__)
    cli.add_argument("out", type=Path, help="fresh private directory")
    cli.add_argument("--video", action="store_true", help="requires Playwright ffmpeg")
    args = cli.parse_args()
    if not __debug__ or sys.platform != "linux":
        raise RuntimeError("Use Linux with Python assertions enabled")
    os.umask(0o077)
    args.out.mkdir(parents=True)
    exact = Path(os.environ["EXACT_ROOT"])
    assert subprocess.check_output(["git", "-C", exact, "rev-parse", "HEAD"], text=True).strip() == PIN
    assert not subprocess.check_output(["git", "-C", exact, "status", "--porcelain"])
    assert subprocess.check_output(["bun", "--version"], text=True).strip() == "1.4.2"
    with tempfile.TemporaryDirectory() as temp:
        preview(stage(Path(temp), args.out), args.out, args.video)
