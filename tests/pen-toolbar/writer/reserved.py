"""Isolated comparison of the two Exact writer layouts. Never stage in the checkout."""
import argparse
from contextlib import contextmanager
import os
from pathlib import Path
import shutil
import subprocess
import tempfile
import threading

from playwright.sync_api import expect, sync_playwright
from entry import stage
from preview import server

HERE = Path(__file__).resolve().parent
PIN = "26396c4acb2ac22328b0f72f84af28f460e73c75"

# The same synthetic sheet on both sides. The public host has no browser ink.
PAPER = '''        column testId="folio-ink" flex=1 min-height=0 width="100%" background-color="light-dark(#FFFCF2, #262B27)" position="relative" overflow="hidden"
          text (erasing ? "eraser" : "pen") display="none" testId="input-mode"
          if writing.active == "a"
            ResponsePlot(history=writing.canUndo)'''

PLOT = '''
component ResponsePlot
  props
    history: bool
  view
    svg width="100%" height="100%" viewBox="0 0 800 490" preserveAspectRatio="xMidYMin meet" fill="none" stroke-linecap="round" stroke-linejoin="round" pointer-events="none" aria-label="Synthetic damped response"
      g stroke=lettering() stroke-width=2.2
        path d="M77 405 L77 66 M69 81 L77 66 L85 81 M48 229 L752 228 M737 221 L752 228 L737 236"
        path d="M45 45 L57 60 M58 45 L44 60 M71 35 Q58 53 70 67 M85 39 L80 57 Q80 63 88 58 M76 46 L91 46 M97 35 Q109 54 95 68 M748 252 L743 271 Q743 275 751 270 M739 260 L754 259"
        for i in range(10) key=i
          line x1=(138 + i * 60) y1=224 x2=(138 + i * 60) y2=234
      path d="M77 84 C248 147 477 211 729 217 M77 374 C248 309 477 246 729 240" stroke=oxide() stroke-width=2 stroke-dasharray="7 7"
      if history
        path testId="sample-wave" d="M77 85 C119 85 129 339 184 339 S238 147 289 147 S351 286 396 286 S453 190 500 190 S553 253 603 253 S655 212 702 212 Q722 212 734 229" stroke="light-dark(#1E52AD, #90BDFF)" stroke-width=3.5
      path testId="upper-mark" d="M477 69 Q529 32 575 61 T697 52 L681 53 M697 52 L685 65" stroke=oxide() stroke-width=3
      path testId="lower-mark" d="M82 440 L287 440 M82 432 L82 447 M287 432 L287 447 M96 434 L83 440 L96 446 M273 434 L286 440 L273 446 M174 406 L196 406 M185 406 L181 430" stroke=lettering() stroke-width=2.25
'''


@contextmanager
def writer(reserved):
    old = Path.cwd()
    with tempfile.TemporaryDirectory() as directory:
        folder = Path(directory)
        stage(folder, paper=PAPER)
        app = folder / "app.contract"
        source = app.read_text()
        # Keep the fixture keys reachable when saving disables every button.
        source = source.replace('main key=fixture', 'main key=fixture tabindex=0')
        app.write_text(source + PLOT)
        if reserved:
            subprocess.run(["git", "apply", "--whitespace=error", HERE / "reserved.patch"],
                           cwd=folder, check=True,
                           env={**os.environ, "GIT_CEILING_DIRECTORIES": str(folder.parent)})
            if 'testId="reserved-index"' not in app.read_text():
                raise RuntimeError("Preview patch did not apply")
        try:
            os.chdir(folder)
            with server() as url:
                yield url
        finally:
            os.chdir(old)


def check_top_edge(page, paper, name):
    # Chromium can route a touch to a nearby button even when elementFromPoint sees paper.
    events = paper.evaluate_handle("""sheet => {
      const hits = [];
      for (const type of ['pointerdown', 'pointerup', 'pointercancel'])
        document.addEventListener(type, e => {
          if (e.pointerType === 'touch')
            hits.push([type, sheet.contains(e.target) ? 'paper' : e.target.closest('[data-testid]')?.dataset.testid]);
        }, {capture: true, passive: true});
      return hits;
    }""")
    top = paper.bounding_box()["y"]
    buttons = page.get_by_role("button").all()
    assert buttons, name
    for button in buttons:
        box = button.bounding_box()
        x = int(box["x"] + box["width"] / 2)
        for inset in range(4):
            page.touchscreen.tap(x, top + inset)
            hits = events.evaluate("hits => hits.splice(0)")
            assert hits == [["pointerdown", "paper"], ["pointerup", "paper"]], (name, x, inset, hits)
    print(name, "top-edge taps delivered to paper", len(buttons) * 4)


