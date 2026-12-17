#!/usr/bin/env python3
"""Build the pinned Folio Simulator app and run one standalone XCTest case."""
import argparse
import hashlib
import json
import os
from pathlib import Path
import platform
import plistlib
import re
import shutil
import signal
import subprocess
import tempfile
import time

HERE = Path(__file__).resolve().parent
REPO = HERE.parents[2]
FOLIO = "607228c1eeb1a4477de29f4e8454708d05c8a12d"
EXACT = "26396c4acb2ac22328b0f72f84af28f460e73c75"
BUNDLE = "com.lukebrevoort.folio"
RUNNER = "com.lukebrevoort.folio.reopentests.xctrunner"
TEST = "FolioReopen/FolioReopenTests/testDrawCommitAndReopen"
UUID = re.compile(r"[0-9a-fA-F]{8}(?:-[0-9a-fA-F]{4}){3}-[0-9a-fA-F]{12}")
PROOF = re.compile(
    rb"FOLIO-XCTEST-PROOF page=(?P<page>[0-9a-fA-F]{8}(?:-[0-9a-fA-F]{4}){3}-[0-9a-fA-F]{12}) "
    rb"revision=(?P<revision>[1-9][0-9]*) sha256=(?P<sha>[0-9a-f]{64}) strokes=1 "
    rb"marked=(?P<marked>[0-9]+) restored=(?P<restored>[0-9]+)"
)


def require(yes, reason):
    if not yes:
        raise RuntimeError(reason)


def allowed_sign(args, root):
    # Exact's pinned Simulator packager always supplies a final target path.
    if len(args) < 3:
        return False
    options = iter(args[:-1])
    flags = {}
    try:
        for flag in options:
            if flag in flags:
                return False
            if flag in ("--sign", "--entitlements"):
                flags[flag] = next(options)
            elif flag in ("--force", "--timestamp=none"):
                flags[flag] = True
            else:
                return False
        return flags.get("--sign") == "-" and all(
            Path(p).resolve(strict=True).is_relative_to(root)
            for p in [args[-1], *([flags["--entitlements"]] if "--entitlements" in flags else [])]
        )
    except (OSError, StopIteration):
        return False


def proof_in(directory):
    matches = []
    for file in directory.rglob("*"):
        if not file.is_file() or file.is_symlink() or file.stat().st_size > 512:
            continue
        data = file.read_bytes()
        marker = PROOF.fullmatch(data)
        if marker:
            marked, restored = map(int, marker.group("marked", "restored"))
            require(marked >= 8 and marked * 8 <= restored * 10 <= marked * 10,
                    "Invalid evidence counts")
            matches.append(data)
    require(len(matches) == 1, "Expected one proof attachment")
    return matches[0]


def validate_store(store, proof):
    marker = PROOF.fullmatch(proof)
    require(marker, "Malformed proof")
    active = marker["page"].decode().upper()
    index = plistlib.loads((store / "folio-notebook.plist").read_bytes())
    require(index.get("active") == active and index.get("order") == [active]
            and index.get("pendingCreation") is None, "Persisted notebook mismatch")
    page = plistlib.loads((store / "folio-pages" / f"{active}.folio-page").read_bytes())
    require(page.get("id") == active and page.get("format") == 1
            and page.get("revision") == int(marker["revision"])
            and hashlib.sha256(page["ink"]).hexdigest() == marker["sha"].decode(),
            "Persisted page or ink mismatch")


def configuration(runner, bundle, app, store):
    return {"FolioReopen": {
        "IsUITestBundle": True,
        "TestHostPath": str(runner),
        "TestBundlePath": str(bundle),
        "UITargetAppPath": str(app),
        "TestingEnvironmentVariables": {"FOLIO_XCTEST_STORE": str(store)},
    }, "__xctestrun_metadata__": {"FormatVersion": 1}}


