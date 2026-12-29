// Actual toolbar and Swift writer. Verify ink pixels independently of the PDF clip.
import assert from 'node:assert/strict';
import {coldPaint} from './cold.mjs';
import {currentThumbnails} from '../../Thumbnails/Tests/primary.mjs';
import {join} from 'node:path';
import {renameSync,writeFileSync} from 'node:fs';

export async function fit(mode,{page,get,send,state,mounted,inventory,out,requests}) {
  if(mode==='paper-fit-compact') {
    await mounted();
    await page.setViewportSize({width:320,height:700});
    await page.evaluate(()=>document.documentElement.style.fontSize='24px');
    await page.waitForFunction(()=>document.querySelector('folio-ink')?.clientWidth===320);
    assert((await send({fixture:'drawingPolicy'})).ok);
    await get('new-page').waitFor();
    const position=await get('fit-page').boundingBox();
    const root=join(out,'store'),live=join(root,'folio-pages'),away=join(root,'offline');
    renameSync(live,away);
    try {
      writeFileSync(live,'synthetic obstruction',{flag:'wx'});
      assert((await send({fixture:'stroke',value:17})).ok);
      await get('retry-save').waitFor();
      assert(await get('fit-page').isDisabled());
      assert.deepEqual(await get('fit-page').boundingBox(),position);
      let right=0;
      for(const name of ['return-library','pages','new-page','retry-save','fit-page','undo','redo']){
        const box=await get(name).boundingBox();
        assert(box.x>=right && box.width>=44 && box.height>=44,name);
        right=box.x+box.width;
      }
      assert(right<=320);
    } finally {
      renameSync(live,join(root,'obstruction'));
      renameSync(away,live);
    }
    await get('retry-save').click();
    await mounted();
    assert.deepEqual(await get('fit-page').boundingBox(),position);
    console.log('PASS stable 320 header, failed save, Retry and Fit');
    return;
  }
  const rotated=mode.endsWith('-rotated'), tray=mode.endsWith('-tray');
  if(!rotated && !tray) {
    const deadline=performance.now()+6000, original=inventory();
    const initial=await mounted();
    const scale=initial.pdfSheet ? 644/380 : 1;
    const extent=initial.pdfSheet ? [280*scale,380*scale] : [1024,644];
    const fit={min:scale,max:8*scale,scale,extent,offset:[(extent[0]-1024)/2,0]};
    await coldPaint({page,state,send},initial,fit,[
      [64,58,0x1e52ad],[60,74,0x1e52ad],[66,114,0xad3946]
    ],deadline);
    assert.deepEqual(inventory(),original);
    console.log('PASS measured cold paint',mode);
  }
  if(rotated) {
    const s=await mounted(), i=s.pages.findIndex(p=>p.id===s.active);
    await get('pages').click();
    await currentThumbnails(page,state,s.pages.length);
    await get('open-page-'+s.pages[i+1].id).click();
    await get('page-list').waitFor({state:'detached'});
    await mounted();
    assert((await send({fixture:'stroke',value:0x1e52ad,x:48,y:56,width:32})).ok);
    await mounted();
  }
  const live=await mounted(), files=inventory();
  const vp=fields=>send({fixture:'viewport',...fields});
  const button=get('fit-page');
  const enabled=()=>page.locator('[data-testid="fit-page"]:enabled').waitFor();
  const pixels=async frame=>{
    await page.waitForFunction(({scale,offset,rotated})=>{
      const c=document.querySelector('folio-ink')?.shadowRoot?.querySelector('canvas');
      if(!c || +c.dataset.scale!==scale || c.width!==c.clientWidth || c.height!==c.clientHeight)return false;
      const ctx=c.getContext('2d');
      return [[64,58,30,82,173],...(rotated?[]:[[60,74,30,82,173],[66,114,173,57,70]])]
        .every(([x,y,r,g,b])=>{
          const p=ctx.getImageData(Math.floor(x*scale-offset[0]),Math.floor(y*scale-offset[1]),1,1).data;
          return p[0]===r && p[1]===g && p[2]===b;
        });
    },{...frame,rotated});
  };
  for(const [width,height,key] of [[390,844,'Enter'],[768,1024,'Space'],[1024,768,'click']]){
    await page.setViewportSize({width,height});
    await page.emulateMedia({colorScheme:width===390?'dark':'light'});
    await page.evaluate(size=>document.documentElement.style.fontSize=size,width===390?'24px':'16px');
    await page.waitForFunction(w=>{
      const el=document.querySelector('folio-ink'),c=el?.shadowRoot?.querySelector('canvas');
      return el?.clientWidth===w && c?.width===w && c.height===el.clientHeight && +c.dataset.ink>0;
    },width);
    await mounted();
    const start=await vp();
    const box=await get('folio-ink').boundingBox();
    const [w,h]=live.pdfSheet ? (rotated?[420,310]:[280,380]) : [box.width,box.height];
    const scale=Math.min(box.width/w,box.height/h);
    assert(Math.abs(start.min-scale)<1e-6);
    if(!tray) {
      assert.equal(start.scale,start.min);
      assert(await button.isDisabled());
      assert.equal(await page.getByRole('button',{name:'Fit page',exact:true}).count(),1);
    }
    const bounds=await button.boundingBox();
    assert(bounds.width>=44 && bounds.height>=44 && bounds.x>=0 && bounds.x+bounds.width<=width);
    const before=await vp({zoom:2.5,x:21,y:32});
    await state();
    await enabled();
    await pixels(before);
    assert.deepEqual(await button.boundingBox(),bounds);
    if(tray) {
      // Seeing a resized surface does not imply that the writing refresh
      // has completed. Deliver one Enter only to a live, focused control.
      const toggle=async()=>{
        const pages=page.locator('[data-testid="pages"]:enabled');
        await pages.focus();
        await page.locator('[data-testid="pages"]:enabled:focus').waitFor();
        await page.keyboard.press('Enter');
      };
      await toggle();
      await get('page-list').waitFor();
      await page.waitForFunction(h=>document.querySelector('folio-ink').shadowRoot.querySelector('canvas').height<h,box.height);
      await currentThumbnails(page,state,live.pages.length);
      assert(await button.isDisabled());
      await toggle();
      await get('page-list').waitFor({state:'detached'});
      await page.waitForFunction(h=>document.querySelector('folio-ink').shadowRoot.querySelector('canvas').height===h,box.height);
      await mounted();
      const after=await vp();
      assert(Math.abs(after.scale-before.scale)<1e-6);
      assert(after.offset.every((v,i)=>Math.abs(v-before.offset[i])<0.5),JSON.stringify(after));
      await pixels(before);
    } else {
      if(width===390){
        const count=()=>requests.filter(r=>r.op==='fitPage').length;
        const n=count();
        assert((await send({fixture:'holdCanvas'})).ok);
        const prior=await send({op:'state',fitPage:true});
        const held=await button.elementHandle();
        await page.mouse.move(bounds.x+16,bounds.y+16);
        await page.mouse.down();
        await vp({x:22,y:32});
        const fresh=await send({op:'state',fitPage:true});
        assert(fresh.fitTicket && prior.fitTicket && fresh.fitTicket!==prior.fitTicket);
        const stale={op:'fitPage',ticket:prior.fitTicket,book:live.book,page:live.active,
          visit:live.visit,revision:live.revision};
        // Await the keyed replacement, not the old still-enabled button.
        await page.waitForFunction(el=>!el.isConnected,held);
        await enabled();
        await page.mouse.up();
        await page.waitForTimeout(100);
        assert.equal(count(),n);
        assert.equal((await send(stale)).ok,false);
        assert.equal((await vp()).offset[0],22);
      }
      if(key==='click')await button.click();
      else {
        await get('pages').focus();
        await page.keyboard.press('Tab');
        assert(await button.evaluate(el=>el===document.activeElement));
        await page.keyboard.press(key);
      }
      await page.locator('[data-testid="fit-page"]:disabled').waitFor();
      const packet=requests.findLast(r=>r.op==='fitPage');
      assert(packet);
      assert.equal((await send(packet)).ok,false);
      assert((await send({fixture:'inputOwners'})).same);
      const after=await vp();
      // Center-preserving resize can leave a positive subpixel remainder.
      // Fit itself must return the reset offset, including exact zero.
      for(const field of ['min','max','scale','extent'])assert.deepEqual(after[field],start[field]);
      assert.deepEqual(after.offset,[Math.min(0,(w*scale-box.width)/2),Math.min(0,(h*scale-box.height)/2)]);
      assert(after.offset.every((v,i)=>Math.abs(v-start.offset[i])<=0.5));
      assert(Math.abs(after.extent[0]-w*scale)<0.5 && Math.abs(after.extent[1]-h*scale)<0.5);
      await pixels(after);
    }
    const current=await mounted();
    for(const field of ['book','visit','active','revision','canUndo','canRedo','visibleStrokeCount'])
      assert.equal(current[field],live[field]);
    assert.deepEqual(inventory(),files);
    await page.screenshot({path:join(out,mode+'-'+width+'.png')});
    console.log('PASS',mode,width,tray?'Pages round trip':key,scale);
  }
}
