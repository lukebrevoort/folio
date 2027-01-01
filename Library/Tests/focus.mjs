import assert from 'node:assert/strict';
import {join} from 'node:path';

export async function exercise(mode,{page,get,mounted,send,inventory,out,requests}) {
  const width=Number(mode.split('-')[1]);
  const reducedMotion=mode.endsWith('reduce')?'reduce':'no-preference';
  await page.emulateMedia({reducedMotion});
  const first=await mounted();
  const pages=get('pages'), list=get('page-list');
  const focused=()=>page.evaluate(()=>document.activeElement.dataset.testid || document.activeElement.tagName);
  const frame=()=>page.evaluate(()=>new Promise(resolve=>requestAnimationFrame(()=>requestAnimationFrame(()=>resolve(true)))));
  const mark=async (value)=>assert((await send({fixture:'stroke',value,x:39,y:49})).ok);
  await mark(17);
  await mounted();
  assert((await send({fixture:'gesture',mode:'left'})).ok);
  const current=await mounted();
  assert.notEqual(first.active,current.active);
  await mark(42);
  await mounted();
  const files=inventory(), active='open-page-'+current.active;

  await page.setViewportSize({width,height:768});
  await page.waitForFunction(()=>{
    const ink=document.querySelector('folio-ink');
    const canvas=ink?.shadowRoot?.querySelector('canvas');
    return canvas?.width===innerWidth && canvas.height===ink.clientHeight;
  });
  const trigger=page.getByRole('button',{name:/^Pages/,disabled:false});
  await frame();
  const fullHeight=await get('folio-ink').evaluate(el=>el.clientHeight);
  // A mounted writer may still be resizing after the tray detaches. Wait
  // for the full paper to publish before resolving the enabled trigger.
  // Share the original locator deadline and issue exactly one key press.
  const reopen=async key=>{
    const deadline=performance.now()+6000;
    await page.waitForFunction(height=>{
      const canvas=document.querySelector('folio-ink')?.shadowRoot?.querySelector('canvas');
      return canvas?.height===height && !!canvas.dataset.painted;
    },fullHeight);
    const timeout=deadline-performance.now();
    assert(timeout>0,'Paper did not publish before the key deadline');
    await trigger.press(key,{timeout});
  };
  const start=requests.length;
  let entered=0,restored=0;
  for(let i=0;i<10;i++) {
    await trigger.press('Enter');
    await list.waitFor();
    await frame();
    if(await focused()===active) entered++;
    if(!i) {
      await page.waitForFunction(()=>{
        const cards=[...document.querySelectorAll('folio-thumbnail')];
        return cards.length===2 && cards.every(c=>c.shadowRoot?.querySelector('img')?.naturalWidth>0) &&
          !document.getAnimations().some(a=>a.playState==='running');
      });
      await page.screenshot({path:join(out,'tile-'+width+'-'+reducedMotion+'.png')});
    }
    await page.keyboard.press('Escape');
    await frame();
    if(!await list.count() && await focused()==='pages') restored++;
    if(!i) await page.screenshot({path:join(out,'escape-'+width+'-'+reducedMotion+'.png')});
    if(await list.count()) await pages.click();
    await list.waitFor({state:'detached'});
  }
  // Keep all ten cycles and the remaining actions on the original request
  // ledger. Observe actual native frame requests without polling the writer.
  const frames=requests.slice(start).filter(r=>r.fixture==='paperFrame');
  const heights=new Set(frames.map(r=>r.height).filter(h=>h!==fullHeight));
  console.log(width,reducedMotion,{entered,restored,fullHeight,heights:[...heights]});

  await pages.tap();
  await list.waitFor();
  await frame();
  assert.notEqual(await focused(),active);
  await pages.click();
  await list.waitFor({state:'detached'});
  assert.equal((await mounted()).active,current.active);
  assert.deepEqual(await send({fixture:'inspect'}),{drawing:[42],input:true});
  assert.deepEqual(inventory(),files);
  await reopen('Space');
  await list.waitFor();
  await frame();
  assert(await get(active).isDisabled());
  assert.deepEqual([entered,restored],[10,10]);
  assert.equal(await focused(),active);
  await page.keyboard.press('Enter');
  assert(await list.isVisible());
  await page.keyboard.press('Shift+Tab');
  assert.equal(await focused(),'open-page-'+first.active);
  await page.keyboard.press('Escape');
  await list.waitFor({state:'detached'});
  assert.equal(await focused(),'pages');
  await reopen('Enter');
  await list.waitFor();
  await frame();
  await page.locator('[data-testid="open-page-'+first.active+'"]:enabled').press('Enter');
  await list.waitFor({state:'detached'});
  assert.equal((await mounted()).active,first.active);
  assert.notEqual(await focused(),'pages');
  assert.deepEqual(await send({fixture:'inspect'}),{drawing:[17],input:true});
  await get('return-library').click();
  await get('notebook-action').press('Enter');
  const name=get('notebook-name');
  await name.fill('Keep this');
  await name.press('Escape');
  assert.equal(await name.inputValue(),'Keep this');
  await name.fill('');
  await name.dispatchEvent('keydown',{key:'Escape',isComposing:true});
  assert.equal(await focused(),'notebook-name');
  await name.press('Escape');
  await frame();
  console.log('empty Escape',await focused());
  assert.equal(await focused(),'notebook-action');
  for(let i=1;i<10;i++) {
    await page.keyboard.press('Enter');
    await name.waitFor();
    assert.equal(await focused(),'notebook-name');
    await page.keyboard.press('Escape');
    await name.waitFor({state:'detached'});
    assert.equal(await focused(),'notebook-action');
  }
  assert.equal(heights.size,1,'Pages resized the paper again after presenting the tray');
  assert([...heights][0]>0 && [...heights][0]<fullHeight);
  assert.deepEqual(Object.entries(inventory()).filter(([key])=>key.endsWith('.folio-page')),
    Object.entries(files).filter(([key])=>key.endsWith('.folio-page')));
}
