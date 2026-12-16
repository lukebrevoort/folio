"""Run with Python Playwright and the pinned Exact checkout. No native host or storage."""
from pathlib import Path
from tempfile import TemporaryDirectory
import os
import shutil
import socket

from playwright.sync_api import expect, sync_playwright
from preview import server

ROOT = Path(__file__).resolve().parents[3]
PAGE = "08CAD225-B343-4A1E-BBE4-F655943EA979"
NEXT = "5B43820E-89B4-426B-8DEC-9597FA4E7754"
GRAY, BLUE, CUSTOM = "#23272c", "#1e52ad", "#aa33cc"
USE, ADD = "pen-use-color", "pen-add-favorite"


def stage(path, origin):
    shutil.copy(ROOT / "toolbar.contract", path)
    shutil.copy(ROOT / "tests/pen-toolbar/app.json", path)
    shutil.copy(ROOT / "app.ts", path / "bridge.ts")
    src = (ROOT / "app.contract").read_text()
    src = src.replace("resource host = exactPage() as shape HostPage",
                      'derive host = HostPage(platform="ios")')
    src = src.replace('main testId="folio"', 'main key=hostChanged testId="folio"')
    # Capture the actual module arguments. A constant color or swapped property
    # in app.contract must be observable here, even if the palette looks right.
    line, = [s for s in src.splitlines() if s.strip().startswith("folio-ink ")]
    args = line.split("folio-ink ")[1].split(" aria-label=")[0]
    for key in ("inkTool", "penColor", "penWidth"):
        args = args.replace(f" {key}=", f", {key}=")
    src = src.replace(line, f"        InkRequest({args})")
    (path / "app.contract").write_text(src + '''
  action hostChanged(k: string)
    if k == "F1"
      refresh writing

component InkRequest
  props
    pageId: string
    inkTool: string
    penColor: string
    penWidth: string
  view
    column testId="folio-ink" flex=1 min-height=0
      text `${pageId}|${inkTool}|${penColor}|${penWidth}` testId="ink-request" display="none"
''')
    # Playwright intercepts the only allowed endpoint. The reserved socket
    # never listens. The production bridge builds every operation dictionary.
    (path / "app.ts").write_text("""
import type {Answer, NativeModule} from './app.contract.d.ts';
import {answer as bridge} from './bridge.ts';
export {sources} from './bridge.ts';
export const grants = 'net.fetch ORIGIN';
const fixture: NativeModule = {
  available:true, watch() {}, call() { throw Error('Unexpected synchronous call'); },
  async later(request) {
    return (await fetch('ORIGIN/ink', {method:'POST', body:JSON.stringify(request)})).json();
  }
};
export const answer: Answer = (name,args,s,t) => bridge(name,args,s,t,fixture);
""".replace("ORIGIN", origin))


def tool(color, recents, custom=None):
    return dict(color=color, width=4.25, custom=custom or [], recents=recents)


