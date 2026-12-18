"""Exercise app.contract on Exact web with a synthetic iOS host and inert paper."""
import os
from pathlib import Path
import shutil
import sys
import tempfile

from playwright.sync_api import expect, sync_playwright
from preview import server

root = Path(__file__).resolve().parents[3]


def stage(path, *, paper=None):
    shutil.copy(root / "toolbar.contract", path)
    shutil.copy(root / "tests/pen-toolbar/app.json", path)
    src = (root / "app.contract").read_text()
    assert src.count('if host.platform == "ios"') == 1
    src = src.replace('if host.platform == "ios"', 'if true')
    src = src.replace('  resource host =', '''  state phase = "ready"
  action fixture(k: string)
    if k == "F2"
      phase = "saving"
    if k == "F3"
      phase = "failed"
    if k == "F9"
      setRootFontSize(26)

  resource host =''').replace('main testId="folio"', 'main key=fixture testId="folio"')
    src = src.replace('writingState(host.platform)', 'writingState(host.platform, phase)')
    line, = [s for s in src.splitlines() if s.strip().startswith("folio-ink ")]
    src = src.replace(line, paper or '''        column testId="folio-ink" flex=1 min-height=0 width="100%" background-color="light-dark(#fffcf2, #262b27)" position="relative" overflow="hidden"
          for y in [64,104,144,184,224,264,304,344,384,424,464,504,544,584,624,664,704,744,784,824,864,904,944,984,1024,1064] key=y
            view position="absolute" top=y left=0 width="100%" height=1 background-color="light-dark(#dce3e6, #474943)"
          text (erasing ? "eraser" : "pen") display="none" testId="input-mode"''')
    (path / "app.contract").write_text(src)
    (path / "app.ts").write_text("""
import type {Answer, Sources, Result} from './app.contract.d.ts';
export const grants = '';
let recovered = false;
let undone = false;
let created = false;
let tool: Result<'writingState'>['tool'] = {color:'#1e52ad', width:3.35, custom:[], recents:[]};
export const sources: Sources = {
  async writingState([platform, phase]) {
    return {ready:true, canvasMounted:true, visibleStrokeCount:0, error:'',
      pages:created ? [{id:'a',title:'Studio Notes'},{id:'b',title:'Page 2'}] : [{id:'a',title:'Studio Notes'}],
      active:created ? 'b' : 'a', tool,
      dirty:phase !== "ready" && !recovered, failed:phase === "failed" && !recovered, canUndo:!undone, canRedo:undone};
  },
  async write([operation,page,color,width,custom,recents]) {
    if (operation === 'newPage' && page === 'a') created = true;
    if (operation === 'retry') recovered = true;
    if (operation === 'undo' || operation === 'redo') undone = operation === 'undo';
    if (operation === 'saveTool') tool = {color,width,custom,recents};
    return {ok:true,error:''};
  }
};
export const answer: Answer = (name,args,s,t,n) => sources[name](args,s,t,n);
""")


def color_editor(page, key):
    loc = page.get_by_test_id
    loc('pen-palette-toggle').tap()
    loc('pen-add-color').tap()
    field, use, favorite = (loc(t) for t in ('pen-hex', 'pen-use-color', 'pen-add-favorite'))
    back = page.get_by_role('button', name='Palette', exact=True)
    expect(field).to_be_focused()
    expect(favorite).to_be_disabled()  # Blue is already a quick color.
    field.fill('invalid')
    expect(use).to_be_disabled()
    expect(favorite).to_be_disabled()
    field.fill('#A3C')
    expect(use).to_be_enabled()
    expect(favorite).to_be_enabled()
    page.screenshot(path=out / f'{key}-editor.png', animations='disabled')
    buttons = [back, use, favorite]
    boxes = [button.bounding_box() for button in buttons]
    assert boxes[2]['y'] >= max(b['y'] + b['height'] for b in boxes[:2]) + 6, (key, boxes)
    assert use.evaluate('b => getComputedStyle(b).backgroundColor') != back.evaluate(
        'b => getComputedStyle(b).backgroundColor')
    for button, box in zip(buttons, boxes):
        assert min(box['width'], box['height']) >= 44, (key, box)
        assert button.evaluate("""b => {
            const r = b.getBoundingClientRect();
            return b.scrollWidth <= b.clientWidth && b.scrollHeight <= b.clientHeight &&
                b.contains(document.elementFromPoint(r.x + r.width/2, r.y + r.height/2));
        }"""), (key, box)
        page.keyboard.press('Tab')
        expect(button).to_be_focused()
        assert button.evaluate("b => getComputedStyle(b).outlineWidth === '2px'")
    page.keyboard.press('Shift+Tab')
    expect(use).to_be_focused()
    page.keyboard.press('Enter')
    expect(loc('pen-palette-toggle')).to_have_attribute('aria-label', 'Color palette, Custom ink #AA33CC')
    expect(loc('pen-palette')).not_to_be_visible()
    expect(loc("input-mode")).to_have_text("pen")
    # Use color must not silently add a favorite. Only the third button does that.
    loc('pen-palette-toggle').tap()
    expect(loc('pen-older-aa33cc')).to_have_count(0)
    loc('pen-add-color').tap()
    back.tap()
    expect(loc('pen-add-color')).to_be_focused()
    loc('pen-add-color').tap()
    favorite.tap()
    expect(loc('pen-palette')).not_to_be_visible()
    loc('pen-palette-toggle').tap()
    expect(loc('pen-older-aa33cc')).to_have_attribute('aria-pressed', 'true')