RUN_PHASES = frozenset({
    "configuration", "evidence-directory", "workspace", "toolchain", "simulator-inventory",
    "simulator-create", "simulator-boot", "simulator-boot-status", "simulator-appearance",
    "pinned-sources",
    "dependencies", "hermes", "folio-build", "verify-build", "install", "xctest-runner",
    "xctest", "xctest-result",
})
CLEANUP_PHASES = frozenset({"simulator-cleanup", "workspace-cleanup"})


class Progress:
    def __init__(self):
        self.active = None
        self.last_attempted = "none"
        self.last_completed = "none"
        self.private_log = None

    def start(self, phase):
        if phase not in RUN_PHASES | CLEANUP_PHASES:
            raise ValueError("Unknown harness phase")
        self.complete()
        self.active = phase
        if phase in RUN_PHASES:
            self.last_attempted = phase
        print(f"PHASE {phase} started", flush=True)

    def complete(self):
        if self.active is not None:
            print(f"PHASE {self.active} completed", flush=True)
            if self.active in RUN_PHASES:
                self.last_completed = self.active
            self.active = None

    def fail(self, error, *, outer=False):
        if isinstance(error, subprocess.TimeoutExpired):
            reason = "command-timeout"
        elif isinstance(error, OSError):
            reason = "filesystem-or-os"
        elif isinstance(error, subprocess.CalledProcessError):
            reason = "command-failed"
        else:
            reason = "validation-or-unexpected"
        phase = self.active or "none"
        label = "OUTER_FAILURE" if outer else "FAILURE"
        print(f"{label} phase={phase} reason={reason} "
              f"last-attempted={self.last_attempted} last-completed={self.last_completed}", flush=True)
        self.active = None
        self.record_private(f"{label} {phase}", error)

    def record_private(self, label, error):
        if self.private_log is not None:
            try:
                with self.private_log.open("ab") as log:
                    log.write(f"\n{label}: {error!r}\n".encode(errors="backslashreplace"))
            except OSError:
                # Public phase data has already been written.
                pass


def run_command(args, *, cwd, env, log, seconds, merge=False):
    log.flush()
    try:
        output = subprocess.run(
            [str(arg) for arg in args], cwd=cwd, env=env, stdin=subprocess.DEVNULL,
            stdout=subprocess.PIPE, stderr=subprocess.STDOUT if merge else log, timeout=seconds,
        )
    except subprocess.TimeoutExpired as error:
        # stdout is the pipe's byte stream, including stderr only in merge mode.
        # In split mode stderr has already been written directly to the log.
        if error.stdout:
            try:
                log.write(error.stdout)
                log.flush()
            except OSError:
                # A failed diagnostic write must not replace the timeout.
                pass
        raise
    log.write(output.stdout)
    log.flush()
    output.check_returncode()
    return output.stdout.decode().strip()


EXACT_BUILD_STEPS = ("prepare", "cargo", "swift", "arms", "modules", "package")
BUILD_HEARTBEAT_LIMIT = 80


# Fixed labels only. Exact also sends Cargo output to JSON pipes and module-specific logs.
CARGO_UNITS = ("trust-gate", "exact-svg-raster", "exact-canvas-vello", "exact-js-bake-tool", "ios-staticlib")


def cargo_unit(args):
    # Ignore any rustc arguments passed through after Cargo's separator.
    if "--" in args:
        args = args[:args.index("--")]

    def option(flag):
        return args[args.index(flag) + 1] if flag in args[:-1] else None

    if args[:1] == ["build"]:
        if option("--bin") == "exact-update-trust-gate-check":
            return "trust-gate"
        if option("-p") == "exact-js-bake-tool" and option("--target") == "aarch64-apple-darwin":
            return "exact-js-bake-tool"
    if args[:1] == ["rustc"] and option("--target") == "aarch64-apple-ios-sim":
        if option("--crate-type") == "staticlib":
            return "ios-staticlib"
        if option("--crate-type") == "cdylib" and option("-p") in ("exact-svg-raster", "exact-canvas-vello"):
            return option("-p")
    return None


