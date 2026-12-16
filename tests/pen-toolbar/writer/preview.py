"""Render only the Exact app compiled from the checkout, using a loopback port."""
from contextlib import contextmanager
from hashlib import sha256
from pathlib import Path
import json
import os
import shutil
import signal
import socket
import subprocess
import sys
import time
import urllib.request

from playwright.sync_api import sync_playwright

TOOLS = ["pen", "eraser", "pen-favorite-23272c", "pen-favorite-1e52ad",
         "pen-favorite-ad3946", "pen-palette-toggle", "pen-width-toggle"]
BUTTONS = ["undo", "redo", *TOOLS]
STATES = {"ready": "Saved", "saving": "Saving…", "refused": "Unsaved ink"}
OUTPUT = Path(sys.argv[1]) if len(sys.argv) > 1 and sys.argv[1] else None


@contextmanager
def server():
    with socket.socket() as sock:
        sock.bind(("127.0.0.1", 0))
        port = sock.getsockname()[1]
    url = f"http://127.0.0.1:{port}/"
    child = subprocess.Popen(["bun", "-e", """
        const {run} = await import(process.env.EXACT_ROOT + "/scripts/app-cli.mjs");
        process.exit(await run({dir: process.cwd(), name: "pen-toolbar",
          exact2: process.env.EXACT_ROOT, args: ["dev", "--port", process.argv[1]]}));
    """, str(port)], start_new_session=True)
    try:
        deadline = time.monotonic() + 90
        while True:
            try:
                with urllib.request.urlopen(url, timeout=2) as reply:
                    assert reply.status == 200
                break
            except OSError:
                if child.poll() is not None or time.monotonic() >= deadline:
                    raise RuntimeError("Exact web did not start")
                time.sleep(.15)
        yield url
    finally:
        if child.poll() is None:
            os.killpg(child.pid, signal.SIGTERM)
            child.wait(timeout=10)


def state(page):
    changes, strokes, undone, hits, writes, color, width, revision, visit = (
        page.get_by_test_id("audit").text_content().split("|"))
    return dict(changes=int(changes), strokes=int(strokes), undone=int(undone),
                hits=int(hits), writes=int(writes), color=color, width=width,
                revision=int(revision), visit=int(visit))


def signal_host(page, *signals):
    # Only the fixture receives save replies. Keep real focus and contacts intact.
    for name in signals:
        page.get_by_test_id("fixture").dispatch_event("keydown", {"key": name})


def capture(page, filename):
    if OUTPUT:
        page.screenshot(path=str(OUTPUT / f"{filename}.png"), animations="disabled")


def visible_buttons(w):
    return [k for k in BUTTONS if w >= 600 or not k.startswith("pen-favorite-")]


def measurements(page):
    buttons = visible_buttons(page.viewport_size["width"])
    targets = buttons + ["writer-palette", "writer-gutter", "paper", "status"]
    frames = {t: page.get_by_test_id(t).bounding_box() for t in targets}
    w, h = page.viewport_size["width"], page.viewport_size["height"]
    g, a, p = [frames[t] for t in ("writer-gutter", "writer-palette", "paper")]
    assert g["height"] == 74 and a["height"] == 58 and p["width"] == w
    assert g["y"] + 8 <= a["y"] and a["y"] + a["height"] + 8 <= p["y"]
    assert a["x"] >= 0 and a["x"] + a["width"] <= w
    assert abs(p["y"] + p["height"] - h) < .02
    for i, name in enumerate(buttons):
        f = frames[name]
        x, y, dx, dy = [f[k] for k in ("x", "y", "width", "height")]
        assert dx >= 44 and dy >= 44 and x >= 0 and x + dx <= w and y + dy <= p["y"], (name, f)
        assert page.get_by_test_id(name).evaluate("""b => {
            const f = b.getBoundingClientRect();
            return b.contains(document.elementFromPoint(f.x+f.width/2, f.y+f.height/2));
        }"""), name
        for other in buttons[:i]:
            b = frames[other]
            assert (x >= b["x"] + b["width"] or y >= b["y"] + b["height"]
                    or b["x"] >= x + dx or b["y"] >= y + dy), (name, other)
    # Chromium rounds the last half-pixel to a point outside the viewport.
    # Test every integer coordinate through the last column and row. Also
    # tap the fractional right edge below, using the actual touch dispatcher.
    samples = page.get_by_test_id("paper").evaluate("""paper => {
        const b=paper.getBoundingClientRect(), top=Math.ceil(b.top);
        let samples=0;
        function hit(x,y) {
            if (!paper.contains(document.elementFromPoint(x,y))) throw Error([x,y]);
            samples++;
        }
        for(let x=0;x<b.right;x++) hit(x,top);
        for(let y=top;y<b.bottom;y++) { hit(0,y);hit(b.right-1,y); }
        return samples;
    }""")
    return frames, samples


