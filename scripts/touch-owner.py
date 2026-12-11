"""Own and reap the diagnostic process tree using Linux child subreaping."""

import ctypes
import os
from pathlib import Path
import signal
import subprocess
import sys
import time


def claim_children():
    if sys.platform != "linux" or not (
        hasattr(os, "pidfd_open") and hasattr(signal, "pidfd_send_signal")
    ):
        return None

    try:
        if int(Path("/proc/self/stat").read_text().split(" ", 1)[0]) != os.getpid():
            return None
        os.close(os.pidfd_open(os.getpid()))
        libc = ctypes.CDLL(None, use_errno=True)
        # PR_SET_CHILD_SUBREAPER. Orphans from this invocation reparent here,
        # including descendants that used setsid() to leave the process group.
        if libc.prctl(36, 1, 0, 0, 0) == 0:
            return True
    except OSError:
        pass
    return None


def owned_children():
    parent = str(os.getpid()).encode()
    for entry in Path("/proc").iterdir():
        if not entry.name.isdecimal():
            continue
        try:
            fields = (entry / "stat").read_bytes().rpartition(b") ")[2].split()
            if len(fields) >= 2 and fields[1] == parent:
                yield int(entry.name)
        except OSError:
            continue


def reap():
    deadline = time.monotonic() + 3
    reclaimed = False
    while True:
        try:
            while time.monotonic() < deadline and os.waitpid(-1, os.WNOHANG)[0]:
                pass
        except ChildProcessError:
            return reclaimed
        if time.monotonic() >= deadline:
            raise TimeoutError("Owned processes could not be reaped")
        # Only this process reaps its children. An exited child stays a zombie
        # until the next waitpid, so its PID cannot be recycled during this loop.
        for pid in owned_children():
            try:
                # Confirm kernel child ownership separately from the proc snapshot.
                if os.waitpid(pid, os.WNOHANG)[0]:
                    continue
                fd = os.pidfd_open(pid)
            except (ChildProcessError, ProcessLookupError):
                continue
            try:
                signal.pidfd_send_signal(fd, signal.SIGKILL)
                reclaimed = True
            except ProcessLookupError:
                pass
            finally:
                os.close(fd)
        time.sleep(0.01)


def main():
    if not claim_children():
        print("Touch cleanup ownership unavailable. Driver launch refused.", flush=True)
        return 1
    interrupted = 0

    def interrupt(signum, _frame):
        nonlocal interrupted
        interrupted = signum

    signal.signal(signal.SIGTERM, interrupt)
    signal.signal(signal.SIGINT, interrupt)
    deadline = time.monotonic() + 240
    try:
        supervisor = subprocess.Popen(sys.argv[1:], stdin=subprocess.DEVNULL)
    except OSError:
        print("Touch supervisor launch failed.", flush=True)
        return 1
    status = 1
    try:
        while True:
            code = supervisor.poll()
            if interrupted:
                status = 128 + interrupted
                break
            if code is not None:
                status = code if code >= 0 else 128 - code
                break
            if time.monotonic() >= deadline:
                print("Touch cleanup owner deadline expired.", flush=True)
                status = 124
                break
            time.sleep(0.01)
    finally:
        try:
            reclaimed = reap()
        except (OSError, TimeoutError) as error:
            print(error, file=sys.stderr)
            print("Touch cleanup could not verify that owned processes exited.", flush=True)
            return 1
        if reclaimed:
            print("Touch cleanup reaped remaining owned processes.", flush=True)
            if status in (0, 3):
                status = 1
    return status


if __name__ == "__main__":
    sys.exit(main())
