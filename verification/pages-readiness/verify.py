"""Drive one disposable Folio fixture through Exact --stdin --json."""
import argparse
import hashlib
import json
import math
import os
from pathlib import Path
import select
import subprocess
import time

from PIL import Image


class Failure(Exception):
    pass


def require(condition, reason):
    if not condition:
        raise Failure(reason)


def pixels(path, fixture):
    """Two tightly calibrated, disjoint crops in the same screenshot."""
    with Image.open(path) as image:
        require(list(image.size) == fixture["size"], "unexpected screenshot geometry")
        image = image.convert("RGB")
        ink = image.crop(fixture["paper"])
        badge = image.crop(fixture["badge"]).resize((40, 40))
    blue = [(x, y) for y in range(ink.height) for x in range(ink.width)
            for r, g, b in [ink.getpixel((x, y))] if b > r + 65 and b > g + 35]
    high_left = sum(x < ink.width / 2 and y < ink.height / 2 for x, y in blue)

    def green(x, y):
        r, g, b = badge.getpixel((x, y))
        return g > r + 30 and g > b and g < 165

    def white(x, y):
        return min(badge.getpixel((x, y))) > 205

    # White check's short arm, elbow and long arm inside the dark green disc.
    marks = sum(any(white(i, j) for i in range(x-2, x+3) for j in range(y-2, y+3))
                for x, y in [(12, 20), (18, 26), (24, 20), (28, 14)])
    surround = sum(green(x, y) for x, y in [(20, 6), (6, 20), (20, 34), (34, 20), (17, 14)])
    return dict(blue=len(blue), high_left=high_left, check=marks, green=surround)


