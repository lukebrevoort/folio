import assert from 'node:assert/strict';
import {join} from 'node:path';

export async function paste(mode,{page,get,send,mounted,inventory,out,requests}) {
  const width=Number(mode.split('-')[2]);
  await page.setViewportSize({width,height:width===320?768:1376});
  await page.emulateMedia({reducedMotion:mode.endsWith('reduce')?'reduce':'no-preference'});
  const live=await mounted(), id=live.active, blue=0x1e52ad;
  const input=get('lasso-input');
  const measure=async n=>{
    await page.waitForFunction(n=>+document.querySelector('folio-ink').shadowRoot.querySelector('canvas').dataset.ink===n,n);
    const s=await mounted();
    assert.equal(s.active,id);
    const {live:marks,saved}=await send({fixture:'geometry',page:id});
    assert.deepEqual(marks,saved);
    assert.equal(marks.length,n);
    const bands=await page.evaluate(()=>{
      const c=document.querySelector('folio-ink').shadowRoot.querySelector('canvas');
      const pixels=c.getContext('2d').getImageData(0,0,c.width,c.height).data;
      let prior=false,rows=0;
      for(let y=0;y<c.height;y++){
        let blue=false;
        for(let i=y*c.width*4;i<(y+1)*c.width*4;i+=4){
          if(pixels[i]===30 && pixels[i+1]===82 && pixels[i+2]===173){blue=true;break}
        }
        if(blue&&!prior)rows++;
        prior=blue;
      }
      return rows;
    });
    console.log('strokes',n,'bands',bands,'status',await get('lasso-count').allInnerTexts());
    return {marks,bands,s};
  };
  for(const y of [90,110]){
    assert((await send({fixture:'stroke',value:blue,x:60,y,width:80})).ok);
    await mounted();
  }
  await get('lasso').click();
  await input.waitFor();
  const {x,y}=await input.boundingBox();
  await page.mouse.move(x+40,y+70);
  await page.mouse.down();
  for(const [a,b] of [[164,70],[164,136],[40,136],[40,70]])await page.mouse.move(x+a,y+b);
  await page.mouse.up();
  const count=get('lasso-count');
  assert.equal(await count.innerText(),'2 selected');
  const files=inventory();
  await get('lasso-copy').click();
  await page.locator('[data-testid=lasso-paste]:enabled').waitFor();
  assert.deepEqual(inventory(),files);
  let last=await measure(2);
  const history=[last];
  for(let i=1;i<=3;i++){
    const action=page.locator('[data-testid=lasso-paste]:enabled');
    if(i===2)await action.press('Enter');
    else await action.click();
    const next=await measure(2+i*2);
    assert.deepEqual(next.marks.slice(0,-2),last.marks);
    assert.equal(next.s.selection.count,2);
    const [a,b]=next.marks.slice(-2);
    assert.deepEqual(b,[blue,a[1],a[2]+20,80,4]);
    assert.deepEqual([next.s.selection.left,next.s.selection.top],[a[1]-8,a[2]-8]);
    history.push(next);
    last=next;
  }
  await page.screenshot({path:join(out,'pasted.png')});
  assert.equal(requests.filter(r=>r.op==='lasso'&&r.action==='paste').length,3);
  assert.deepEqual(history.map(h=>h.bands),[2,4,6,8]);
  assert.equal(await count.innerText(),'Pasted · 2 selected');
  // The latest group can start a drag. Cancelling must not add an edit
  // or leave the announcement on a selection that no longer exists.
  const beforeCancel=inventory();
  const [,left,top]=last.marks.at(-2);
  await input.evaluate(el=>el.addEventListener('pointerdown',e=>window.pastePointer=e.pointerId,{once:true}));
  await page.mouse.move(x+left+10,y+top+2);
  await page.mouse.down();
  await page.mouse.move(x+left+20,y+top+12);
  assert.equal(await count.innerText(),'2 selected');
  await input.evaluate(el=>el.dispatchEvent(new PointerEvent('pointercancel',
    {bubbles:true,pointerType:'mouse',pointerId:window.pastePointer,isPrimary:true,buttons:0})));
  await page.mouse.up();
  await count.waitFor({state:'detached'});
  assert.deepEqual(inventory(),beforeCancel);
  assert.equal(requests.filter(r=>r.op==='lasso'&&r.action==='move').length,0);
  await get('undo').click();
  assert.deepEqual((await measure(6)).marks,history[2].marks);
  assert.equal(await count.count(),0);
  await get('redo').click();
  assert.deepEqual((await measure(8)).marks,last.marks);
  assert.equal(await count.count(),0);
}
