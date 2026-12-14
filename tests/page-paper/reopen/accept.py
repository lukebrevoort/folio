"""Tap the actual PagePaperMenu. All persistence here belongs to fixture_host."""
from contextlib import contextmanager
from hashlib import sha256
from importlib.metadata import version
from multiprocessing import get_context
from pathlib import Path
from tempfile import TemporaryDirectory
import json
import os
import sys

from playwright.sync_api import expect, sync_playwright
from fixture_host import serve


A = "A047A690-CE59-4AC6-B2F3-5B9F167EDD11"
B = "B278EC3A-B14A-4C60-AF75-0294EA1BC522"
LABEL = {"blank": "Blank", "ruled": "Ruled", "grid": "Grid", "dot-grid": "Dots"}
MARKS = {"blank": 0, "ruled": 4, "grid": 7, "dot-grid": 12}
ORIGIN = "http://127.0.0.1:" + os.environ["FOLIO_PORT"]
OUT = Path(sys.argv[1])


def log(event, **data):
    print(json.dumps(dict(event=event, **data), sort_keys=True))


def record(page, template):
    return b"folio-paper/1\n" + page.encode() + b"\n" + template.encode() + b"\n"


def inventory(root, skip=None):
    # An identical-byte replacement is still a write.
    return {p.name: (p.stat().st_ino, p.stat().st_mtime_ns, p.read_bytes())
            for p in root.iterdir() if p != skip and p.is_file()}


class Visit:
    def __init__(self, pipe, page):
        self.pipe = pipe
        self.page = page
        self.get = page.get_by_test_id

    def call(self, op, value=None):
        self.pipe.send((op, value))
        assert self.pipe.poll(12), ("no fixture reply", op)
        return self.pipe.recv()

    def check(self, owner, template, pending=False):
        self.get(f"owner-{owner['page']}-{owner['session']}").wait_for()
        if not template:
            expect(self.get("paper-unavailable")).to_have_text("Paper unavailable")
            expect(self.get("paper-menu-button")).to_have_count(0)
            return
        trigger = self.get("paper-menu-button")
        if pending:
            expect(trigger).to_be_disabled()
        else:
            expect(trigger).to_be_enabled()
        assert self.get("paper-menu-current").inner_text() == LABEL[template], "wrong visible caption"
        if not self.get("paper-menu").is_visible():
            trigger.tap()
        expect(self.page.get_by_role("dialog", name="Page paper")).to_be_visible()
        expect(self.page.get_by_role("group", name="Page paper")).to_be_visible()
        assert self.page.locator('[aria-pressed="true"]').count() == 1, "selection count"
        assert trigger.locator(":scope > :first-child > *").count() == MARKS[template], "wrong thumbnail"
        for key, label in LABEL.items():
            target = self.get("paper-" + key)
            name = "Dot grid" if key == "dot-grid" else label
            selected = key == template
            expect(target).to_be_in_viewport(ratio=1)
            assert target.is_disabled() == pending, "pending lock"
            assert target.get_attribute("aria-label") == name + " paper"
            assert target.get_attribute("aria-pressed") == str(selected).lower(), "wrong selected paper"
            assert self.get("label-" + key).inner_text() == label
            marker = target.locator(":scope > :last-child")
            colored = marker.evaluate("e => getComputedStyle(e).backgroundColor !== 'rgba(0, 0, 0, 0)'")
            assert colored == selected, "wrong visible underline"
            if selected:
                assert trigger.get_attribute("aria-label") == "Paper, " + name

    def hold(self, owner, confirmed, choice, *, keyboard=False):
        target = self.get("paper-" + choice)
        if keyboard:
            target.press("Space")
        else:
            target.tap()
        request = self.call("take")
        expected = dict(page=owner["page"], session=owner["session"], templateId=choice)
        assert request == expected, ("incorrect save identity", request, expected)
        self.check(owner, confirmed, pending=True)
        if keyboard:
            expect(self.get("paper-done")).to_be_focused()
        else:
            # A real second tap while pending must not enqueue a duplicate.
            box = target.bounding_box()
            self.page.touchscreen.tap(box["x"] + box["width"] / 2, box["y"] + box["height"] / 2)
        log("held", request=request, visible=confirmed)
        return request

    def resolve(self, expected, owner, template, after=None):
        outcome, state = self.call("process")
        assert outcome == expected, ("save outcome", outcome, expected)
        if expected == "accepted":
            assert state["session"] != owner["session"], "accepted session reused"
        else:
            assert state == owner, "rejected save changed confirmed state"
        if expected == "accepted":
            self.check(owner, owner["templateId"], pending=True)
        if after:
            state = self.call("activate", after)
        assert state["templateId"] == template, "wrong refreshed template"
        self.call("reply")
        self.check(state, template)
        assert self.call("idle"), "duplicate save"
        log("resolved", outcome=outcome, owner=state, visible=template)
        return state

    def keyboard_return(self):
        expect(self.get("paper-done")).to_be_focused()
        self.page.keyboard.press("Escape")
        expect(self.get("paper-menu")).to_be_hidden()
        expect(self.get("paper-menu-button")).to_be_focused()
        self.page.keyboard.press("Enter")
        expect(self.get("paper-menu")).to_be_visible()
        assert self.call("idle"), "reopening sent a save"

    def capture(self, name):
        self.page.evaluate("() => document.fonts.ready")
        image = self.page.screenshot(path=OUT / (name + ".png"))
        digest = sha256(image).hexdigest()
        log("capture", name=name, sha256=digest)
        return digest


