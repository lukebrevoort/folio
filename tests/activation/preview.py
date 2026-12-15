"""Linux Exact UI replay from synthetic Swift test states. No drawing simulation."""
from contextlib import contextmanager
from hashlib import sha256
import json
import os
from pathlib import Path
import shutil
import signal
import socket
import subprocess
import sys
import tempfile
import time
import urllib.request

from playwright.sync_api import sync_playwright

EXACT = Path(os.environ["EXACT_ROOT"]).resolve()
PIN = "26396c4acb2ac22328b0f72f84af28f460e73c75"
SOURCE = Path(sys.argv[1]).resolve()
TRACE = Path(sys.argv[2]).resolve()
OUT = Path(sys.argv[3]).resolve()
states = json.loads(TRACE.read_text())
retry_receipt = states.pop("retryReceipt")
before = "WriterHistory(" not in (SOURCE / "app.contract").read_text()


def git(folder, *args):
    return subprocess.check_output(["git", "-C", folder, *args], text=True).strip()


def prepare(folder):
    for name in ("toolbar.contract", "library.contract", "app.json"):
        shutil.copyfile(SOURCE/name, folder/name)
    if not before:
        shutil.copyfile(SOURCE/"pages-organizer.contract", folder/"pages-organizer.contract")
    shutil.copytree(SOURCE/"assets", folder/"assets")
    # Swap the test host flag and omit only the iOS-only view. Never draw
    # simulated ink or add fixture controls to the production UI.
    src = (SOURCE/"app.contract").read_text()
    assert src.count('host.platform == "ios"') == src.count("writingState(host.platform)") == 1
    assert len([line for line in src.splitlines() if line.strip().startswith("folio-ink ")]) == 1
    src = "".join(line for line in src.splitlines(keepends=True) if not line.strip().startswith("folio-ink "))
    (folder/"app.contract").write_text(src.replace('host.platform == "ios"', 'host.platform == "web"')
                                      .replace("writingState(host.platform)", 'writingState("ios")'))
    ts = (SOURCE/"app.ts").read_text()
    assert ts.count("export const answer: Answer") == 1
    ts = ts.replace("export const answer: Answer", "const real: Answer")
    replay = r"""
const trace: Record<string, any> = TRACE_DATA;
let at = "refusal";
const steps: Record<string, [string, string]> = {
  refusal: ['retry', 'saved'], saved: ['showPages', 'adding'], adding: ['newPage', 'added'], added: ['showPages', 'grid'],
  grid: ['openPage', 'selected'], selected: ['library', 'library'],
  library: ['openNotebook', 'second'], second: ['library', 'again'],
  again: ['openNotebook', 'returned'],
};
const fixture = {
  available: true, watch() {}, call() { throw new Error('unexpected sync call') },
  async later(request: Record<string, any>) {
    if (request.op === 'state') return trace[at];
    const [op, next] = steps[at] || [];
    if (op !== request.op) throw new Error('unexpected replay operation');
    if (trace[at].scope) {
      const source = trace[at].scope;
      const destination = ['openPage', 'openNotebook'].includes(op) ? trace[next].scope : source;
      if (!request.source || request.book !== destination.book || request.page !== destination.page
          || request.revision !== (op === 'openPage' ? destination.revision : '')) throw new Error('wrong target');
      for (const k of Object.keys(source)) {
        if (source[k] !== request.source[k]) throw new Error('stale input');
      }
    }
    at = next;
    return op === 'retry' ? RETRY_RECEIPT : { ok: true, request, selected: trace[at].scope };
  }
};
export const answer: Answer = (name, args, store, storage) => real(name, args, store, storage, fixture);
"""
    data = states
    if before:
        # 99b33ca still uses a direct New page command and has no toolbar ticket.
        omit = {"canvasVisit", "ticket", "rtl", "erasing", "previews", "previewStart"}
        data = {key: {k: v for k, v in state.items() if k not in omit} for key, state in states.items()}
        replay = replay.replace("saved: ['showPages', 'adding'], adding:", "saved:")
    replay = replay.replace("RETRY_RECEIPT", json.dumps(retry_receipt))
    (folder/"app.ts").write_text(ts + replay.replace("TRACE_DATA", json.dumps(data)))


