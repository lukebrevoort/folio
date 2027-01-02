// After bash Navigation/Tests/Linux/run.sh, use its freshly built Linux app:
// node tests/pen-toolbar/ruler.mjs "$out"
// Drive the built primary app and its Linux writer. The browser supplies no tool state.
import assert from 'node:assert/strict';
import { spawn } from 'node:child_process';
import { once } from 'node:events';
import { mkdirSync, mkdtempSync, readFileSync, writeFileSync } from 'node:fs';
import { join, resolve } from 'node:path';
import { createInterface } from 'node:readline';

const out = resolve(process.argv[2]);
for (const file of ['app.contract', 'app.ts', 'toolbar.contract', 'lasso.contract']) {
  assert.ok(readFileSync(join(out, 'src', file)).equals(readFileSync(file)),
    'Run the toolbar check from the Folio root with a matching rehearsal output for ' + file);
}
const site = join(out, 'site');
const evidence = mkdtempSync(join(out, 'toolbar-'));
const { chromium } = await import(process.env.EXACT_ROOT + '/node_modules/playwright-core/index.mjs');
const browser = await chromium.launch({executablePath: process.env.CHROME, chromiumSandbox: true});

async function check(width, height, colorScheme) {
  const dir = join(evidence, width + '-' + colorScheme);
  mkdirSync(dir);
  writeFileSync(join(dir, '.synthetic-test'), '');
  const page = await browser.newPage({viewport: {width, height}, colorScheme});
  page.setDefaultTimeout(6000);
  const errors = [];
  page.on('pageerror', error => errors.push(String(error)));
  const child = spawn(join(out, 'bin-Onone/connected'), [dir], {stdio: ['pipe', 'pipe', 'inherit']});
  const closed = once(child, 'close');
  const replies = createInterface({input: child.stdout})[Symbol.asyncIterator]();
  const commands = [];
  let holdState, hasLassoTicket, rulerProp;
  let queue = Promise.resolve(), notices = 0;
  try {
    // Navigation/Tests/Linux/module.js forwards the production root's requests here.
    const send = message => queue = queue.then(async () => {
      if (message.fixture === 'props' && message.props?.ruler !== undefined) rulerProp = message.props.ruler;
      if (message.op && message.op !== 'state') commands.push(message.op === 'lasso' ? message.action : message.op);
      if (message.op === 'state' && holdState) await holdState;
      child.stdin.write(JSON.stringify(message) + '\n');
      const reply = await replies.next();
      assert.ok(!reply.done, 'Linux writer exited before replying');
      const {response, notices: count} = JSON.parse(reply.value);
      if (message.op === 'state') hasLassoTicket = !!response.selection?.ticket;
      if (notices !== count) {
        notices = count;
        await page.evaluate(() => window.dispatchEvent(new Event('fixture-writing')));
      }
      return response;
    });
    await page.exposeFunction('folioFixture', send);
    await page.route('**/*', route => {
      const url = new URL(route.request().url());
      const path = resolve(site, url.pathname === '/' ? 'index.html' : '.' + url.pathname);
      if (url.origin !== 'https://folio.invalid' || !path.startsWith(site + '/')) return route.abort();
      return route.fulfill({path});
    });
    await page.goto('https://folio.invalid/?agent=1&platform=ios');
    // Exact's agent clock is paused. Land the writer's real response and
    // any change tasks due now without moving time or synthesizing a click.
    const settle = async (selecting = false) => {
      const deadline = Date.now() + 5000;
      while (hasLassoTicket !== selecting && Date.now() < deadline) await page.waitForTimeout(10);
      assert.equal(hasLassoTicket, selecting, 'Swift writer selection ticket');
      await mounted.waitFor();
      const clock = await page.evaluate(() => globalThis.exact.agentSettled({op: 'clock', data: true}));
      assert.equal(clock.settled, true, JSON.stringify(clock));
    };
    const button = name => page.getByRole('button', {name, exact: true});
    const focused = name => button(name).evaluate(el => el === document.activeElement);
    const paper = page.getByTestId('folio-ink');
    const capture = name => page.screenshot({path: join(dir, name + '.png'), clip: {x: 0, y: 0, width, height: 174}});
    // The Library button can be painted before the first canvas owns input.
    const mounted = page.locator('[data-testid="lasso"]:enabled');
    await mounted.waitFor();
    await button('Library').click();
    await page.getByTestId('library-continue').click();
    await mounted.waitFor();
    const sheet = await paper.boundingBox();
    const tools = ['Pen', 'Eraser', 'Lasso'];
    const geometry = () => Promise.all(tools.map(name => button(name).boundingBox()));
    const checkTools = async selected => {
      const palette = page.getByTestId('writer-palette');
      const header = page.getByTestId('page-controls');
      assert.equal(await button('Lasso').count(), 1, 'One visible Lasso selector');
      assert.equal(await header.getByTestId('lasso').count(), 0, 'Lasso belongs with the drawing tools');
      for (const name of ['Undo', 'Redo']) assert.ok(await header.getByRole('button', {name, exact: true}).isVisible());
      for (const name of tools) {
        const key = palette.getByRole('button', {name, exact: true});
        assert.equal(await key.getAttribute('aria-pressed'), String(name === selected), name);
      }
      // Include disabled actions. Their space must stay reachable once enabled.
      const boxes = await page.getByRole('button').evaluateAll(keys => keys.map(key =>
        ({id: key.dataset.testid, ...key.getBoundingClientRect().toJSON()})));
      for (const box of boxes) {
        assert.ok(box.width >= 44 && box.height >= 44 && box.left >= 0 && box.right <= width &&
          box.top >= 0 && box.bottom <= sheet.y, 'Target must fit above the paper: ' + box.id);
        for (const other of boxes) if (other !== box) {
          assert.ok(box.right <= other.left || box.left >= other.right || box.bottom <= other.top ||
            box.top >= other.bottom, box.id + ' overlaps ' + other.id);
        }
      }
      assert.deepEqual(await paper.boundingBox(), sheet);
    };
    // Build 210 fails here: Ruler is inside the closed Style popover.
    const ruler = page.getByTestId('writer-palette').getByRole('button', {name: 'Ruler', exact: true});
    assert.ok(await ruler.isVisible(), 'Ruler must be directly reachable without opening Style');
    const waitRuler = async expected => {
      const deadline = Date.now() + 6000;
      while (rulerProp !== expected && Date.now() < deadline) await page.waitForTimeout(10);
      assert.equal(rulerProp, expected, 'native ruler prop');
      await settle();
      assert.equal(await ruler.getAttribute('aria-pressed'), String(expected === 'on'));
      assert.deepEqual(await paper.boundingBox(), sheet, 'ruler does not shift paper');
      await checkTools('Pen');
    };
    await waitRuler('off');
    const row = await geometry();
    await capture('ruler-off');
    await ruler.click();
    await waitRuler('on');
    await capture('ruler-on');
    assert.deepEqual(await geometry(), row);
    await ruler.press('Enter');
    await waitRuler('off');
    assert.deepEqual(await geometry(), row);
    // A visit-scoped toggle never writes a notebook mutation.
    assert.deepEqual(commands, ['returnToLibrary', 'openNotebook']);
    assert.deepEqual(errors, []);
    console.log('PASS', width, colorScheme, 'direct ruler on/off, native prop, no layout shift or notebook mutation command');
  } finally {
    await page.close();
    child.stdin.end();
    assert.deepEqual(await closed, [0, null]);
  }
}

try {
  console.log('Ruler captures', evidence);
  for (const width of [320, 390, 456, 600, 672, 759, 760, 848, 920, 1024]) {
    await check(width, 768, width === 390 || width === 848 ? 'dark' : 'light');
  }
} finally {
  await browser.close();
}