@contextmanager
def cold(pw, root, page_id, expected, display):
    # 'spawn' creates a new interpreter, without inherited storage state.
    context = get_context("spawn")
    pipe, child = context.Pipe()
    process = context.Process(target=serve, args=(child, root, page_id, int(os.environ["PAPER_PORT"]), ORIGIN))
    process.start()
    child.close()
    try:
        assert pipe.poll(10), "no host boot"
        pid, owner = pipe.recv()
        assert pid == process.pid and owner["page"] == page_id and owner["templateId"] == expected, (
            "wrong cold record", owner, page_id, expected)
        w, h, theme, size = display
        browser = pw.chromium.launch(executable_path=os.environ.get("CHROME", "/usr/bin/chromium"),
                                     args=[f"--blink-settings=defaultFontSize={size}"])
        try:
            page = browser.new_page(viewport={"width": w, "height": h}, color_scheme=theme, has_touch=True)
            errors = []
            page.on("pageerror", lambda error: errors.append(str(error)))
            page.set_default_timeout(6000)
            visit = Visit(pipe, page)
            page.goto(ORIGIN, wait_until="domcontentloaded")
            visit.check(owner, expected)
            assert page.evaluate("getComputedStyle(document.documentElement).fontSize") == f"{size}px"
            assert page.evaluate("matchMedia('(prefers-color-scheme: dark)').matches") == (theme == "dark")
            assert visit.call("idle"), "opening the picker emitted a save"
            log("cold", pid=pid, owner=owner, visible=expected, display=display, browser=browser.version)
            yield visit, owner
            assert not errors, errors
        finally:
            browser.close()
        assert visit.call("stop"), "unexpected pending save"
        process.join(6)
        assert process.exitcode == 0, ("host did not exit", process.exitcode)
        log("exit", pid=pid, code=process.exitcode)
    finally:
        if process.is_alive():
            process.terminate()
            process.join()
        pipe.close()


PORTRAIT = (834, 1194, "light", 16)
LANDSCAPE = (1194, 834, "dark", 32)


