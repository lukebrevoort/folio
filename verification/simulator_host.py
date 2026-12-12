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


def observe():
    at = time.monotonic()
    total, _, used, _, _ = sysctl(b"vm.swapusage", "=QQQII")
    pressure, = sysctl(b"kern.memorystatus_vm_pressure_level", "=I")
    free = min(shutil.disk_usage(path).free for path in
               (Path(__file__).resolve().parents[1], os.environ.get("TMPDIR") or "/tmp"))
    return Sample(at, os.cpu_count(), os.getloadavg()[0], pressure, used, total, free)


def classify(samples, now):
    if len(samples) not in (2, 3) or not math.isfinite(now):
        return "missing-sample"
    for i, s in enumerate(samples):
        if (not isinstance(s, Sample) or not math.isfinite(s.at) or not math.isfinite(s.load)
                or s.load < 0 or type(s.cpus) is not int or s.cpus <= 0 or s.cpus != samples[0].cpus
                or not 0 <= s.used <= s.total or s.free_disk < 0):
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
