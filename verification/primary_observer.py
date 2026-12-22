"""Fresh, separately pinned Linux rehearsal. Partial evidence, never a pass."""
import hashlib
import json
import os
from pathlib import Path
import secrets
import signal
import shutil
import subprocess
import sys
import tempfile

HARNESS_SHA = "ca5be7100c6bc2287c8eef5073f131dd6b0a8c07"
EXACT_SHA = "26396c4acb2ac22328b0f72f84af28f460e73c75"
# Provision this reviewed public checkout beside the verifier checkout.
# Neither candidate code nor environment variables select the observer.
HARNESS = Path(__file__).resolve().parents[2] / "folio-primary-harness"
FIXTURES = {
    "Navigation/Tests/Linux/Drain.swift": "0f8c59829ada61c332ed0d7f5290206e9e87c282",
    "Navigation/Tests/Linux/Host.swift": "8c79d429c597b6c0a92ea8596b3fe1aa8f76a85a",
    "Navigation/Tests/Linux/Probe.swift": "a930cc1ec57e5d9eef73ffb489bceaa19d538ee3",
    "Navigation/Tests/Linux/README.md": "3f8a6ae86628ec3cc9d624a1f699fa357e522196",
    "Navigation/Tests/Linux/combined.mjs": "23c872dd6a046780e3f530213c3af56da5d8eeff",
    "Navigation/Tests/Linux/compile.sh": "6128b12cb3f576a7aed22f753f07c3ebc86a48ad",
    "Navigation/Tests/Linux/finger.mjs": "2132fa881d37a6f8f3b02f370509c9f9003ba488",
    "Navigation/Tests/Linux/module.js": "ca7f1e00596fb152307e8f729f79cf5c5055f8f1",
    "Navigation/Tests/Linux/replay.mjs": "c36e4cc3e369f4d47684508a2d6c1a1df9a32c0e",
    "Navigation/Tests/Linux/run.sh": "936f149df4ef627699b4919837a48baec9c2f003",
    "tests/lasso/LinuxHost.swift": "795a97fa8fe09078e3866c2d30c62b8e4dc995df",
    "tests/lasso/Marks.swift": "10aecefdd233bdd5b6827ab9b9169c8879c02f43"
}
PRODUCTION = [
    "app.contract",
    "lasso.contract",
    "saved-library.contract",
    "toolbar.contract",
    "app.ts",
    "lasso.ts",
    "Library/fileNotebook.ts",
    "Library/NotebookOrganization.swift",
    "Library/FilingVisit.swift",
    "app.json",
    "assets/folio-app-icon.png",
    "Storage/Sources/FolioStorage/PageStore.swift",
    "Navigation/NotebookRoutes.swift",
    "Navigation/OriginalPageTurns.swift",
    "Navigation/SavedShelf.swift",
    "Navigation/WriterNavigation.swift",
    "Viewport/PageSwipe.swift",
    "Viewport/PaperViewport.swift",
    "modules/apple/FolioInk.swift",
    "modules/apple/InkLasso.swift",
    "modules/apple/InkNotebook.swift",
    "modules/apple/InkPages.swift",
    "modules/apple/LassoGeometry.swift"
]
GAPS = ("runtime qualification of pinned supplemental observers and compatibility fixture",)



POINT_SHA256 = "cb439fdd11aa4b4f43d20ee7a3c90cd4358c1c406fca4d80ae7260929c20dacf"
SUPPLEMENT_SHA = "2e913366d7089968ce97f042db2a785fdb725e7c"
SUPPLEMENTS = {"combined":"d11f066a6ae765d7a35461d084ee8cdc5465bdcc","replay":"c6024df80b93ce3607236678239e30e7792c5043"}

def swift_fixture(version, fixture=None):
    lines = version.splitlines()
    matches = lambda v: any(x == "Swift version "+v or x.startswith("Swift version "+v+" ") for x in lines)
    if matches("6.2.3"):
        if fixture is not None:
            raise ValueError("Point compatibility fixture forbidden on Swift 6.2.3.")
        return b""
    if not matches("6.1.2") or sys.platform != "linux":
        raise ValueError("Unsupported Swift version/platform.")
    if fixture is None:
        raise ValueError("Swift 6.1.2 requires approved external Point.swift.")
    if len(fixture) != 171 or not fixture.endswith(b"\n") or b"\r" in fixture or hashlib.sha256(fixture).hexdigest() != POINT_SHA256:
        raise ValueError("Point.swift size/digest mismatch.")
    return fixture