def exercise(page, url, endpoint):
    loc = page.get_by_test_id
    state = dict(ready=True, canvasMounted=True, visibleStrokeCount=2, error="",
                 pages=[dict(id=PAGE, title="Notes"), dict(id=NEXT, title="Draft")],
                 active=PAGE, tool=tool(GRAY, [GRAY]), dirty=False, failed=False,
                 canUndo=True, canRedo=False)
    pending, commands, errors = [], [], []
    hold_refresh = False

    def reply(route, data):
        route.fulfill(json=data, headers={"Access-Control-Allow-Origin": url.rstrip("/")})

    def receive(route):
        request = route.request.post_data_json
        if request == {"op": "state"}:
            if not hold_refresh:
                reply(route, state)
                return
        else:
            commands.append(request)
        pending.append(route)

    def refresh(**values):
        state.update(values)
        with page.expect_request(endpoint):
            loc("folio").dispatch_event("keydown", {"key": "F1"})

    def ink(mode, color):
        expect(loc("ink-request")).to_have_text(f"{state['active']}|{mode}|{color}|4.25")

    def write(target, expected, *, mode, accepted=True, key=False, **updated):
        nonlocal hold_refresh
        prior = state["tool"]["color"]
        ink(mode, prior)
        count = len(commands)
        assert not pending
        with page.expect_request(endpoint):
            if key:
                loc(target).press("Enter")
            else:
                loc(target).tap()
        expect(loc("pen")).to_be_disabled()
        assert commands[count:] == [expected], commands
        ink(mode, prior)
        hold_refresh = True
        with page.expect_request(endpoint):
            reply(pending.pop(), dict(ok=accepted, error="" if accepted else "Refused"))
        expect(loc("pen")).to_be_disabled()
        ink(mode, prior)  # command result alone cannot authorize a different tool
        state.update(updated)
        hold_refresh = False
        reply(pending.pop(), state)
        if state["failed"]:
            expect(loc("retry-save")).to_be_enabled()
        else:
            expect(loc("pen")).to_be_enabled()
        assert commands[count:] == [expected] and not pending, commands
        if not accepted:
            expect(loc("operation-error")).to_have_text("Refused")

    def editor(value):
        loc("pen-palette-toggle").tap()
        loc("pen-add-color").tap()
        loc("pen-hex").fill(value)

    def fire(target, event, contact=17, device="touch"):
        loc(target).dispatch_event(event, dict(pointerId=contact, pointerType=device,
            isPrimary=True, button=0, buttons=int(event == "pointerdown"), detail=int(event == "click")))

    page.on("pageerror", lambda error: errors.append(str(error)))
    page.context.route(endpoint, receive)
    page.goto(url)
    loc("pen").wait_for()
    loc("eraser").tap()
    ink("eraser", GRAY)
    loc("pen-palette-toggle").tap()
    fire("pen-hue-317158", "pointerdown")
    fire("pen-hue-6341a4", "pointerup")
    fire("pen-hue-6341a4", "click")
    expect(loc("pen-palette")).to_be_visible()
    loc("pen-add-color").tap()
    loc("pen-hex").fill("#12G")
    expect(loc(USE)).to_be_disabled()
    expect(loc(ADD)).to_be_disabled()
    loc("pen-hex").fill("#A3C")
    for target, other, device, cancel in [
            (ADD, 17, "touch", False), (USE, 18, "touch", False),
            (USE, 17, "pen", False), (USE, 17, "touch", True)]:
        fire(USE, "pointerdown")
        if cancel:
            fire(USE, "pointercancel")
        fire(target, "pointerup", other, device)
        fire(target, "click", other, device)
        fire(USE, "pointercancel")  # isolate the next adverse trace
        expect(loc(USE)).to_be_visible()
    loc(USE).hover()
    page.mouse.down()
    loc("pen-hex").fill("#B2C")
    page.mouse.up()
    expect(loc(USE)).to_be_visible()
    assert not commands
    page.keyboard.press("Escape")

    blue = tool(BLUE, [BLUE, GRAY])
    quick = "pen-favorite-1e52ad"
    if page.viewport_size["width"] < 600:
        loc("pen-palette-toggle").tap()
        quick = "pen-hue-1e52ad"
    write(quick, dict(op="saveTool", page=PAGE, tool=blue), mode="eraser", tool=blue)
    ink("pen", BLUE)
    loc("eraser").tap()
    custom = tool(CUSTOM, [CUSTOM, BLUE, GRAY])
    request = dict(op="saveTool", page=PAGE, tool=custom)
    editor("#A3C")
    write(USE, request, mode="eraser", accepted=False)
    ink("eraser", BLUE)
    editor("#A3C")
    write(USE, request, mode="eraser", tool=custom, key=True)
    ink("pen", CUSTOM)
    expect(loc("pen-palette-toggle")).to_be_focused()
    editor("#A3C")
    loc(USE).press("Enter")  # equivalent color with Pen active
    expect(loc("pen-palette")).not_to_be_visible()
    assert len(commands) == 3
    favorite = dict(custom, custom=[CUSTOM])
    editor("#AA33CC")
    write(ADD, dict(op="saveTool", page=PAGE, tool=favorite), mode="pen", tool=favorite)
    ink("pen", CUSTOM)
    loc("pen-palette-toggle").tap()
    expect(loc("pen-older-aa33cc")).to_have_attribute("aria-pressed", "true")
    held = "pen-hue-317158"
    loc(held).hover()
    page.mouse.down()
    refresh(dirty=True)
    expect(loc("saving")).to_be_visible()
    refresh(failed=True)
    expect(loc("retry-save")).to_be_enabled()
    page.mouse.up()
    expect(loc("pen-palette")).not_to_be_visible()
    assert len(commands) == 4
    retry = dict(op="retry", page=PAGE)
    write("retry-save", retry, mode="pen", accepted=False)
    write("retry-save", retry, mode="pen")  # reply OK, refreshed state still failed
    expect(loc("retry-save")).to_be_visible()
    ink("pen", CUSTOM)
    refresh(dirty=False, failed=False)
    expect(loc("undo")).to_be_enabled()
    write("undo", dict(op="undo", page=PAGE), mode="pen", canUndo=False, canRedo=True)
    ink("pen", CUSTOM)
    expect(loc("redo")).to_be_enabled()

    # A success for a different tool or a replacement page cannot end Eraser.
    loc("eraser").tap()
    for owner in (PAGE, NEXT):
        editor("#1E52AD")
        expected = tool(BLUE, [BLUE, CUSTOM, GRAY], [CUSTOM])
        write(USE, dict(op="saveTool", page=PAGE, tool=expected), mode="eraser",
              active=owner, tool=favorite if owner == PAGE else expected)
        ink("eraser", state["tool"]["color"])
    # Deliver an old release to a new instance of the same action. The
    # original node and the replacement must both refuse it after recovery.
    for replacement in (False, True):
        editor("#A3C")
        old = loc(USE).element_handle()
        fire(USE, "pointerdown")
        if replacement:
            refresh(active=PAGE)
            ink("eraser", BLUE)
        else:
            refresh(dirty=True, failed=True)
            expect(loc("retry-save")).to_be_visible()
            refresh(dirty=False, failed=False)
        expect(loc("pen-palette")).not_to_be_visible()
        editor("#A3C")
        assert not old.evaluate("b => b.isConnected")
        old.evaluate("b => b.click()")
        fire(USE, "pointerup")
        fire(USE, "click")
        expect(loc(USE)).to_be_visible()
        assert len(commands) == 9
        if not replacement:
            page.keyboard.press("Escape")
    write(USE, dict(op="saveTool", page=PAGE, tool=favorite), mode="eraser", tool=favorite)
    ink("pen", CUSTOM)
    assert len(commands) == 10 and not errors, (commands, errors)
    print(page.viewport_size, "PASS", len(commands), "checked operations and authoritative Pen props")


def main():
    with TemporaryDirectory() as tmp, socket.socket() as sock:
        sock.bind(("127.0.0.1", 0))
        origin = f"http://127.0.0.1:{sock.getsockname()[1]}"
        stage(Path(tmp), origin)
        os.chdir(tmp)
        with server() as url, sync_playwright() as api:
            browser = api.chromium.launch(executable_path=shutil.which("chromium"))
            for w, h in [(507, 768), (1194, 834)]:
                page = browser.new_page(has_touch=True, viewport={"width": w, "height": h})
                page.set_default_timeout(5000)
                exercise(page, url, origin + "/ink")
                page.close()
            browser.close()


if __name__ == "__main__":
    main()
