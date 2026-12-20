"""Disposable Linux probe for the public catalog's post-replacement boundary."""
import hashlib
import os
from pathlib import Path
import subprocess
import sys
import tempfile

BASE = "7399ad28f86a2a17f1fa6448c1bb2f0650a5768c"
HERE = Path(__file__).resolve().parent
SOURCE = "16aa60e35f3c26ac4daf2333198821f2dfbd8c1adec13c62ddf3c7fac20702c3"
ANCHOR = """        guard save.session == session, issued[page.id] == page.revision else { return false }
        try write(page)
        return true"""
FAULT = r'''        #if FOLIO_TEST_POSTWRITE
        let env = ProcessInfo.processInfo.environment
        if page.id.uuidString == env["FOLIO_POSTWRITE_TARGET"], page.revision == 2,
           page.ink == Data("Studio B2 post-write".utf8),
           let marker = env["FOLIO_POSTWRITE_MARKER"], !FileManager.default.fileExists(atPath: marker) {
            enum ProbeError: Error { case afterWrite }
            let hit = "AFTER_WRITE \(page.id.uuidString) \(page.revision)"
            try Data(hit.utf8).write(to: URL(fileURLWithPath: marker), options: .withoutOverwriting)
            throw ProbeError.afterWrite
        }
        #endif
'''


def once(text, old, new):
    if text.count(old) != 1:
        raise RuntimeError("Unexpected source anchor")
    return text.replace(old, new)


def inject():
    stage = Path(os.environ["FOLIO_TEST_ROOT"]).resolve()
    path = stage / "direct/PageStore.swift"
    if path.resolve() != path or hashlib.sha256(path.read_bytes()).hexdigest() != SOURCE:
        raise RuntimeError("Unexpected staged PageStore")
    code = once(path.read_text(), ANCHOR, ANCHOR.replace("        return true", FAULT + "        return true"))
    path.write_text(code)
    print("TEST staged PageStore", hashlib.sha256(path.read_bytes()).hexdigest(), flush=True)


def run(catalog):
    if not __debug__ or sys.platform != "linux" or os.geteuid() == 0:
        raise RuntimeError("Run unprivileged on Linux with assertions enabled")
    os.umask(0o077)
    for key in ("GIT_DIR", "GIT_COMMON_DIR", "GIT_WORK_TREE", "GIT_INDEX_FILE", "GIT_OBJECT_DIRECTORY",
                "GIT_ALTERNATE_OBJECT_DIRECTORIES", "FOLIO_POSTWRITE_MARKER", "FOLIO_POSTWRITE_TARGET"):
        os.environ.pop(key, None)
    os.environ.update(GIT_NO_REPLACE_OBJECTS="1", GIT_NO_LAZY_FETCH="1", POSTWRITE_RUNNER=str(HERE / "run.py"))
    git = ["git", "-C", str(catalog.resolve())]
    if subprocess.check_output([*git, "rev-parse", "HEAD"], text=True).strip() != BASE:
        raise SystemExit("Expected public catalog " + BASE)
    with tempfile.TemporaryDirectory() as tmp:
        root = Path(tmp)
        archive = root / "source.tar"
        subprocess.run([*git, "archive", "-o", archive, BASE], check=True)
        subprocess.run(["tar", "-xf", archive, "-C", root], check=True)
        suite = root / "tests/catalog-route/receiver"
        # Reuse only the pinned synthetic seed, bridge and process helpers.
        helpers, _ = (suite / "check.mjs").read_text().split("// The same state request that fails")
        helpers = once(helpers, "watch(){},close,async later", "watch(){},close,pid:child.pid,async later")
        (suite / "probe.mjs").write_text(helpers + (HERE / "probe.mjs").read_text())
        # Preserve the existing Linux staging, seed and host compilation in both modes.
        launcher = (suite / "check.sh").read_text()
        start = launcher.index('  swiftc -swift-version "$mode"')
        build = launcher[start:launcher.index("elif [[", start)]
        calls = '''  timeout 30s bun --no-install "$here/probe.mjs" staged plain
  python3 -IB "$POSTWRITE_RUNNER" --inject
'''
        instrumented = once(build, "-D STAGED_CATALOG", "-D STAGED_CATALOG -D FOLIO_TEST_POSTWRITE")
        launcher = once(launcher, build, build + calls + instrumented)
        launcher = once(launcher, 'timeout 30s bun --no-install "$here/check.mjs" "${2:-}"',
                        '''for scenario in disabled retry-ok stale-replay stale-edit stale-revision stale-readback save retry; do
  timeout 30s bun --no-install "$here/probe.mjs" staged "$scenario"
done''')
        (suite / "probe.sh").write_text(launcher)
        for mode in ("5", "6"):
            print(f"Public catalog {BASE}, Swift language mode {mode}", flush=True)
            subprocess.run(["bash", suite / "probe.sh", mode, "staged"], cwd=root, check=True)
        print("HOLD live recovery after the injected error in both modes. Cold reopen recovered the edit.")


if __name__ == "__main__":
    if sys.argv[1:] == ["--inject"]:
        inject()
    elif len(sys.argv) == 2:
        run(Path(sys.argv[1]))
    else:
        raise SystemExit("Usage: python3 -IB run.py /path/to/public-catalog")
