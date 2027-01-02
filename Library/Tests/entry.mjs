// Primary Exact app -> TypeScript -> production Swift writer with Linux window,
// Files and drawing doubles. Optional projection below supplies display data
// only. Never rewrite an open request, a receipt, the writer or its catalog.
import assert from 'node:assert/strict';
import {drainAndClose} from './drain.mjs';
import { spawn, execFileSync } from 'node:child_process';
import { once } from 'node:events';
import { createInterface } from 'node:readline';
import { join, resolve } from 'node:path';
import { readFileSync, readdirSync } from 'node:fs';
import { createHash } from 'node:crypto';

const [writer, layout, out, site, baseline, filingCase] = process.argv.slice(2);
const { chromium } = await import(process.env.EXACT_ROOT + '/node_modules/playwright-core/index.mjs');
const root = join(out, 'store');
assert.equal(readFileSync(join(root, '.synthetic-test')).length, 0);
const hash = path => createHash('sha256').update(readFileSync(path)).digest('hex');
const inventory = () => Object.fromEntries(readdirSync(root, {recursive:true,withFileTypes:true})
  .filter(f => f.isFile() && join(f.parentPath,f.name) !== join(root,'folio-library-layout.plist'))
  .map(f => [join(f.parentPath, f.name), hash(join(f.parentPath, f.name))]));
const browser = await chromium.launch({executablePath:process.env.CHROME});
let child, exit, lines, attachedTiles, pixels;
const observePaint=filingCase?.startsWith('paper-fit-') || filingCase==='organizer-supersession' || filingCase?.startsWith('pages');
const publications = new Map();
// Only these seed workflows have a known four-page pixel oracle.
const inserted=filingCase==='organizer-supersession' ? 'after' :
  /^paper-fit-(after|end)-(tray|rotated)$/.exec(filingCase)?.[1];
