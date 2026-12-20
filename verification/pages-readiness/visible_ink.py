"""Fixed synthetic Chromium crops around real Linux InkNotebook transactions."""
from contextlib import contextmanager
from dataclasses import replace
from io import BytesIO
import json
import os
from pathlib import Path
import plistlib
import shutil
import subprocess
import sys
import time

from PIL import Image, ImageDraw
from playwright.sync_api import sync_playwright

sys.path.insert(0, str(Path(__file__).resolve().parent))
from catalog_frames import Frame, Reading, SIZE
from test_catalog_frames import crop

PEN = [36, 144, 118, 144]
# Index, visit ordinal, revision, history. Reopening starts a fresh history.
ROUTE = [(1, 1, 0, False, False), (2, 2, 0, False, False), (1, 3, 0, False, False),
         (12, 4, 0, False, False), (12, 4, 1, True, False), (12, 4, 2, False, True),
         (12, 4, 3, True, False), (11, 5, 0, False, False), (12, 6, 3, False, False)]


def require(condition, message):
    if not condition:
        raise ValueError(message)


def expected(index, revision):
    y = index * 10
    lines = [] if index == 11 else [[16, y, 70, y], [100, y, 150, y]]
    if revision in (1, 3):
        lines.append(PEN)
    return lines


def score(order, tokens, samples):
    """Only for this calibrated integer-grid fixture. Keep every miss."""
    require(len(samples) == 2 * len(ROUTE), "incomplete route")
    visits = {}
    end = -1
    for n, frame in enumerate(samples, 1):
        index, visit, revision, undo, redo = ROUTE[(n-1)//2]
        page = order[index-1]
        lines = expected(index, revision)
        require(frame.number == n and end < frame.start < frame.end, "capture order")
        end = frame.end
        for reading in (frame.before, frame.after):
            s = reading.writing
            require(s["active"] == page and [p["id"] for p in s["pages"]] == order, "page")
            token = s["visit"]
            require(isinstance(token, str) and token and token == tokens[visit-1]
                    and visits.setdefault(visit, token) == token
                    and len(set(visits.values())) == visit, "visit")
            require(type(s["revision"]) is int and s["revision"] == revision, "revision")
            require(s["ready"] is True and s["dirty"] is False and s["failed"] is False
                    and s["error"] == "" and s["canUndo"] is undo and s["canRedo"] is redo, "history")
            ink = json.dumps(lines, separators=(",", ":")).encode()
            require(s["lines"] == lines and plistlib.loads(reading.stored_page) ==
                    dict(id=page, format=1, revision=revision, ink=ink), "archive")
        reference = Image.new("RGB", SIZE, "white")
        for x, y, right, _ in lines:
            ImageDraw.Draw(reference).rectangle((x, y-3, right-1, y+2), "#214e85")
        with Image.open(BytesIO(frame.png), formats=["PNG"]) as image:
            require(image.size == SIZE and image.n_frames == 1 and
                    image.convert("RGBA").tobytes() == reference.convert("RGBA").tobytes(),
                    "ink pixels" if lines else "intentional blank")


@contextmanager
def session(stage):
    with subprocess.Popen([stage/"probe", stage/"book"], text=True,
                          stdin=subprocess.PIPE, stdout=subprocess.PIPE) as proc:
        def send(command):
            print(command, file=proc.stdin, flush=True)
            return json.loads(proc.stdout.readline())
        try:
            yield send
        finally:
            proc.stdin.close()
            require(proc.wait(timeout=10) == 0, "Swift probe failed")


def draw_pen(page):
    cdp = page.context.new_cdp_session(page)
    for kind, x in [("mousePressed", 36), ("mouseMoved", 118), ("mouseReleased", 118)]:
        cdp.send("Input.dispatchMouseEvent", dict(type=kind, pointerType="pen", button="left",
                 buttons=0 if kind == "mouseReleased" else 1, x=x, y=144, clickCount=1))
    line = page.evaluate("window.mark")
    require(line == PEN, "missing pen event")
    return json.dumps(line)


def check_neighbors(order, seed, disk):
    require(disk.keys() == seed.keys() and all(disk[k] == seed[k] for k in order[:-1]),
            "neighbor changed")


def capture(stage, page):
    (stage/"book").mkdir()
    page.set_content("""<style>body{margin:0}</style><canvas width=180 height=160></canvas>
    <script>
    const paper = document.querySelector('canvas'), ctx = paper.getContext('2d');
    function stroke([x,y,u,v]) {
      ctx.strokeStyle = '#214e85'; ctx.lineWidth = 6;
      ctx.beginPath(); ctx.moveTo(x,y); ctx.lineTo(u,v); ctx.stroke();
    }
    function render(lines) {
      ctx.fillStyle = 'white'; ctx.fillRect(0,0,180,160); lines.forEach(stroke);
    }
    let start;
    paper.onpointerdown = e => {if (e.pointerType === 'pen') start = [e.offsetX,e.offsetY]};
    paper.onpointerup = e => {
      if (start && e.pointerType === 'pen') {
        window.mark = [...start,e.offsetX,e.offsetY]; stroke(window.mark);
      }
    };
    </script>""")
    samples = []
    tokens = []
    files = stage/"book"/"folio-pages"

    def archives():
        return {p.stem: p.read_bytes() for p in files.glob("*.folio-page")}

    def read():
        s = send("read")
        disk = archives()
        check_neighbors(order, seed, disk)
        return Reading(s, disk[s["active"]])

    def pair(command):
        state = send(command)
        if command.isdigit():
            tokens.append(state["visit"])
        # Keep the live Pen image. All other frames paint from the Swift snapshot.
        if not command.startswith("["):
            page.evaluate("render", state["lines"])
        for _ in range(2):
            before = read()
            start = time.monotonic_ns()
            png = page.screenshot()
            end = time.monotonic_ns()
            after = read()
            i = len(samples)+1
            samples.append(Frame(i, start, end, before, png, after))

    with session(stage) as send:
        first = send("read")
        seed = archives()
        order = [p["id"] for p in first["pages"]]
        require(len(order) == len(seed) == 12 and set(order) == seed.keys(), "seed")
        for command in ("1", "2", "1", "12"):
            pair(command)
        pair(draw_pen(page))
        for command in ("undo", "redo", "11"):
            pair(command)
    with session(stage) as send:
        require(send("read")["active"] == order[10], "reopen position")
        pair("12")
    score(order, tokens, samples)
    return order, tokens, samples, seed


def controls(order, tokens, samples, seed):
    contaminated = seed.copy()
    contaminated[order[10]] = samples[8].after.stored_page
    try:
        check_neighbors(order, seed, contaminated)
    except ValueError as error:
        require(str(error) == "neighbor changed", "neighbor control")
        print("REJECT Pen archive written to neighbor")
    else:
        raise AssertionError("false accept: neighbor overwritten")

    def reject(name, reason, changed):
        try:
            score(order, tokens, changed)
        except ValueError as error:
            require(str(error) == reason, f"{name} failed for {error}")
            print("REJECT", name)
        else:
            raise AssertionError(f"false accept: {name}")

    def substitute(name, reason, i, **changes):
        altered = samples.copy()
        altered[i] = replace(samples[i], **changes)
        reject(name, reason, altered)

    # Reuse the observed browser crops while leaving the reported model intact.
    for name, i, source in [("empty replacement", 0, 14), ("equal-count B on A", 4, 2),
                            ("A on far page", 7, 0), ("missing Pen", 8, 6),
                            ("Undo ghost", 10, 8), ("lost Redo on reopen", 17, 10)]:
        substitute(name, "ink pixels", i, png=samples[source].png)
    substitute("ink on blank", "intentional blank", 14, png=samples[0].png)
    substitute("legacy catalog triangle", "ink pixels", 0, png=crop("root"))
    partial = Image.open(BytesIO(samples[2].png)).convert("RGB")
    ImageDraw.Draw(partial).rectangle((110, 14, 145, 25), "white")
    out = BytesIO()
    partial.save(out, "PNG")
    substitute("partial second stroke", "ink pixels", 2, png=out.getvalue())
    substitute("first A on return", "visit", 4, before=samples[0].before)
    substitute("same ink stale revision", "revision", 13, after=samples[8].after)
    substitute("cross-page after", "page", 1, after=samples[2].after)
    bad = replace(samples[8].after, stored_page=samples[6].after.stored_page)
    substitute("stale disk after Pen", "archive", 8, after=bad)
    stale = replace(samples[10].before, writing=dict(samples[10].before.writing, canRedo=False))
    substitute("lost Redo availability", "history", 10, before=stale)
    substitute("replayed capture", "capture order", 1, start=samples[0].start)
    reject("skip return", "incomplete route", samples[:4]+samples[6:])
    reject("skip far jump", "incomplete route", samples[:6]+samples[8:])


if __name__ == "__main__":
    with sync_playwright() as pw:
        chromium = os.getenv("CHROME") or shutil.which("chromium")
        require(chromium, "set CHROME to installed Chromium")
        browser = pw.chromium.launch(executable_path=chromium)
        page = browser.new_page(viewport=dict(width=SIZE[0], height=SIZE[1]), device_scale_factor=1)
        result = capture(Path(sys.argv[1]), page)
        browser.close()
    print("PASS 8 marked pairs and 1 intentional blank pair, synthetic Chromium paper")
    print("PASS Swift 1→2→1→12, Pen/Undo/Redo revisions 1/2/3, 11 neighbors unchanged, reopen")
    controls(*result)
