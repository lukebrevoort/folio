"""Opt-in admission and launch of a prebuilt Folio Simulator app. No build or driver."""
import argparse
import fcntl
import json
import os
from pathlib import Path
import plistlib
import re
import signal
import subprocess
import sys
import tempfile
import time

sys.path.insert(0, str(Path(__file__).resolve().parent))
import simulator_host as host

BUNDLES = {"com.lukebrevoort.folio", "com.lukebrevoort.folio.syntheticdemo"}
UDID = re.compile(r"[0-9a-fA-F]{8}(?:-[0-9a-fA-F]{4}){3}-[0-9a-fA-F]{12}")


class Blocked(Exception):
    pass


class Interrupted(Exception):
    pass


def require(ok, reason):
    if not ok:
        raise Blocked(reason)


def command(root, *args, timeout=8):
    # Only this job's simctl process group. CoreSimulator services are not ours.
    proc = subprocess.Popen(["xcrun", "simctl", "--set", str(root), *args],
                            stdout=subprocess.PIPE, stderr=subprocess.DEVNULL,
                            start_new_session=True)
    try:
        output, _ = proc.communicate(timeout=timeout)
    except BaseException:
        try:
            os.killpg(proc.pid, signal.SIGKILL)
        except ProcessLookupError:
            pass
        proc.wait(timeout=3)
        raise
    require(proc.returncode == 0, "simctl-" + args[0])
    return output.decode().strip()


def identity(paths):
    result = []
    for path in paths:
        info = path.stat()
        require(host.uint(info.st_dev) and host.uint(info.st_ino) and info.st_ino,
                "invalid-volume")
        result.append((info.st_dev, info.st_ino))
    return result


def device(root, args, uid, state):
    groups = json.loads(command(root, "list", "devices", "--json"))["devices"]
    matches = [(runtime, row) for runtime, rows in groups.items() for row in rows]
    require(len(matches) == 1, "ambiguous-device")
    runtime, row = matches[0]
    require(runtime == args.runtime and row["udid"] == uid and row["state"] == state
            and row["deviceTypeIdentifier"] == args.device_type and row["isAvailable"] is True
            and row["name"] == "Folio verification", "device-changed")
    if state == "Shutdown":
        return
    path = (root / uid / "data").resolve(strict=True)
    require(path == Path(row["dataPath"]).resolve(strict=True) and path.parent.parent == root,
            "device-path")
    return path


def healthy(samples, paths, expected):
    require(identity(paths) == expected, "remounted")
    sample = host.observe()
    require(identity(paths) == expected, "remounted")
    require(host.free_bytes(paths[2]) >= 8 * host.GIB, "disk-budget")
    samples.append(sample)
    if len(samples) >= 2:
        reason = host.classify(samples[-2:], time.monotonic())
        require(reason == "admitted", reason)
    require(host.reading(sample.load) and host.uint(sample.cpus, 32) and sample.cpus
            and sample.load < 1.5 * sample.cpus, "high-or-unknown-load")