def dispatch_cargo(argv):
    probe = Path(argv[0]).parent.resolve()
    # Preserve rustup's cargo basename and the existing signing guard on PATH.
    search = os.pathsep.join(part for part in os.get_exec_path() if Path(part).resolve() != probe)
    cargo = shutil.which("cargo", path=search)
    require(cargo, "Missing Cargo executable")
    unit = cargo_unit(argv[1:])
    if unit:
        (probe / (unit + ".seen")).touch()
    os.execv(cargo, [cargo, *argv[1:]])


def run_folio_build(args, *, cwd, env, log, seconds, heartbeat=30, poll_interval=0.25):
    """Relay only Exact's fixed step tags while keeping command bytes private."""
    tags = {f"exact-step {step}".encode(): index for index, step in enumerate(EXACT_BUILD_STEPS)}
    probe = Path(env["FOLIO_ADHOC_ROOT"]) / "cargo-probe" if "FOLIO_ADHOC_ROOT" in env else None
    if probe:
        probe.mkdir()
        (probe / "cargo").symlink_to(Path(__file__).resolve())
        env = env | {"PATH": os.pathsep.join([str(probe), env["PATH"]])}
    pending_units = list(CARGO_UNITS)
    last_index = -1
    heartbeats = 0
    pending = b""
    discard = False
    started = time.monotonic()
    deadline = started + seconds
    next_heartbeat = started + heartbeat

    def report(state):
        elapsed = int(time.monotonic() - started)
        last = EXACT_BUILD_STEPS[last_index] if last_index >= 0 else "awaiting-exact"
        print(f"BUILD state={state} exact-step={last} elapsed-seconds={elapsed} "
              f"budget-seconds={seconds}", flush=True)

    def observe(chunk):
        nonlocal pending, discard, last_index
        lines = chunk.split(b"\n")
        for fragment in lines[:-1]:
            if not discard:
                step = tags.get(pending + fragment)
                if step is not None and step > last_index:
                    last_index = step
                    report("observed")
            pending, discard = b"", False
        if not discard:
            pending += lines[-1]
            if len(pending) > 64:
                pending, discard = b"", True

    log.flush()
    report("started")
    try:
        wait_flags = os.WEXITED | os.WNOHANG | os.WNOWAIT
        with open(log.name, "rb", buffering=0) as source:
            source.seek(log.tell())
            child = subprocess.Popen(
                [str(arg) for arg in args], cwd=cwd, env=env | {"EXACT_BUILD_STEPS": "1"},
                stdin=subprocess.DEVNULL, stdout=log, stderr=subprocess.STDOUT,
                start_new_session=True,
            )
            try:
                while True:
                    status = os.waitid(os.P_PID, child.pid, wait_flags)
                    chunk = source.read(65536)
                    if chunk:
                        observe(chunk)
                    if probe:
                        for unit in pending_units.copy():
                            if (probe / (unit + ".seen")).is_file():
                                pending_units.remove(unit)
                                elapsed = int(time.monotonic() - started)
                                print(f"CARGO dispatch={unit} elapsed-seconds={elapsed}", flush=True)
                    now = time.monotonic()
                    if status is not None and (not chunk or now >= deadline):
                        break
                    if now >= deadline:
                        raise subprocess.TimeoutExpired(args, seconds)
                    if now >= next_heartbeat and heartbeats < BUILD_HEARTBEAT_LIMIT:
                        report("heartbeat")
                        heartbeats += 1
                        next_heartbeat = now + heartbeat
                    if not chunk:
                        time.sleep(min(poll_interval, deadline - now))
            finally:
                # Keep the session leader waitable until after signaling its group so its ID
                # cannot be recycled. Refuse to signal if we no longer own the child.
                os.waitid(os.P_PID, child.pid, wait_flags)
                try:
                    os.killpg(child.pid, signal.SIGKILL)
                except ProcessLookupError:
                    pass
                child.wait(timeout=5)
        if child.returncode:
            raise subprocess.CalledProcessError(child.returncode, args)
        report("completed")
    except subprocess.TimeoutExpired:
        report("timed-out")
        raise
    except (OSError, subprocess.CalledProcessError):
        report("failed")
        raise
    finally:
        log.seek(0, os.SEEK_END)