def validate_workspace_link(relative, literal):
    if relative != "@exact/actions" or literal != "../../packages/actions":
        raise ValueError("Unapproved external dependency link.")


def validate_workspace_files(tracked, observed):
    if not tracked or set(tracked) != set(observed):
        raise ValueError("Workspace target has missing or untracked files.")
    for path, data in tracked.items():
        if observed[path] != data:
            raise ValueError("Workspace tracked source changed.")
    return hashlib.sha256(b"".join(
        json.dumps((path, hashlib.sha256(tracked[path]).hexdigest())).encode()+b"\n"
        for path in sorted(tracked))).hexdigest()


def workspace_identity(exact):
    if git(exact, "rev-parse", "HEAD").decode().strip() != EXACT_SHA:
        raise ValueError("Workspace target requires pinned Exact HEAD.")
    target = exact / "packages/actions"
    # No symlink aliases in the target or its parents.
    if (exact / "packages").is_symlink() or target.is_symlink():
        raise ValueError("Workspace target alias forbidden.")
    tracked = {}
    modes = {}
    records = git(exact, "ls-tree", "-r", "-z", EXACT_SHA, "--", "packages/actions")
    for record in records.split(b"\0"):
        if not record:
            continue
        meta, raw_path = record.split(b"\t", 1)
        mode, kind, blob = meta.decode().split()
        path = raw_path.decode()
        if mode not in ("100644", "100755") or kind != "blob":
            raise ValueError("Workspace target contains non-regular tracked input.")
        if not path.startswith("packages/actions/"):
            raise ValueError("Workspace tracked path escaped allowlist.")
        tracked[path] = git(exact, "show", EXACT_SHA + ":" + path)
        modes[path] = mode
    observed = {}
    for path in target.rglob("*"):
        if path.is_symlink():
            raise ValueError("Workspace target contains symlink/cycle.")
        if path.is_file():
            relative = str(path.relative_to(exact))
            if relative not in modes or bool(path.stat().st_mode & 0o111) != (modes[relative] == "100755"):
                raise ValueError("Untracked workspace file or executable mode drift.")
            observed[relative] = path.read_bytes()
        elif path.is_dir():
            prefix = str(path.relative_to(exact)) + "/"
            if not any(name.startswith(prefix) for name in tracked):
                raise ValueError("Untracked workspace directory.")
        else:
            raise ValueError("Workspace target contains special input.")
    closure = validate_workspace_files(tracked, observed)
    return {"commit": EXACT_SHA,
            "tree": git(exact, "rev-parse", EXACT_SHA+"^{tree}").decode().strip(),
            "closure": closure}


def dependency_identity(root):
    root = root.resolve(strict=True)
    if not root.is_dir():
        raise ValueError("Missing dependency directory.")
    digest = hashlib.sha256()
    for path in sorted(root.rglob("*")):
        relative = str(path.relative_to(root))
        literal = os.readlink(path) if path.is_symlink() else None
        resolved = path.resolve(strict=True)
        if resolved != root and root not in resolved.parents:
            validate_workspace_link(relative, literal)
            exact = root.parent
            # Validate literal and canonical location before reading any target files.
            if resolved != exact / "packages/actions":
                raise ValueError("Workspace link target alias/escape.")
            record = (relative, literal, workspace_identity(exact))
            digest.update(json.dumps(record, sort_keys=True).encode()+b"\n")
            continue
        if literal is not None:
            digest.update(json.dumps((relative, "symlink", literal)).encode()+b"\n")
        if path.is_file():
            data = path.read_bytes()
            record = (relative, str(resolved.relative_to(root)), hashlib.sha256(data).hexdigest())
            digest.update(json.dumps(record).encode()+b"\n")
    return digest.hexdigest()


def tool_identity(records):
    observed = {}
    for name,row in records.items():
        executable = shutil.which(row["invocation"])
        if executable is None:
            raise ValueError("Tool selector no longer resolves: " + row["invocation"])
        target = Path(executable).resolve(strict=True)
        observed[name] = {"invocation": row["invocation"], "path": str(target),
                          "sha256": hashlib.sha256(target.read_bytes()).hexdigest()}
    return observed


def runtime_matches(records, dependency_root, expected_dependencies):
    return (tool_identity(records) == records
            and dependency_identity(dependency_root) == expected_dependencies)


