// Synthetic Linux test only. Drive the real built Contract/TS using Exact's
// test platform override. Its normal module callbacks go to the real Swift
// adapter under Linux doubles. Never draw a substitute canvas in the browser.
import { exerciseChoice } from './finger.mjs';
import { combined } from './combined.mjs';
import { spawn } from 'node:child_process';
import { once } from 'node:events';
import { createInterface } from 'node:readline';
import { readFileSync, writeFileSync, mkdirSync, mkdtempSync, renameSync, readdirSync } from 'node:fs';
import { join, resolve } from 'node:path';
import assert from 'node:assert/strict';

const [root, binary, output, mode] = process.argv.slice(2);
const { chromium } = await import(process.env.EXACT_ROOT + '/node_modules/playwright-core/index.mjs');
mkdirSync(output, { recursive: true });
const store = mkdtempSync(join(output, 'temp-notebook-'));
writeFileSync(join(store, '.synthetic-test'), '');
const mime = { js: 'text/javascript', css: 'text/css', html: 'text/html', json: 'application/json', png: 'image/png' };
const browser = await chromium.launch({ executablePath: process.env.CHROME });
const recorded = [];
const check = (passed, label) => { assert.ok(passed, label); console.log('PASS', label); };
const file = id => readFileSync(join(store, 'folio-pages', id + '.folio-page'));
let processID;
async function start() {
  const child = spawn(binary, [store], { stdio: ['pipe', 'pipe', 'inherit'] });
  await once(child, 'spawn');
  assert.notEqual(child.pid, processID);
  processID = child.pid;
  const lines = createInterface({input: child.stdout})[Symbol.asyncIterator]();
  // Each cold reopen starts a new writer. Keep its refresh limit local
  // while retaining every request across visits in the evidence trace.
  let queue = Promise.resolve(), notices = 0, requests = 0;
  let refuse = null;
  const send = request => queue = queue.then(async () => {
    const sent = request;
    if (request.op === refuse) {
      request = {...request, visit: '00000000-0000-4000-8000-000000000031'};
      refuse = null;
    }
    child.stdin.write(JSON.stringify(request) + '\n');
    const response = await lines.next();
    assert.equal(response.done, false, 'Swift test host exited');
    const {response:reply, notices:count} = JSON.parse(response.value);
    recorded.push({request, sent, reply});
    if (notices !== count) {
      notices = count;
      if (!page.isClosed()) await page.evaluate(() => window.dispatchEvent(new Event('fixture-writing')));
    }
    if (++requests > 400) throw Error('Repeated refresh');
    return reply;
  });
  const page = await browser.newPage({ viewport: mode === 'spot' ? {width:1024,height:768} : {width:1032, height:1376}, colorScheme: 'light', deviceScaleFactor: 1 });
  page.setDefaultTimeout(6000);
  const errors = [];
  page.on('pageerror', error => errors.push(String(error)));
  await page.exposeFunction('folioFixture', send);
  await page.route('**/*', async route => {
    const u = new URL(route.request().url());
    if (u.origin !== 'https://folio.invalid') return route.abort();
    const file = u.pathname === '/' ? '/index.html' : u.pathname;
    const absolute = resolve(root, '.' + file);
    if (!absolute.startsWith(resolve(root) + '/')) return route.abort();
    try { await route.fulfill({ body: readFileSync(absolute), contentType: mime[file.split('.').at(-1)] || 'application/octet-stream' }); }
    catch { await route.fulfill({ status: 404, body: 'missing' }); }
  });
  const get = id => page.getByTestId(id);
  const state = () => send({op:'state'});
  const wait = async (check, why) => {
    const stop = Date.now() + 5000;
    do {
      const value = await state();
      if (check(value)) return value;
      await page.waitForTimeout(50);
    } while (Date.now() < stop);
    throw Error(why);
  };
  const image = async name => {
    await page.evaluate(() => document.fonts.ready.then(() => null));
    await page.screenshot({path:join(output, name + '.png')});
  };
  const stop = async () => {
    await page.close();
    await queue;
    const exit = once(child, 'exit');
    child.stdin.end();
    assert.deepEqual(await exit, [0, null]);
    assert.deepEqual(errors, []);
  };
  const show = async () => {
    await page.goto('https://folio.invalid/?agent=1&platform=ios');
    await get('pen-toolbar').waitFor();
    await wait(s => s.canvasMounted && !s.dirty, 'writer props did not bind');
  };
  return {page, get, send, state, show, image, wait, stop, errors, stale: op => {refuse = op;}};
}
let c = await start();
async function run() {
  await c.show();
  const first = await c.state();
  if (mode !== 'before') await c.get('new-page').waitFor({state:'detached'});
  await c.image('writer');
  if (mode === 'tips') {
    for (const width of [1032,320]) {
      await c.page.setViewportSize({width,height:768});
      for (const tip of ['pencil','marker','pen']) {
        await c.get('pen-width-toggle').click();
        await c.get('pen-width-settings').waitFor();
        // The Exact agent pauses CSS animations. Sample the final visual frame.
        await c.get('pen-width-settings').evaluate(el=>el.getAnimations().forEach(a=>a.finish()));
        await c.image('tips-'+width+'-'+tip);
        const choice=c.get('tip-'+tip);
        await choice.waitFor();
        assert(await choice.evaluate(el=>{
          const r=el.getBoundingClientRect();
          return r.right<=innerWidth && r.left>=0 && r.width>=76 && r.height>=54;
        }));
        if(tip==='marker') await choice.press('Enter');
        else await choice.click();
        await c.get('pen-width-settings').waitFor({state:'hidden'});
        await c.page.waitForFunction(t=>document.querySelector('[data-testid="pen"]').getAttribute('aria-label')===t,tip[0].toUpperCase()+tip.slice(1));
        const installed=await c.send({fixture:'tip'});
        const expected=({pen:3.35,pencil:5.35,marker:10.35})[tip];
        assert.equal(installed.tip,tip);
        assert.equal(installed.width,expected);
        assert.ok((await c.get('pen-width-toggle').getAttribute('aria-label')).includes(expected.toFixed(2)));
        await c.image('selected-'+width+'-'+tip);
        check((await c.state()).active===first.active && (await c.state()).visibleStrokeCount===0, width+' '+tip+' selected on live surface without drawing');
      }
    }
    return;
  }
  if (mode === 'spot') {
    // Forward the measured native slot from the primary app, including the
    // loss of vertical space to Pages. Swift owns the resulting transform.
    const layout = async () => {
      const {width,height} = await c.get('folio-ink').boundingBox();
      assert.ok((await c.send({fixture:'layout',width,height})).ok);
      return height;
    };
    const viewport = (args={}) => c.send({fixture:'viewport',...args});
    const tray = async open => {
      await c.get('pages').click();
      await c.get('page-list').waitFor({state:open?'visible':'detached'});
      return layout();
    };
    const full = await layout();
    const errors = [];
    for (const count of [1,9]) {
      if (count === 9) {
        await c.stop();
        c = await start();
        await c.show();
        await layout();
        for (let n=2; n<=count; n++) {
          await c.send({fixture:'gesture',mode:'left'});
          await c.wait(s => s.canvasMounted && s.pages.length===n && s.active===s.pages[n-1].id, 'append for tray');
        }
        await layout();
      }
      const page = (await c.state()).active;
      assert.ok((await c.send({fixture:'stroke',value:count,x:250,y:505})).ok);
      await c.wait(s => !s.dirty && s.visibleStrokeCount===1, 'mark saved');
      const bytes = file(page);
      const ink = await c.send({fixture:'geometry',page});
      assert.deepEqual(ink.live,ink.saved);
      assert.deepEqual(ink.live[0].slice(0,3),[count,250,505]);
      const position = v => [250*v.scale-v.offset[0],505*v.scale-v.offset[1]];
      for (const reducedMotion of ['no-preference','reduce']) {
        await c.page.emulateMedia({reducedMotion});
        const shifts = [];
        for (let i=0; i<10; i++) {
          const start = await viewport({zoom:2.5,x:210,y:850});
          assert.ok((await tray(true)) < full);
          if (i%2) {
            await c.send({fixture:'holdTurn'});
            await c.send({fixture:'releaseTurn',cancel:true});
          }
          assert.equal(await tray(false),full);
          const end = await viewport();
          const shift = Math.max(...position(start).map((x,j)=>Math.abs(x-position(end)[j])));
          shifts.push(shift);
          assert.equal(end.scale,start.scale);
          assert.equal((await c.state()).active,page);
          assert.ok(bytes.equals(file(page)));
        }
        console.log(count, reducedMotion, 'max shift', Math.max(...shifts), 'px');
        errors.push(...shifts);
      }
    }
    check(Math.max(...errors)<=1, 'marked point returns within one pixel on all forty Pages round trips');
    await c.stop();
    c = await start();
    await c.show();
    await layout();
    const ninth = (await c.state()).active;
    const lastInk = file(ninth), firstInk = file(first.active);
    const zoom = {zoom:2.5,x:210,y:850};
    await viewport(zoom);
    await tray(true);
    await viewport({x:150,y:120});
    await tray(false);
    assert.deepEqual((await viewport()).offset,[150,120]);
    check((await c.state()).active === ninth, 'a deliberate pan wins over the saved position');
    await viewport(zoom);
    await tray(true);
    await viewport({zoom:2,x:90,y:45});
    await tray(false);
    const pinched = await viewport();
    assert.deepEqual([pinched.scale,...pinched.offset],[2,90,45]);
    await viewport(zoom);
    await tray(true);
    await c.get('open-page-'+first.active).click();
    await c.get('page-list').waitFor({state:'detached'});
    await c.wait(s => s.active === first.active && s.canvasMounted, 'selected original page');
    await layout();
    const fresh = await viewport();
    assert.deepEqual([fresh.scale,...fresh.offset],[1,0,0]);
    check(file(ninth).equals(lastInk) && file(first.active).equals(firstInk), 'page change drops the old pan and leaves both archives intact');
    await c.stop();
    c = await start();
    await c.show();
    await layout();
    assert.deepEqual(await viewport(),fresh);
    check((await c.state()).active===first.active && file(ninth).equals(lastInk) && file(first.active).equals(firstInk), 'cold reopen retains selection and both pages');
    return;
  }
  if (mode === 'continuity') {
    const sampleControls = () => c.page.evaluate(() => ['eraser','pen','pages','return-library'].map(id => {
      const button = document.querySelector('[data-testid="' + id + '"]');
      // The Exact agent freezes transitions. Check their target contrast.
      return [id, button.disabled, button.style.opacity];
    }));
    assert.ok((await sampleControls()).every(([,disabled,opacity]) => !disabled && opacity === '1'));
    // Hold one ordinary refresh at the transport boundary so a one-frame
    // opacity change cannot escape sampling on a faster machine.
    await c.page.evaluate(() => {
      const send = window.folioFixture;
      window.folioFixture = async packet => {
        if (packet.op === 'state') {
          window.folioFixture = send;
          await new Promise(resolve => { window.resumeRead = resolve; });
        }
        return send(packet);
      };
      window.dispatchEvent(new Event('fixture-writing'));
    });
    await c.page.waitForFunction(() => !!window.resumeRead);
    const controls = await sampleControls();
    await c.page.evaluate(() => window.resumeRead());
    console.log('refresh sample', controls);
    check(controls.every(([,disabled,opacity]) => disabled && opacity === '1'), 'pending refresh gates input without dimming available controls');
    await c.page.waitForFunction(() => !document.querySelector('[data-testid="eraser"]').disabled);
    const lift = await c.send({fixture:'lift'});
    await c.wait(s => !s.dirty && s.visibleStrokeCount === 1, 'first mark saved');
    const before = file(first.active);
    const peek = await c.send({fixture:'peek'});
    console.log({lift, peek});
    const threshold = await c.send({fixture:'peek', threshold:true});
    assert.deepEqual(threshold.states,['off','new','new','release','release','release','new','off','off']);
    assert.equal((await c.state()).pages.length,1);
    check(lift.sameCanvas && lift.sameInk, 'lift retains the canvas and its mark');
    check(lift.savingUpdates === 0, 'short save does not publish a transient busy toolbar');
    assert.deepEqual(peek.widths, [0,-17,-85,0,-34,0]);
    for (const interrupt of ['pencil','zoom']) {
      assert.deepEqual((await c.send({fixture:'peek',interrupt})).widths, peek.widths);
    }
    check((await c.state()).active === first.active && before.equals(file(first.active)), 'cancel, Pencil and zoom keep identity and ink');
    await c.send({fixture:'gesture',mode:'left'});
    const second = await c.wait(s => s.pages.length === 2 && s.canvasMounted && s.active === s.pages[1].id, 'append after release');
    const neighbor = file(second.active);
    assert.deepEqual((await c.send({fixture:'peek'})).widths, [0,-17,-85,68,-34,0]);
    check((await c.state()).active === second.active && before.equals(file(first.active)) &&
      neighbor.equals(file(second.active)), 'reversing the hint does not select or change either page');
    return;
  }
  if (mode === 'motion') {
    // The Exact UI is real. Paper-layer motion still requires an iPad.
    await c.page.evaluate(() => {
      window.folioMotion = [];
      document.addEventListener('animationstart', e => window.folioMotion.push(e.animationName));
    });
    const pages = c.get('pages');
    const anchor = await pages.boundingBox();
    for (let i = 0; i < 10; i++) {
      await pages.click();
      await c.get('page-list').waitFor();
      await pages.click();
      await c.get('page-list').waitFor({state:'detached'});
    }
    assert.deepEqual(await pages.boundingBox(), anchor);
    await c.get('pen-palette-toggle').click();
    await c.get('pen-palette-close').click();
    await c.get('eraser').click();
    await c.get('eraser-tools').waitFor();
    await c.get('lasso').click();
    await c.get('lasso-done').click();
    await c.get('return-library').click();
    await c.get('library').waitFor();
    await c.page.waitForFunction(() => window.folioMotion.includes('revealShelf'));
    const events = await c.page.evaluate(() => window.folioMotion);
    assert.ok(events.includes('revealPanel') && events.includes('revealTools'));
    await c.get('library-continue').click();
    await c.wait(s => s.canvasMounted && s.active === first.active && !s.dirty, 'resume after burst');
    check((await c.state()).pages.length === 1, 'repeated panels, tool feedback and resume preserve the page and hit area');
    // The current card is disabled. Create a neighbor so we can test a real destination.
    assert.equal((await c.send({fixture:'gesture', mode:'left'})).ok, true);
    await c.wait(s => s.canvasMounted && s.pages.length === 2 && s.active === s.pages[1].id, 'second page');
    const card = c.get('open-page-' + first.active);
    const results = [];
    for (const reducedMotion of ['no-preference', 'reduce']) {
      await c.page.emulateMedia({reducedMotion});
      await c.page.evaluate(() => {
        window.panelMotion = null;
        document.addEventListener('animationstart', function freeze(event) {
          if (event.animationName !== 'revealPanel') return;
          document.removeEventListener('animationstart', freeze);
          const motion = event.target.getAnimations().find(a => a.animationName === event.animationName);
          motion.pause();
          window.panelMotion = motion;
        });
      });
      await pages.click();
      await card.waitFor();
      assert.ok(await card.isEnabled());
      await c.page.waitForFunction(() => !!window.panelMotion);
      const result = await card.evaluate(button => {
        const motion = window.panelMotion;
        const duration = motion.effect.getTiming().duration;
        motion.currentTime = 0;
        const start = button.getBoundingClientRect();
        const x = start.left + start.width / 2, y = start.top + 2;
        const misses = [], shifts = [];
        for (let frame = 0; frame <= 20; frame++) {
          motion.currentTime = duration * frame / 20;
          const box = button.getBoundingClientRect();
          if (!button.contains(document.elementFromPoint(x, y))) misses.push(frame);
          if (['top','left','width','height'].some(k => box[k] !== start[k])) shifts.push(frame);
        }
        motion.finish();
        return {x, y, misses, shifts};
      });
      console.log('Pages hit test', reducedMotion, JSON.stringify(result));
      results.push(result);
      await pages.click();
      await c.get('page-list').waitFor({state:'detached'});
    }
    check(results.every(r => !r.misses.length && !r.shifts.length), 'enabled page card stays hittable throughout both motion preferences');
    return;
  }
  if (mode === 'before') {
    assert.equal(await c.get('return-library').count(), 0);
    console.log('BEFORE no Library command');
  } else {
    const custom = (fixture, values = {}) => c.send({fixture,...values});
    const gesture = async mode => assert.equal((await custom('gesture', {mode})).ok, true);
    const ink = async expected => assert.deepEqual(await custom('inspect'), {drawing: expected, input: true});
    const mounted = (id, count) => c.wait(s => s.canvasMounted && s.active === id && !s.dirty && s.visibleStrokeCount === count, 'wrong mounted selection');
    const onPage = async n => {
      await c.page.waitForFunction(n => document.querySelector('[data-testid="pages"]')?.textContent.includes('Page '+n), n);
      return c.wait(s => s.canvasMounted && s.active === s.pages[n-1]?.id && !s.dirty, 'wrong selected page');
    };
    const mark = async (value, immediate = false, box = {}) => {
      const before = await c.state();
      assert.equal((await custom('stroke', {value,immediate,...box})).ok, true);
      const result = await mounted(before.active, before.visibleStrokeCount + 1);
      assert.equal(BigInt(result.revision), BigInt(before.revision) + 1n);
      assert.equal(result.pages.length, before.pages.length);
      return result;
    };
    const resume = async (saved, cover) => {
      await c.get('return-library').click();
      await c.get('library').waitFor();
      const shelf = await c.state();
      assert.equal(await c.get('folio-ink').count(), 0);
      assert.deepEqual(shelf.shelf.positions, [{notebookID: saved.book, pageID: saved.active, reachable:true}]);
      assert.equal(shelf.shelf.recent, saved.book);
      assert.equal(shelf.canvasMounted, false);
      const open = {op:'openNotebook', book:saved.book, page:saved.active, source:'', revision:'', folder:'', visit:shelf.visit};
      for (const wrong of [{book:crypto.randomUUID()}, {folder:crypto.randomUUID()}, {page:crypto.randomUUID()}, {visit:saved.visit}, {source:saved.active}]) {
        assert.equal((await c.send({...open,...wrong})).ok, false);
      }
      if (!cover) {
        await c.image('library');
        assert.equal((await c.get('continue-target').innerText()).trim(),'My notebook · Page 2');
      }
      await c.get(cover ? 'library-open-' + saved.book : 'library-continue').click();
      const reopened = await mounted(saved.active, saved.visibleStrokeCount);
      assert.equal(reopened.book,saved.book);
      assert.notEqual(reopened.visit,saved.visit);
      assert.equal(reopened.revision,saved.revision);
      assert.equal((await c.send(open)).ok, false);
      const previous = recorded.findLast(r => r.sent.op === 'returnToLibrary' && r.reply.ok);
      assert.equal((await c.send(previous.sent)).ok, false);
      assert.equal((await c.state()).inLibrary,false);
      check(reopened.active === saved.active, (cover?'cover':'Continue') + ' exact saved book/page, no canvas on shelf, stale and foreign requests refused');
    };
    if (mode === 'eraser') {
      const { exerciseEraser } = await import('../../../tests/eraser/primary.mjs');
      const restart = async () => { await c.stop(); c = await start(); await c.show(); };
      return exerciseEraser({current: () => c, first, gesture, mark, file, onPage, recorded, restart});
    }
    if (mode === 'simulator-policy' || mode === 'combined') {
      const current = () => c;
      const chooseSwipe = mode === 'simulator-policy'
        ? await exerciseChoice({current,first,custom,gesture,check,file,recorded}) : undefined;
      const restart = async () => { await c.stop(); c = await start(); await c.show(); };
      return combined({current, chooseSwipe, first, gesture, mark, resume, file, onPage, recorded, check, restart});
    }
    check(first.fingerMode === '' && first.fingerTicket === '' && !(await c.get('finger-mode').count()),
      'device policy never offers Simulator controls');
    assert.equal((await c.send({op:'fingerInput', ticket:crypto.randomUUID(), mode:'swipe',
      book:first.book, visit:first.visit, source:first.active, page:first.active, revision:'0', folder:''})).ok,false);
    const newSource = {op:'newPage', page:first.active, book:first.book, source:first.active, visit:first.visit, revision:'0', folder:''};
    check(!(await c.send(newSource)).ok, 'a forged New page cannot bypass the fitted route');
    check(first.pages.length===1 && first.swipeAvailable && first.active===first.pages[0].id, 'single original notebook and genuine surface props');
    await mark(17, true);
    await ink([17]);
    check(!(await c.send({...newSource,op:'returnToLibrary'})).ok, 'stale displayed revision refused after the edit');
    const neighbor = file(first.active);
    for (let i = 0; i < 10; i++) {
      assert.deepEqual(await custom('lockCost'), {encodes: 1});
    }
    check(file(first.active).equals(neighbor), 'ten input locks encode once each without rewriting saved ink');
    check((await c.state()).pages.length === 1, 'stroke immediately followed by a swipe during settlement created no page');
    const fit = await custom('viewport');
    assert.equal(fit.min, 1);
    assert.equal(fit.max, 8);
    assert.ok(fit.extent.every(n => n > 0));
    const zoom = await custom('viewport', {zoom:1.5, x:90, y:60});
    assert.deepEqual(zoom.extent, fit.extent.map(n => n * 1.5));
    await gesture('left');
    assert.deepEqual(await custom('viewport'), zoom);
    await custom('viewport', {zoom:1, x:0, y:0});
    assert.ok((await custom('holdTurn')).ok);
    await custom('viewport', {zoom:2, x:40, y:60});
    await custom('viewport', {zoom:1, x:0, y:0});
    assert.ok((await custom('releaseTurn')).ok);
    const stayed = await c.state();
    check(stayed.visit === first.visit && stayed.pages.length === 1 && file(first.active).equals(neighbor),
      'zoomed and interrupted swipes preserved the saved page');
    for (const mode of ['pencil','cancel','zoomed','pan','tall','overflow','multi','transient','short','right']) {
      await gesture(mode);
      const current = await c.state();
      check(current.active===first.active && current.pages.length===1, mode + ' creates no page');
    }
    const feedback = async count => assert.deepEqual(await custom('feedback'), {requests:count});
    await feedback(0);
    await gesture('duplicate');
    const second = await onPage(2);
    await feedback(1);
    check(second.pages.length===2 && second.revision==='0' && second.visibleStrokeCount===0, 'duplicate release produced exactly one blank');
    await ink([]);
    const saved = await mark(34);
    await ink([34]);
    await custom('viewport', {zoom:1.5, x:90, y:60});
    await c.get('undo').click();
    await mounted(saved.active, 0);
    await ink([]);
    assert.deepEqual(await custom('viewport'), zoom);
    await c.get('redo').click();
    const redone = await mounted(saved.active, 1);
    await ink([34]);
    assert.deepEqual(await custom('viewport'), zoom);
    check(redone.visit===saved.visit && redone.revision==='3','Undo and Redo retained the original writer and visit');
    const source = file(saved.active);
    await resume(redone, false);
    assert.deepEqual(await custom('viewport'), fit);
    await custom('viewport', {zoom:1.5, x:90, y:60});
    await ink([34]);
    await c.get('pages').click();
    await c.get('page-list').waitFor();
    c.stale('openPage');
    await c.get('open-page-' + first.active).click();
    await c.get('operation-error').waitFor();
    check(await c.get('page-list').isVisible() && (await c.state()).active===saved.active, 'refused page turn preserved list and selection');
    await feedback(1);
    await c.get('open-page-' + first.active).click();
    await onPage(1);
    await c.get('page-list').waitFor({state:'detached'});
    assert.deepEqual(await custom('viewport'), fit);
    await ink([17]);
    await feedback(2);
    await gesture('left');
    const back = await onPage(2);
    await ink([34]);
    check(back.pages.length===2 && back.active===saved.active, 'ordinary fitted turn selects existing Page 2');
    await feedback(3);
    await resume(back, true);
    await gesture('left');
    const blank = await onPage(3);
    check(blank.pages.length===3 && blank.revision==='0', 'new last-page contact appends one blank');
    await ink([]);
    await c.get('pages').click();
    await c.get('open-page-'+saved.active).click();
    await onPage(2);
    await feedback(5);
    await gesture('roundedRight');
    const previous = await onPage(1);
    assert.equal(previous.active, first.active);
    await ink([17]);
    await gesture('roundedLeft');
    const returned = await onPage(2);
    check(returned.active === saved.active && returned.pages.length === 3,
      'pixel-rounded fit turns both ways without appending or changing ink');
    await ink([34]);
    await feedback(7);
    assert.deepEqual(file(saved.active),source);
    assert.deepEqual(file(first.active),neighbor);
    for (let i=0;i<2;i++) {
      await c.stop();
      c=await start();
      await c.show();
      const cold=await onPage(2);
      assert.equal(cold.active, saved.active);
      assert.equal(cold.book, saved.book);
      assert.deepEqual(cold.pages,blank.pages);
      assert.deepEqual(file(first.active),neighbor);
      await ink(i===0 ? [34] : [34,51]);
      if (i===0) {
        assert.deepEqual(file(saved.active),source);
        await mark(51);
        await ink([34,51]);
      }
      check(cold.revision === String(i+3), 'cold process ' + (i+1) + ' restored source revision and marks, original neighbor file unchanged');
    }
    // A current drawing missing its last delegate callback must be captured
    // at the input fence. The old command cannot leave on its stale revision.
    const liveBefore = await c.state();
    assert.equal((await custom('unreported')).ok, true);
    await c.get('return-library').click();
    const captured = await mounted(saved.active, 3);
    await c.get('operation-error').waitFor();
    await ink([34,51,69]);
    check(captured.visit===liveBefore.visit && captured.revision==='5' && !captured.inLibrary,
      'unreported last Pen sample saved before leaving, stale navigation refused');
    assert.equal((await custom('holdCanvas')).ok, true);
    const onDisk = file(saved.active);
    await c.get('return-library').click();
    await c.get('library').waitFor();
    await c.get('folio-ink').waitFor({state:'detached'});
    assert.equal((await custom('late')).ok,true);
    const shelf = await c.state();
    check(shelf.inLibrary && shelf.revision===captured.revision && file(saved.active).equals(onDisk),
      'retired delegate cannot change saved ink or invalidate the shelf');
    await c.get('library-continue').click();
    const resumed = await onPage(2);
    assert.notEqual(resumed.visit,captured.visit);
    await ink([34,51,69]);
    const fresh = await mark(70);
    const freshBytes = file(saved.active);
    for (const destroy of [false,true]) {
      assert.equal((await custom('late',{destroy})).ok,true);
      const observed = await c.state();
      await ink([34,51,69,70]);
      assert.deepEqual(file(first.active),neighbor);
      check(observed.visit===fresh.visit && observed.revision===fresh.revision && file(saved.active).equals(freshBytes),
        'late old ' + (destroy ? 'destroy' : 'callback') + ' cannot replace newer same-page ink');
    }
    // A second valid factory can also arrive before the old view's destroy
    // within the same visit. Preserve a final unreported sample exactly once.
    assert.equal((await custom('holdCanvas')).ok,true);
    assert.equal((await custom('unreported')).ok,true);
    assert.equal((await custom('replace')).ok,true);
    const replaced = await c.state();
    check(replaced.visit===fresh.visit && replaced.revision==='7' && replaced.visibleStrokeCount===5,
      'same-visit replacement captured the departing Pen sample exactly once');
    await ink([34,51,69,70,69]);
    const next = await mark(71);
    const nextBytes = file(saved.active);
    for (const destroy of [false,true]) {
      assert.equal((await custom('late',{destroy})).ok,true);
      const observed = await c.state();
      await ink([34,51,69,70,69,71]);
      assert.deepEqual(file(first.active),neighbor);
      check(observed.visit===next.visit && observed.revision===next.revision && file(saved.active).equals(nextBytes),
        'late replaced view ' + (destroy ? 'destroy' : 'callback') + ' cannot overwrite the current owner');
    }
    await custom('drawingPolicy');
    const current=await c.state();
    check(!current.swipeAvailable, 'finger ink host does not advertise swipe');
    await gesture('left');
    assert.equal((await c.state()).active,saved.active);
    await feedback(0);
    await c.get('new-page').click();
    const manual = await onPage(4);
    await feedback(1);
    check(manual.pages.length===4 && manual.revision==='0', 'existing New page works only where direct touches draw');
    await c.stop();
    c=await start();
    await c.show();
    const clean = await onPage(4);
    // Obstruct only this test’s own disposable page directory. The page store
    // must actually refuse the save. No live data or recovery command is used.
    const live = join(store, 'folio-pages'), away = join(store, 'offline');
    const index = join(store, 'folio-notebook.plist');
    const oldIndex = readFileSync(index);
    const archives = () => readdirSync(live).filter(n=>n.endsWith('.folio-page')).sort()
      .map(name => [name, readFileSync(join(live, name))]);
    const beforeFailure = archives();
    renameSync(live,away);
    try {
      writeFileSync(live, 'synthetic refusal', {flag:'wx'});
      assert.equal((await custom('stroke', {value:68})).ok,true);
      await c.get('retry-save').waitFor();
      const failed = await c.state();
      check(failed.failed && failed.dirty && failed.revision===clean.revision,'actual synthetic file write refused, no revision advance');
      await gesture('left');
      const blocked = await c.state();
      assert.equal(blocked.active,clean.active);
      assert.deepEqual(blocked.pages,clean.pages);
      assert.deepEqual(readFileSync(index),oldIndex);
      assert.equal(await c.get('return-library').isDisabled(),true);
      await ink([68]);
    } finally {
      renameSync(live, join(store,'obstruction.txt'));
      renameSync(away,live);
    }
    assert.deepEqual(archives(),beforeFailure);
    assert.deepEqual(file(first.active),neighbor);
    await feedback(0);
    check(readdirSync(live).filter(n=>n.endsWith('.folio-page')).length===4,'failed save blocks turns and Library, preserves pending input and all files');
    await c.get('retry-save').click();
    await mounted(clean.active, 1);
    const retry = recorded.findLast(r => r.sent.op === 'retry' && r.reply.ok);
    assert.ok(retry);
    assert.equal((await c.send(retry.sent)).ok, false);
    await feedback(0);
    check(file(first.active).equals(neighbor), 'save retry and duplicate silent, neighbor unchanged');
  }
}
try {
  await run();
} catch (error) {
  console.error(c.errors, await c.page.locator('body').innerText(), recorded.slice(-2));
  throw error;
} finally {
  writeFileSync(join(output, 'synthetic.json'), JSON.stringify(recorded, null, 2));
  await c.stop();
  await browser.close();
}
