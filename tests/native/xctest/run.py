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
import subprocess
import tempfile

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


def run(parent, runtime, device_type):
    env = os.environ.copy()
    require(platform.system() == "Darwin" and platform.machine() == "arm64", "Requires arm64 macOS")
    require(not any(env.get(name) for name in (
        "EXACT_PROFILE", "EXACT_IDENTITY", "EXACT_DEVELOPER_ID", "EXACT_APPSTORE_ID",
        "EXACT_APPLE_CODESIGN", "APPLE_ID", "APP_STORE_CONNECT_API_KEY",
    )), "Unexpected signing inputs")
    # Suppress inherited Exact build modes and pass no signing selectors to tools.
    env = {key: value for key, value in env.items() if key in (
        "PATH", "HOME", "TMPDIR", "USER", "LOGNAME", "DEVELOPER_DIR", "RUSTUP_HOME", "CARGO_HOME",
        "LANG", "LC_ALL", "SSL_CERT_FILE", "SSL_CERT_DIR",
    )}
    require(re.fullmatch(r"com\.apple\.CoreSimulator\.SimRuntime\.iOS-27-[01]", runtime), "Unsupported runtime")
    require(device_type.startswith("com.apple.CoreSimulator.SimDeviceType.iPad-"), "Expected iPad device type")
    parent = parent.resolve(strict=True)
    require(parent.is_dir() and not parent.is_relative_to(REPO), "Evidence must be outside the checkout")
    evidence = Path(tempfile.mkdtemp(prefix="folio-xctest-", dir=parent))
    phase = "prerequisites"
    simulator = None
    passed = False
    with tempfile.TemporaryDirectory(prefix="folio-xctest-build-") as directory, (
        evidence / "commands.log"
    ).open("w+b") as log:
        scratch = Path(directory).resolve()

        def command(*args, cwd=scratch, seconds=60, merge=False):
            log.flush()
            output = subprocess.run(
                [str(arg) for arg in args], cwd=cwd, env=env, stdin=subprocess.DEVNULL,
                stdout=subprocess.PIPE, stderr=subprocess.STDOUT if merge else log, timeout=seconds,
            )
            log.write(output.stdout)
            log.flush()
            output.check_returncode()
            return output.stdout.decode().strip()

        def plist(path, values):
            path.write_bytes(plistlib.dumps(values))

        def sign(path, *options):
            command("codesign", "--force", "--sign", "-", *options, path)

        try:
            require(command("xcrun", "--sdk", "iphonesimulator", "--show-sdk-version") == "27.1", "SDK mismatch")
            require(command("xcodebuild", "-version").splitlines()[0] == "Xcode 27.1", "Xcode mismatch")
            require(command("bun", "--version") == "1.4.2", "Bun mismatch")
            require(command("cargo", "+1.100.1", "--version").startswith("cargo 1.100.1 "), "Cargo mismatch")
            require("Swift version 6.4" in command("xcrun", "swift", "--version"), "Swift mismatch")
            sdk_platform = Path(command("xcrun", "--sdk", "iphonesimulator", "--show-sdk-platform-path"))
            require(sdk_platform.name == "iPhoneSimulator.platform", "Wrong platform")

            phase = "disposable-simulator"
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
            simulator = command("xcrun", "simctl", "create", "Folio XCTest Disposable", device_type, runtime)
            require(UUID.fullmatch(simulator), "Missing newly created device UUID")
            command("xcrun", "simctl", "boot", simulator)
            command("xcrun", "simctl", "bootstatus", simulator, "-b", seconds=180)
            command("xcrun", "simctl", "ui", simulator, "appearance", "light")

            phase = "pinned-build"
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
            command("rustup", "toolchain", "install", "1.100.1", "--profile", "minimal",
                    "--component", "llvm-tools", "--target", "aarch64-apple-ios-sim", "--no-self-update", seconds=300)
            command("bun", "install", "--frozen-lockfile", cwd=exact, seconds=300)
            command("cargo", "+1.100.1", "fetch", "--locked", cwd=exact, seconds=300)
            command("cargo", "+1.100.1", "run", "--locked", "--manifest-path",
                    "vendor/ibex/crates/hermes-lean-sys-installer/Cargo.toml", "--",
                    "--target", "aarch64-apple-ios-sim", cwd=exact, seconds=600)
            command("bash", app_source / "scripts/run-ios.sh", "--build-only", cwd=app_source, seconds=2400)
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

            phase = "install"
            command("xcrun", "simctl", "install", simulator, app)
            installed = Path(command("xcrun", "simctl", "get_app_container", simulator, BUNDLE, "app"))
            require(hashlib.sha256((installed / executable).read_bytes()).hexdigest() == binary_sha, "Installed binary mismatch")
            container = Path(command("xcrun", "simctl", "get_app_container", simulator, BUNDLE, "data"))
            store = container / "Library/Application Support/exact" / BUNDLE / "data"
            require(not store.exists(), "Expected a fresh Folio app data store")

            phase = "xctest-runner"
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

            phase = "draw-save-reopen"
            result = evidence / "FolioReopen.xcresult"
            command("xcodebuild", "test-without-building", "-xctestrun", xctestrun,
                    "-destination", f"id={simulator}", "-parallel-testing-enabled", "NO",
                    "-test-timeouts-enabled", "YES", "-maximum-test-execution-time-allowance", "120",
                    f"-only-testing:{TEST}", "-resultBundlePath", result, seconds=360)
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
            passed = True
        except Exception as error:
            log.write(f"\n{phase}: {error!r}\n".encode())
        finally:
            if simulator and UUID.fullmatch(simulator):
                try:
                    try:
                        command("xcrun", "simctl", "shutdown", simulator, seconds=30)
                    except (subprocess.SubprocessError, OSError) as error:
                        log.write(f"\nshutdown: {error!r}\n".encode())
                    command("xcrun", "simctl", "delete", simulator)
                except Exception as error:
                    log.write(f"\ncleanup: {error!r}\n".encode())
                    phase, passed = "cleanup", False
    print("PASS: one committed stroke, same page and archive, visible ink after relaunch."
          if passed else f"FAIL: {phase}. Inspect private evidence.")
    return 0 if passed else 1


if __name__ == "__main__":
    import sys
    if Path(sys.argv[0]).name == "codesign":
        root = os.environ.get("FOLIO_ADHOC_ROOT")
        if not root or not allowed_sign(sys.argv[1:], Path(root)):
            sys.exit("Refused non-allowlisted signing")
        os.execv("/usr/bin/codesign", ["codesign", *sys.argv[1:]])
    os.umask(0o077)
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--evidence-parent", type=Path, required=True)
    parser.add_argument("--runtime", required=True)
    parser.add_argument("--device-type", required=True)
    args = parser.parse_args()
    try:
        sys.exit(run(args.evidence_parent, args.runtime, args.device_type))
    except (OSError, RuntimeError):
        sys.exit("FAIL: prerequisites. Requires arm64 macOS and a private evidence parent.")
