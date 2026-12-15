"""Read-only admission for the Exact iPad runner. Exit 75 means no app test ran.

Local policy, not Apple requirements. Require two consecutive one-minute load
samples below 1.5 per logical CPU, five seconds apart. A transient first spike
gets one extra sample. Never average away memory, swap or disk limits.
"""
import ctypes
import math
import os
from pathlib import Path
import shutil
import struct
import sys
import time
from dataclasses import dataclass

GIB = 1024 ** 3
INTERVAL = 5


@dataclass(frozen=True)
class Sample:
    at: float
    cpus: int
    load: float
    pressure: int
    used: int
    total: int
    free_disk: int


def sysctl(key, layout):
    # Darwin sys/sysctl.h xsw_usage and sys/event_private.h memory pressure.
    buf = ctypes.create_string_buffer(struct.calcsize(layout))
    size = ctypes.c_size_t(len(buf))
    read = ctypes.CDLL(None).sysctlbyname
    if read(key, buf, ctypes.byref(size), None, ctypes.c_size_t(0)) or size.value != len(buf):
        raise OSError("unavailable host observation")
    return struct.unpack(layout, buf.raw)


def uint(value, bits=64):
    return type(value) is int and 0 <= value < 2**bits


def reading(value):
    # Test the range before float conversion, including for oversized integers.
    return type(value) in (int, float) and 0 <= value < 2**64 and math.isfinite(value)


def free_bytes(path):
    # Validate each volume separately. min(valid, NaN) can hide the bad value.
    disk = shutil.disk_usage(path)
    if not uint(disk.total) or not uint(disk.free) or disk.free > disk.total:
        raise ValueError("invalid disk capacity")
    return disk.free


def observe():
    at = time.monotonic()
    total, available, used, _, _ = sysctl(b"vm.swapusage", "=QQQII")
    if not all(uint(n) for n in (total, available, used)) or used + available != total:
        raise ValueError("invalid swap capacity")
    pressure, = sysctl(b"kern.memorystatus_vm_pressure_level", "=I")
    free = min(free_bytes(path) for path in
               (Path(__file__).resolve().parents[1], os.environ.get("TMPDIR") or "/tmp"))
    return Sample(at, os.cpu_count(), os.getloadavg()[0], pressure, used, total, free)


def classify(samples, now):
    if len(samples) not in (2, 3) or not reading(now):
        return "missing-sample"
    for i, s in enumerate(samples):
        if (not isinstance(s, Sample) or not reading(s.at) or not reading(s.load)
                or not uint(s.cpus, 32) or not s.cpus or s.cpus != samples[0].cpus
                or not uint(s.pressure, 32) or not uint(s.used) or not uint(s.total)
                or s.used > s.total or not uint(s.free_disk)):
            return "invalid-sample"
        if i and not INTERVAL <= s.at - samples[i-1].at <= INTERVAL + 2:
            return "stale-sample"
    if not 0 <= now - samples[-1].at <= 2:
        return "stale-sample"
    if any(s.pressure != 1 for s in samples):
        return "memory-pressure"
    if any(s.free_disk < 8 * GIB for s in samples):
        return "disk-budget"
    loaded = samples[-1].load >= 1.5 * samples[-1].cpus
    if any(s.total and s.used * 10 >= 9 * s.total for s in samples):
        return "high-load+swap-budget" if loaded else "swap-budget"
    if loaded:
        return "high-load"
    if samples[-2].load >= 1.5 * samples[-2].cpus:
        return "confirm-recovery"
    return "admitted"


def main():
    if len(sys.argv) != 1:
        print("Usage: python3 -I -B verification/simulator_host.py", file=sys.stderr)
        return 2
    reason = "unsupported-host"
    if sys.platform == "darwin":
        try:
            samples = [observe()]
            for _ in range(2):
                time.sleep(INTERVAL)
                samples.append(observe())
                reason = classify(samples, time.monotonic())
                if reason != "confirm-recovery":
                    break
        except (OSError, AttributeError, IndexError, TypeError, ValueError, OverflowError, struct.error):
            reason = "missing-sample"
    if reason != "admitted":
        print("HOST_BLOCKED " + reason + " (Simulator and app not run)", file=sys.stderr)
        return 75
    return 0


if __name__ == "__main__":
    sys.exit(main())
