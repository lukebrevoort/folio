"""Linux only. Compare each worker reply with the existing one-shot CLI."""
from pathlib import Path
import struct
import subprocess
import sys
import pymupdf


def sheets(count):
    with pymupdf.open() as doc:
        for n in range(count):
            doc.new_page(width=200+n, height=300)
        return doc.tobytes()


def check():
    cli = [sys.executable, "-B", str(Path(__file__).with_name("fixture.py"))]
    first, second = sheets(100), sheets(2)
    cases = [
        ("boxes", first, 0), ("digest", first, 0),
        ("boxes", b"invalid", 1), ("digest", b"", 0),
        ("boxes", second, 0), ("digest", second, 0),
        ("boxes", sheets(101), 2), ("digest", bytes(range(256))*512, 0),
        ("boxes", first, 0), ("digest", first, 0),
    ]
    with subprocess.Popen(cli + ["worker"], stdin=subprocess.PIPE, stdout=subprocess.PIPE) as worker:
        for op, data, status in cases:
            reference = subprocess.run(cli + [op], input=data, capture_output=True)
            assert reference.returncode == status
            worker.stdin.write(f"{op} {len(data)}\n".encode() + data)
            worker.stdin.flush()
            code, size = struct.unpack(">BI", worker.stdout.read(5))
            assert (code, worker.stdout.read(size)) == (status, reference.stdout)
        worker.stdin.close()
        assert worker.wait(timeout=5) == 0 and worker.stdout.read() == b""
    print("PASS identical bytes and statuses across files, invalid input, limit and return")


if __name__ == "__main__":
    if not __debug__ or sys.platform != "linux":
        raise RuntimeError("Requires Linux and assertions")
    check()
