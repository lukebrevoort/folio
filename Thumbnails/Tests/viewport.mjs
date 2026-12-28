// Production Exact page controls, Swift admission/slots and file-backed
// notebooks. Only the ink, PDF rasterizer and platform view are Linux doubles.
import assert from 'node:assert/strict';
import {createHash} from 'node:crypto';
import {join} from 'node:path';
import {writeFileSync, readFileSync} from 'node:fs';

const digest=files=>createHash('sha256').update(JSON.stringify(Object.entries(files).sort())).digest('hex');
const marks=new Map([[2,0x1e52ad],[3,0x247547],[98,0x9a509e],[99,0xb12828]]);
const median=values=>values.toSorted((a,b)=>a-b)[Math.floor(values.length/2)];

export async function exercise(mode,{page,get,send,state,mounted,shelf,requests,inventory,out}) {
  const record=join(out,'schedule.json');
  const log=async action=>send({fixture:'rasterLog',action});
  const quiet=async ()=>{
    const limit=performance.now()+10000;
    while((await log()).running>0) {
      assert(performance.now()<limit,'A retired raster never finished');
      await page.waitForTimeout(25);
    }
  };
  const shot=label=>page.screenshot({path:join(out,'schedule-'+label+'.png')});
  const content=()=>Object.fromEntries(Object.entries(inventory()).filter(([path])=>
    path.endsWith('.folio-page') || path.endsWith('.pdf') || path.endsWith('source.plist'))
    .map(([path,data])=>[path.slice(out.length+1),data]));
  const first=await mounted();
  // Set the measurement's starting sheet through the existing writer. All
  // timed opens, scrolls, closes and card taps go through the primary app.
  const position=async index=>{
    const s=await mounted(), to=s.pages[index-1].id;
    if(s.active!==to) {
      const reply=await send({op:'openPage',book:s.book,page:to,source:s.active,
        visit:s.visit,revision:s.revision,folder:''});
      assert(reply.ok);
      await page.waitForFunction(id=>document.querySelector('[data-testid="pages"]')?.innerText.includes('Page '+id),index);
    }
    const settled=await mounted();
    assert.equal(settled.active,to);
    return settled;
  };
  if(mode==='schedule-paper') {
    assert(!first.fixedPages && first.pages.length===1);
    for(let n=2;n<=21;n++) {
      assert((await send({fixture:'gesture',mode:'left'})).ok);
      assert.equal((await mounted()).pages.length,n);
    }
    const book=await mounted(), files=inventory(), ids=book.pages.map(p=>p.id);
    assert.equal(book.active,ids[20]);
    const list=get('page-list');
    const selected=async offset=>{
      await list.waitFor();
      await page.waitForFunction(()=>{
        const view=document.querySelector('folio-ink');
        const c=view?.shadowRoot?.querySelector('canvas');
        return c && c.width===view.clientWidth && c.height===view.clientHeight;
      });
      const live=await mounted();
      assert.equal(live.active,book.active);
      await page.waitForFunction(({id,stamp})=>{
        const tile=document.querySelector('[data-testid="open-page-'+id+'"] folio-thumbnail');
        const img=tile?.shadowRoot?.querySelector('img');
        return img?.complete && img.naturalWidth && img.dataset.presentation===stamp;
      },{id:book.active,stamp:live.thumbnailSession});
      const order=(await log()).starts.slice(offset).map(id=>ids.indexOf(id)+1);
      assert.equal(order[0],21,'The first draw on return from Paper must be the selected page');
      assert(order.every(n=>n>=13),'Previous rows started on the new grid');
      assert(await list.evaluate(el=>el.scrollTop===el.scrollHeight-el.clientHeight && el.scrollTop>0));
    };
    const initial=(await log()).starts.length;
    await get('pages').click();
    await selected(initial);
    await list.hover();
    await page.mouse.wheel(0,-5000);
    await get('open-page-'+ids[0]).locator('folio-thumbnail img').waitFor();
    await get('paper-open').click();
    await get('paper-picker').waitFor();
    const offset=(await log()).starts.length;
    await get('paper-cancel').click();
    await selected(offset);
    await shot('paper-cancel');
    await get('pages').click();
    await list.waitFor({state:'detached'});
    await quiet();
    assert.deepEqual(inventory(),files);
    console.log('PASS 21 ordinary pages, scroll to start, Paper cancel remeasured at page 21, no stale rows or writes');
    return;
  }
  if(mode==='schedule-seed') {
    assert(!first.fixedPages);
    await shelf();
    await get('library-import-pdf').click();
    const pdf=await mounted();
    assert(pdf.fixedPages && pdf.pages.length===100);
    for(const [n,value] of marks) {
      await position(n);
      assert((await send({fixture:'stroke',value,x:n<50?38:164,y:n<50?112:288,width:114})).ok);
      assert.equal((await mounted()).visibleStrokeCount,1);
    }
    await position(2);
    const saved=content();
    assert.equal(Object.keys(saved).filter(x=>x.endsWith('.folio-page')).length,101);
    writeFileSync(record,JSON.stringify({book:pdf.book,ids:pdf.pages.map(p=>p.id),saved}),{flag:'wx'});
    console.log('PASS fresh primary import, 100 distinct sheets, four committed edits, baseline '+digest(saved));
    return;
  }
  const {book,ids,saved}=JSON.parse(readFileSync(record));
  assert.equal(first.book,book);
  assert.deepEqual(first.pages.map(p=>p.id),ids);
  assert.deepEqual(content(),saved);
  const card=n=>get('open-page-'+ids[n-1]);
  const list=get('page-list');
  const starts=async from=>(await log()).starts.slice(from).map(id=>ids.indexOf(id)+1);
  const visible=()=>list.evaluate(el=>{
    const port=el.getBoundingClientRect();
    return [...el.querySelectorAll('button')].flatMap((card,i)=>{
      const r=card.getBoundingClientRect();
      return r.top<port.bottom && r.bottom>port.top ? [i+1] : [];
    });
  });
  const image=async n=>{
    await page.waitForFunction(id=>{
      const tile=document.querySelector('[data-testid="open-page-'+id+'"] folio-thumbnail');
      const img=tile?.shadowRoot?.querySelector('img');
      return img?.complete && img.naturalWidth>0;
    },ids[n-1],{timeout:120000});
  };
  const pixels=async n=>{
    const data=await card(n).locator('folio-thumbnail img').evaluate(img=>{
      const c=document.createElement('canvas');
      c.width=img.naturalWidth; c.height=img.naturalHeight;
      const ctx=c.getContext('2d');
      ctx.drawImage(img,0,0);
      const pixel=(x,y)=>Array.from(ctx.getImageData(x,y,1,1).data);
      return {label:pixel(12,12),high:pixel(40,56),low:pixel(96,144),stamp:img.dataset.presentation};
    });
    assert.equal(data.stamp,(await state()).thumbnailSession);
    assert.equal(data.label[0],n,'Wrong PDF source under ink on page '+n);
    const ink=marks.get(n);
    const white=[255,255,255,255], rgb=ink?[(ink>>16)&255,(ink>>8)&255,ink&255,255]:white;
    assert.deepEqual(data.high,n<50?rgb:white,'Incorrect high mark on '+n);
    assert.deepEqual(data.low,n>=50?rgb:white,'Incorrect low mark on '+n);
  };
  const open=async ()=>{
    await get('pages').click();
    await list.waitFor();
    assert.equal(await list.locator('button').count(),100);
  };
  const close=async ()=>{
    await get('pages').click();
    await list.waitFor({state:'detached'});
    await mounted();
  };
  if(mode==='schedule-time') {
    const times={2:[],99:[]}, bad=[];
    for(let sample=0;sample<3;sample++) {
      for(const n of [2,99]) {
        await position(n);
        const before=inventory(), count=(await log()).starts.length;
        const t=performance.now();
        await open();
        await image(n);
        const ms=Math.round(performance.now()-t);
        times[n].push(ms);
        const seen=await starts(count), window=await visible();
        assert(window.includes(n) && await card(n).isDisabled(),'Initial scroll missed selection '+n);
        await pixels(n);
        const prior=seen.slice(0,seen.indexOf(n));
        const outside=prior.filter(x=>!window.includes(x));
        if(seen[0]!==n || outside.length) bad.push({n,outside:outside.length,first:seen[0]});
        console.log('sample '+(sample+1)+' page '+n+' '+ms+'ms earlier '+prior.length+' offscreen '+outside.length);
        if(sample===0) await shot('selected-'+n);
        await close();
        assert.deepEqual(inventory(),before);
      }
    }
    await quiet();
    console.log('active preview medians ms, page 2 '+median(times[2])+', page 99 '+median(times[99]));
    assert.deepEqual(content(),saved);
    assert.deepEqual(bad,[],'Active preview waited behind another page');
    console.log('PASS active first, matched 2 and 99, no offscreen starts before active, unchanged archives '+digest(saved));
    return;
  }

  const poll=async (check,message)=>{
    const limit=performance.now()+10000;
    while(performance.now()<limit) {
      const result=await check();
      if(result) return result;
      await page.waitForTimeout(25);
    }
    assert.fail(message);
  };
  if(mode==='schedule-switch') {
    assert.equal(first.active,ids[97],'Reopened the wrong PDF sheet');
    const count=(await log('hold')).starts.length;
    let other;
    try {
      await open();
      await poll(async()=>(await log()).waiting,'No held PDF raster');
      const library=await shelf();
      const entry=library.items.find(i=>i.kind==='notebook' && i.id!==book);
      await get('library-open-'+entry.id).click();
      other=await mounted();
      assert(!other.fixedPages && other.book===entry.id && other.pages.length===1);
      await get('pages').click();
      await get('open-page-'+other.active).waitFor();
      const held=await log();
      assert(held.waiting && held.running===1);
      assert.deepEqual(held.starts.slice(count),[first.active]);
    } finally { await log('resume'); }
    await get('open-page-'+other.active).locator('folio-thumbnail img').waitFor();
    assert.deepEqual((await log()).starts.slice(count),[first.active,other.active]);
    assert.deepEqual((await send({fixture:'inspect'})).drawing,[]);
    await close();
    assert.deepEqual(content(),saved);
    console.log('PASS held PDF → Library → ordinary notebook, only the new page started after departure, hashes unchanged');
    // A canceled draw can still have a subprocess writing its final PNG.
    // The test-only teardown must wait for it before ending the Swift host.
    try {
      await log('hold');
      await get('pages').click();
      await poll(async()=>(await log()).waiting,'No in-flight raster at shutdown');
      await close();
      assert((await log()).waiting);
    } finally { await log('resume'); }
    assert((await send({fixture:'closeTiles'})).ok);
    assert.equal((await log()).running,0,'The host retired with a live raster');
    console.log('PASS Linux test host waits for the canceled raster before closing its pipe');
    return;
  }
  assert.equal(mode,'schedule-stress');
  const port=async (end=false,columns=6)=>{
    return poll(async()=>{
      const dim=await list.evaluate(el=>({top:el.scrollTop,height:el.clientHeight,max:el.scrollHeight-el.clientHeight}));
      const props=requests.findLast(x=>x.fixture==='props')?.props;
      if(dim.max>0 && dim.top===(end?dim.max:0) &&
          Number(props?.gridTop)===dim.top && Number(props?.gridHeight)===dim.height &&
          Number(props?.gridColumns)===columns && props?.presentation===(await state()).thumbnailSession) return props;
    },'Exact did not supply the measured '+(end?'last':'first')+' window to the mounted writer');
  };
  const scroll=async end=>{
    await list.hover();
    await page.mouse.wheel(0,end?50000:-50000);
    return port(end);
  };
  const ready=async (from,active)=>{
    const window=await visible();
    assert(window.length>0 && window.length<100);
    const order=window.toSorted((a,b)=>Math.abs(a-active)-Math.abs(b-active) || a-b);
    await page.waitForFunction(expected=>[...document.querySelectorAll('folio-thumbnail')]
      .flatMap((view,i)=>{
        const img=view.shadowRoot?.querySelector('img');
        return img?.complete && img.naturalWidth>0?[i+1]:[];
      }).join(',')===expected.join(','),window,{timeout:30000});
    for(const n of window) await pixels(n);
    assert.deepEqual(await starts(from),order,'Wrong priority, repeat start, stale work or starvation');
    return order;
  };
  async function block(at) {
    const count=(await log('hold')).starts.length;
    await open();
    const measured=await port(at===99);
    await poll(async()=>(await log()).waiting,'No native draw began');
    assert.deepEqual(await starts(count),[at]);
    return {count,measured};
  }
  const unchanged=async (prior,before)=>{
    const s=await mounted();
    assert.equal(s.active,prior.active);
    assert.equal(s.visit,prior.visit);
    assert.equal(s.revision,prior.revision);
    assert.deepEqual(inventory(),before);
  };
  const active=await position(2), before=inventory();
  assert.deepEqual((await send({fixture:'inspect'})).drawing,[marks.get(2)]);
  // Defer the selected tile's real request while the other 99 enter the
  // host. Do not synthesize an image, an acknowledgement or a viewport.
  await page.evaluate(()=>{
    const deliver=window.folioFixture;
    window.folioFixture=message=>{
      if(message.fixture==='tile' && message.props.pageId===message.props.sourceId) {
        window.folioFixture=deliver;
        return new Promise((resolve,reject)=>{
          window.releaseTile=()=>deliver(message).then(resolve,reject);
        });
      }
      return deliver(message);
    };
  });
  await open();
  await port();
  await page.waitForFunction(()=>!!window.releaseTile);
  const firstCard=requests.findLast(x=>x.fixture==='tile' && x.props.pageId===ids[0]);
  assert.equal(Object.keys((await log()).bindings).length,99);
  // Reapplying identical props to an already-mounted neighbor waits on the
  // real slot. A missing current-card guard would have started page 1.
  const result=await send({fixture:'tile',number:firstCard.number,props:firstCard.props});
  assert.deepEqual(await starts(0),[],'Premature raster before active tile binding');
  assert(!result.png);
  await page.evaluate(()=>window.releaseTile());
  await image(2);
  await pixels(2);
  assert.equal((await starts(0))[0],2);
  await close();
  await quiet();
  await unchanged(active,before);
  console.log('PASS 99 mounted before the selected tile, zero premature starts, fresh page 2 first');

  let bindings,begin;
  try {
    const initial=await block(2);
    begin=initial.count;
    bindings=(await log()).bindings;
    assert.deepEqual(Object.keys(bindings).sort(),ids.toSorted());
    assert.equal(new Set(Object.values(bindings)).size,100);
    const last=await scroll(true);
    assert(Number(last.gridSequence)>Number(initial.measured.gridSequence));
    // Replay within this same writer. A delayed serial, wrong presentation
    // or wrong revision must not hide the newly visible bottom sheets.
    for(const props of [
      initial.measured,
      {...initial.measured,gridSequence:last.gridSequence},
      {...initial.measured,presentation:crypto.randomUUID(),gridSequence:'900001'},
      {...initial.measured,sourceRevision:'900002',gridSequence:'900002'}
    ]) await send({fixture:'props',props});
    assert((await log()).waiting);
    assert.deepEqual(await starts(begin),[2]);
  } finally { await log('resume'); }
  const bottom=await ready(begin+1,2);
  assert(bottom.includes(99) && !bottom.includes(2));
  await shot('scrolled-end');
  assert.deepEqual((await log()).bindings,bindings);
  const middle=(await log()).starts.length;
  await scroll(false);
  const top=await ready(middle,2);
  assert(top[0]===2 && top.includes(3) && !top.includes(99));
  await shot('scrolled-back');
  assert.deepEqual((await log()).bindings,bindings,'Scroll rebound a live tile');
  await close();
  await unchanged(active,before);
  console.log('PASS held page 2 → bottom → top, stale metrics refused, 100 stable bindings, painted in order '+bottom+' then '+top);

  // Depart before the first raster may publish. An old queue racing the
  // next open will show up before, or interleaved with, its real starts.
  const next=async (select,from,to)=>{
    const prior=await mounted(), files=inventory();
    let count;
    try {
      ({count}=await block(from));
      if(select) {
        await card(to).click();
        await list.waitFor({state:'detached'});
        assert.equal((await mounted()).active,ids[to-1]);
        assert.deepEqual((await send({fixture:'inspect'})).drawing,[marks.get(to)]);
      } else {
        await close();
        await unchanged(prior,files);
      }
      const held=await log();
      assert(held.waiting && held.running===1);
      assert.deepEqual(held.bindings,{});
    } finally { await log('resume'); }
    await quiet();
    assert.deepEqual(await starts(count),[from],'Already retired work started');
    if(!select) await position(to);
    await open();
    await port(true);
    const order=await ready(count+1,to);
    assert.equal(order[0],to);
    await close();
    await quiet();
    assert.deepEqual(content(),saved);
    console.log('PASS '+(select?'neighbor tap':'close')+' during draw, 0 further old starts, fresh '+to+' then '+order.slice(1));
  };
  await next(false,2,99);
  await next(true,99,98);
  const firstWindow=(await log()).starts.length;
  await open();
  await port(true);
  const wide=await ready(firstWindow,98);
  assert.equal(wide[0],98);
  await page.setViewportSize({width:390,height:812});
  await port(true,3);
  // At three columns page 98 is in the penultimate row. Its requested
  // position is at the scroll limit. Page 99 at six columns clamps to 1320.
  const narrow=await ready(firstWindow+wide.length,98);
  assert(narrow.includes(98) && narrow.includes(100) && narrow.length<wide.length);
  await shot('narrow');
  await close();
  await quiet();
  assert.deepEqual(content(),saved);
  assert.equal((await state()).active,ids[97]);
  console.log('PASS resized to three columns, actual clamped window '+narrow+'; 104 source/archive hashes unchanged '+digest(saved));
}
