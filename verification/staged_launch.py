"""Opt-in admission and launch of a prebuilt Folio Simulator app. No build or driver."""
import argparse
from contextlib import ExitStack, contextmanager
import fcntl
import hashlib
import json
import os
from pathlib import Path
import plistlib
import re
import shutil
import signal
import stat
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


def manifest(app):
    """Hash the complete tree, including names and executable bits. No linked inputs."""
    entries = {}

    def visit(path):
        info = path.lstat()
        name = path.relative_to(app).as_posix()
        if stat.S_ISDIR(info.st_mode):
            entries[name] = None
            for child in path.iterdir():
                visit(child)
        else:
            require(stat.S_ISREG(info.st_mode) and info.st_nlink == 1, "invalid-entry")
            digest = hashlib.sha256()
            with path.open("rb") as stream:
                for chunk in iter(lambda: stream.read(1024 * 1024), b""):
                    digest.update(chunk)
            entries[name] = (bool(info.st_mode & 0o111), digest.digest())

    visit(app)
    return entries


def bundle_id(app):
    with (app / "Info.plist").open("rb") as handle:
        info = plistlib.load(handle)
    bundle = info["CFBundleIdentifier"]
    require(app.suffix == ".app" and bundle in BUNDLES
            and info["CFBundleSupportedPlatforms"] == ["iPhoneSimulator"], "invalid-app")
    return bundle


def stage(app, private, expected):
    # simctl receives a separate, private snapshot, never the caller's mutable path.
    require(not private.resolve().is_relative_to(app), "nested-staging")
    copy = shutil.copytree(app, private / "Folio.app", symlinks=True)
    require(manifest(copy) == expected, "copy-changed")
    for name, entry in expected.items():
        (copy / name).chmod(0o500 if entry is None or entry[0] else 0o400)
    return copy


class CleanupFailed(Exception):
    pass


@contextmanager
def private_copy():
    tmp = tempfile.TemporaryDirectory(prefix="folio-copy-")
    try:
        yield Path(tmp.name)
    finally:
        try:
            tmp.cleanup()
        except OSError as exc:
            print("CLEANUP_UNCONFIRMED app-copy", file=sys.stderr)
            raise CleanupFailed() from exc


def pin_directory(handles, name, parent=None):
    # Keep the inode alive even if an empty directory is removed and recreated.
    try:
        fd = os.open(name, os.O_RDONLY | os.O_DIRECTORY | os.O_NOFOLLOW, dir_fd=parent)
        handles.callback(os.close, fd)
        info = os.fstat(fd)
    except OSError as exc:
        raise Blocked("missing-anchor") from exc
    return fd, (info.st_dev, info.st_ino)


class Device:
    def __init__(self, root, args, uid, owner, handles, root_fd):
        self.root, self.args, self.uid, self.owner = root, args, uid, owner
        self.paths = [root / uid, root / uid / "data"]
        device_fd, device_id = pin_directory(handles, uid, root_fd)
        _, data_id = pin_directory(handles, "data", device_fd)
        self.anchor = [device_id, data_id]
        self.trusted = True

    def roster(self):
        require(identity([self.root]) == [self.owner], "set-changed")
        groups = json.loads(command(self.root, "list", "devices", "--json"))["devices"]
        require(isinstance(groups, dict) and self.args.runtime in groups
                and all(isinstance(rows, list) for rows in groups.values()),
                "invalid-list")
        require(identity([self.root]) == [self.owner], "set-changed")
        return [(runtime, row) for runtime, rows in groups.items() for row in rows]

    def check_paths(self):
        require(all(path.is_dir() and path.resolve(strict=True) == path for path in self.paths),
                "device-path")
        require(identity(self.paths) == self.anchor, "device-replaced")

    def confirm(self, state):
        # A failed observation permanently disqualifies this job from cleanup.
        require(self.trusted, "identity-lost")
        self.trusted = False
        self.check_paths()
        matches = self.roster()
        self.check_paths()
        require(len(matches) == 1, "ambiguous-device")
        runtime, row = matches[0]
        require(runtime == self.args.runtime and row["udid"] == self.uid
                and row["deviceTypeIdentifier"] == self.args.device_type
                and row["isAvailable"] is True and row["name"] == "Folio verification"
                and row["state"] == state, "device-changed")
        require(row["dataPath"] == str(self.paths[-1]), "device-path")
        self.trusted = True

    def cleanup(self):
        phase = "shutdown"
        try:
            self.confirm("Booted")
            command(self.root, "shutdown", self.uid, timeout=30)
            phase = "delete"
            self.confirm("Shutdown")
            command(self.root, "delete", self.uid, timeout=30)
            require(not self.roster(), "still-present")
        except Exception as exc:
            print("CLEANUP_UNCONFIRMED " + phase, file=sys.stderr)
            raise CleanupFailed() from exc
        print("CLEANUP_CONFIRMED")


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


