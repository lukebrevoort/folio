"""Drive real Exact pointers and compare the actual binary PageStore files."""
from contextlib import contextmanager
from pathlib import Path
from urllib.request import Request, urlopen
import json
import math
import os
import plistlib
import signal
import subprocess
import sys

from playwright.sync_api import expect, sync_playwright

if not __debug__:
    raise RuntimeError("Run this check with assertions enabled")

stage = Path(sys.argv[1])
url = f"http://127.0.0.1:{int(sys.argv[2])}"
proof = Path(sys.argv[3]) if sys.argv[3] else None
notes = stage / "notes"
assert not notes.exists(), "check requires fresh, disposable data"
if proof:
    proof.mkdir(parents=True, exist_ok=True)


@contextmanager
def serve():
    child = subprocess.Popen([sys.executable, "-B", str(Path(__file__).with_name("serve.py")),
                              str(stage), sys.argv[2]], stdout=subprocess.PIPE, text=True)
    try:
        assert url in child.stdout.readline()
        yield
    finally:
        child.send_signal(signal.SIGINT)
        child.wait(timeout=10)


def call(**operation):
    req = Request(url + "/edit", json.dumps(operation).encode(),
                  {"Content-Type": "application/json", "Origin": url})
    with urlopen(req, timeout=5) as reply:
        return json.load(reply)


def capture(name):
    if proof:
        page.screenshot(path=proof / f"{name}.png", animations="disabled")


def saved(revision):
    record = plistlib.loads(a.read_bytes())
    assert record["revision"] == revision and b.read_bytes() == witness
    return record["ink"]


def point(x, y, steps=1):
    box = get("paper").bounding_box()
    page.mouse.move(box["x"] + x * box["width"] / 800, box["y"] + y * box["height"] / 480, steps=steps)


def loop():
    point(53, 250)
    page.mouse.down()
    for x, y in [(102, 153), (150, 109), (262, 100), (359, 130), (420, 226),
                 (412, 299), (372, 319), (140, 326), (58, 303), (53, 250)]:
        point(x, y, 4)
    page.mouse.up()
    expect(get("selection")).to_have_text("5 selected")


def drag():
    point(204, 230)
    page.mouse.down()
    point(274, 165, 16)


def history(action, revision, ink):
    get(action).click()
    expect(get("revision")).to_contain_text(f"Revision {revision}")
    assert saved(revision) == ink


def check_move(before, after):
    start, end = json.loads(before), json.loads(after)
    assert len(start) == len(end) == 21 and start[5:] == end[5:]
    for p, q in zip(start[:5], end[:5]):
        assert p["color"] == q["color"] and p["width"] == q["width"]
        assert len(p["points"]) == len(q["points"])
        for (x, y), (xx, yy) in zip(p["points"], q["points"]):
            assert math.isclose(xx - x, 70, abs_tol=1.5) and math.isclose(yy - y, -65, abs_tol=1.5)


with sync_playwright() as pw:
    browser = pw.chromium.launch(executable_path=os.getenv("CHROME") or None,
                                 args=["--disk-cache-size=16384", "--media-cache-size=16384"])
    page = browser.new_page(viewport={"width": 1180, "height": 820}, color_scheme="light")
    errors = []
    page.on("pageerror", lambda e: errors.append(str(e)))
    get = page.get_by_test_id
    with serve():
        page.goto(url)
        expect(get("paper")).to_be_visible()
        expect(get("undo")).to_be_disabled()
        a, b = sorted(notes.glob("*.folio-page"))
        witness, first_file = b.read_bytes(), a.read_bytes()
        original = saved(0)
        assert plistlib.loads(witness)["revision"] == 0
        capture("01-before")
        loop()
        frame = call(op="state")
        assert call(op="move", scope=frame["scope"], dx=math.ulp(72.5), dy=0)["error"]
        assert a.read_bytes() == first_file and call(op="state")["count"] == 5
        print("PASS partial displacement refused before saving, selection preserved")
        page.reload()
        expect(get("selection")).to_have_text("5 selected")
        captured = call(op="state")["scope"]
        capture("02-selected")
        drag()
        expect(get("hint")).to_contain_text("Release")
        assert a.read_bytes() == first_file
        get("paper").dispatch_event("pointercancel", {"pointerId": 1, "isPrimary": True, "pointerType": "mouse"})
        page.mouse.up()
        expect(get("save-status")).to_have_text("Saved")
        assert call(op="move", scope=captured, dx=55, dy=-28)["error"], "late canceled move accepted"
        assert a.read_bytes() == first_file and saved(0) == original
        expect(get("selection")).to_have_text("Select ink")
        print("PASS canceled drag retires its scope without writing either file")
        loop()
        captured = call(op="state")["scope"]
        drag()
        capture("03-drag")
        page.mouse.up()
        expect(get("revision")).to_contain_text("Revision 1")
        moved = saved(1)
        check_move(original, moved)
        capture("04-moved")
        assert call(op="move", scope=captured, dx=20, dy=5)["error"]
        assert saved(1) == moved
        history("undo", 2, original)
        capture("05-undo")
        print("PASS five selected strokes moved, 16 others and neighbor intact, stale replay refused, Undo exact")
        loop()
        before_failure = a.read_bytes()
        drag()
        notes.chmod(0o500)
        try:
            page.mouse.up()
            expect(get("feedback")).to_contain_text("Could not apply")
            assert a.read_bytes() == before_failure and saved(2) == original
        finally:
            notes.chmod(0o700)
        history("redo", 4, moved)
        print("PASS read-only save refusal retains revision 2 and Redo restores the move at 4")
        page.reload()
        expect(get("revision")).to_contain_text("Revision 4")
        assert saved(4) == moved
        history("undo", 5, original)
        page.set_viewport_size({"width": 820, "height": 1180})
        page.emulate_media(color_scheme="dark")
        loop()
        drag()
        page.mouse.up()
        expect(get("revision")).to_contain_text("Revision 6")
        final = saved(6)
        check_move(original, final)
        capture("06-portrait")
        old = call(op="state")["scope"]
        print("PASS portrait coordinates preserve the same logical movement")
    with serve():
        page.reload()
        expect(get("revision")).to_contain_text("Revision 6")
        expect(get("undo")).to_be_disabled()
        assert saved(6) == final
        assert call(op="undo", scope=old)["error"]
        assert saved(6) == final and not errors, errors
        print("PASS fresh Swift process reopens exact saved ink and rejects the retired scope")
    browser.close()