function connect(binary) {
  attachedTiles=false;
  child = spawn(binary, [root], {stdio:['pipe','pipe','inherit','pipe']});
  // Relay native image updates separately from request/response. Never
  // derive a window, pick a page or paint a tile in this transport.
  pixels=Promise.resolve();
  createInterface({input:child.stdio[3]}).on('line',line=>{
    const target=page;
    pixels=pixels.then(async()=>{
      if (!target || target.isClosed()) return;
      const event=JSON.parse(line);
      if(observePaint) {
        if(event.png) publications.set(event.number,event);
        else publications.delete(event.number);
      }
      await target.evaluate(detail=>window.dispatchEvent(new CustomEvent('fixture-thumbnail',{detail})),event)
        .catch(e=>{if(!target.isClosed()) errors.push(e.message)});
    });
  });
  exit = once(child, 'exit');
  lines = createInterface({input:child.stdout})[Symbol.asyncIterator]();
}
async function closePage() {
  if (!page) return;
  await drainAndClose(() => [queue, pixels], () => {
    const target = page;
    page = undefined;
    return target;
  });
  // Finish any final transport requests sent as the document unloads.
  await queue;
  assert.deepEqual(errors,[]);
}
async function disconnect() {
  await closePage();
  if(attachedTiles) assert((await send({fixture:'closeTiles'})).ok);
  child.stdin.end();
  assert.deepEqual(await exit,[0,null]);
  notices = 0;
}
const requests = [];
let tileEvents=0, observations=0;
const hundredSheets=filingCase?.startsWith('schedule-');
const errors = [];
let page, notices = 0, queue = Promise.resolve();
const send = req => queue = queue.then(async () => {
  // Mount/unmount traffic scales with the number of cards. Keep the
  // original refresh bound on the writer even during the 100-page test.
  requests.push(req);
  if(req.fixture==='tile' || req.fixture==='retireTile') {
    if(req.observe) attachedTiles=true;
    assert(++tileEvents <= (hundredSheets ? 3400 : 120),'Unexpected tile churn');
  } else if(req.fixture==='rasterLog') {
    assert(++observations<1000,'Raster observation loop');
  } else {
    assert(requests.length-tileEvents-observations<250, 'unexpected refresh loop');
  }
  child.stdin.write(JSON.stringify(req)+'\n');
  const {response, notices: count} = JSON.parse((await lines.next()).value);
  if (notices !== count) {
    notices = count;
    if (page && !page.isClosed()) await page.evaluate(() => window.dispatchEvent(new Event('fixture-writing')));
  }
  return response;
});
const state = () => send({op:'state'});
// Observe the live Swift bindings and the independent image channel. Never
// send tile props, trigger a draw, or manufacture a presentation in this probe.
if(observePaint) state.thumbnailPaint = async () => {
  const {bindings}=await send({fixture:'rasterLog'});
  const live=new Map();
  for(const r of requests) {
    if(r.fixture==='tile' && r.observe) live.set(r.number,r);
    if(r.fixture==='retireTile') live.delete(r.number);
  }
  const channels=[...live.values()].map(({number,observe,props})=>({
    number,observe,props,image:publications.get(number)
  }));
  const grid=requests.findLast(r=>r.fixture==='props')?.props;
  const latest=Math.max(0,...requests.filter(r=>r.fixture==='props' &&
    r.props.presentation===grid?.presentation).map(r=>Number(r.props.gridSequence)));
  // Do not alias a request or image between the two sides of the DOM read.
  return structuredClone({bindings,channels,grid,latest,inserted});
};
const get = id => page.getByTestId(id);
async function mounted() {
  await get('pen-toolbar').waitFor();
  for (let i=0; i<35; i++) {
    const value = await state();
    if (value.canvasMounted && !value.inLibrary && !value.dirty) return value;
    await page.waitForTimeout(50);
  }
  throw Error('No settled writer');
}
async function shelf() {
  await get('return-library').click();
  await get('library-continue').waitFor();
  const s = await state();
  assert(s.inLibrary && !s.canvasMounted);
  return s.shelf;
}
async function launch(path, projection = false) {
  await closePage();
  page = await browser.newPage({viewport:{width:1024,height:768},hasTouch:filingCase==='identity'||filingCase?.startsWith('focus-')});
  page.setDefaultTimeout(6000);
  page.on('pageerror', e => errors.push(e.message));
  await page.exposeFunction('folioFixture', async req => {
    const response = await send(req);
    if (projection && req.op === 'state' && response.inLibrary) {
      response.shelf = JSON.parse(execFileSync(layout, [root,'read'], {input:JSON.stringify(response.shelf)}));
    }
    return response;
  });
  await page.route('**/*', async route => {
    const u = new URL(route.request().url());
    const file = resolve(path, '.'+(u.pathname === '/' ? '/index.html' : u.pathname));
    if (u.origin !== 'https://folio.invalid' || !file.startsWith(resolve(path)+'/')) return route.abort();
    const mime = {js:'text/javascript',css:'text/css',html:'text/html',json:'application/json',png:'image/png'};
    try { await route.fulfill({body:readFileSync(file),contentType:mime[file.split('.').at(-1)]}); }
    catch { await route.fulfill({status:404}); }
  });
  await page.goto('https://folio.invalid/?agent=1&platform=ios');
}
async function capture(label) {
  for (const [width,height,colorScheme] of [[1024,768,'light'],[360,800,'dark']]) {
    await page.setViewportSize({width,height});
    await page.emulateMedia({colorScheme});
    await page.evaluate(async () => { await document.fonts.ready; });
    const bounds = await get('library').evaluate(el => [el.clientWidth,el.scrollWidth]);
    assert.equal(bounds[0],bounds[1]);
    for (const b of await get('library').getByRole('button').all()) {
      const box = await b.boundingBox();
      assert(box && box.width >= 44 && box.height >= 44 && box.x >= 0 && box.x+box.width <= width);
    }
    await page.screenshot({path:join(out,label+'-'+width+'.png')});
  }
}
async function largeText(label) {
  await page.setViewportSize({width:320,height:760});
  await page.evaluate(() => { document.documentElement.style.fontSize = '24px'; });
  await page.screenshot({path:join(out,label+'-large-text.png')});
  const fits = await get('library').evaluate(el => el.scrollWidth <= el.clientWidth &&
    [...el.querySelectorAll('button')].every(node => node.scrollWidth <= node.clientWidth+1 &&
      node.scrollHeight <= node.clientHeight+1));
  assert(fits,'A Library action or its label clipped at enlarged text');
  const lines = await get('library-title').evaluate(el => {
    const r = document.createRange();
    r.selectNodeContents(el);
    return new Set([...r.getClientRects()].map(rect => Math.round(rect.top))).size;
  });
  await page.evaluate(() => { document.documentElement.style.removeProperty('font-size'); });
  await page.setViewportSize({width:360,height:800});
  return lines;
}
async function presentation() {
  await launch(site);
  const first = await mounted();
  assert(!first.fixedPages);
  for (const n of [11,22,33]) {
    if (n !== 11) {
      await get('library-import-pdf').click();
      const imported = await mounted();
      assert(imported.fixedPages && imported.pages.length === 2);
      if (n === 33) {
        await get('pages').click();
        await get('open-page-'+imported.pages[1].id).click();
        assert.equal((await mounted()).active,imported.pages[1].id);
      }
    }
    assert((await send({fixture:'stroke',value:n,x:39,y:49})).ok);
    assert.equal((await mounted()).visibleStrokeCount,1);
    await shelf();
  }
  let raw = (await state()).shelf;
  assert.equal(raw.items.length,3);
  const active = raw.positions.find(p => p.notebookID === raw.recent);
  assert.equal(active.pageID,raw.items[2].pageIDs[1]);
  assert.equal(hash(join(root,'Lecture.pdf')),hash(join(root,'folio-pdfs',raw.recent,'source.pdf')));
  const before = inventory();
  if (baseline) {
    // Give each entry its actual writer. Only one process at a time
    // owns this temporary store. Check exact page IDs on both cold opens.
    const reopen = async (binary, entry) => {
      await disconnect();
      connect(binary);
      await launch(entry);
      const restored = await mounted();
      assert.equal(restored.book,raw.recent);
      assert.equal(restored.active,active.pageID);
      assert.deepEqual(await send({fixture:'inspect'}),{drawing:[33],input:true});
      const next = await shelf();
      assert.notEqual(next.visit,raw.visit);
      assert.deepEqual({...next,visit:raw.visit},raw);
      assert.deepEqual(inventory(),before);
      raw = next;
    };
    await reopen(join(out,'before','host','connected'),baseline);
    await capture('before');
    const beforeLines = await largeText('before');
    assert.equal(await get('library-edit-'+raw.recent).count(),0,'Expected a baseline without Edit');
    if (!await get('library-notebook-heading').count()) assert.equal(beforeLines,2);
    console.log('BASELINE same live shelf without an Edit action');
    await reopen(writer,site);
  }
  await capture('primary');
  assert.equal(await get('library-edit-'+raw.recent).count(),1);
  assert.equal(await largeText('primary'),1,'Library title split across lines');
  assert.equal(await get('library-notebook-heading').count(),1,'Expected a notebook section on the flat Library');
  assert.equal(await get('library-notebook-heading').innerText(),'Notebooks');
  assert.equal(await get('library-notebook-count').innerText(),'3');
  assert.equal(await get('library-folder-heading').count(),0);
  assert.deepEqual((await state()).shelf,raw);
  assert.deepEqual(inventory(),before);
  await get('library-continue').click();
  const primary = await mounted();
  assert.equal(primary.book,raw.recent);
  assert.equal(primary.active,active.pageID);
  assert.deepEqual(await send({fixture:'inspect'}),{drawing:[33],input:true});
  const prior = raw;
  raw = await shelf();
  assert.notEqual(raw.visit,prior.visit);
  assert.deepEqual({...raw, visit:prior.visit},prior);
  assert.deepEqual(inventory(),before);
  console.log('PASS primary entry, 2 PDF imports, 3 marked books, heading and touch bounds at both widths, exact Page 2 Continue');
  console.log(execFileSync(layout,[root,'exercise'],{input:JSON.stringify(raw)}).toString().trim());
  assert.deepEqual(inventory(),before);
  // Each projection reopens the layout in a separate Swift process.
  await launch(site,true);
  await get('library-continue').waitFor();
  const folder = page.getByRole('button',{name:/^Open folder Studio/});
  assert.equal(await get('library-folder-count').innerText(),'1');
  assert.equal(await get('library-notebook-count').innerText(),'2');
  assert.equal(await get('continue-label').innerText(),'Continue in Studio');
  assert.equal(await get('continue-target').innerText(),'Dynamics · Page 2');
  await capture('projected');
  await folder.focus();
  await page.keyboard.down('Enter');
  await get('library-back').waitFor();
  await page.keyboard.down('Enter');
  await page.keyboard.up('Enter');
  assert(await get('library-back').evaluate(b => b === document.activeElement));
  assert.equal(await get('library-name-'+raw.recent).innerText(),'Dynamics');
  assert.equal(await get('library-import-pdf').count(),0);
  await capture('inside');
  // A separate model changed the layout after this visit. Neither a
  // projected child nor root Continue may use the retired projection.
  const selected = get('library-open-'+raw.recent);
  await selected.click();
  await get('operation-error').waitFor();
  const attempted = requests.findLast(r => r.op === 'openNotebook');
  assert(attempted.folder && attempted.book === raw.recent && attempted.page === active.pageID);
  assert.deepEqual((await state()).shelf,raw);
  assert.deepEqual(inventory(),before);
  console.log('PASS held visit refuses the foreign folder without redirecting or writing');
  await get('library-back').focus();
  await page.keyboard.press('Enter');
  await folder.waitFor();
  assert(await folder.evaluate(b => b === document.activeElement));
  assert.deepEqual(inventory(),before);
  await get('library-continue').focus();
  await page.keyboard.press('Enter');
  await page.waitForFunction(()=>document.querySelector('[data-testid="library-continue"]')?.disabled===false);
  assert.deepEqual((await state()).shelf,raw);
  const opens = requests.filter(r => r.op === 'openNotebook' && !r.folder && r.visit === raw.visit);
  assert.equal(opens.length,1);
  assert.equal(opens[0].folder,'');
  assert.equal(opens[0].visit,raw.visit);
  assert.equal((await send(opens[0])).ok,false);
  assert.deepEqual(inventory(),before);
  assert.deepEqual(errors,[]);
  console.log('PASS stale supplemental projection and held Continue refused, keyboard return and bytes retained');
}
connect(writer);
try {
  if (filingCase) {
    const {exercise} = filingCase==='linked' ? await import('../../Board/Tests/linked.mjs') : filingCase==='boards' ? await import('../../Board/Tests/library.mjs') : filingCase==='identity' ? await import('./identity.mjs') : filingCase.startsWith('focus-') ? await import('./focus.mjs') : filingCase.startsWith('organizer')
      ? await import('../../Thumbnails/Tests/primary.mjs')
      : filingCase.startsWith('pages') ? await import('../../Pages/Tests/primary.mjs')
      : filingCase.startsWith('mixed-') ? await import('../../PDF/Export/Tests/mixed.mjs')
      : filingCase.startsWith('writable-') ? await import('../../PDF/Export/Tests/writable.mjs')
      : filingCase.startsWith('export') ? await import('../../PDF/Export/Tests/primary.mjs')
      : filingCase.startsWith('schedule-') ? await import('../../Thumbnails/Tests/viewport.mjs')
      : filingCase.startsWith('paper') ? await import('../../Paper/Tests/primary.mjs')
      : await import('./filing-entry.mjs');
    await launch(site);
    await exercise(filingCase, {page, get, send, state, mounted, shelf, requests, inventory, capture, out});
    assert.deepEqual(errors,[]);
  } else await presentation();
} finally {
  try { await disconnect(); } finally { await browser.close(); }
}