def launch(args, root, bundle, staged, contents, handles):
    paths = [Path(__file__).resolve().parents[1], Path(os.getenv("TMPDIR") or "/tmp"),
             args.app, args.app / "Info.plist", root]
    expected = identity(paths)
    root_fd, owned = pin_directory(handles, root)
    require(owned == expected[-1], "set-changed")
    pre = []
    healthy(pre, paths, expected)
    time.sleep(host.INTERVAL)
    healthy(pre, paths, expected)
    uid = command(root, "create", "Folio verification", args.device_type, args.runtime, timeout=30)
    require(UDID.fullmatch(uid), "invalid-udid")
    device = Device(root, args, uid, owned, handles, root_fd)
    require(identity(paths) == expected, "remounted")
    device.confirm("Shutdown")
    try:
        command(root, "boot", uid, timeout=30)
        status = command(root, "bootstatus", uid, timeout=90)
        require(status and status.splitlines()[-1].strip() == "Finished", "unconfirmed-boot")
        print("BOOT_READY observing", flush=True)
        device.confirm("Booted")
        post = []
        for i in range(4):
            if i:
                time.sleep(host.INTERVAL)
                device.confirm("Booted")
            healthy(post, paths, expected)
            require(post[-1].cpus == pre[-1].cpus, "cpu-changed")
        require(manifest(args.app) == contents and bundle_id(args.app) == bundle,
                "source-changed")
        require(manifest(staged) == contents and bundle_id(staged) == bundle,
                "staged-app-changed")
        require(all(not (staged / name).lstat().st_mode & 0o222 for name in contents),
                "mutable-copy")
        device.confirm("Booted")
        require(identity(paths) == expected, "remounted")
        require(host.classify(post[-2:], time.monotonic()) == "admitted", "expired-postboot")
        print("POSTBOOT_ADMITTED installing", bundle, "verified-private-copy", flush=True)
        try:
            command(root, "install", uid, str(staged), timeout=60)
        except (Blocked, OSError, subprocess.SubprocessError, UnicodeError):
            print("INSTALL_UNCONFIRMED", file=sys.stderr)
            return 1
        device.confirm("Booted")
        # Installation can itself be expensive. Observe another independent pair.
        final = []
        healthy(final, paths, expected)
        time.sleep(host.INTERVAL)
        device.confirm("Booted")
        healthy(final, paths, expected)
        require(final[-1].cpus == pre[-1].cpus, "cpu-changed")
        device.confirm("Booted")
        require(host.classify(final, time.monotonic()) == "admitted", "expired-launch")
        try:
            result = command(root, "launch", uid, bundle, timeout=30)
            require(re.fullmatch(re.escape(bundle) + r": [1-9][0-9]*", result), "launch-receipt")
        except (Blocked, OSError, subprocess.SubprocessError, UnicodeError):
            print("LAUNCH_UNCONFIRMED", file=sys.stderr)
            return 1
        print("LAUNCH_ACKNOWLEDGED")
        return 0
    finally:
        device.cleanup()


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
        contents = manifest(args.app)
        bundle = bundle_id(args.app)
        with Path(__file__).open("rb") as lease, private_copy() as tmp:
            fcntl.flock(lease, fcntl.LOCK_EX | fcntl.LOCK_NB)
            staged = stage(args.app, tmp, contents)
            root = Path(tempfile.mkdtemp(prefix="folio-set-")).resolve(strict=True)
            original = identity([root])
            try:
                with ExitStack() as handles:
                    return launch(args, root, bundle, staged, contents, handles)
            finally:
                # Never recursively remove a device set on uncertain cleanup.
                try:
                    if original == identity([root]):
                        root.rmdir()
                except OSError:
                    print("PRIVATE_SET_RETAINED", file=sys.stderr)
    except CleanupFailed:
        return 1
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