def check(browser, url, reserved, output):
    variant = "reserved" if reserved else "floating"
    for w, h, theme, large in [(507, 768, "dark", True), (320, 667, "light", False),
                               (834, 1194, "dark", False), (1194, 834, "light", False)]:
        name = f"{variant}-{w}x{h}-{theme}"
        page = browser.new_page(viewport={"width": w, "height": h}, color_scheme=theme, has_touch=True)
        page.set_default_timeout(5000)
        errors = []
        page.on("pageerror", lambda error: errors.append(str(error)))
        page.goto(url)
        loc = page.get_by_test_id
        loc("pen").wait_for()
        if large:
            loc("folio").press("F9")
            expect(page.locator("html")).to_have_css("font-size", "26px")
        paper = loc("folio-ink")
        upper = paper.get_by_test_id("upper-mark")
        keys = ["pages", "pen", "eraser", "undo", "redo", "pen-palette-toggle", "pen-width-toggle"]

        def measure(phase):
            page.screenshot(path=output / f"{name}-{phase}.png", animations="disabled")
            assert paper.evaluate("""p => {
              const r = p.getBoundingClientRect();
              for (const b of document.querySelectorAll('button')) {
                const a = b.getBoundingClientRect();
                if (!a.width) continue;
                if (a.width < 44 || a.height < 44 || a.left < 0 || a.right > innerWidth ||
                    a.top < 0 || (a.bottom > r.top && a.right > r.left) ||
                    !b.contains(document.elementFromPoint(a.x+a.width/2, a.y+a.height/2))) return false;
              }
              for (const t of [.01,.25,.5,.75,.99]) {
                const x=r.x+r.width*t, y=r.y+r.height*t;
                for (const [a,b] of [[x,r.top+2],[x,r.bottom-2],[r.left+2,y],[r.right-2,y]])
                  if (!p.contains(document.elementFromPoint(a,b))) return false;
              }
              return true;
            }"""), (name, phase)
            return [loc(k).bounding_box() for k in keys], paper.bounding_box(), upper.bounding_box()

        original = measure("ready")
        pixels = page.screenshot(clip=original[2])
        check_top_edge(page, paper, name)
        if reserved:
            expect(loc("new-page")).to_have_count(0)
        loc("pen").focus()
        page.keyboard.press("Tab")
        expect(loc("eraser")).to_be_focused()
        page.keyboard.press("Enter")
        expect(loc("input-mode")).to_have_text("eraser")
        loc("pen").press("Enter")
        expect(loc("input-mode")).to_have_text("pen")
        wave = paper.get_by_test_id("sample-wave")
        expect(wave).to_be_visible()
        loc("undo").click()
        expect(wave).to_have_count(0)
        loc("redo").click()
        expect(wave).to_be_visible()
        for menu, dialog, first in [("palette", "pen-palette", "pen-palette-close"),
                                    ("width", "pen-width-settings", "pen-width-slider")]:
            toggle = loc(f"pen-{menu}-toggle")
            toggle.press("Enter")
            expect(loc(first)).to_be_focused()
            box = loc(dialog).bounding_box()
            assert paper.bounding_box() == original[1] and upper.bounding_box() == original[2]
            visible = page.screenshot(clip=original[2]) == pixels
            page.screenshot(path=output / f"{name}-{menu}.png")
            print(name, menu, "top", box["y"], "upper mark unchanged", visible)
            if reserved and w < 600:
                assert 0 <= box["x"] and box["x"] + box["width"] <= w
                assert visible and box["y"] >= original[2]["y"] + original[2]["height"]
                assert box["y"] + box["height"] <= h - 8
            page.keyboard.press("Escape")
            expect(toggle).to_be_focused()
            expect(loc(dialog)).to_be_hidden()
            assert measure(menu + "-closed") == original
            assert page.screenshot(clip=original[2]) == pixels

        loc("pages").press("Enter")
        expect(loc("open-page-a")).to_be_visible()
        opened = measure("pages")
        assert opened[0] == original[0] and opened[1] != original[1]
        if reserved:
            expect(loc("new-page")).to_be_visible()
            assert loc("sheet-a").is_visible() == (w >= 900)
            assert (opened[1]["x"] > 0) == (w >= 900)
        page.keyboard.press("Enter")
        expect(loc("pages")).to_be_focused()
        expect(loc("page-list")).to_have_count(0)
        assert measure("dismissed") == original and page.screenshot(clip=original[2]) == pixels

        loc("folio").press("F2")
        expect(loc("saving")).to_be_visible()
        assert measure("saving") == original
        page.keyboard.press("F3")
        expect(loc("retry-save")).to_be_visible()
        for key in keys:
            expect(loc(key)).to_be_disabled()
        page.keyboard.press("Tab")
        expect(loc("retry-save")).to_be_focused()
        assert measure("refused") == original
        page.keyboard.press("Enter")
        expect(loc("pen")).to_be_enabled()
        expect(loc("retry-save")).to_have_count(0)
        if reserved:
            expect(loc("pen")).to_be_focused()
        expect(wave).to_be_visible()
        assert measure("recovered") == original and page.screenshot(clip=original[2]) == pixels
        print(name, "sheet", original[1], "index", opened[1], "after Retry",
              page.evaluate("document.activeElement.getAttribute('data-testid') || document.activeElement.tagName"))
        assert not errors, errors
        page.close()


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    mode = parser.add_mutually_exclusive_group()
    mode.add_argument("--baseline", action="store_true", help="serve the floating comparison")
    mode.add_argument("--check", type=Path, metavar="OUTPUT", help="compare both layouts in Chromium")
    args = parser.parse_args()
    root = Path(os.environ["EXACT_ROOT"]).resolve()
    if subprocess.check_output(["git", "-C", root, "rev-parse", "HEAD"], text=True).strip() != PIN:
        raise SystemExit(f"Expected Exact {PIN}")
    if args.check:
        output = args.check.resolve()
        if output.is_relative_to(HERE.parents[2]):
            parser.error("Use an evidence directory outside the checkout")
        output.mkdir(parents=True, exist_ok=True)
        with sync_playwright() as api:
            browser = api.chromium.launch(executable_path=shutil.which("chromium"), chromium_sandbox=True)
            for reserved in [False, True]:
                with writer(reserved) as url:
                    check(browser, url, reserved, output)
            browser.close()
    else:
        with writer(not args.baseline) as url:
            print(f"Scripted writer on {url} • Ctrl-C to stop", flush=True)
            try:
                threading.Event().wait()
            except KeyboardInterrupt:
                pass


if __name__ == "__main__":
    main()