def selection(page, tool, dark):
    for name in ("pen", "eraser"):
        b = page.get_by_test_id(name)
        assert b.get_attribute("aria-pressed") == ("true" if name == tool else "false")
        width, color = b.evaluate("""b => {
            const s = getComputedStyle(b);
            return [s.borderTopWidth, s.borderTopColor];
        }""")
        assert width == ("2px" if tool == name else "0px"), name
        if tool == name:
            assert color == ("rgb(255, 180, 153)" if dark else "rgb(145, 59, 38)")


def geometry(page, url, w, h, dark=False, large_rtl=False):
    page.set_viewport_size({"width": w, "height": h})
    scheme = "dark" if dark else "light"
    page.emulate_media(color_scheme=scheme)
    page.goto(url)
    loc = page.get_by_test_id
    loc("paper").wait_for()
    if large_rtl:
        signal_host(page, "F6", "F9")
    label = f"{w}x{h}-{scheme}" + ("-rtl26" if large_rtl else "")
    expected = None
    assert page.evaluate("getComputedStyle(document.documentElement).fontSize") == (
        "26px" if large_rtl else "16px")
    selection(page, "pen", dark)
    if (w, h) in [(834, 1194), (1194, 834), (320, 667)]:
        signal_host(page, "F7")
        loc("pen-toolbar").wait_for()
        capture(page, f"{label}-legacy")
        signal_host(page, "F7")
    edges = 0
    for name, k in (("ready", "F1"), ("saving", "F2"), ("refused", "F3"), ("ready", "F1")):
        signal_host(page, k)
        assert loc("save-label").text_content() == STATES[name]
        assert loc("save-label").evaluate("(s)=>s.scrollHeight <= s.parentNode.clientHeight + 1")
        frames, count = measurements(page)
        assert (frames["pen"]["x"] > frames["eraser"]["x"]) == large_rtl
        assert (frames["undo"]["x"] > frames["redo"]["x"]) == large_rtl
        edges += count
        if expected is None:
            expected = frames
        assert frames == expected, (label, name)
        for t in visible_buttons(w):
            assert loc(t).is_disabled() == (name != "ready" or t == "redo"), (name, t)
        if name != "ready":
            loc("eraser").evaluate("button => button.click()")
            assert state(page)["changes"] == 0
        if (w, h) in [(834, 1194), (1194, 834), (320, 667)]:
            capture(page, f"{label}-{name}")
    # Use real touch dispatch on the synthetic paper, projected under all keys.
    y = frames["paper"]["y"] + 2
    for x, top in [(2, y), (w - 2, y), (2, h - 2), (w - 2, h - 2)] + [
            (frames[t]["x"] + frames[t]["width"]/2, y) for t in visible_buttons(w)[2:]]:
        page.touchscreen.tap(x, top)
    page.touchscreen.tap(w - .5, y)
    assert state(page)["hits"] == 3 + len(visible_buttons(w)) and state(page)["changes"] == 0
    loc("eraser").tap()
    selection(page, "eraser", dark)
    assert measurements(page)[0] == expected
    if (w, h) in [(834, 1194), (1194, 834)]:
        capture(page, f"{label}-eraser")
    print(label, "paper", frames["paper"]["height"], "edge samples", edges)
    return {"case": label, "edgeSamples": edges, "frames": frames}

