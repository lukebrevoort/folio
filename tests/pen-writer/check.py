"""Observe real Exact input, Swift responses and the binary page, in a new notebook per view."""
from contextlib import contextmanager
import io
import json
import os
from pathlib import Path
import plistlib
import shutil
import signal
import subprocess
import sys
import time

from PIL import Image, ImageChops
from playwright.sync_api import expect, sync_playwright

if not __debug__:
    raise RuntimeError("Assertions must be enabled")
stage = Path(sys.argv[1]).resolve()
url = f"http://127.0.0.1:{int(sys.argv[2])}"
server = Path(__file__).resolve().parents[1] / "joint" / "serve.py"


@contextmanager
def notebook(name):
    root = stage / name
    root.mkdir()
    for asset in ("web", "preview"):
        (root / asset).symlink_to(stage / asset)
    process = subprocess.Popen([sys.executable, "-B", server, root, sys.argv[2]],
                               stdout=subprocess.PIPE, text=True)
    try:
        assert url in process.stdout.readline()
        yield root / "notes" / "folio-pages"
    finally:
        process.send_signal(signal.SIGINT)
        assert process.wait(timeout=10) == 0


def exercise(browser, directory, w, h, theme):
    page = browser.new_page(viewport={"width": w, "height": h}, has_touch=True, color_scheme=theme)
    page.set_default_timeout(5000)
    errors, requests, held = [], [], []
    lose = ""
    page.on("pageerror", lambda e: errors.append(str(e)))

    def observe(route):
        body = route.request.post_data_json
        requests.append(body)
        if len(requests) == 3 or body["op"] == "retry":
            # Let Swift finish. Delay only delivery of its real reply to Exact.
            held.append((route, route.fetch()))
        elif lose and body["op"] == "pen":
            held.append((route, route.fetch() if lose == "reply" else None))
        else:
            route.continue_()

    page.route(url + "/edit", observe)
    page.goto(url)
    get = page.get_by_test_id
    status, paper = get("status"), get("paper")
    expect(status).to_have_text("Saved")
    node = paper.element_handle()
    frame = paper.bounding_box()
    file, = directory.glob("*.folio-page")
    index = directory.parent / "folio-notebook.plist"
    initial_index = index.read_bytes()
    blank = file.read_bytes()
    assert json.loads(plistlib.loads(blank)["ink"]) == []
    undo, redo, retry = get("undo"), get("redo"), get("retry")
    colors = [get("pen-favorite-" + code) for code in ("23272c", "1e52ad", "ad3946")]
    widths = [get("pen-preset-" + name) for name in ("fine", "medium", "bold")]
    keys = colors + widths + [undo, redo]
    buttons = [key.bounding_box() for key in keys]

    def selected(color, width):
        active = page.locator('button[aria-pressed="true"]').evaluate_all("a => a.map(k => k.dataset.testid)")
        assert active == ["pen-favorite-" + color, "pen-preset-" + width], active

    def geometry():
        assert index.read_bytes() == initial_index and list(directory.glob("*.folio-page")) == [file]
        assert node.evaluate("n => n === document.querySelector('[data-testid=paper]')")
        assert frame == paper.bounding_box() and buttons == [key.bounding_box() for key in keys]
        targets = buttons + ([retry.bounding_box()] if retry.count() else [])
        for i, b in enumerate(targets):
            for other in targets[:i]:
                assert any(b[a] + b[n] <= other[a] or other[a] + other[n] <= b[a]
                           for a, n in (("x", "width"), ("y", "height")))
            assert min(b["width"], b["height"]) >= 44 and b["y"] + b["height"] <= frame["y"]
            assert b["x"] >= 0 and b["x"] + b["width"] <= w

    def image():
        rendered = get("ink").locator("polyline").evaluate_all("""paths => paths.map(line => [
            Array.from(line.points, p => [p.x, p.y]), getComputedStyle(line).stroke, getComputedStyle(line).strokeWidth
        ])""")
        pixels = Image.open(io.BytesIO(page.screenshot(clip=frame))).convert("RGB")
        return rendered, pixels

    def unchanged(before, refocused=False):
        geometry()
        after = image()
        assert before[0] == after[0] and len(after[0]) == 3
        diff = ImageChops.difference(before[1], after[1])
        # A new SVG layer can round a few antialiased edge pixels differently.
        # The point list, width, color, canvas, and toolbar must still agree exactly.
        peak = max(high for _, high in diff.getextrema())
        mass = sum(intensity * count for channel in diff.split()
                   for intensity, count in enumerate(channel.histogram()))
        # Focusing the paper can rerasterize a sloped line on compact views.
        # Allow under three white pixels of total difference then, at most 5%
        # per channel. Elsewhere permit only slight background dot rounding.
        limit, high = (3 * 255 * 3, 12) if refocused else (24, 3)
        assert mass < limit and peak <= high, (diff.getbbox(), mass, peak)

    def pick(key, method):
        def state():
            return file.read_bytes(), image()[0], len(requests), undo.is_enabled(), redo.is_enabled()
        before = state()
        if method == "tap":
            key.tap()
        else:
            key.press(method)
            expect(key).to_be_focused()
        expect(key).to_have_attribute("aria-pressed", "true")
        geometry()
        assert state() == before  # Picking never changes previous marks, bytes, or history.

    def saved(revision):
        record = plistlib.loads(file.read_bytes())
        assert record["revision"] == revision
        return record["ink"]

    def settled(revision):
        expect(get("revision")).to_have_text(f"Revision {revision}")
        expect(status).to_have_text("Saved")
        geometry()
        data = saved(revision)
        lines = json.loads(data)
        assert get("ink").locator("polyline").count() == len(lines)
        for i, stroke in enumerate(lines):
            mark = get(f"stroke-{i}")
            expect(mark).to_have_css("stroke-width", f'{stroke["penWidth"]}px')
            swatch = get("pen-favorite-" + stroke["color"][1:])
            tint = swatch.evaluate("b => getComputedStyle(b.firstElementChild.firstElementChild).backgroundColor")
            assert mark.evaluate("m => getComputedStyle(m).stroke") == tint
            points = mark.get_attribute("points")
            assert [list(map(float, pair.split(","))) for pair in points.split()] == stroke["points"]
        return data

    def deferred(op):
        # The SVG can paint before route.fetch() has returned. Pump Playwright
        # until the matching interception completes, before reading disk or replying.
        deadline = time.monotonic() + 5
        while not held and time.monotonic() < deadline:
            page.wait_for_timeout(10)
        assert len(held) == 1, (op, len(held))
        route, reply = held.pop()
        assert route.request.post_data_json["op"] == op
        assert reply is None or reply.ok
        return route, reply

    def release(route, reply):
        assert reply is not None
        route.fulfill(response=reply)
        return reply.json()

    def drag(x, y):
        page.mouse.move(frame["x"] + x, frame["y"] + y)
        page.mouse.down()
        page.mouse.move(frame["x"] + x + 36, frame["y"] + y + 42, steps=6)
        page.mouse.move(frame["x"] + x + 120, frame["y"] + y + 9, steps=3)
        expect(get("live")).to_be_visible()
        expect(get("live")).to_have_css("stroke-width", "6.2px")
        for key in keys:
            expect(key).to_be_disabled()
        page.mouse.up()

    selected("23272c", "medium")
    # A Chromium touch cancellation must not consume a stroke or a save attempt.
    cdp = page.context.new_cdp_session(page)
    cdp.send("Input.dispatchTouchEvent", {"type": "touchStart", "touchPoints": [
        {"x": frame["x"] + 30, "y": frame["y"] + 50}]})
    expect(get("live")).to_be_attached()
    cdp.send("Input.dispatchTouchEvent", {"type": "touchCancel", "touchPoints": []})
    expect(get("live")).to_have_count(0)
    assert file.read_bytes() == blank and len(requests) == 1

    # Chromium's pen pointer exercises the browser input path, including an edge start.
    event = paper.evaluate_handle("""el => {
      const result = [];
      el.addEventListener('pointerdown', e => result.push(e.pointerType), {once:true});
      return result;
    }""")
    for kind, x, y in [("mousePressed", 20, 1), ("mouseMoved", 56, 43), ("mouseReleased", 140, 10)]:
        cdp.send("Input.dispatchMouseEvent", {
            "type": kind, "pointerType": "pen", "button": "left", "clickCount": 1,
            "x": frame["x"] + x, "y": frame["y"] + y, "buttons": int(kind != "mouseReleased")})
    assert event.json_value() == ["pen"]
    one = settled(1)
    assert len(json.loads(one)[0]["points"]) >= 3
    assert json.loads(one)[0]["points"][0] == [20, 1]
    assert json.loads(one)[0]["points"][-1] == [140, 10]
    first_file = file.read_bytes()
    assert json.loads(one)[0]["penWidth"] == 3.35
    pick(colors[1], "Enter")
    selected("1e52ad", "medium")
    pick(widths[2], "Space")
    selected("1e52ad", "bold")
    assert file.read_bytes() == first_file
    drag(68, 120)
    expect(status).to_have_text("Saving…")
    expect(get("ink").locator("polyline")).to_have_count(2)
    pen = deferred("pen")
    assert requests[-1]["color"] == "#1e52ad" and requests[-1]["penWidth"] == 6.2
    # This dot finishes while the previous write has no reply. It must wait behind Retry.
    dot = (frame["x"] + 64, frame["y"] + 210)
    page.touchscreen.tap(*dot)
    expect(get("ink").locator("polyline")).to_have_count(3)
    pending = image()
    paths = get("ink").locator("polyline").element_handles()
    refused = release(*pen)
    expect(status).to_have_text("Unsaved ink")
    expect(retry).to_be_focused()
    geometry()
    assert refused["pending"] and len(refused["paths"]) == 2
    assert file.read_bytes() == first_file
    unchanged(pending)
    for key in keys:
        expect(key).to_be_disabled()
    for b in (buttons[2], buttons[3]):
        page.touchscreen.tap(b["x"] + 22, b["y"] + 22)
    selected("1e52ad", "bold")

    hits = paper.evaluate_handle("""sheet => {
      const hits = [];
      for (const type of ['pointerdown','pointerup','pointercancel'])
        document.addEventListener(type, e => hits.push([type, e.target === sheet]), {capture:true, passive:true});
      return hits;
    }""")
    for b in buttons + [retry.bounding_box()]:
        for inset in range(4):
            page.touchscreen.tap(int(b["x"] + b["width"]/2), frame["y"] + inset)
            assert hits.evaluate("hits => hits.splice(0)") == [["pointerdown", True], ["pointerup", True]]
    assert len(requests) == 3 and file.read_bytes() == first_file
    expect(retry).to_be_enabled()
    page.keyboard.press("Shift+Tab")
    expect(retry).to_be_focused()
    page.keyboard.press("Enter")
    expect(status).to_have_text("Saving…")
    unchanged(pending)
    retry_pair = deferred("retry")
    retried = saved(2)
    accepted = release(*retry_pair)
    assert not accepted["pending"] and accepted["revision"] == "2"
    assert accepted["paths"] == refused["paths"]
    assert set(requests[3]) == {"op", "scope"}
    selected("1e52ad", "bold")
    three = settled(3)
    unchanged(pending, refocused=True)
    assert all(path.evaluate("p => p.isConnected") for path in paths)
    assert [r["op"] for r in requests] == ["state", "pen", "pen", "retry", "pen"]
    lines = json.loads(three)
    assert [x["color"] for x in lines] == ["#23272c", "#1e52ad", "#1e52ad"]
    assert [x["penWidth"] for x in lines] == [3.35, 6.2, 6.2]
    assert lines[2]["points"] == [[64, 210], [64, 210]]
    expect(paper).to_be_focused()
    expect(paper).to_have_css("outline-offset", "2px")
    for old in requests[2:4]:
        reply = page.request.post(url + "/edit", data=old, headers={"Origin": url}).json()
        assert not reply["accepted"] and reply["error"] == "Page changed"
        assert saved(3) == three

    undo.tap()
    two = settled(4)
    assert two == retried and json.loads(two) == lines[:2]
    undo.press("Enter")
    assert settled(5) == one
    expect(undo).to_be_focused()
    selected("1e52ad", "bold")
    pick(widths[0], "tap")
    selected("1e52ad", "fine")
    pick(colors[2], "tap")
    selected("ad3946", "fine")
    redo.press("Enter")
    assert settled(6) == two
    expect(redo).to_be_focused()
    redo.tap()
    assert settled(7) == three
    selected("ad3946", "fine")
    unchanged(pending)
    for i in range(10):
        page.mouse.click(frame["x"] + 30 + i * 15, frame["y"] + 250)
    final = json.loads(settled(17))
    assert final[:3] == lines and len(final) == 13
    assert [stroke["points"] for stroke in final[3:]] == [[[30 + i * 15, 250]] * 2 for i in range(10)]
    # Three more dots. Lose the first request on one view and its reply on the other.
    # Neither a dropped mark nor a duplicate is acceptable after checking the owner.
    lose = "reply" if w >= 740 else "request"
    for dx in (60, 90, 120):
        page.mouse.click(frame["x"] + dx, frame["y"] + 310)
    expect(get("ink").locator("polyline")).to_have_count(16)
    route, response = deferred("pen")
    assert (response is not None) == (lose == "reply")
    if response:
        # A check for the same generation with a different pen is not a receipt.
        stored = file.read_bytes()
        for wrong in ({"penWidth": 6.2}, {"color": "#1e52ad"}):
            body = {**route.request.post_data_json, "op": "check", **wrong}
            reply = page.request.post(url + "/edit", data=body, headers={"Origin": url}).json()
            assert not reply["accepted"] and reply["error"] == "Page changed"
            assert file.read_bytes() == stored
    assert len(json.loads(saved(18 if response else 17))) == (14 if response else 13)
    lose = ""
    route.abort()
    expect(status).to_have_text("Unconfirmed")
    expect(retry).to_be_focused()
    expect(get("ink").locator("polyline")).to_have_count(16)
    retry.press("Enter")
    confirmed = json.loads(settled(20))
    assert confirmed[:13] == final
    assert all((mark["color"], mark["penWidth"]) == ("#ad3946", 2.1) for mark in confirmed[3:])
    check, = [body for body in requests if body["op"] == "check"]
    assert check["penWidth"] == 2.1 and check["color"] == "#ad3946"
    selected("ad3946", "fine")
    assert [x["points"] for x in confirmed[13:]] == [[[dx, 310]] * 2 for dx in (60, 90, 120)]
    expect(paper).to_be_focused()
    assert not errors, errors
    print(f"PASS {w}×{h} {theme} · 36 edge taps · mixed color/width · refusal, Retry, queued dot, history, "
          f"10 quick dots, lost {'reply' if response else 'request'} · revision 20")
    page.close()


with sync_playwright() as api:
    chrome = os.getenv("CHROME") or shutil.which("chromium")
    if not chrome:
        raise RuntimeError("Set CHROME to an installed Chromium executable")
    browser = api.chromium.launch(executable_path=chrome, chromium_sandbox=True)
    for width, height, theme in [(1040, 784, "light"), (390, 820, "dark")]:
        with notebook(str(width)) as pages:
            exercise(browser, pages, width, height, theme)
    browser.close()