def git(root, *args):
    return subprocess.check_output(["git", "-C", str(root), *args],
                                   stderr=subprocess.STDOUT, timeout=30)


def identity(root, allow_ignored=False):
    args = ["status", "--porcelain", "--untracked-files=all"]
    if not allow_ignored:
        args.append("--ignored=matching")
    if git(root, *args).strip():
        raise ValueError("Checkout is not clean.")
    return (git(root, "rev-parse", "HEAD").decode().strip(),
            git(root, "rev-parse", "HEAD^{tree}").decode().strip())


def source_bytes(root, sha, path, expected_blob=None):
    record = git(root, "ls-tree", sha, "--", path).decode().strip()
    if not record:
        raise ValueError("Missing source: " + path)
    meta, found = record.split("\t")
    mode, kind, blob = meta.split()
    if found != path or kind != "blob" or mode not in ("100644", "100755"):
        raise ValueError("Non-regular source: " + path)
    if expected_blob is not None and blob != expected_blob:
        raise ValueError("Trusted harness blob changed: " + path)
    return git(root, "show", sha + ":" + path)


def stage_sources(candidate, sha, harness, stage):
    # Read committed bytes only. Candidate harness files are never copied.
    manifest = {}
    for root, revision, paths in ((candidate, sha, {p: None for p in PRODUCTION}),
                                  (harness, HARNESS_SHA, FIXTURES)):
        for path, pin in paths.items():
            data = source_bytes(root, revision, path, pin)
            target = stage / path
            target.parent.mkdir(parents=True, exist_ok=True)
            target.write_bytes(data)
            manifest[path] = {"origin": "candidate" if pin is None else "harness",
                              "sha256": hashlib.sha256(data).hexdigest()}
    return manifest


def stop_group(child):
    """Stop our new-session process group, including a surviving descendant."""
    try:
        os.killpg(child.pid, signal.SIGTERM)
    except ProcessLookupError:
        pass
    try:
        child.wait(timeout=5)
    except subprocess.TimeoutExpired:
        pass
    # The leader exiting does not prove that its descendants exited.
    try:
        os.killpg(child.pid, signal.SIGKILL)
    except ProcessLookupError:
        pass
    try:
        child.wait(timeout=5)
    except subprocess.TimeoutExpired:
        return False
    try:
        os.killpg(child.pid, 0)
    except ProcessLookupError:
        return True
    return False


def completion(code, unchanged):
    if not unchanged:
        return "blocked", "Inputs changed during observation."
    if code:
        return "failed", "Trusted rehearsal failed."
    return "blocked", "Fresh rehearsal completed; missing observers: " + ", ".join(GAPS)


