// Hold the real reply after the Swift edit. A press started while locked
// cannot turn into a resize or a selection when the new ticket arrives.
import assert from 'node:assert/strict';

export async function check({page,get,mounted,send,inventory,requests}) {
  const id=(await mounted()).active, blue=0x1e52ad;
  for(const y of [90,110]) {
    assert((await send({fixture:'stroke',value:blue,x:60,y,width:80})).ok);
    await mounted();
  }
  await get('lasso').click();
  const input=get('lasso-input'), count=get('lasso-count');
  const ready=()=>page.locator('[data-testid=lasso-input][aria-disabled=false]').waitFor();
  await ready();
  const {x,y}=await input.boundingBox();
  const point=(a,b)=>page.mouse.move(x+a,y+b);
  const down=async(a,b)=>{await point(a,b);await page.mouse.down()};
  const select=async(a,b)=>{
    await down(a,b);
    for(const [dx,dy] of [[124,0],[124,66],[0,66],[0,0]])await point(a+dx,b+dy);
    await page.mouse.up();
    await count.waitFor();
    assert.equal(await count.innerText(),'2 selected');
  };
  const geometry=async(revision,left,top,width,height)=>{
    const r=await send({fixture:'geometry',page:id});
    assert.equal(+r.revision,revision);
    assert.deepEqual(r.saved,r.live);
    assert.deepEqual(r.saved,[[blue,left,top,width,height],[blue,left,top+5*height,width,height]]);
  };
  const hold=op=>page.evaluate(op=>{
    const original=window.folioFixture;
    window.folioFixture=async request=>{
      if(request.op!==op)return original(request);
      window.folioFixture=original;
      const reply=await original(request);
      await new Promise(resolve=>{window.releaseEdit=resolve});
      return reply;
    };
  },op);
  const interrupt=async(a,b)=>{
    await page.waitForFunction(()=>!!window.releaseEdit);
    await get('lasso-paused').waitFor();
    assert.equal(await input.getAttribute('aria-disabled'),'true');
    const files=inventory(), start=requests.length;
    await down(a,b);
    await page.evaluate(()=>{window.releaseEdit();delete window.releaseEdit});
    await ready();
    await point(a+40,b+12);
    await page.mouse.up();
    await mounted();
    assert.deepEqual(inventory(),files);
    assert(!requests.slice(start).some(r=>r.op==='lasso'));
  };
  await select(40,70);
  await hold('lasso');
  await down(100,100);
  await point(240,180);
  await page.mouse.up();
  await interrupt(288,202);
  await geometry(3,200,170,80,4);
  await down(288,202);
  await point(328,214);
  await page.mouse.up();
  await ready();
  await geometry(4,200,170,120,6);
  await hold('undo');
  await get('undo').click();
  await interrupt(175,145);
  await geometry(5,200,170,80,4);
  await select(175,145);
  await geometry(5,200,170,80,4);
  console.log('PASS paused Move and Undo refused held input, fresh corner and selection accepted once');
}
