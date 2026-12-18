"""Drive real Exact pointers and compare the actual binary PageStore files."""
from contextlib import contextmanager
from pathlib import Path
from urllib.request import Request, urlopen
import json
import io
from PIL import Image, ImageChops
import math
import os
import plistlib
import shutil
import signal
import subprocess
import sys

from playwright.sync_api import expect, sync_playwright

if not __debug__:
    raise RuntimeError("Run this check with assertions enabled")

stage = Path(sys.argv[1])
url = f"http://127.0.0.1:{int(sys.argv[2])}"
notes = stage / "notes"
reserved = sys.argv[3:] == ["reserved"]
assert not notes.exists(), "check requires fresh, disposable data"


@contextmanager
def serve():
    child = subprocess.Popen([sys.executable, "-B", str(Path(__file__).with_name("serve.py")),
                              str(stage), sys.argv[2]], stdout=subprocess.PIPE, text=True)
    try:
        assert url in child.stdout.readline()
        yield
    finally:
        child.send_signal(signal.SIGINT)
        assert child.wait(timeout=10) == 0


def call(**operation):
    req = Request(url + "/edit", json.dumps(operation).encode(),
                  {"Content-Type": "application/json", "Origin": url})
    with urlopen(req, timeout=5) as reply:
        return json.load(reply)


def saved(revision):
    record = plistlib.loads(page_two.read_bytes())
    assert record["revision"] == revision and page_one.read_bytes() == witness
    return record["ink"]


def check_move(before, after):
    start, end = json.loads(before), json.loads(after)
    assert len(start) == len(end) == 21 and start[5:] == end[5:]
    for p, q in zip(start[:5], end[:5]):
        assert p["color"] == q["color"] and p["width"] == q["width"]
        assert len(p["points"]) == len(q["points"])
        for (x, y), (xx, yy) in zip(p["points"], q["points"]):
            assert math.isclose(xx - x, 70, abs_tol=1.5) and math.isclose(yy - y, -65, abs_tol=1.5)


def touch(points):
    box = get('paper').bounding_box()
    for i,(x,y) in enumerate(points):
        session.send('Input.dispatchTouchEvent',dict(type='touchMove' if i else 'touchStart',
            touchPoints=[dict(x=box['x']+x*box['width']/800, y=box['y']+y*box['height']/480)]))
        page.wait_for_timeout(40)
    page.wait_for_timeout(200)
    session.send('Input.dispatchTouchEvent',dict(type='touchEnd',touchPoints=[]))

def swipe():
    touch([(660-i*45,240) for i in range(10)])

def compare_paper():
    def pixels(png):
        return Image.open(io.BytesIO(png)).convert("RGB")
    diff=ImageChops.difference(pixels(visible), pixels(get("paper").screenshot()))
    changed=sum(pixel != (0,0,0) for pixel in diff.get_flattened_data())
    print("changed paper pixels",changed)
    # Allow subpixel raster differences. The paths and archive bytes are checked exactly.
    assert changed <= 8

def verify(phase):
    if reserved:
        assert paper.evaluate("node => node === document.querySelector('[data-testid=paper]')")
        assert get("paper").bounding_box() == frame
    state=call(op='state')
    assert state['phase']==phase, state['phase']
    assert len(list(notes.glob('*.folio-page')))==(3 if phase=='blank' else 2)
    assert state['pageID']==(third.stem if phase=='blank' else page_two.stem)
    assert page_one.read_bytes()==witness
    if phase in ('draft','refused'):
        assert page_two.read_bytes()==first_file
    expect(get('revision')).to_contain_text('Page 3 of 3' if phase=='blank' else 'Page 2 of 2')
    print(phase,state['pageID'],state['revision'],len(state['paths']),flush=True)
    return state['paths']

with sync_playwright() as pw, serve():
    chromium = os.getenv("CHROME") or shutil.which("chromium")
    if not chromium:
        raise RuntimeError("Set CHROME to an installed Chromium executable")
    browser = pw.chromium.launch(executable_path=chromium)
    page=browser.new_page(viewport={'width':1040,'height':784},has_touch=True,color_scheme='light')
    errors=[]
    page.on('pageerror',lambda e: errors.append(str(e)))
    session=page.context.new_cdp_session(page)
    get=page.get_by_test_id
    page.goto(url)
    expect(get('paper')).to_be_visible()
    if reserved:
        paper = get("paper").element_handle()
        frame = get("paper").bounding_box()
    page_one, page_two = sorted(notes.glob("*.folio-page"))
    first_file,witness=page_two.read_bytes(),page_one.read_bytes()
    original=saved(0)
    before=verify('lasso')
    initial=get('paper').screenshot()
    touch([(53,250),(102,153),(150,109),(262,100),(359,130),(420,226),(412,299),(372,319),(140,326),(58,303),(53,250)])
    expect(get('selection')).to_have_text('5 selected')
    assert page_one.read_bytes() == witness and page_two.read_bytes() == first_file
    touch([(204+i*7,230-i*6.5) for i in range(11)])
    expect(get('save-status')).to_have_text('Unsaved move')
    moved=verify('draft')
    assert before[:5]!=moved[:5] and before[5:]==moved[5:]
    visible=get('paper').screenshot()
    assert visible!=initial
    swipe()
    expect(get('retry')).to_be_visible()
    assert verify('refused')==moved
    compare_paper()
    if reserved:
        page.keyboard.press("Tab")
        retry = get("retry")
        expect(retry).to_be_focused()
        expect(retry).to_have_css("outline-width", "2px")
        box = retry.bounding_box()
        assert box["height"] >= 44 and box["y"] + box["height"] <= frame["y"]
        # Probe the real touch target directly below Retry, one pixel inside the paper.
        hits = paper.evaluate_handle("""node => {
            const hits = [];
            for (const type of ['pointerdown', 'pointerup'])
                document.addEventListener(type, e => hits.push([e.pointerType, e.target === node]), {once:true});
            return hits;
        }""")
        with page.expect_response(lambda r: r.url == url + "/edit" and
                                  r.request.post_data_json.get("op") == "state"):
            page.touchscreen.tap(box["x"] + box["width"] / 2, frame["y"] + 1)
        assert hits.json_value() == [["touch", True], ["touch", True]]
        expect(retry).to_be_enabled()
        assert verify("refused") == moved
        print("PASS reserved Retry focus and top-edge touch", frame)
    get('retry').tap()
    expect(get('revision')).to_contain_text('Revision 1')
    assert verify('saved')==moved
    compare_paper()
    check_move(original,saved(1))
    committed=page_two.read_bytes()
    swipe()
    expect(get('revision')).to_contain_text('Page 3 of 3')
    third,=set(notes.glob('*.folio-page'))-{page_two, page_one}
    assert verify('blank')==[] and page_two.read_bytes()==committed
    blank = plistlib.loads(third.read_bytes())
    assert blank["revision"] == 0 and json.loads(blank["ink"]) == []
    assert get('ink').locator('path').count()==0 and not errors, errors
    print("PASS synthetic refusal preserved the draft and both original files")
    print("PASS Retry saved five moved strokes, Page 1 unchanged, one fresh swipe added a blank archive")
    browser.close()
