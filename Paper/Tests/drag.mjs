// Mounted Exact app. Numeric mark rectangles and a Linux overlay, no PDF background pixels.
import assert from 'node:assert/strict';
import {readFileSync,writeFileSync} from 'node:fs';
import {join} from 'node:path';

export async function drag(mode,{page,get,send,state,mounted,shelf,inventory,out,requests}) {
  const kind=mode.split('-')[2], cold=mode.endsWith('-cold');
  const record=join(out,'drop.json'), pdf=kind!=='ordinary';
  const shot=name=>page.screenshot({path:join(out,name+'.png')});
  const open=async()=>{await get('pages').click(); await get('page-list').waitFor()};
  const jump=async id=>{
    await open(); await get('open-page-'+id).click();
    await get('page-list').waitFor({state:'detached'});
    assert.equal((await mounted()).active,id);
  };
  const stroke=async(value,x,y,width)=>{
    assert((await send({fixture:'stroke',value,x,y,width})).ok);
    await mounted();
  };
  await mounted();
  if(mode.endsWith('-seed')) {
    if(kind==='fixed'){
      await shelf();await get('library-import-pdf').click();
      assert((await mounted()).fixedPages);
    }else{
      if(pdf){
        await shelf();await get('notebook-action').click();
        await get('notebook-name').fill('Fieldwork');await get('notebook-save').click();
        const opened = await mounted();
        await shelf();
        const book=(await state()).shelf.items.find(b=>b.title==='Fieldwork');
        assert.equal(opened.book,book.id);
        await get('library-open-'+book.id).click();await mounted();
      }
      const origin=(await state()).active;
      assert((await send({fixture:'gesture',mode:'left'})).ok);
      assert.equal((await mounted()).pages.length,2);
      await stroke(0x317158,80,80,24);
      await jump(origin);
      if(pdf){
        await open();await get('insert-pdf').click();await get('insert-'+kind).click();
        await get('page-list').waitFor({state:'detached'});
        const s=await mounted();
        assert.equal(s.pages.length,4);
        await jump(s.pages[kind==='after'?1:2].id);
      }
    }
    if(kind==='fixed'){
      const s=await mounted();
      await jump(s.pages[1].id);await stroke(0x317158,80,80,24);await jump(s.active);
    }
    await stroke(0x1e52ad,48,56,32);
    await stroke(0x1e52ad,48,72,24);
    await stroke(0xad3946,48,112,36);
    assert.equal((await mounted()).visibleStrokeCount,3);
    return;
  }
  const live=await mounted();
  assert.equal(live.pdfSheet,pdf);
  const before=inventory(), key=Object.keys(before).find(p=>p.endsWith('/'+live.active+'.folio-page'));
  assert(key && Object.keys(before).some(p=>p!==key && p.endsWith('.folio-page')));
  const knob=pdf?{fixture:'render',scale:3.75}:{fixture:'paperFrame',scale:3.75,x:0,y:0};
  const render=await send(knob);
  assert.equal(render.scale,3.75);
  if(pdf)assert(render.visible);
  await page.evaluate(()=>window.dispatchEvent(new Event('fixture-writing')));
  // Inspect the visible canvas backing pixels, independently of the selection SVG.
  const check=async(dx,dy)=>{
    await page.waitForFunction(([dx,dy])=>{
      const c=document.querySelector('folio-ink')?.shadowRoot?.querySelector('canvas');
      if(!c || c.dataset.scale!=='3.75' || c.width!==c.clientWidth || c.height!==c.clientHeight)return false;
      const data=c.getContext('2d').getImageData(0,0,c.width,c.height).data;
      let blue=0,red=0;
      for(let i=0;i<data.length;i+=4){
        const x=(i/4)%c.width,y=Math.floor(i/4/c.width);
        const rgb=data[i]*65536+data[i+1]*256+data[i+2];
        if(rgb===0x1e52ad){
          if(x<180+dx || !((y>=210+dy && y<225+dy && x<300+dx) ||
            (y>=270+dy && y<285+dy && x<270+dx)))return false;
          blue++;
        }
        if(rgb===0xad3946){
          if(x<180||x>=315||y<420||y>=435)return false;
          red++;
        }
      }
      return blue===3150 && red===2025;
    },[dx,dy]);
  };
  if(cold){
    const saved=JSON.parse(readFileSync(record));
    assert.deepEqual([live.book,live.active,live.revision],[saved.book,saved.active,saved.revision]);
    assert.deepEqual(inventory(),saved.files);
    await check(90,30);
    await shot('cold');
    console.log('PASS',kind,'cold saved pixel positions and all archives');
    return;
  }
  await check(0,0);
  await get('lasso').click();
  const input=get('lasso-input');
  await input.waitFor();
  await page.evaluate(()=>document.addEventListener('pointerdown',e=>window.lastPointer=e.pointerId,true));
  const {x,y}=await input.boundingBox();
  const point=(a,b)=>page.mouse.move(x+a,y+b,{steps:3});
  const moves=()=>requests.filter(r=>r.op==='lasso' && r.action==='move').length;
  for(const action of ['cancel','drop']){
    await point(152,180);await page.mouse.down();
    for(const [a,b] of [[334,180],[334,315],[152,315],[152,180]])await point(a,b);
    await page.mouse.up();await get('lasso-count').waitFor();
    await page.waitForFunction(()=>document.querySelector('[data-testid="lasso-cut"]:enabled'));
    assert.equal((await state()).selection.count,2);
    await point(204,216);await page.mouse.down();
    for(let i=0;i<=6;i++){
      if(i)await point(204+i*15,216+i*5);
      await check(i*15,i*5);
      await shot(action+i);
      assert.equal((await state()).revision,live.revision);
      assert.deepEqual(inventory(),before);
      assert.equal(moves(),0);
    }
    if(action==='cancel'){
      await input.evaluate(el=>el.dispatchEvent(new PointerEvent('pointercancel',
        {bubbles:true,pointerType:'mouse',pointerId:window.lastPointer,isPrimary:true,buttons:0})));
      await page.mouse.up();await get('lasso-count').waitFor({state:'detached'});
      await check(0,0);await shot('restored');
      assert.equal(moves(),0);
      assert.deepEqual(inventory(),before);
    }else{
      await page.mouse.up();
      await page.waitForFunction(()=>document.querySelector('[data-testid="lasso-cut"]:enabled'));
      const end=await mounted();
      assert.equal(+end.revision,+live.revision+1);
      assert.equal(moves(),1);
      await check(90,30);await shot('released');
      const files=inventory();
      assert.deepEqual(Object.keys(files).sort(),Object.keys(before).sort());
      assert.deepEqual(Object.keys(files).filter(p=>before[p]!==files[p]),[key]);
      writeFileSync(record,JSON.stringify({book:end.book,active:end.active,revision:end.revision,files}));
    }
  }
  console.log('PASS',kind,'six held positions each, cancel, single drop and neighbor isolation at 3.75x');
}
