"""Linux-only flat module inventory. Use the existing wrapper with command doubles."""
import json
from pathlib import Path
import shutil
import sys

ROOT = Path(__file__).resolve().parents[3]
sys.path.insert(0, str(ROOT / "verification"))
from test_direct_ipad import DEMO, DirectIPad, UDID

SWIFT = ("LibraryStore", "LibraryPlacement", "PageStore", "NotebookPages",
         "CatalogReceiver", "CatalogAdapter", "CatalogModule")


def check_initializer(module, output):
    # Linux skips the iOS conditional. Type-check its actual lazy session and
    # nested self capture against the real adapter. Stand in only for the
    # platform payload and context. Never run this probe or infer iOS support.
    source = (module / "CatalogModule.swift").read_text()
    start = source.index("@MainActor fileprivate lazy var session")
    body = source[start:source.index("override func later(", start)]
    assert body.count("self.session.closed") == 1
    assert body.count("PKDrawing().dataRepresentation()") == 1
    assert body.count("try PKDrawing(data: $0)") == 1
    body = body.replace("PKDrawing().dataRepresentation()", "Data()")
    body = body.replace("try PKDrawing(data: $0)", "Data($0)")
    probe = """import Foundation
private final class SessionCompileProbe {
    struct Context {
        let data: URL
        func changed(_ name: String) {}
    }
    let context = Context(data: URL(fileURLWithPath: "/"))
""" + body + "}\n"
    with output.open("x") as new_file:
        new_file.write(probe)


def stage(out, probe=None):
    if not __debug__ or sys.platform != "linux":
        raise RuntimeError("Use Linux with assertions enabled")
    case = DirectIPad()
    try:
        root, result, _ = case.invoke("--ipad", UDID)
        assert result.returncode == 0, result.stderr
        [manifest] = (root / "tmp").rglob("app.json")
        assert json.loads(manifest.read_text())["id"] == DEMO
        module = manifest.parent / "modules/apple"
        observed = {p.name for p in module.iterdir()}
        expected = {name + ".swift" for name in SWIFT}
        assert observed == expected, ("Wrong direct-demo Swift closure", sorted(observed), sorted(expected))
        assert all(p.is_file() and not p.is_symlink() for p in module.iterdir())
        shutil.copytree(module, out)
        if probe is not None:
            check_initializer(out, probe)
        print("PASS isolated demo module", ", ".join(sorted(observed)))
    finally:
        case.doCleanups()


if __name__ == "__main__":
    stage(Path(sys.argv[1]), Path(sys.argv[2]) if len(sys.argv) == 3 else None)