def scenario(driver, spec, out, timeout, launch, synthetic):
    started = time.monotonic()
    phase = "library"
    deadline = started + launch
    op = 0
    buffer = b""
    active = spec["active"]
    order = spec["pages"]

    def record(event, **fields):
        elapsed = time.monotonic() - started
        row = dict(phase=phase, op=op, event=event, ms=round(elapsed * 1000), **fields)
        with (out / "events.jsonl").open("a") as log:
            print(json.dumps(row), file=log)
        print(json.dumps(row), flush=True)

    def enter(name):
        nonlocal phase, deadline
        phase = name
        deadline = time.monotonic() + timeout
        record("begin", budget=timeout)

    def remaining():
        left = deadline - time.monotonic()
        require(left > 0, "phase deadline exceeded")
        return left

    def ask(command):
        nonlocal buffer, op
        remaining()
        op += 1
        record("request", command=command)
        proc.stdin.write((command + "\n").encode())
        proc.stdin.flush()
        while b"\n" not in buffer:
            require(select.select([proc.stdout], [], [], remaining())[0], "response withheld")
            block = os.read(proc.stdout.fileno(), 65536)
            require(block, "agent disconnected")
            buffer += block
            require(len(buffer) <= 8_000_000, "oversized reply")
        raw, buffer = buffer.split(b"\n", 1)
        remaining()
        reply = json.loads(raw)
        require(isinstance(reply, dict), "unexpected reply")
        require(not reply.get("error") and reply.get("delivery") != "unsupported", "agent refused")
        record("reply", digest=hashlib.sha256(raw).hexdigest())
        return reply

    def until(check):
        while not check():
            time.sleep(min(0.12, remaining()))
        remaining()

    def tree():
        return {n.get("props", {}).get("testId") for n in ask("tree")["nodes"]
                if not any(n.get(k) for k in ("hidden", "inactive", "unshown"))}

    def state():
        s = ask("state writing")
        ids = [p["id"] for p in s["pages"]]
        record("writing", active=s["active"], pages=ids, ready=s["ready"],
               library=s["inLibrary"], mounted=s["canvasMounted"], strokes=s["visibleStrokeCount"])
        require(ids == order and s["active"] == active, "stale or wrong page identity")
        require(s["failed"] is False and s["dirty"] is False, "unsafe writing state")
        return s

    def identity():
        book = ask("state legacy")
        require(book["id"] == spec["notebook"] and book["pageIDs"] == order,
                "stale or wrong notebook")

    def writer():
        s = state()
        require(s["inLibrary"] is False, "returned to Library")
        return (s["ready"] is True and s["canvasMounted"] is True
                and type(s["visibleStrokeCount"]) is int and s["visibleStrokeCount"] == spec["strokes"]
                and {"folio-ink", "pages"} <= tree())

    previous = None

    def rendered():
        nonlocal previous
        path = out / f"frame-{op + 1}.png"
        require(not path.exists(), "reused frame")
        shot = ask("screenshot " + json.dumps(str(path.resolve())))
        require(shot.get("front") is not False and shot.get("screenshot") == str(path.resolve()),
                "unverified foreground capture")
        counts = pixels(path, spec)
        record("pixels", frame=path.name, **counts)
        if previous:
            previous.unlink()
        previous = path
        if counts["blue"] < 12:
            return False
        require(counts["high_left"] >= .9 * counts["blue"], "wrong ink position")
        enter("marker")
        require(counts["check"] == 4 and counts["green"] == 5, "current marker obscured")
        return True

    with (out / "agent.stderr").open("wb") as err:
        proc = subprocess.Popen(driver, stdin=subprocess.PIPE, stdout=subprocess.PIPE, stderr=err)
    try:
        record("begin", budget=launch)
        ask("clock data")
        identity()
        require(state()["inLibrary"] is True and "library-continue" in tree(), "missing Continue")
        enter("continue")
        ask("tap library-continue")
        ask("clock data")
        until(lambda: state()["inLibrary"] is False)
        enter("writer")
        until(writer)
        identity()
        enter("pages")
        ask("tap pages")
        until(lambda: {"page-list", "page-grid", "open-page-" + active} <= tree())
        enter("preview")
        until(lambda: "preview-" + active in tree())
        enter("ink")
        until(rendered)
        enter("confirm")
        identity()
        s = state()
        require(type(s["visibleStrokeCount"]) is int and s["ready"] is True and s["inLibrary"] is False and s["canvasMounted"] is True
                and s["visibleStrokeCount"] == spec["strokes"], "writer changed during capture")
        nodes = tree()
        require({"page-list", "current-" + active, "preview-" + active} <= nodes
                and not any("current-" + p in nodes for p in order if p != active), "stale marker")
        remaining()
        # The legacy display key can survive a full notebook replacement.
        # Neither matching pixels nor a driver assertion authenticates a book.
        record("synthetic-pass" if synthetic else "unverified",
               readinessObserved=True, sameNotebookVerified=False,
               identityEvidence="display key and ordered page IDs only")
        return 0 if synthetic else 2
    except (Failure, OSError, ValueError, KeyError, TypeError) as exc:
        record("fail", reason=str(exc), sameNotebookVerified=False)
        return 1
    finally:
        try:
            proc.stdin.close()
        except BrokenPipeError:
            pass
        try:
            proc.wait(timeout=2)
        except subprocess.TimeoutExpired:
            proc.kill()
            proc.wait()
        proc.stdout.close()


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--synthetic", action="store_true",
                        help="protocol double only, never certifies a native run")
    parser.add_argument("fixture", type=Path)
    parser.add_argument("out", type=Path)
    parser.add_argument("--timeout", type=float, default=12)
    parser.add_argument("--launch", type=float, default=90)
    parser.add_argument("driver", nargs=argparse.REMAINDER)
    args = parser.parse_args()
    spec = json.loads(args.fixture.read_text())
    require(args.driver and all(math.isfinite(t) and t > 0 for t in (args.timeout, args.launch)),
            "driver and positive deadlines required")
    require(spec["notebook"] and spec["active"] in spec["pages"]
            and len(set(spec["pages"])) == len(spec["pages"])
            and type(spec["strokes"]) is int and spec["strokes"] > 0, "invalid fixture")
    w, h = spec["size"]
    for x, y, right, bottom in [spec["paper"], spec["badge"]]:
        require(0 <= x < right <= w and 0 <= y < bottom <= h, "invalid crop")
    require(spec["badge"][3] <= spec["paper"][1], "badge must be above paper")
    args.out.mkdir(mode=0o700)
    return scenario(args.driver, spec, args.out, args.timeout, args.launch, args.synthetic)


if __name__ == "__main__":
    raise SystemExit(main())