def interactions(page, url, w, h):
    page.set_viewport_size({"width": w, "height": h})
    page.emulate_media(color_scheme="light")
    loc = page.get_by_test_id
    for t in BUTTONS:
        page.goto(url)
        loc("paper").wait_for()
        if t == "pen":
            loc("eraser").tap()
        if t == "redo":
            loc("undo").tap()
        if t == "pen-favorite-23272c":
            loc("pen-favorite-1e52ad").tap()
        assert loc(t).is_enabled()
        before = state(page)
        for initial, changes in [((), ("F2", "F3", "F1")), (("F2",), ("F1",)),
                                 (("F3",), ("F1",)), ((), ("F4",))]:
            start = state(page)
            signal_host(page, *initial)
            assert loc(t).is_disabled() == bool(initial)
            loc(t).hover()
            page.mouse.down()
            signal_host(page, *changes)
            end = state(page)
            assert end["revision"] == start["revision"] + len(changes) + len(initial)
            assert end["visit"] == start["visit"] + int("F4" in changes)
            assert loc(t).is_enabled()
            page.mouse.up()
            assert state(page)["changes"] == before["changes"], t
            assert not loc("pen-width-settings").is_visible()
            assert not loc("pen-palette").is_visible()
        loc(t).tap()
        if t.endswith("-toggle"):
            dialog = "pen-width-settings" if t == "pen-width-toggle" else "pen-palette"
            loc(dialog).wait_for()
            page.keyboard.press("Escape")
            loc(dialog).wait_for(state="hidden")
        else:
            assert state(page)["changes"] == before["changes"] + 1, t
        assert state(page)["hits"] == 0
    page.goto(url)
    loc("paper").tap()
    assert state(page)["strokes"] == 2
    loc("undo").focus()
    page.keyboard.down("Enter")
    focus(page, "undo")
    assert state(page)["strokes"] == 1
    page.keyboard.down("Enter")  # auto-repeat while the original key is still held
    page.keyboard.up("Enter")
    assert state(page)["strokes"] == 1 and state(page)["changes"] == 1
    loc("undo").press("Enter")
    assert state(page)["strokes"] == 0 and state(page)["changes"] == 2
    page.goto(url)
    loc("eraser").focus()
    page.keyboard.down("Space")
    signal_host(page, "F4")
    page.keyboard.up("Space")
    assert state(page)["changes"] == 0
    loc("eraser").press("Space")
    assert loc("eraser").get_attribute("aria-pressed") == "true"
    assert state(page)["changes"] == 1
    capture(page, f"{w}x{h}-eraser")
    loc("pen").evaluate("b => b.click()")  # eventless assistive-style activation
    assert state(page)["changes"] == 2
    loc("eraser").hover()
    page.mouse.down()
    loc("pen-favorite-ad3946").hover()
    page.mouse.up()
    assert state(page)["changes"] == 2
    loc("pen-favorite-ad3946").tap()
    assert state(page)["color"] == "#ad3946"
    capture(page, f"{w}x{h}-red")
    print(f"{w}x{h} nine controls, held/fresh and keyboard checks ok")


def focus(page, name):
    page.wait_for_function("(id) => document.activeElement.id === id", arg=name)


def rtl_hex_editing(page, url):
    page.set_viewport_size({"width": 507, "height": 768})
    page.goto(url)
    loc = page.get_by_test_id
    signal_host(page, "F6")
    loc("pen-palette-toggle").press("Enter")
    loc("pen-add-color").press("Enter")
    focus(page, "pen-hex")
    assert loc("pen-palette").evaluate("e => getComputedStyle(e).direction") == "rtl"
    field = loc("pen-hex")
    for value in ("#A3C", "#123456", "#1A2B3C"):
        field.fill(value)
        # Move past the hash and replace only the first hex digit.
        for key in ("Home", "ArrowRight", "Shift+ArrowRight", "f"):
            page.keyboard.press(key)
        assert field.input_value() == "#f" + value[2:], (value, field.input_value())
    assert field.evaluate("e => getComputedStyle(e).direction") == "ltr"
    assert state(page)["changes"] == 0
    loc("pen-use-color").press("Enter")
    focus(page, "pen-palette-toggle")
    result = state(page)
    assert (result["color"], result["changes"], result["hits"]) == ("#fa2b3c", 1, 0), result