def run(parent, runtime, device_type, *, build_only=False):
    progress = Progress()
    try:
        return run_native(parent, runtime, device_type, progress, build_only=build_only)
    except Exception as error:
        progress.fail(error, outer=True)
        return 1


def run_native(parent, runtime, device_type, progress, *, build_only=False):
    progress.start("configuration")
    env = os.environ.copy()
    require(platform.system() == "Darwin" and platform.machine() == "arm64", "Requires arm64 macOS")
    require(not any(env.get(name) for name in (
        "EXACT_PROFILE", "EXACT_IDENTITY", "EXACT_DEVELOPER_ID", "EXACT_APPSTORE_ID",
        "EXACT_APPLE_CODESIGN", "APPLE_ID", "APP_STORE_CONNECT_API_KEY",
    )), "Unexpected signing inputs")
    require(all(hasattr(os, name) for name in ("waitid", "P_PID", "WEXITED", "WNOHANG", "WNOWAIT", "killpg")),
            "Requires POSIX waitid and process groups (Python 3.13 or later on macOS)")
    # Suppress inherited Exact build modes and pass no signing selectors to tools.
    env = {key: value for key, value in env.items() if key in (
        "PATH", "HOME", "TMPDIR", "USER", "LOGNAME", "DEVELOPER_DIR", "RUSTUP_HOME", "CARGO_HOME",
        "LANG", "LC_ALL", "SSL_CERT_FILE", "SSL_CERT_DIR",
    )}
    require(re.fullmatch(r"com\.apple\.CoreSimulator\.SimRuntime\.iOS-27-[01]", runtime), "Unsupported runtime")
    require(device_type.startswith("com.apple.CoreSimulator.SimDeviceType.iPad-"), "Expected iPad device type")
    progress.start("evidence-directory")
    parent = parent.resolve(strict=True)
    require(parent.is_dir() and not parent.is_relative_to(REPO), "Evidence must be outside the checkout")
    evidence = Path(tempfile.mkdtemp(prefix="folio-xctest-", dir=parent))
    simulator = None
    passed = False
    progress.start("workspace")
    progress.private_log = evidence / "failures.log"
    with tempfile.TemporaryDirectory(prefix="folio-xctest-build-") as directory, (
        evidence / "commands.log"
    ).open("w+b") as log:
        scratch = Path(directory).resolve()

        def command(*args, cwd=scratch, seconds=60, merge=False):
            return run_command(args, cwd=cwd, env=env, log=log, seconds=seconds, merge=merge)

        def plist(path, values):
            path.write_bytes(plistlib.dumps(values))

        def sign(path, *options):
            command("codesign", "--force", "--sign", "-", *options, path)

        try:
            progress.start("toolchain")
            require(command("xcrun", "--sdk", "iphonesimulator", "--show-sdk-version") == "27.1", "SDK mismatch")
            require(command("xcodebuild", "-version").splitlines()[0] == "Xcode 27.1", "Xcode mismatch")
            require(command("bun", "--version") == "1.4.2", "Bun mismatch")
            require(command("cargo", "+1.100.1", "--version").startswith("cargo 1.100.1 "), "Cargo mismatch")
            require("Swift version 6.4" in command("xcrun", "swift", "--version"), "Swift mismatch")
            sdk_platform = Path(command("xcrun", "--sdk", "iphonesimulator", "--show-sdk-platform-path"))
            require(sdk_platform.name == "iPhoneSimulator.platform", "Wrong platform")

            progress.start("simulator-inventory")
            runtimes = json.loads(command("xcrun", "simctl", "list", "runtimes", "--json"))
            devices = json.loads(command("xcrun", "simctl", "list", "devicetypes", "--json"))
            supported = [
                candidate for candidate in runtimes["runtimes"]
                if candidate["identifier"] == runtime and candidate["isAvailable"]
                and any(device["identifier"] == device_type for device in candidate["supportedDeviceTypes"])
            ]
            require(len(supported) == 1 and any(
                device["identifier"] == device_type for device in devices["devicetypes"]
            ), "Required Simulator runtime and iPad combination unavailable")
            progress.start("simulator-create")
            simulator = command("xcrun", "simctl", "create", "Folio XCTest Disposable", device_type, runtime)
            require(UUID.fullmatch(simulator), "Missing newly created device UUID")
            progress.start("simulator-boot")
            command("xcrun", "simctl", "boot", simulator)
            progress.start("simulator-boot-status")
            command("xcrun", "simctl", "bootstatus", simulator, "-b", seconds=180)
            if not build_only:
                progress.start("simulator-appearance")
                command("xcrun", "simctl", "ui", simulator, "appearance", "light", seconds=60)

            progress.start("pinned-sources")
            app_source, exact, output = scratch / "folio", scratch / "exact", scratch / "output"
            command("git", "clone", "--shared", "--no-checkout", REPO, app_source)
            command("git", "switch", "--detach", FOLIO, cwd=app_source)
            require(command("git", "rev-parse", "HEAD", cwd=app_source) == FOLIO, "Folio pin mismatch")
            command("bash", app_source / "scripts/fetch-exact.sh", exact, seconds=300)
            require(command("git", "rev-parse", "HEAD", cwd=exact) == EXACT, "Exact pin mismatch")
            guard = scratch / "guard"
            guard.mkdir()
            shim = guard / "codesign"
            shim.symlink_to(Path(__file__).resolve())
            env.update(
                PATH=f"{guard}:{env['PATH']}",
                FOLIO_ADHOC_ROOT=str(scratch),
                EXACT_ROOT=str(exact),
                EXACT_FEEDBACK="0",
                EXACT_APPLE_OUTPUT=str(output),
                EXACT_IOS_SIM_ARCH="arm64",
                EXACT_UPDATE_TRUST="development",
                HERMES_LEAN_SYS_MIRROR="https://github.com/expo/ibex2/releases/download",
            )
            progress.start("dependencies")
            command("rustup", "toolchain", "install", "1.100.1", "--profile", "minimal",
                    "--component", "llvm-tools", "--target", "aarch64-apple-ios-sim", "--no-self-update", seconds=300)
            command("bun", "install", "--frozen-lockfile", cwd=exact, seconds=300)
            command("cargo", "+1.100.1", "fetch", "--locked", cwd=exact, seconds=300)
            progress.start("hermes")
            command("cargo", "+1.100.1", "run", "--locked", "--manifest-path",
                    "vendor/ibex/crates/hermes-lean-sys-installer/Cargo.toml", "--",
                    "--target", "aarch64-apple-ios-sim", cwd=exact, seconds=600)
            progress.start("folio-build")
            run_folio_build(
                ["bash", app_source / "scripts/run-ios.sh", "--build-only"],
                cwd=app_source, env=env, log=log, seconds=2400,
            )
            progress.start("verify-build")
            apps = []
            for candidate in output.rglob("*.app"):
                info_file = candidate / "Info.plist"
                if info_file.is_file():
                    info = plistlib.loads(info_file.read_bytes())
                    if info.get("CFBundleIdentifier") == BUNDLE:
                        apps.append((candidate, info))
            require(len(apps) == 1, "Expected exactly one built Folio app")
            app, info = apps[0]
            require(info["CFBundleSupportedPlatforms"] == ["iPhoneSimulator"], "Folio is not Simulator-only")
            require(not list(app.rglob("embedded.mobileprovision")), "Unexpected provisioning profile")
            executable = info["CFBundleExecutable"]
            binary_sha = hashlib.sha256((app / executable).read_bytes()).hexdigest()
            signature = command("/usr/bin/codesign", "-dv", "--verbose=4", app, merge=True)
            require("Signature=adhoc" in signature.splitlines(), "Expected ad-hoc signature")

            if not build_only:
                progress.start("install")
                command("xcrun", "simctl", "install", simulator, app)
                installed = Path(command("xcrun", "simctl", "get_app_container", simulator, BUNDLE, "app"))
                require(hashlib.sha256((installed / executable).read_bytes()).hexdigest() == binary_sha, "Installed binary mismatch")
                container = Path(command("xcrun", "simctl", "get_app_container", simulator, BUNDLE, "data"))
                store = container / "Library/Application Support/exact" / BUNDLE / "data"
                require(not store.exists(), "Expected a fresh Folio app data store")

                progress.start("xctest-runner")
                developer = sdk_platform / "Developer"
                runner = scratch / "FolioReopen-Runner.app"
                shutil.copytree(developer / "Library/Xcode/Agents/XCTRunner.app", runner, symlinks=True)
                info_path = runner / "Info.plist"
                runner_info = plistlib.loads(info_path.read_bytes())
                runner_info.update(CFBundleIdentifier=RUNNER, CFBundleName="FolioReopen-Runner",
                                   CFBundleExecutable="XCTRunner", CFBundleSupportedPlatforms=["iPhoneSimulator"])
                plist(info_path, runner_info)
                frameworks = runner / "Frameworks"
                frameworks.mkdir(exist_ok=True)
                for source, names in (
                    ("Library/Frameworks", r"(XCTest|XCUIAutomation|Testing|_Testing_Foundation)\.framework"),
                    ("Library/PrivateFrameworks", r"(XCT|XCUnit).*"),
                    ("usr/lib", r"(libXCTestSwiftSupport|lib_TestingInterop)\.dylib"),
                ):
                    for product in (developer / source).iterdir():
                        if re.fullmatch(names, product.name):
                            destination = frameworks / product.name
                            if product.is_dir():
                                shutil.copytree(product, destination, symlinks=True, dirs_exist_ok=True)
                            else:
                                shutil.copy2(product, destination)
                for name in ("XCTest.framework", "XCUIAutomation.framework"):
                    require((frameworks / name).is_dir(), "Missing XCTest framework")
                bundle = runner / "PlugIns/FolioReopen.xctest"
                bundle.mkdir(parents=True)
                command("xcrun", "--sdk", "iphonesimulator", "swiftc", "-emit-library", "-module-name", "FolioReopen",
                        "-target", "arm64-apple-ios27.0-simulator", "-F", developer / "Library/Frameworks",
                        "-F", developer / "Library/PrivateFrameworks", "-I", developer / "usr/lib",
                        "-L", developer / "usr/lib", "-framework", "XCTest", "-framework", "XCUIAutomation",
                        "-Xlinker", "-rpath", "-Xlinker", "@executable_path/Frameworks",
                        "-module-cache-path", scratch / "swift-cache", "-o", bundle / "FolioReopen",
                        HERE / "FolioEvidence.swift", HERE / "FolioReopenTests.swift", seconds=300)
                plist(bundle / "Info.plist", {
                    "CFBundleIdentifier": "com.lukebrevoort.folio.reopentests",
                    "CFBundleExecutable": "FolioReopen", "CFBundlePackageType": "BNDL",
                    "CFBundleVersion": "1", "CFBundleSupportedPlatforms": ["iPhoneSimulator"],
                })
                require(not list(runner.rglob("embedded.mobileprovision")), "Unexpected runner provisioning profile")
                sign(bundle)
                for framework in sorted(frameworks.iterdir()):
                    sign(framework)
                sign(runner, "--entitlements", runner / "RunnerEntitlements.plist")
                xctestrun = scratch / "FolioReopen.xctestrun"
                plist(xctestrun, configuration(runner, bundle, app, store))

                progress.start("xctest")
                result = evidence / "FolioReopen.xcresult"
                command("xcodebuild", "test-without-building", "-xctestrun", xctestrun,
                        "-destination", f"id={simulator}", "-parallel-testing-enabled", "NO",
                        "-test-timeouts-enabled", "YES", "-maximum-test-execution-time-allowance", "120",
                        f"-only-testing:{TEST}", "-resultBundlePath", result, seconds=360)
                progress.start("xctest-result")
                require(Path(command("xcrun", "simctl", "get_app_container", simulator, BUNDLE, "data")) == container,
                        "Folio data container changed")
                installed = Path(command("xcrun", "simctl", "get_app_container", simulator, BUNDLE, "app"))
                require(hashlib.sha256((installed / executable).read_bytes()).hexdigest() == binary_sha,
                        "Tested binary changed")
                attachments = evidence / "attachments"
                attachments.mkdir()
                command("xcrun", "xcresulttool", "export", "attachments", "--path", result, "--output-path", attachments)
                proof = proof_in(attachments)
                validate_store(store, proof)
                (evidence / "verified.txt").write_bytes(proof + b"\n")
            (evidence / "build-inputs.json").write_text(json.dumps({
                "folio": FOLIO, "exact": EXACT, "binarySHA256": binary_sha, "runtime": runtime,
            }) + "\n")
            progress.complete()
            passed = True
        except Exception as error:
            progress.fail(error)
        finally:
            if simulator and UUID.fullmatch(simulator):
                progress.start("simulator-cleanup")
                try:
                    try:
                        command("xcrun", "simctl", "shutdown", simulator, seconds=30)
                    except (subprocess.SubprocessError, OSError) as error:
                        progress.record_private("Simulator shutdown", error)
                    command("xcrun", "simctl", "delete", simulator)
                except Exception as error:
                    progress.fail(error)
                    passed = False
            progress.start("workspace-cleanup")
    progress.complete()
    if passed:
        verdict = ("PASS: pinned Folio Simulator build verified." if build_only else
                   "PASS: one committed stroke, same page and archive, visible ink after relaunch.")
    else:
        verdict = "FAIL: Folio build-only diagnostic. See phase markers." if build_only else \
            "FAIL: Folio XCTest harness. See phase markers."
    print(verdict, flush=True)
    return 0 if passed else 1


if __name__ == "__main__":
    import sys
    if Path(sys.argv[0]).name == "cargo":
        dispatch_cargo(sys.argv)
    if Path(sys.argv[0]).name == "codesign":
        root = os.environ.get("FOLIO_ADHOC_ROOT")
        if not root or not allowed_sign(sys.argv[1:], Path(root)):
            sys.exit("Refused non-allowlisted signing")
        os.execv("/usr/bin/codesign", ["codesign", *sys.argv[1:]])
    os.umask(0o077)
    class PublicParser(argparse.ArgumentParser):
        def error(self, message):
            self.exit(2, "OUTER_FAILURE phase=configuration reason=invalid-arguments "
                      "last-attempted=configuration last-completed=none\n")

    parser = PublicParser(description=__doc__)
    parser.add_argument("--evidence-parent", type=Path, required=True)
    parser.add_argument("--runtime", required=True)
    parser.add_argument("--device-type", required=True)
    parser.add_argument("--build-only", action="store_true", help="Verify the pinned build and clean up without installing or running XCTest")
    args = parser.parse_args()
    sys.exit(run(args.evidence_parent, args.runtime, args.device_type, build_only=args.build_only))