@contextmanager
def server(folder):
    with socket.socket() as listen:
        listen.bind(("127.0.0.1", 0))
        port = listen.getsockname()[1]
    url = f"http://127.0.0.1:{port}/"
    proc = subprocess.Popen(["bun", "-e", """
      const {run} = await import(process.env.EXACT_ROOT + "/scripts/app-cli.mjs");
      process.exit(await run({dir: process.cwd(), name: "folio", exact2: process.env.EXACT_ROOT,
        args: ["dev", "--port", process.argv[1]]}));
    """, str(port)], cwd=folder, start_new_session=True,
        env=dict(os.environ, EXACT_APP_DIR=str(folder), EXACT_FEEDBACK="0"))
    try:
        deadline = time.monotonic() + 120
        while True:
            try:
                with urllib.request.urlopen(url, timeout=2) as response:
                    assert response.status == 200
                break
            except OSError:
                if proc.poll() is not None or time.monotonic() >= deadline:
                    raise RuntimeError("Exact web did not start")
                time.sleep(.2)
        yield url
    finally:
        if proc.poll() is None:
            os.killpg(proc.pid, signal.SIGTERM)
            proc.wait(timeout=10)


def replay(page, url):
    page.goto(url)
    loc = page.get_by_test_id

    def shot(name):
        page.screenshot(path=str(OUT/(name+".png")), animations="disabled")

    def hit(name):
        target = loc(name)
        target.wait_for()
        rect = target.bounding_box()
        assert rect["width"] >= 44 and rect["height"] >= 44, (name, rect)
        target.click()

    loc("retry-save").wait_for(timeout=20000)
    assert loc("back-library").is_disabled() and loc("pages").is_disabled()
    if before:
        assert loc("new-page").is_disabled()
    else:
        assert not loc("new-page").count()
        assert all(loc(key).is_disabled() for key in ("pen", "eraser", "undo", "redo"))
    shot("01-unsaved")
    hit("retry-save")
    loc("unsaved-ink").wait_for(state="detached")
    shot("02-writer")
    if before:
        hit("new-page")
    else:
        hit("pages")
        hit("plus")
        hit("add")
    loc("page-list").wait_for(state="detached")
    page.get_by_text("Page 3", exact=True).wait_for()
    hit("pages")
    loc("page-list").wait_for()
    first = states["selected"]["active"]
    if not before:
        assert loc("ink-"+first).count() == 1 and loc("blank-"+states["added"]["active"]).count() == 1
    shot("03-pages")
    hit(("open-page-" if before else "tile-")+first)
    loc("page-list").wait_for(state="detached")
    hit("back-library")
    loc("library-continue").wait_for()
    assert not loc("library-add").count()
    shot("04-library")
    folder = next(item["id"] for item in states["library"]["items"] if item["kind"] == "folder")
    hit("library-open-"+folder)
    hit("library-open-"+states["second"]["scope"]["book"])
    loc("back-library").wait_for()
    hit("back-library")
    loc("library-back").wait_for()
    assert loc("library-title").text_content() == "Studio"
    shot("05-studio")
    hit("library-back")
    hit("library-open-"+states["returned"]["scope"]["book"])
    loc("back-library").wait_for()
    assert not loc("operation-error").count()
    assert loc("pages").text_content().strip() == "Page 1"
    shot("06-return")


def main():
    assert git(EXACT, "rev-parse", "HEAD") == PIN
    assert not git(SOURCE, "status", "--porcelain"), "preview needs a clean source checkout"
    OUT.mkdir(parents=True, exist_ok=False)
    errors = []
    with tempfile.TemporaryDirectory() as tmp:
        folder = Path(tmp)/"folio"
        folder.mkdir()
        prepare(folder)
        with server(folder) as url, sync_playwright() as api:
            browser = api.chromium.launch(executable_path=shutil.which("chromium"))
            page = browser.new_page(has_touch=True, viewport={"width": 1032, "height": 1376},
                                    color_scheme="light", device_scale_factor=1)
            page.set_default_timeout(6000)
            page.on("pageerror", lambda exc: errors.append(str(exc)))
            page.on("console", lambda msg: print(msg.type, msg.text[:250]) if msg.type == "error" else None)
            try:
                replay(page, url)
                assert not errors, errors
            except Exception:
                print(page.locator("body").inner_text()[:600], errors)
                raise
            record = dict(head=git(SOURCE, "rev-parse", "HEAD"), tree=git(SOURCE, "rev-parse", "HEAD^{tree}"),
                          exact=PIN, chromium=browser.version, host="Linux Exact web, synthetic Swift states",
                          viewport="1032x1376 portrait, light, default text", native=False,
                          sha256={p.name: sha256(p.read_bytes()).hexdigest() for p in
                                  [TRACE, *(SOURCE/n for n in ("app.contract", "toolbar.contract",
                                                              "library.contract", "app.ts")), *( [] if before else [SOURCE/"pages-organizer.contract"]), *sorted(OUT.glob("*.png"))]})
            (OUT/"evidence.json").write_text(json.dumps(record, indent=2)+"\n")
            print("PASS Exact replay", record["head"])
            browser.close()


if __name__ == "__main__":
    main()