def settings(page, url):
    page.set_viewport_size({"width": 320, "height": 667})
    page.goto(url)
    loc = page.get_by_test_id
    # ToggleEvent can be coalesced. Open, close and reopen within one task
    # before it is delivered. Observe the real popup, ARIA and focus together.
    for name, dialog, initial in [
            ("pen-palette", "pen-palette", "pen-palette-close"),
            ("pen-width", "pen-width-settings", "pen-width-slider")]:
        trigger = name + "-toggle"
        result = loc(trigger).evaluate("""(button, ids) => {
            const popup = document.getElementById(ids.dialog);
            const read = () => [popup.matches(":popover-open"),
                button.getAttribute("aria-expanded"), document.activeElement.id];
            button.click();
            const opened = read();
            document.getElementById(ids.close).click();
            const closed = read();
            button.click();
            return [opened, closed, read()];
        }""", {"dialog": dialog, "close": name + "-close"})
        assert result == [[True, "true", initial], [False, "false", trigger],
                          [True, "true", initial]], result
        page.keyboard.press("Escape")
        focus(page, trigger)

    loc("pen-palette-toggle").press("Enter")
    focus(page, "pen-palette-close")
    loc("pen-older-356e8c").click()
    assert state(page)["color"] == "#356e8c"
    focus(page, "pen-palette-toggle")
    page.keyboard.press("Enter")
    loc("pen-add-color").press("Enter")
    focus(page, "pen-hex")
    loc("pen-hex").fill("#317158")
    assert loc("pen-add-favorite").is_disabled()
    assert "Already a favorite" in loc("pen-add-favorite").text_content()
    loc("pen-hex").fill("#FCFAF4")
    loc("pen-use-color").press("Enter")
    focus(page, "pen-palette-toggle")
    assert state(page)["color"] == "#fcfaf4"
    for theme in ("light", "dark"):
        page.emulate_media(color_scheme=theme)
        sample = loc("pen-current-color")
        assert sample.evaluate("(s) => getComputedStyle(s).borderTopWidth") == "1px"
        assert sample.evaluate("(s) => getComputedStyle(s).backgroundColor") == "rgb(252, 250, 244)"
        loc("pen-width-toggle").press("Enter")
        focus(page, "pen-width-slider")
        for size in ("fine", "medium", "bold"):
            color = loc(f"pen-sample-{size}").evaluate("s => getComputedStyle(s).backgroundColor")
            expected = "rgb(35, 55, 47)" if theme == "light" else "rgb(239, 245, 238)"
            assert color == expected, (theme, color)
        capture(page, f"pale-{theme}")
        page.keyboard.press("Escape")
        focus(page, "pen-width-toggle")

    signal_host(page, "F8")
    page.keyboard.press("Enter")
    focus(page, "pen-width-slider")
    for i, (prior, accepted) in enumerate([("3.35", "3.40"), ("3.40", "3.45")], 1):
        page.keyboard.press("ArrowRight")
        focus(page, "pen-width-close")
        assert state(page)["writes"] == i and state(page)["width"] == prior
        assert loc("pen-width-slider").is_disabled()
        page.keyboard.press("ArrowRight")
        assert state(page)["writes"] == i
        signal_host(page, "F1")
        focus(page, "pen-width-slider")
        assert state(page)["width"] == accepted and state(page)["writes"] == i

    def pointer(slider, event, pid, kind="touch", primary=True):
        slider.dispatch_event(event, {"pointerId": pid, "pointerType": kind,
                                      "isPrimary": primary, "button": 0,
                                      "buttons": int(event == "pointerdown")})

    def change(slider):
        slider.evaluate("s => s.dispatchEvent(new Event('change', {bubbles:true}))")

    def preview(old):
        old.evaluate("""slider => {
            slider.value = '6.50';
            slider.dispatchEvent(new Event('input', {bubbles:true}));
        }""")

    # An ineligible down must never open the pointerless (keyboard/AT) path.
    # Deliver the remaining callbacks to that original control after retirement.
    for concurrent in (False, True):
        for early_change in (False, True):
            old = loc("pen-width-slider").element_handle()
            if concurrent:
                pointer(old, "pointerdown", 8, kind="pen")
                preview(old)
                assert loc("pen-width-value").text_content() == "6.50 pt"
            pointer(old, "pointerdown", 9, primary=concurrent)
            assert not old.evaluate("s => s.isConnected")
            preview(old)
            if early_change:
                change(old)
            pointer(old, "pointercancel", 9, primary=concurrent)
            if concurrent:
                pointer(old, "pointerup", 8, kind="pen")
            change(old)
            assert state(page)["writes"] == 2 and state(page)["width"] == "3.45"
            assert loc("pen-width-value").text_content() == "3.45 pt"

    for before_cancel in (False, True):
        old = loc("pen-width-slider").element_handle()
        pointer(old, "pointerdown", 4)
        preview(old)
        assert loc("pen-width-value").text_content() == "6.50 pt"
        pointer(old, "pointercancel", 5)
        assert old.evaluate("s => s.isConnected")
        if before_cancel:
            change(old)
        assert state(page)["writes"] == 2
        pointer(old, "pointercancel", 4)
        assert not old.evaluate("s => s.isConnected")
        assert loc("pen-width-value").text_content() == "3.45 pt"
        change(old)
        assert state(page)["writes"] == 2 and state(page)["width"] == "3.45"
    loc("pen-width-slider").press("ArrowRight")
    focus(page, "pen-width-close")
    signal_host(page, "F3")
    assert state(page)["width"] == "3.45" and state(page)["writes"] == 3
    page.keyboard.press("Escape")
    loc("pen-width-settings").wait_for(state="hidden")
    signal_host(page, "F1")
    assert not loc("pen-width-settings").is_visible()
    loc("pen-width-toggle").click()
    focus(page, "pen-width-slider")
    page.keyboard.press("ArrowRight")
    focus(page, "pen-width-close")
    signal_host(page, "F4", "F1")
    loc("pen-width-settings").wait_for(state="hidden")
    assert state(page)["width"] == "3.45" and state(page)["writes"] == 4
    assert page.evaluate("document.activeElement.id") != "pen-width-slider"
    # Challenge both possible host orderings without simulating UIKit.
    page.goto(url)
    loc("pen-width-toggle").click()
    focus(page, "pen-width-slider")
    for i, value in enumerate(["6.50", "7.00"], 1):
        old = loc("pen-width-slider").element_handle()
        pointer(old, "pointerdown", i)
        old.evaluate("""(slider, value) => {
            slider.value = value;
            slider.dispatchEvent(new Event('input', {bubbles:true}));
        }""", value)
        if i == 1:
            change(old)
            assert state(page)["writes"] == 0
            pointer(old, "pointerup", i)
        else:
            pointer(old, "pointerup", i)
            assert state(page)["writes"] == 1
            change(old)
        focus(page, "pen-width-slider")
        change(old)
        assert state(page)["writes"] == i and state(page)["width"] == value
    print("compact favorites, pale width/color, delayed ack, drag ordering and replacement ok")


