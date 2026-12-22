import assert from 'node:assert/strict';
import {spawn, execFileSync} from 'node:child_process';
import {once} from 'node:events';
import {cpSync, mkdtempSync, readFileSync, writeFileSync} from 'node:fs';
import {join, resolve} from 'node:path';
import {createInterface} from 'node:readline';

const out = resolve(process.argv[2]);
const root = join(out, 'site');
const count = Number(process.argv[3] ?? 20);
assert(Number.isInteger(count) && count > 0);
const dir = mkdtempSync(join(out,'perf-'));
console.error(dir);
const {chromium} = await import(process.env.EXACT_ROOT + '/node_modules/playwright-core/index.mjs');
const browser = await chromium.launch({executablePath:process.env.CHROME});
const books = [1,12], modes = ['Onone','O'];
const rows = [];

async function session(mode, n, seed, setup = false) {
  const folder = setup ? seed : mkdtempSync(join(dir,'run-'));
  if (!setup) cpSync(seed,folder,{recursive:true});
  const page = await browser.newPage({viewport:{width:1032,height:1376},colorScheme:'light'});
  const errors = [];
  page.on('pageerror', e => errors.push(String(e)));
  page.setDefaultTimeout(10000);
  await page.route('**/*', route => {
    const u = new URL(route.request().url());
    const path = resolve(root, u.pathname === '/' ? 'index.html' : '.'+u.pathname);
    if (u.origin !== 'https://folio.invalid' || !path.startsWith(root+'/')) return route.abort();
    return route.fulfill({path});
  });
  const get = id => page.getByTestId(id);
  let queue = Promise.resolve(), notices = 0;
  const send = message => queue = queue.then(async () => {
    const requestStart = performance.now();
    child.stdin.write(JSON.stringify(message)+'\n');
    const line = await replies.next();
    assert(!line.done);
    const packet = JSON.parse(line.value);
    if (message.op === "state" && row.initialState === undefined) row.initialState = performance.now()-requestStart;
    if (packet.notices !== notices) {
      notices = packet.notices;
      await page.evaluate(() => window.dispatchEvent(new Event('fixture-writing')));
    }
    return packet.response;
  });
  await page.exposeFunction('folioFixture',send);
  const state = () => send({op:'state'});
  const mount = async index => {
    await page.getByRole('button',{name:'Pages, Page '+index,exact:true}).waitFor();
    if (!setup || (await state()).fixedPages) {
      const {width,height} = await get("folio-ink").boundingBox();
      const render = await send({fixture:"render",width,height});
      assert(render.visible && !render.failed, JSON.stringify(render));
    }
    await page.locator('[data-testid="lasso"]:enabled').waitFor();
    const s = await state();
    assert(s.canvasMounted && !s.dirty && s.active === s.pages[index-1].id);
    return s;
  };
  const shelf = async total => {
    await get('return-library').click();
    await get('library').waitFor();
    const s = await state();
    assert(s.inLibrary && !s.canvasMounted);
    assert.equal(s.shelf.positions.length,total);
    assert.equal(await page.locator('[data-testid^="library-open-"]').count(),total);
    return s;
  };
  const row = {mode,n,trial:Math.floor(rows.length/4)+1};
  const start = performance.now();
  const child = spawn(join(out,'bin-'+mode,'connected'),[folder],{stdio:['pipe','pipe','inherit']});
  const closed = once(child,'close');
  const replies = createInterface({input:child.stdout})[Symbol.asyncIterator]();
  try {
    await page.goto('https://folio.invalid/?agent=1&platform=ios');
    const first = await mount(1);
    row.open = performance.now()-start;
    assert(row.initialState > 0);
    if (setup) {
      for (let i=0;i<n;i++) {
        await shelf(i+1);
        await get('library-import-pdf').click();
        const s = await mount(1);
        assert(s.fixedPages && s.pages.length === 2);
      }
      return;
    }
    assert(first.fixedPages && first.pages.length === 2 && first.visibleStrokeCount === 0);
    let t = performance.now();
    const library = await shelf(n+1);
    row.library = performance.now()-t;
    assert(library.shelf.positions.some(p => p.notebookID === first.book && p.pageID === first.active));
    t = performance.now();
    await get('library-continue').click();
    const resumed = await mount(1);
    assert(resumed.active === first.active && resumed.book === first.book && resumed.visit !== first.visit);
    row.resume = performance.now()-t;
    const archive = id => readFileSync(join(folder,'folio-pdfs',first.book,'folio-pages',id+'.folio-page'));
    const neighbor = archive(first.pages[1].id);
    t = performance.now();
    assert((await send({fixture:'stroke',value:11,x:39,y:49})).ok);
    row.stroke = performance.now()-t;
    const marked = await state();
    assert(!marked.dirty && marked.visibleStrokeCount === 1 && BigInt(marked.revision) === BigInt(first.revision)+1n);
    const saved = archive(first.active);
    t = performance.now();
    assert((await send({fixture:'gesture',mode:'duplicate'})).ok);
    row.gesture = performance.now()-t;
    const second = await mount(2);
    row.turn = performance.now()-t;
    assert(second.active === first.pages[1].id && second.visibleStrokeCount === 0);
    await get('pages').click();
    await get('open-page-'+first.active).waitFor();
    t = performance.now();
    await get('open-page-'+first.active).click();
    const back = await mount(1);
    row.card = performance.now()-t;
    assert(back.active === first.active && back.visibleStrokeCount === 1 && back.revision === marked.revision);
    assert.deepEqual(await send({fixture:"inspect"}), {drawing:[11],input:true});
    assert.deepEqual(archive(first.active), saved);
    assert.deepEqual(archive(second.active), neighbor);
    row.swiftHwmKiB = Number(readFileSync('/proc/'+child.pid+'/status','utf8').match(/VmHWM:\s+(\d+)/)[1]);
    row.jsHeapBytes = (await (await page.context().newCDPSession(page)).send('Runtime.getHeapUsage')).usedSize;
  } finally {
    await page.close();
    child.stdin.end();
    assert.deepEqual(await closed,[0,null]);
    assert.deepEqual(errors,[]);
  }
  rows.push(row);
  console.log(JSON.stringify(row));
}

try {
  const seeds = new Map();
  for (const n of books) {
    const folder = mkdtempSync(join(dir,'seed-'));
    writeFileSync(join(folder,'.synthetic-test'),'');
    execFileSync('python3',['-B','-c','import sys; from pathlib import Path; sys.path.insert(0,"PDF/Tests"); from fixture import lecture; lecture(Path(sys.argv[1]),"Synthetic geometry")',join(folder,'Lecture.pdf')]);
    await session('O',n,folder,true);
    seeds.set(n,folder);
  }
  const cases = modes.flatMap(mode=>books.map(n=>[mode,n]));
  for (let i=0;i<count;i++) {
    for (const [mode,n] of i%2 ? cases.toReversed() : cases) await session(mode,n,seeds.get(n));
  }
  for (const [mode,n] of cases) {
    const data = rows.filter(r=>r.mode===mode && r.n===n);
    assert.equal(data.length,count);
    const summary = {mode,n,count};
    for (const key of Object.keys(data[0]).slice(3)) {
      const v = data.map(r=>r[key]).sort((a,b)=>a-b);
      summary[key] = [(v[Math.floor((count-1)/2)]+v[Math.floor(count/2)])/2,v[Math.ceil(.95*count)-1]];
    }
    console.error(JSON.stringify(summary));
  }
} finally {
  await browser.close();
}