def interrupted(pw, root, display, outcome):
    """Never auto-open a dismissed menu until the keyboard assertion has run."""
    a = root / (A + ".folio-paper")
    a.write_bytes(record(A, "ruled"))
    neighbors = inventory(root, skip=a)
    with cold(pw, root, A, "ruled", display) as (visit, owner):
        page = visit.page
        trigger = visit.get("paper-menu-button")
        menu = visit.get("paper-menu")
        done = visit.get("paper-done")
        posts = []

        def count_save(request):
            if request.method == "POST" and request.url.endswith("/save"):
                posts.append(request.post_data_json)

        page.on("request", count_save)
        for mode in ("escape", "tap", "across", "done", "leave", "outside", "expired"):
            done.tap()
            expect(menu).to_be_hidden()
            trigger.press("Enter")
            expect(menu).to_be_visible()
            before = inventory(root)
            current = owner["templateId"]
            choice = "grid" if current == "ruled" else "ruled"
            posts.clear()
            request = visit.hold(owner, current, choice, keyboard=True)
            if mode in ("tap", "across"):
                # Locator.tap() waits for enablement. Start on the locked swatch itself.
                blank = visit.get("paper-blank")
                box = blank.bounding_box()
                point = dict(x=box["x"] + box["width"] / 2, y=box["y"] + box["height"] / 2)
                if mode == "tap":
                    page.touchscreen.tap(point["x"], point["y"])
                else:
                    finger = page.context.new_cdp_session(page)
                    finger.send("Input.dispatchTouchEvent", dict(type="touchStart", touchPoints=[point]))
                expect(done).to_be_focused()
            else:
                if mode == "outside":
                    # The last few pixels below an enlarged popup must still dismiss it.
                    bounds = menu.bounding_box()
                    bottom = display[1] - 1
                    assert bounds["y"] + bounds["height"] < bottom
                    page.touchscreen.tap(display[0] / 2, bottom)
                elif mode == "done":
                    done.tap()
                else:
                    page.keyboard.press("Escape")
                expect(menu).to_be_hidden()
                if mode == "leave":
                    page.touchscreen.tap(2, display[1] - 2)
            assert inventory(root) == before, "early save"
            expected = "expired" if mode == "expired" else outcome
            if expected == "expired":
                visit.call("activate", B)
                visit.call("activate", A)
            elif expected == "refused":
                (root / "pending").mkdir()
            result, owner = visit.call("process")
            if expected == "refused":
                (root / "pending").rmdir()
            assert result == expected, (mode, result, expected)
            confirmed = choice if result == "accepted" else current
            visit.call("reply")
            visit.get(f"owner-{A}-{owner['session']}").wait_for()
            expect(trigger).to_be_enabled()
            expect(visit.get("paper-menu-current")).to_have_text(LABEL[confirmed])
            if mode == "across":
                finger.send("Input.dispatchTouchEvent", dict(type="touchEnd", touchPoints=[]))
                finger.detach()
            if mode in ("tap", "across"):
                visit.keyboard_return()
            elif mode in ("leave", "outside", "expired"):
                expect(menu).to_be_hidden()
                # Let queued focus changes run before testing the negative.
                page.evaluate("() => new Promise(r => requestAnimationFrame(() => requestAnimationFrame(r)))")
                expect(trigger).not_to_be_focused()
                trigger.tap()
            else:
                expect(menu).to_be_hidden()
                expect(trigger).to_be_focused()
                page.keyboard.press("Enter")
            expect(menu).to_be_visible()
            visit.check(owner, confirmed)
            assert posts == [request] and visit.call("idle"), ("extra save", posts)
            assert a.read_bytes() == record(A, confirmed)
            if result != "accepted":
                assert inventory(root) == before
            assert inventory(root, skip=a) == neighbors
            log("interrupted", mode=mode, result=result, confirmed=confirmed, posts=len(posts))
        visit.hold(owner, confirmed, "blank")
        visit.resolve("accepted", owner, "blank")
        assert a.read_bytes() == record(A, "blank") and inventory(root, skip=a) == neighbors


