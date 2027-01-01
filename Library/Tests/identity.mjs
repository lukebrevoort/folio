import assert from 'node:assert/strict';
import {join} from 'node:path';

// A disposable Library store with the same two-page Lecture.pdf as presentation.
export async function exercise(mode,{page,get,mounted,shelf,out,send,inventory,requests}) {
  const pages=get('pages'), bar=get('page-controls'), paper=get('folio-ink');
  const first=await mounted();
  const title='Field notes from the winter expedition';
  const width=async w=>{
    await page.setViewportSize({width:w,height:w===1032?1376:768});
    await page.emulateMedia({reducedMotion:w===320?'reduce':'no-preference'});
    await page.waitForFunction(()=>document.querySelector("folio-ink").shadowRoot.querySelector("canvas").width===innerWidth);
  };
  const verify=async (name,index,total,label)=>{
    const w=page.viewportSize().width;
    assert.equal(await pages.getAttribute('aria-label'),'Pages, Page '+index);
    assert.equal(await get('writer-book').count(),1);
    assert.equal(await get('writer-book').innerText(),name);
    assert.equal(await get('writer-position').innerText(),w<480?index+' / '+total:'Page '+index+' of '+total);
    const sample=await bar.evaluate(el=>{
      const button=el.querySelector('[data-testid=pages]');
      const title=el.querySelector('[data-testid=writer-book]');
      const position=el.querySelector('[data-testid=writer-position]');
      const rects=Array.from(el.querySelectorAll('button'),x=>x.getBoundingClientRect());
      return [document.getElementById(button.getAttribute('aria-describedby'))===title,
        title.getBoundingClientRect().width, position.getBoundingClientRect().right<=button.getBoundingClientRect().right,
        rects.every((r,i)=>r.width>=44 && r.height>=44 && r.right<=innerWidth && (!i || rects[i-1].right<=r.left))];
    });
    console.log(label,w,name,index,total,sample);
    assert(sample[0] && sample[1]>=36 && sample[2] && sample[3]);
    assert.equal((await paper.boundingBox()).y,124);
    await page.screenshot({path:join(out,label+'-'+w+'.png')});
  };
  await verify('My notebook',1,1,'original');
  await shelf();
  await get('notebook-action').click();
  await get('notebook-name').fill(title);
  await get('notebook-save').click();
  const live=await mounted();
  assert.notEqual(live.book,first.book);
  assert.equal(requests.filter(r=>r.destination==='createNotebook').length,1);
  for(const w of [320,390,480,720,1032]) {
    await width(w);
    await verify(title,1,1,'created');
  }
  assert((await send({fixture:'stroke',value:17,x:39,y:49})).ok);
  await mounted();
  assert((await send({fixture:'gesture',mode:'left'})).ok);
  const second=await mounted();
  assert.notEqual(second.active,live.active);
  const files=inventory();
  const zoom=await send({fixture:'viewport',zoom:2.5,x:110,y:245});
  assert.equal(zoom.scale,2.5);
  await verify(title,2,2,'zoom');
  await page.getByRole('button',{name:'Pages, Page 2',disabled:false}).press('Enter');
  await get('page-list').waitFor();
  assert.equal(await get('writer-position').count(),0);
  assert.equal(await get('page-position').innerText(),'Page 2 of 2');
  await page.keyboard.press('Escape');
  await get('page-list').waitFor({state:'detached'});
  assert(await pages.evaluate(el=>el===document.activeElement));
  await page.waitForFunction(()=>document.querySelector('folio-ink').shadowRoot.querySelector('canvas').height===innerHeight-124);
  assert.deepEqual(await send({fixture:'viewport'}),zoom);
  assert.deepEqual(inventory(),files);
  await shelf();
  await get('library-edit-'+live.book).click();
  await get('library-edit-title').fill('Fieldwork');
  await get('library-edit-save').click();
  await get('library-edit-title').waitFor({state:'detached'});
  await get('library-open-'+live.book).click();
  assert.equal((await mounted()).active,second.active);
  await verify('Fieldwork',2,2,'renamed');
  await width(320);
  await pages.tap();
  await get('open-page-'+live.active).tap();
  assert.equal((await mounted()).active,live.active);
  await verify('Fieldwork',1,2,'switched');
  assert.deepEqual(await send({fixture:'inspect'}),{drawing:[17],input:true});
  await shelf();
  await get('library-import-pdf').click();
  const pdf=await mounted();
  assert(pdf.fixedPages && pdf.pages.length===2);
  await verify('Lecture',1,2,'pdf');
  await width(1032);
  await pages.click();
  await page.waitForFunction(()=>{
    const tiles=[...document.querySelectorAll('folio-thumbnail')];
    return tiles.length===2 && tiles.every(t=>t.shadowRoot.querySelector('img')?.naturalWidth>0);
  });
  await get('open-page-'+pdf.pages[1].id).click();
  assert.equal((await mounted()).active,pdf.pages[1].id);
  await verify('Lecture',2,2,'pdf');
  await shelf();
  await get('library-open-'+first.book).click();
  assert.equal((await mounted()).active,first.active);
  await verify('My notebook',1,1,'returned');
}
