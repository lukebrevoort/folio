// After bash Navigation/Tests/Linux/run.sh, use its freshly built Linux app:
// node tests/pen-toolbar/selected-tool.mjs "$out"
// Drive the built primary app and its Linux writer. The browser supplies no tool state.
import assert from 'node:assert/strict';
import { spawn } from 'node:child_process';
import { once } from 'node:events';
import { mkdirSync, mkdtempSync, readFileSync, renameSync, writeFileSync } from 'node:fs';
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
  let holdState, hasLassoTicket;
  let queue = Promise.resolve(), notices = 0;
  try {
    // Navigation/Tests/Linux/module.js forwards the production root's requests here.
    const send = message => queue = queue.then(async () => {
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
    const frame = name => button(name).evaluate(el => {
      const {borderWidth, borderColor, borderStyle, backgroundColor} = getComputedStyle(el);
      return {borderWidth, borderColor, borderStyle, backgroundColor};
    });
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
    const initial = await button('Lasso').boundingBox();
    const idle = await frame('Lasso');
    const active = await frame('Pen');
    assert.ok(initial.width >= 44 && initial.height >= 44 && initial.y + initial.height <= sheet.y);
    assert.equal(active.borderWidth, '2px');
    assert.equal(active.borderStyle, 'solid');
    assert.notEqual(active.backgroundColor, idle.backgroundColor);
    await capture('pen');
    await checkTools('Pen');
    const row = await geometry();
    assert.ok(row.every(box => box.y === initial.y), 'Drawing tools must share one row');
    assert.ok(row[0].x < row[1].x && row[1].x < row[2].x, 'Pen, Eraser, Lasso in order');
    await button('Eraser').press('Enter');
    await page.locator('[data-testid="eraser"][aria-pressed="true"]').waitFor();
    await settle();
    assert.ok(await focused('Eraser'));
    assert.deepEqual(await frame('Eraser'), active);
    await checkTools('Eraser');
    await capture('eraser');
    await button('Lasso').click();
    await page.getByTestId('lasso-input').waitFor();
    await settle(true);
    await page.mouse.move(0, 0);
    await capture('lasso');
    await checkTools('Lasso');
    assert.deepEqual(await geometry(), row);
    for (const name of ['Cut selection', 'Copy selection', 'Paste selection', 'Done']) {
      assert.ok(await button(name).isVisible(), name);
      assert.equal(await button(name).isDisabled(), name !== 'Done', name);
    }
    assert.equal(await button('Lasso').getAttribute('aria-pressed'), 'true');
    assert.deepEqual(await frame('Lasso'), active, 'Selected Lasso must match Pen and Eraser');
    assert.deepEqual(await button('Lasso').boundingBox(), initial);
    assert.deepEqual(await page.getByTestId('lasso-input').boundingBox(), sheet);
    await button('Done').click();
    await page.locator('[data-testid="eraser"][aria-pressed="true"]').waitFor();
    await settle();
    assert.equal(await button('Lasso').getAttribute('aria-pressed'), 'false');
    assert.deepEqual(await frame('Lasso'), idle);
    assert.deepEqual(await paper.boundingBox(), sheet);
    await capture('done');
    for (const [key, next] of [['Space', 'Pen'], ['Enter', 'Eraser']]) {
      await button('Lasso').press(key);
      await settle(true);
      assert.ok(await focused('Lasso'));
      await page.keyboard.press('Tab');
      assert.ok(await focused('Done'), 'Disabled clipboard actions are skipped');
      await page.keyboard.press(key);
      await page.getByTestId('lasso-input').waitFor({state: 'detached'});
      await settle();
      assert.ok(await focused('Lasso'), 'Done returns focus to Lasso');
      await page.keyboard.press(key);
      await page.getByTestId('lasso-input').waitFor();
      await settle(true);
      await button(next).press(key);
      await page.getByTestId('lasso-input').waitFor({state: 'detached'});
      await settle();
      assert.ok(await focused(next));
      await checkTools(next);
    }
    // A delayed selection refresh cannot reclaim focus after Tab.
    const delayed = Promise.withResolvers();
    holdState = delayed.promise;
    try {
      await button('Lasso').press('Enter');
      await page.locator('[data-testid="lasso"]:disabled').waitFor();
      await page.keyboard.press('Tab');
    } finally {
      holdState = undefined;
      delayed.resolve();
    }
    await settle(true);
    assert.ok(!await focused('Lasso'));
    await checkTools('Lasso');
    await button('Done').click();
    await settle();
    await queue;
    assert.deepEqual(commands, ['returnToLibrary', 'openNotebook']);
    await checkTools('Eraser');
    await button('Pen').click();
    await settle();
    // Hold the original down across a real write refusal and the existing
    // Retry. Move only the disposable fixture's own archive directory.
    const live = join(dir, 'folio-pages'), away = join(dir, 'offline');
    const clean = await send({op:'state'});
    const history = () => Promise.all(['Undo', 'Redo'].map(name => button(name).boundingBox()));
    const before = await history();
    await page.mouse.move(initial.x + initial.width / 2, initial.y + initial.height / 2);
    await page.mouse.down();
    renameSync(live, away);
    try {
      writeFileSync(live, 'synthetic refusal', {flag:'wx'});
      assert.ok((await send({fixture:'stroke', value:68})).ok);
      await page.getByTestId('retry-save').waitFor();
      const failed = await send({op:'state'});
      assert.ok(failed.failed && failed.dirty && failed.revision === clean.revision);
      await checkTools('Pen');
      assert.deepEqual(await geometry(), row);
      assert.deepEqual(await history(), before);
      for (const name of [...tools, 'Undo', 'Redo']) assert.ok(await button(name).isDisabled(), name);
      await capture('refused');
    } finally {
      renameSync(live, join(dir, 'obstruction.txt'));
      renameSync(away, live);
    }
    await page.getByTestId('retry-save').press('Enter');
    await mounted.waitFor();
    await page.mouse.up();
    await settle();
    await checkTools('Pen');
    assert.deepEqual(await geometry(), row);
    assert.deepEqual(await history(), before);
    const saved = await send({op:'state'});
    assert.ok(!saved.dirty && !saved.failed && saved.active === clean.active && saved.visit === clean.visit);
    assert.equal(BigInt(saved.revision), BigInt(clean.revision) + 1n);
    const ink = await send({fixture:'geometry', page:saved.active});
    assert.deepEqual(ink.live, [[68,50,50,4,4]]);
    assert.deepEqual(ink.saved, ink.live);
    assert.deepEqual(commands, ['returnToLibrary', 'openNotebook', 'retry']);
    await capture('recovered');
    await button('Lasso').click();
    await settle(true);
    await checkTools('Lasso');
    // A second contact may lock then unlock Cut without changing the
    // selection ticket. The first contact must not regain permission.
    const point = (x, y) => page.mouse.move(sheet.x + x, sheet.y + y);
    await point(30, 30);
    await page.mouse.down();
    for (const [x, y] of [[80,30], [80,80], [30,80], [30,30]]) await point(x, y);
    await page.mouse.up();
    const cut = page.getByTestId('lasso-cut');
    await page.locator('[data-testid="lasso-cut"]:enabled').waitFor();
    await settle(true);
    const selected = (await send({op:'state'})).selection;
    assert.equal(selected.count, 1);
    const touch = type => cut.evaluate((key, type) => key.dispatchEvent(new PointerEvent(type, {
      pointerType:'touch', pointerId:31, isPrimary:true, button:0, buttons:type === 'pointerdown' ? 1 : 0,
      bubbles:true, cancelable:true, detail:type === 'click' ? 1 : 0
    })), type);
    await touch('pointerdown');
    await point(52, 52);
    await page.mouse.down();
    await page.locator('[data-testid="lasso-cut"]:disabled').waitFor();
    for (const name of [...tools, 'Done', 'Copy selection']) assert.ok(await button(name).isDisabled(), name);
    await page.mouse.up();
    await settle(true);
    assert.ok(await cut.isEnabled());
    assert.deepEqual((await send({op:'state'})).selection, selected);
    await touch('pointerup');
    await touch('click');
    await settle(true);
    assert.deepEqual(commands, ['returnToLibrary', 'openNotebook', 'retry', 'select'], 'stale Cut dispatched');
    assert.deepEqual(await send({fixture:'geometry', page:saved.active}), ink);
    const actionsFocused = () => page.getByRole('group', {name:'Selection actions'})
      .evaluate(el => document.activeElement === el);
    await cut.press('Enter');
    await page.locator('[data-testid="lasso-paste"]:enabled').waitFor();
    await settle(true);
    assert.ok(await actionsFocused());
    const afterCut = await send({fixture:'geometry', page:saved.active});
    assert.equal(BigInt(afterCut.revision), BigInt(saved.revision) + 1n);
    assert.deepEqual(afterCut.live, []);
    assert.deepEqual(afterCut.saved, []);
    await page.keyboard.press('Tab');
    assert.ok(await focused('Paste selection'));
    await page.keyboard.press('Space');
    await page.locator('[data-testid="lasso-copy"]:enabled').waitFor();
    await settle(true);
    assert.ok(await actionsFocused());
    const pasted = await send({fixture:'geometry', page:saved.active});
    assert.equal(BigInt(pasted.revision), BigInt(afterCut.revision) + 1n);
    assert.deepEqual(pasted.live, [[68,70,70,4,4]]);
    assert.deepEqual(pasted.saved, pasted.live);
    await button('Copy selection').press('Enter');
    await settle(true);
    assert.ok(await actionsFocused());
    assert.deepEqual(await send({fixture:'geometry', page:saved.active}), pasted);
    await button('Done').press('Space');
    await settle();
    await checkTools('Pen');
    assert.ok(await focused('Lasso'));
    assert.deepEqual(commands, ['returnToLibrary', 'openNotebook', 'retry', 'select', 'cut', 'paste', 'copy']);
    assert.deepEqual(errors, []);
    console.log('PASS', width, colorScheme, 'stable tools, focus, refusal, held release, Retry, Cut/Paste/Copy and Done');
  } finally {
    await page.close();
    child.stdin.end();
    assert.deepEqual(await closed, [0, null]);
  }
}

try {
  console.log('Toolbar captures', evidence);
  await check(390, 844, 'dark');
  await check(768, 1024, 'light');
  await check(1024, 768, 'light');
  await check(320, 700, 'light');
} finally {
  await browser.close();
}