def exercise(pw, root):
    a = root / (A + ".folio-paper")
    b = root / (B + ".folio-paper")
    b.write_bytes(record(B, "ruled"))
    # Sentinels detect stray writes only. They are not native archives.
    (root / "index.guard").write_bytes((A + B).encode())
    for page, revision in ((A, 7), (B, 23)):
        (root / (page + ".guard")).write_bytes(b"fake ink\0" + bytes([revision]))
    neighbors = inventory(root, skip=a)
    current = "blank"
    for choice, display in (("ruled", PORTRAIT), ("grid", LANDSCAPE),
                            ("blank", LANDSCAPE), ("dot-grid", PORTRAIT)):
        before = inventory(root)
        with cold(pw, root, A, current, display) as (visit, owner):
            visit.get("paper-" + current).tap()
            visit.get("paper-done").tap()
            expect(visit.get("paper-menu")).to_be_hidden()
            visit.check(owner, current)
            assert visit.call("idle"), "same selection or dismissal wrote"
            visit.hold(owner, current, choice, keyboard=choice == "grid")
            assert inventory(root) == before, "early write"
            saved = visit.resolve("accepted", owner, choice)
            if choice == "grid":
                visit.keyboard_return()
            assert a.is_file() and a.read_bytes() == record(A, choice), "wrong A bytes"
            assert inventory(root, skip=a) == neighbors, "neighbor changed"
            # Both captures begin by opening the menu from its resting state.
            visit.get("paper-done").tap()
            expect(visit.get("paper-menu")).to_be_hidden()
            visit.check(saved, choice)
            image = visit.capture("A-" + choice + "-confirmed")
        snapshot = inventory(root)
        with cold(pw, root, A, choice, display) as (visit, reopened):
            assert reopened["session"] != saved["session"], "cold session reused"
            ghost = dict(saved, templateId=current)
            assert visit.call("replay", ghost) == "expired", "previous process accepted"
            assert visit.call("replay", dict(ghost, session=reopened["session"], page=B)) == "wrong-page"
            log("rejected", attempt=ghost, old="expired", wrong_page="wrong-page")
            assert visit.capture("A-" + choice + "-cold") == image, "visible cold pixels differ"
        with cold(pw, root, B, "ruled", display) as (visit, _):
            visit.capture("B-after-" + choice)
        assert inventory(root) == snapshot, "read, old process or wrong page wrote"
        log("pair", template=choice, record=a.read_text(), neighbor=b.read_text(), unchanged=True)
        current = choice

    # Make the real temporary write fail. No chmod or access to any user file.
    before = inventory(root)
    with cold(pw, root, A, "dot-grid", PORTRAIT) as (visit, owner):
        (root / "pending").mkdir()
        visit.hold(owner, "dot-grid", "grid", keyboard=True)
        visit.resolve("refused", owner, "dot-grid")
        visit.keyboard_return()
        visit.capture("A-refused")
        (root / "pending").rmdir()
        assert inventory(root) == before, "refusal wrote"
        visit.hold(owner, "dot-grid", "grid")
        other = visit.call("activate", B)
        visit.resolve("wrong-page", other, "ruled")
        visit.capture("B-stale-A")
        assert inventory(root) == before, "late save touched B"
    with cold(pw, root, A, "dot-grid", LANDSCAPE) as (visit, owner):
        visit.hold(owner, "dot-grid", "blank")
        visit.call("activate", B)
        back = visit.call("activate", A)
        assert back["session"] != owner["session"]
        visit.resolve("expired", back, "dot-grid")
        visit.capture("A-returned")
        assert inventory(root) == before, "rapid return applied old A request"
        # A committed change, with only its acknowledgement delayed until B.
        visit.hold(back, "dot-grid", "grid")
        visit.resolve("accepted", back, "ruled", after=B)
        assert a.read_bytes() == record(A, "grid"), "delayed reply lost A"
        assert inventory(root, skip=a) == neighbors, "delayed reply changed B"
        visit.capture("B-after-late-ack")
    with cold(pw, root, A, "grid", PORTRAIT) as (visit, _):
        visit.capture("A-recovered")
    # Same template bytes alone must not validate another page's record.
    for case, bad in (("foreign", record(B, "grid")), ("case", record(A.lower(), "grid")),
                      ("truncated", record(A, "grid")[:-1])):
        a.write_bytes(bad)
        snapshot = inventory(root)
        display = {"case": (320, 568, "light", 42), "truncated": (375, 667, "dark", 53)}.get(case, PORTRAIT)
        with cold(pw, root, A, "", display) as (visit, _):
            # Even at the largest size each of the two words fits on one line.
            lines, overflow = visit.get("paper-unavailable").evaluate("""e => {
                const range = new Range();
                range.selectNodeContents(e);
                return [range.getClientRects().length, e.scrollWidth > e.clientWidth];
            }""")
            assert 1 <= lines <= 2 and not overflow, ("split or clipped status", display, lines)
            if case == "foreign":
                visit.capture("A-unavailable")
        assert inventory(root) == snapshot, "invalid metadata rewritten"
        log("unavailable", reason=case, unchanged=True)
    assert inventory(root, skip=a) == neighbors
    interrupted(pw, root, (320, 568, "light", 42), "accepted")
    interrupted(pw, root, (320, 568, "dark", 53), "refused")
    log("pass", scope="Exact picker and synthetic file host only")


if __name__ == "__main__":
    if not __debug__:
        raise SystemExit("Run without Python optimization")
    log("tools", playwright=version("playwright"), python=sys.version.split()[0])
    with TemporaryDirectory() as directory, sync_playwright() as playwright:
        exercise(playwright, Path(directory))