def run_rehearsal(candidate):
    result = dict(command=[], environment={}, exit_code=None, artifacts=[],
                  status="blocked", reason="Linux rehearsal prerequisites unavailable.")
    if sys.platform != "linux":
        return result, ""
    output = None
    try:
        candidate = Path(candidate).resolve(strict=True)
        before = identity(candidate)
        harness_before = identity(HARNESS)
        if harness_before[0] != HARNESS_SHA:
            raise ValueError("Trusted harness checkout differs from pin.")
        exact = Path(os.environ["EXACT_ROOT"]).resolve(strict=True)
        if exact == candidate or candidate in exact.parents:
            raise ValueError("Exact must be independent of candidate.")
        exact_before = identity(exact, allow_ignored=True)
        if exact_before[0] != EXACT_SHA:
            raise ValueError("Exact pin mismatch.")
        versions = {}
        tool_hashes = {}
        chrome = os.environ["CHROME"]
        for name, command in (("Bun", ["bun", "--version"]), ("Swift", ["swiftc", "--version"]),
                              ("Node", ["node", "--version"]), ("Chrome", [chrome, "--version"])):
            executable = shutil.which(command[0])
            if executable is None:
                raise ValueError("Missing executable: " + command[0])
            tool_hashes[name] = {"invocation": command[0], "path": str(Path(executable).resolve()),
                                 "sha256": hashlib.sha256(Path(executable).read_bytes()).hexdigest()}
            versions[name] = subprocess.check_output(command, timeout=30, text=True).strip()
        if versions["Bun"] != "1.4.2" or versions["Node"] != "v24.22.3":
            raise ValueError("Bun, Node, or Swift pin mismatch.")
        point_path = os.environ.get("FOLIO_POINT_FIXTURE")
        point_file = Path(point_path).resolve(strict=True) if point_path else None
        if point_file is not None and (point_file == candidate or candidate in point_file.parents):
            raise ValueError("Point fixture must be external to candidate.")
        point = swift_fixture(versions["Swift"], point_file.read_bytes() if point_file else None)
        dependencies = dependency_identity(exact / "node_modules")
        output = Path(tempfile.mkdtemp(prefix="folio-primary-observer-"))
        stage = output / "source"
        stage.mkdir()
        manifest = stage_sources(candidate, before[0], HARNESS, stage)
        for name, pin in SUPPLEMENTS.items():
            source = "verification/observers/linux/" + name + ".mjs"
            data = source_bytes(HARNESS, SUPPLEMENT_SHA, source, pin)
            target = "Navigation/Tests/Linux/" + name + ".mjs"
            (stage / target).write_bytes(data)
            manifest[target] = {"origin": "supplement", "commit": SUPPLEMENT_SHA, "blob": pin,
                                "sha256": hashlib.sha256(data).hexdigest()}
        if point:
            # Append only to the trusted Linux fixture compilation unit.
            host = stage / "Navigation/Tests/Linux/Host.swift"
            host.write_bytes(host.read_bytes()+b"\n"+point)
            manifest["Navigation/Tests/Linux/Host.swift"]["sha256"] = hashlib.sha256(host.read_bytes()).hexdigest()
            manifest["Point.swift"] = {"origin":"external compatibility fixture", "sha256":POINT_SHA256}
        binding = dict(dependencies=dependencies, sha=before[0], tree=before[1], exact=exact_before,
                       harness=harness_before, toolchain=versions, executables=tool_hashes,
                       fixtures=manifest, nonce=secrets.token_hex(32))
        (output / "binding.json").write_text(json.dumps(binding, indent=2))
        # The unchanged trusted runner demands a clean committed stage.
        # This private hybrid commit is identified separately, never as candidate SHA.
        subprocess.run(["git", "init", "-q", str(stage)], check=True)
        subprocess.run(["git", "-C", str(stage), "add", "."], check=True)
        subprocess.run(["git", "-C", str(stage), "-c", "user.name=Folio observer",
                        "-c", "user.email=observer@invalid", "commit", "-qm",
                        "Disposable candidate-source and pinned-harness stage"], check=True)
        binding["stage"] = identity(stage)
        (output / "binding.json").write_text(json.dumps(binding, indent=2))
        env = {k:v for k,v in os.environ.items() if k in ("PATH", "HOME", "CARGO_HOME", "RUSTUP_HOME", "CARGO_TARGET_DIR")}
        env.update(EXACT_ROOT=str(exact), CHROME=tool_hashes["Chrome"]["path"], EXACT_NO_CACHE="1",
                   EXACT_FEEDBACK="0", CARGO_NET_OFFLINE="true")
        command = ["bash", "Navigation/Tests/Linux/run.sh", str(output)]
        result.update(command=command, environment=binding)
        if not runtime_matches(tool_hashes, exact / "node_modules", dependencies):
            raise ValueError("Tool resolution or dependencies changed before dispatch.")
        with (output / "observer.log").open("wb") as log:
            child = subprocess.Popen(command, cwd=stage, env=env, stdout=log,
                                     stderr=subprocess.STDOUT, start_new_session=True)
            try:
                code = child.wait(timeout=1800)
            except subprocess.TimeoutExpired:
                stopped = stop_group(child)
                raise ValueError("Observer timed out; " + ("owned process group absent." if stopped
                                 else "owned process-group cleanup could not be confirmed."))
        result["exit_code"] = code
        runtime_unchanged = (runtime_matches(tool_hashes, exact / "node_modules", dependencies)
                             and (point_file is None or point_file.read_bytes() == point))
        unchanged = (runtime_unchanged and identity(candidate) == before and identity(HARNESS) == harness_before
                     and identity(exact, allow_ignored=True) == exact_before
                     and identity(stage) == tuple(binding["stage"]))
        result["status"], result["reason"] = completion(code, unchanged)
    except (OSError, KeyError, ValueError, subprocess.SubprocessError) as error:
        result.update(status="blocked", reason=str(error))
    if output is not None:
        result["artifacts"] = [{"label":"Fresh observer directory", "location":str(output)}]
        (output / "result.json").write_text(json.dumps(result, indent=2))
    # Never accept candidate PASS strings or a preexisting manifest as readiness.
    return result, ""