def replaced_settings(page, url):
    # A host may coalesce width -> color -> width into one open event. Deliver
    # the late lift to the original element, as well as a fresh positive control.
    for name in ("pen-width-slider", "pen-preset-fine", "pen-hue-6341a4"):
        page.goto(url)
        loc = page.get_by_test_id
        loc("paper").wait_for()
        before = state(page)
        detached, visible, preview = page.evaluate("""name => {
            const el = id => document.getElementById(id);
            const colors = el("pen-palette-toggle"), width = el("pen-width-toggle");
            const [first, other] = name.includes("hue") ? [colors, width] : [width, colors];
            first.click();
            const old = document.querySelector('[data-testid="' + name + '"]');
            const fire = type => old.dispatchEvent(new PointerEvent(type, {
                bubbles:true, button:0, buttons:Number(type==="pointerdown"),
                pointerId:81, pointerType:"pen", isPrimary:true, detail:Number(type==="click")
            }));
            const change = type => old.dispatchEvent(new Event(type, {bubbles:true}));
            fire("pointerdown");
            let preview = "";
            if (name === "pen-width-slider") {
                old.value = "6.50";
                change("input");
                change("change");
                preview = document.querySelector('[data-testid="pen-width-value"]').textContent;
            }
            other.click();
            first.click();
            const detached = !old.isConnected;
            fire("pointerup");
            if (name === "pen-width-slider") change("change"); else fire("click");
            return [detached, el(first.getAttribute("aria-controls")).matches(":popover-open"), preview];
        }""", name)
        assert detached and visible and state(page) == before, (name, state(page))
        if name == "pen-width-slider":
            assert preview == "6.50 pt"
            assert loc("pen-width-value").text_content() == "3.35 pt"
            loc(name).press("ArrowRight")
            assert state(page)["width"] == "3.40" and state(page)["writes"] == 1
        else:
            loc(name).click()
            if name == "pen-preset-fine":
                assert state(page)["width"] == "2.10" and state(page)["writes"] == 1
            else:
                assert state(page)["color"] == "#6341a4" and state(page)["writes"] == 0
        assert state(page)["changes"] == 1
    print("three replaced menu controls discarded stale input and accepted one fresh change each")


def main():
    if OUTPUT:
        OUTPUT.mkdir(parents=True, exist_ok=True)
    results, errors = [], []
    with server() as url, sync_playwright() as api:
        browser = api.chromium.launch(executable_path=shutil.which("chromium"))
        page = browser.new_page(has_touch=True)
        page.set_default_timeout(5000)
        page.on("pageerror", lambda error: errors.append(str(error)))
        for w, h in [(320, 667), (507, 768), (834, 1194), (1194, 834), (1366, 1024)]:
            for dark, large in [(False, False), (True, False), (True, True)]:
                results.append(geometry(page, url, w, h, dark, large))
        for w, h in [(834, 1194), (1194, 834)]:
            interactions(page, url, w, h)
        settings(page, url)
        replaced_settings(page, url)
        rtl_hex_editing(page, url)
        assert not errors, errors
        if OUTPUT:
            record = {"browser": browser.version, "geometry": results,
                      "sha256": {f.name: sha256(f.read_bytes()).hexdigest() for f in
                                 [Path("toolbar.contract"), Path("app.contract"), *sorted(OUTPUT.glob("*.png"))]}}
            (OUTPUT / "evidence.json").write_text(json.dumps(record, indent=2) + "\n")
        browser.close()


if __name__ == "__main__":
    main()
