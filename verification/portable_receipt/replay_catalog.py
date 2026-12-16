"""Linux-only synthetic catalog receipt check. Supply the clean public 7399ad2 checkout."""
import hashlib
import json
from pathlib import Path
import shutil
import subprocess
import sys
import tempfile

HERE = Path(__file__).resolve().parent
sys.path.insert(0, str(HERE))
from ipad_inputs import CATALOG_COMMIT, CATALOG_TREE, INPUTS, git


def replay(repo, temp):
    identity = git(repo, "rev-parse", "--show-toplevel", "HEAD", "HEAD^{tree}").decode().splitlines()
    assert identity == [str(repo), CATALOG_COMMIT, CATALOG_TREE]
    assert not git(repo, "status", "--porcelain", "--untracked-files=all")
    for name in ("verification/test_direct_ipad.py", "scripts/run-ios.sh", "scripts/ipad.py"):
        assert (repo / name).read_bytes() == git(repo, "cat-file", "blob", CATALOG_COMMIT + ":" + name)

    # Only the pinned public fixture runs the wrapper. Its command path is closed.
    sys.path.insert(0, str(repo / "verification"))
    import test_direct_ipad as wrapper
    case = wrapper.DirectIPad()
    try:
        root, result, _ = case.invoke("--ipad", wrapper.UDID)
        assert result.returncode == 0
        [config] = (root / "tmp").rglob("app.json")
        case.check_files(config.parent, wrapper.FILES)
        stage = shutil.copytree(config.parent, temp / "catalog", symlinks=True)
    finally:
        case.doCleanups()

    pins = dict(commit=CATALOG_COMMIT, tree=CATALOG_TREE, run="synthetic-catalog-only")
    evidence = temp / "receipt"
    evidence.mkdir()
    log = (HERE / "fixtures/exact.txt").read_bytes()
    (evidence / "exact.log").write_bytes(log)
    row = dict(pins, exit=0, sha256=hashlib.sha256(log).hexdigest())
    (evidence / "exact.json").write_text(json.dumps(row))
    receipt = evidence / "inputs.json"

    def check(label, *, mode="check", path=stage, catalog=True, error=None, **changes):
        command = [sys.executable, "-I", "-B", HERE / "ipad_inputs.py", mode, evidence,
                   "--candidate", repo, "--stage", path]
        if catalog:
            command.append("--pinned-catalog")
        for key, value in (pins | changes).items():
            command.extend(["--" + key, value])
        p = subprocess.run(command, capture_output=True, text=True, timeout=15)
        result = json.loads(p.stdout)
        assert result["native_verified"] is result["ipad_verified"] is False
        if error:
            assert p.returncode == 1 and result["status"] == "refused" and error in result["error"], result
        else:
            assert p.returncode == 0 and result["profile"] == "catalog-7399ad2", result
            assert result["status"] == ("inputs-recorded" if mode == "record" else "portable-exact-and-inputs-match")
        print(label, p.returncode, result.get("error", result["status"]))
        return result

    # Wrong nine-file shape, but from the very same source, with correct Demo identity.
    stale = temp / "legacy"
    for source in INPUTS:
        destination = stale / wrapper.staged_name(source)
        destination.parent.mkdir(parents=True, exist_ok=True)
        shutil.copy(stage / source if source == "app.json" else repo / source, destination)
    check("wrong nine", mode="record", path=stale, error="staged roster")
    check("no legacy fallback", mode="record", path=stale, catalog=False, error="requires --pinned-catalog")
    loop = temp / "loop"
    loop.symlink_to(loop)
    check("unresolvable stage", mode="record", path=loop, error="without aliases")
    assert not receipt.exists()

    captured = check("catalog", mode="record")
    original = receipt.read_bytes()
    saved = json.loads(original)
    paths = {wrapper.staged_name(s) for s in wrapper.FILES}
    assert len(paths) == 14 and sum(p.endswith(".swift") for p in paths) == 7
    assert saved["sha256"] == {p: hashlib.sha256((stage / p).read_bytes()).hexdigest() for p in paths}
    assert check("match")["stage_sha256"] == captured["stage_sha256"]
    check("wrong tree", tree="0"*40, error="wrong public catalog")
    receipt.write_text(json.dumps(saved | {"tree": "0"*40}))
    check("stale receipt", error="staged-input receipt")
    receipt.write_bytes(original)

    key = "modules/apple/CatalogReceiver.swift"
    module = stage / key
    copy = module.rename(temp / "saved.swift")
    module.symlink_to(copy)
    check("same bytes via alias", error="invalid-entry")
    module.unlink()
    module.write_bytes(copy.read_bytes() + b" ")
    saved["sha256"][key] = hashlib.sha256(module.read_bytes()).hexdigest()
    receipt.write_text(json.dumps(saved))
    check("changed and rehashed", error="staged roster")
    receipt.write_bytes(original)
    copy.replace(module)
    assert check("restored")["stage_sha256"] == captured["stage_sha256"]
    print("SYNTHETIC 14 inputs, 7 Swift, no native or iPad verification", captured["stage_sha256"])


if __name__ == "__main__":
    if not __debug__ or sys.platform != "linux" or len(sys.argv) != 2:
        sys.exit("Run with assertions enabled on Linux and one clean public catalog checkout")
    with tempfile.TemporaryDirectory() as tmp:
        replay(Path(sys.argv[1]).resolve(strict=True), Path(tmp))
