// From a matching clean Folio checkout, run bash Navigation/Tests/Linux/run.sh
// then node tests/pages/chooser.mjs "$out" using the printed output directory.
// The normal app and Linux Swift fixture own the pages and archive bytes.
import assert from 'node:assert/strict';
import { spawn } from 'node:child_process';
import { once } from 'node:events';
import { mkdtempSync, readFileSync, writeFileSync } from 'node:fs';
import { join, resolve } from 'node:path';
import { createInterface } from 'node:readline';

const out = resolve(process.argv[2]);
const site = join(out, 'site');
for (const source of ['app.contract', 'app.ts', 'toolbar.contract']) {
  assert.ok(readFileSync(join(out, 'src', source)).equals(readFileSync(source)), 'Stale build of ' + source);
}
const {chromium} = await import(process.env.EXACT_ROOT + '/node_modules/playwright-core/index.mjs');
const browser = await chromium.launch({executablePath: process.env.CHROME});
const evidence = mkdtempSync(join(out, 'page-cards-'));
console.log('Pages captures', evidence);

async function exercise(width, height, colorScheme) {
  const dir = mkdtempSync(join(evidence, width + '-' + colorScheme + '-'));
  writeFileSync(join(dir, '.synthetic-test'), '');
  const page = await browser.newPage({viewport: {width, height}, colorScheme});
  page.setDefaultTimeout(6000);
  const errors = [];
  page.on('pageerror', e => errors.push(String(e)));
  const host = spawn(join(out, 'bin-Onone/connected'), [dir], {stdio: ['pipe', 'pipe', 'inherit']});
  const closed = once(host, 'close');
  const replies = createInterface({input: host.stdout})[Symbol.asyncIterator]();
  const jumps = [];
  let queue = Promise.resolve(), notices = 0, staleVisit;
  const send = message => queue = queue.then(async () => {
    // Deliver one prior visit with the real target. Swift decides whether to accept it.
    const request = message.op === 'openPage' && staleVisit ? {...message, visit: staleVisit} : message;
    host.stdin.write(JSON.stringify(request) + '\n');
    const line = await replies.next();
    assert.ok(!line.done, 'Writer exited');
    const {response, notices: count} = JSON.parse(line.value);
    if (message.op === 'openPage') {
      jumps.push({message, request, ok: response.ok});
      staleVisit = undefined;
    }
    if (count !== notices) {
      notices = count;
      await page.evaluate(() => window.dispatchEvent(new Event('fixture-writing')));
    }
    return response;
  });
  try {
    await page.exposeFunction('folioFixture', send);
    await page.route('**/*', route => {
      const url = new URL(route.request().url());
      const path = resolve(site, url.pathname === '/' ? 'index.html' : '.' + url.pathname);
      if (url.origin !== 'https://folio.invalid' || !path.startsWith(site + '/')) return route.abort();
      return route.fulfill({path});
    });
    await page.goto('https://folio.invalid/?agent=1&platform=ios');
    const get = name => page.getByTestId(name);
    const state = () => send({op: 'state'});
    const archive = id => readFileSync(join(dir, 'folio-pages', id + '.folio-page'));
    const capture = name => page.screenshot({path: join(dir, name + '.png')});
    const list = get('page-list');
    const card = id => get('open-page-' + id);
    const current = n => page.getByRole('button', {name: 'Pages, Page ' + n, exact: true}).waitFor();
    const turn = async n => {
      assert.ok((await send({fixture:'gesture', mode:'duplicate'})).ok);
      await current(n);
      const s = await state();
      assert.equal(s.pages.length, n);
      assert.equal(s.active, s.pages[n-1].id);
      assert.equal(s.visibleStrokeCount, 0);
      return s;
    };
    await page.locator('[data-testid="lasso"]:enabled').waitFor();
    const paper = await get('folio-ink').elementHandle();
    const first = await state();
    assert.ok((await send({fixture:'stroke', value:17})).ok);
    const neighbor = archive(first.active);
    const second = await turn(2);
    assert.ok((await send({fixture:'stroke', value:34})).ok);
    const source = archive(second.active);
    const third = await turn(3);
    const blank = archive(third.active);
    const checkPosition = async id => {
      const viewport = await list.boundingBox(), active = await card(id).boundingBox();
      assert.ok(active.y >= viewport.y - 1 && active.y + active.height <= viewport.y + viewport.height + 1,
        'Current card must fit the scrollport before Playwright can scroll it into view');
      return active;
    };
    const open = async (s, n, name) => {
      await get('pages').click();
      await list.waitFor();
      await page.mouse.move(0, 0);
      await capture(name);
      const cells = list.getByRole('button');
      assert.equal(await cells.count(), n);
      assert.equal(await list.locator('[aria-current="page"]').count(), 1);
      assert.ok(await card(s.active).isDisabled());
      assert.equal(await card(s.active).getAttribute('aria-current'), 'page');
      assert.equal(await get('page-position').innerText(), 'Page ' + n + ' of ' + n);
      assert.ok(await card(s.active).getByTestId('current-page-mark').isVisible());
      const active = await checkPosition(s.active);
      assert.ok((await paper.boundingBox()).height >= height * 0.4);
      if (n === 3) {
        const left = await card(first.active).boundingBox();
        assert.equal(left.y, active.y, 'Short notebooks fit on one row');
        assert.ok(left.x + left.width <= active.x && active.width < 160);
      }
      assert.ok(await cells.evaluateAll(items => items.every(el => {
        const box = el.getBoundingClientRect();
        return box.width >= 44 && box.height >= 44 && box.x >= 0 && box.right <= innerWidth &&
          el.scrollWidth <= el.clientWidth + 1 && el.scrollHeight <= el.clientHeight + 1;
      })), 'Card targets fit the writing window and their labels');
    };
    await open(third, 3, 'three');
    staleVisit = second.visit;
    await card(second.active).click();
    await get('operation-error').waitFor();
    assert.ok(await list.isVisible());
    assert.equal((await state()).active, third.active);
    assert.equal(jumps[0].ok, false);
    assert.deepEqual(archive(second.active), source);
    assert.deepEqual(archive(third.active), blank);
    assert.equal(jumps[0].request.visit, second.visit);
    await card(first.active).focus();
    await page.keyboard.press('Tab');
    assert.ok(await card(second.active).evaluate(el => el === document.activeElement));
    await page.keyboard.press('Enter');
    await current(2);
    await list.waitFor({state:'detached'});
    assert.equal(jumps.length, 2);
    assert.ok(jumps[1].ok);
    assert.deepEqual(jumps[1].request, jumps[0].message);
    assert.equal(jumps[1].request.visit, third.visit);
    assert.equal(jumps[1].request.page, second.active);
    assert.equal((await state()).active, second.active);
    assert.deepEqual((await send({fixture:'inspect'})).drawing, [34]);
    await get('pages').press('Enter');
    await list.waitFor();
    await capture('selected-two');
    assert.ok(await card(second.active).getByTestId('current-page-mark').isVisible());
    assert.equal(await get('page-position').innerText(), 'Page 2 of 3');
    await card(third.active).click();
    await list.waitFor({state:'detached'});
    await current(3);
    let last;
    for (let n = 4; n <= 25; ++n) last = await turn(n);
    await open(last, 25, 'many');
    if (width === 390) {
      // Shortening the window keeps the same columns but changes two rows to one.
      await page.setViewportSize({width, height:568});
      await page.waitForFunction(() => document.querySelector('[data-testid="page-list"]')?.clientHeight === 100);
      await capture('compact-height');
      await checkPosition(last.active);
    }
    await card(first.active).press('Enter');
    await current(1);
    await list.waitFor({state:'detached'});
    assert.ok(await paper.evaluate(el => el.isConnected), 'The writer remains mounted');
    assert.deepEqual((await send({fixture:'inspect'})).drawing, [17]);
    assert.deepEqual(archive(first.active), neighbor);
    assert.deepEqual(archive(second.active), source);
    assert.deepEqual(archive(third.active), blank);
    assert.deepEqual(errors, []);
    console.log('PASS', width, height, colorScheme, 'current, stale, keyboard, 25 pages, mounted paper and bytes');
  } finally {
    await page.close();
    host.stdin.end();
    assert.deepEqual(await closed, [0, null]);
  }
}

try {
  for (const [width, height] of [[390,844], [1032,1376]]) {
    for (const scheme of ['light','dark']) await exercise(width, height, scheme);
  }
} finally {
  await browser.close();
}