def exercise(browser, url, w, h, large):
    page = browser.new_page(viewport={"width":w, "height":h}, has_touch=True)
    page.set_default_timeout(4500)
    page.on('pageerror', lambda error: print(error))
    page.goto(url)
    loc = page.get_by_test_id
    loc('pen').wait_for()
    def signal(k):
        loc('folio').dispatch_event('keydown', {'key':k})
    if large:
        signal('F9')
    key = f'{w}x{h}-{"large" if large else "normal"}'
    def capture(state):
        page.wait_for_timeout(160)
        page.screenshot(path=out / f'{key}-{state}.png')
        bounds = page.locator('button:visible').evaluate_all("""bs => bs.map(b => {
          const r=b.getBoundingClientRect();
          return [b.id || b.textContent,r.x,r.width,r.height,r.right,r.bottom];
        })""")
        paper = loc('folio-ink').bounding_box()
        for label,x,width,height,right,bottom in bounds:
            assert x >= 0 and right <= w and min(width,height)>=44 and bottom<=paper['y'], (key,label,bounds)
        return [loc(id).bounding_box() for id in ['pages','new-page','pen','eraser','undo','redo','folio-ink']]
    expect(loc('redo')).to_be_disabled()
    expect(loc('pen')).to_have_attribute('aria-pressed','true')
    # The baseline shell owns the only creation route. Never add one inside Pages.
    expect(loc('page-controls').get_by_test_id('new-page')).to_be_visible()
    expect(loc('page-list')).to_have_count(0)
    positions = capture('ready')
    loc('pen').focus()
    page.keyboard.press('Tab')
    expect(loc('eraser')).to_be_focused()
    assert loc('eraser').evaluate("b=>getComputedStyle(b).outlineWidth==='2px'")
    assert capture('focus') == positions
    page.keyboard.press('Enter')
    expect(loc('eraser')).to_have_attribute('aria-pressed','true')
    expect(loc('input-mode')).to_have_text('eraser')
    assert capture('eraser') == positions
    loc('undo').tap()
    expect(loc('redo')).to_be_enabled()
    loc('redo').tap()
    expect(loc('undo')).to_be_enabled()
    loc('pen-width-toggle').tap()
    expect(loc('pen-width-settings')).to_be_visible()
    signal('F2')
    expect(loc('saving')).to_be_visible()
    expect(loc('pen')).to_be_disabled()
    expect(loc('undo')).to_be_disabled()
    expect(loc('pen-width-settings')).not_to_be_visible()
    assert capture('saving') == positions
    signal('F3')
    expect(loc('retry-save')).to_be_visible()
    expect(loc('new-page')).to_be_disabled()
    expect(loc('pen')).to_be_disabled()
    page.keyboard.press('Tab')
    expect(loc('retry-save')).to_be_focused()
    assert capture('retry') == positions
    page.keyboard.press('Enter')
    expect(loc('retry-save')).to_have_count(0)
    expect(loc('pen')).to_be_enabled()
    assert capture('recovered') == positions
    loc('pages').tap()
    expect(loc('page-list')).to_be_visible()
    expect(loc('page-list').get_by_role('button')).to_have_count(1)
    expect(loc('page-list').get_by_test_id('open-page-a')).to_be_visible()
    expect(loc('page-list').get_by_test_id('new-page')).to_have_count(0)
    page.screenshot(path=out / f'{key}-pages.png')
    loc('pages').tap()
    expect(loc('page-list')).to_have_count(0)
    loc('new-page').tap()
    expect(loc('pages')).to_have_attribute('aria-label', 'Pages, Page 2')
    if w >= 400:
        expect(loc('pages')).to_have_text('Page 2')
    page.emulate_media(color_scheme='dark' if large else 'light')
    color_editor(page, key)
    print(key, positions, flush=True)
    page.close()


if __name__ == "__main__":
    out = Path(sys.argv[1]).resolve()
    out.mkdir(parents=True, exist_ok=True)
    with tempfile.TemporaryDirectory() as temp:
        stage(Path(temp))
        os.chdir(temp)
        with server() as url, sync_playwright() as api:
            browser = api.chromium.launch(executable_path=shutil.which('chromium'))
            for w,h in [(507,768),(834,1194),(1194,834),(320,667)]:
                for large in [False,True]:
                    exercise(browser,url,w,h,large)
            browser.close()
