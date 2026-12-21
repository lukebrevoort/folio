// After bash Navigation/Tests/Linux/run.sh, use its freshly built Linux app:
// node tests/pen-toolbar/selected-tool.mjs "$out"
// Drive the built primary app and its Linux writer. The browser supplies no tool state.
import assert from 'node:assert/strict';
import { spawn } from 'node:child_process';
import { once } from 'node:events';
import { mkdirSync, mkdtempSync, readFileSync, writeFileSync } from 'node:fs';
import { join, resolve } from 'node:path';
import { createInterface } from 'node:readline';

const out = resolve(process.argv[2]);
assert.ok(readFileSync(join(out, 'src/toolbar.contract')).equals(readFileSync('toolbar.contract')),
  'Run the toolbar check from the Folio root with a matching rehearsal output');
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
  let queue = Promise.resolve(), notices = 0;
  try {
    // Navigation/Tests/Linux/module.js forwards the production root's requests here.
    await page.exposeFunction('folioFixture', message => queue = queue.then(async () => {
      if (message.op && message.op !== 'state') commands.push(message.op);
      child.stdin.write(JSON.stringify(message) + '\n');
      const reply = await replies.next();
      assert.ok(!reply.done, 'Linux writer exited before replying');
      const {response, notices: count} = JSON.parse(reply.value);
      if (notices !== count) {
        notices = count;
        await page.evaluate(() => window.dispatchEvent(new Event('fixture-writing')));
      }
      return response;
    }));
    await page.route('**/*', route => {
      const url = new URL(route.request().url());
      const path = resolve(site, url.pathname === '/' ? 'index.html' : '.' + url.pathname);
      if (url.origin !== 'https://folio.invalid' || !path.startsWith(site + '/')) return route.abort();
      return route.fulfill({path});
    });
    await page.goto('https://folio.invalid/?agent=1&platform=ios');
    const button = name => page.getByRole('button', {name, exact: true});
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
    const initial = await button('Lasso').boundingBox();
    const idle = await frame('Lasso');
    const active = await frame('Pen');
    assert.ok(initial.width >= 44 && initial.height >= 44 && initial.y + initial.height <= sheet.y);
    assert.equal(active.borderWidth, '2px');
    assert.equal(active.borderStyle, 'solid');
    assert.notEqual(active.backgroundColor, idle.backgroundColor);
    await capture('pen');
    await button('Eraser').press('Enter');
    await page.locator('[data-testid="eraser"][aria-pressed="true"]').waitFor();
    assert.deepEqual(await frame('Eraser'), active);
    await capture('eraser');
    await button('Lasso').click();
    await page.getByTestId('lasso-input').waitFor();
    await page.mouse.move(0, 0);
    await capture('lasso');
    assert.equal(await button('Lasso').getAttribute('aria-pressed'), 'true');
    assert.deepEqual(await frame('Lasso'), active, 'Selected Lasso must match Pen and Eraser');
    assert.deepEqual(await button('Lasso').boundingBox(), initial);
    assert.deepEqual(await page.getByTestId('lasso-input').boundingBox(), sheet);
    await button('Done').click();
    await page.locator('[data-testid="eraser"][aria-pressed="true"]').waitFor();
    assert.equal(await button('Lasso').getAttribute('aria-pressed'), 'false');
    assert.deepEqual(await frame('Lasso'), idle);
    assert.deepEqual(await paper.boundingBox(), sheet);
    await capture('done');
    await queue;
    assert.deepEqual(commands, ['returnToLibrary', 'openNotebook']);
    assert.deepEqual(errors, []);
    console.log('PASS', width, colorScheme, 'selected tools, same writing area, no extra commands');
  } finally {
    await page.close();
    child.stdin.end();
    assert.deepEqual(await closed, [0, null]);
  }
}

try {
  console.log('Toolbar captures', evidence);
  await check(390, 844, 'dark');
  await check(1024, 768, 'light');
} finally {
  await browser.close();
}