def launch(args, root, bundle):
    paths = [Path(__file__).resolve().parents[1], Path(os.getenv("TMPDIR") or "/tmp"),
             args.app, args.app / "Info.plist", root]
    expected = identity(paths)
    owned = expected[-1]
    pre = []
    healthy(pre, paths, expected)
    time.sleep(host.INTERVAL)
    healthy(pre, paths, expected)
    uid = command(root, "create", "Folio verification", args.device_type, args.runtime, timeout=30)
    require(UDID.fullmatch(uid), "invalid-udid")
    attempted = False
    try:
        device(root, args, uid, "Shutdown")
        require(identity(paths) == expected, "remounted")
        attempted = True
        command(root, "boot", uid, timeout=30)
        status = command(root, "bootstatus", uid, timeout=90)
        require(status.splitlines()[-1:] == ["Finished"], "unconfirmed-boot")
        print("BOOT_READY observing", flush=True)
        path = device(root, args, uid, "Booted")
        paths.append(path)
        expected.extend(identity([path]))
        post = []
        for i in range(4):
            if i:
                time.sleep(host.INTERVAL)
                device(root, args, uid, "Booted")
            healthy(post, paths, expected)
            require(post[-1].cpus == pre[-1].cpus, "cpu-changed")
        print("POSTBOOT_ADMITTED installing", flush=True)
        try:
            command(root, "install", uid, str(args.app), timeout=60)
        except (Blocked, OSError, subprocess.SubprocessError, UnicodeError):
            print("INSTALL_UNCONFIRMED", file=sys.stderr)
            return 1
        device(root, args, uid, "Booted")
        # Installation can itself be expensive. Observe another independent pair.
        final = []
        healthy(final, paths, expected)
        time.sleep(host.INTERVAL)
        device(root, args, uid, "Booted")
        healthy(final, paths, expected)
        require(final[-1].cpus == pre[-1].cpus, "cpu-changed")
        try:
            result = command(root, "launch", uid, bundle, timeout=30)
            require(re.fullmatch(re.escape(bundle) + r": [1-9][0-9]*", result), "launch-receipt")
        except (Blocked, OSError, subprocess.SubprocessError, UnicodeError):
            print("LAUNCH_UNCONFIRMED", file=sys.stderr)
            return 1
        print("LAUNCH_ACKNOWLEDGED")
        return 0
    finally:
        refusing = sys.exc_info()[0] is not None
        for action in (["shutdown", "delete"] if attempted else ["delete"]):
            try:
                require(identity([root]) == [owned], "set-changed")
                command(root, action, uid, timeout=30)
            except (Blocked, OSError, subprocess.SubprocessError, UnicodeError):
                print("CLEANUP_UNCONFIRMED " + action, file=sys.stderr)
                if action == "delete" and not refusing:
                    raise Interrupted()


def stop(*_):
    raise Interrupted()


def main():
    parser = argparse.ArgumentParser(allow_abbrev=False)
    parser.add_argument("--app", type=Path, required=True)
    parser.add_argument("--runtime", required=True)
    parser.add_argument("--device-type", required=True)
    parser.add_argument("--dry-run", action="store_true")
    args = parser.parse_args()
    if not (re.fullmatch(r"com\.apple\.CoreSimulator\.SimRuntime\.iOS-[0-9]+(?:-[0-9]+)+", args.runtime)
            and re.fullmatch(r"com\.apple\.CoreSimulator\.SimDeviceType\.iPad[-A-Za-z0-9.]+", args.device_type)):
        parser.error("expected full iOS runtime and iPad device type identifiers")
    if args.dry_run:
        print("PLAN private create → boot → ready → 4 samples → install → 2 samples → launch → cleanup")
        return 0
    signal.signal(signal.SIGTERM, stop)
    try:
        require(sys.platform == "darwin", "unsupported-host")
        args.app = args.app.resolve(strict=True)
        with (args.app / "Info.plist").open("rb") as handle:
            info = plistlib.load(handle)
        bundle = info["CFBundleIdentifier"]
        require(args.app.suffix == ".app" and bundle in BUNDLES
                and info["CFBundleSupportedPlatforms"] == ["iPhoneSimulator"], "invalid-app")
        with Path(__file__).open("rb") as lease:
            fcntl.flock(lease, fcntl.LOCK_EX | fcntl.LOCK_NB)
            root = Path(tempfile.mkdtemp(prefix="folio-set-")).resolve(strict=True)
            original = identity([root])
            try:
                return launch(args, root, bundle)
            finally:
                # Never recursively remove a device set on uncertain cleanup.
                try:
                    if original == identity([root]):
                        root.rmdir()
                except OSError:
                    print("PRIVATE_SET_RETAINED", file=sys.stderr)
    except Blocked as e:
        reason = str(e)
    except (Interrupted, KeyboardInterrupt):
        print("JOB_INTERRUPTED", file=sys.stderr)
        return 1
    except Exception:
        reason = "unknown-observation"
    print("HOST_BLOCKED " + reason + " (no app launch or driver)", file=sys.stderr)
    return 75


if __name__ == "__main__":
    sys.exit(main())
