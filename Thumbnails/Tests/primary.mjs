// Primary app, real production writer and file-backed records. The Linux host
// supplies numeric RGB marks instead of PencilKit and a test-only rasterizer.
import assert from 'node:assert/strict';
import {join} from 'node:path';
import {readFileSync, writeFileSync} from 'node:fs';

// The tray changes the actual writing height. An already-decoded image
// from the pre-layout presentation is insufficient after that resize.
export async function currentThumbnails(page,state,count) {
  await page.waitForFunction(()=>{
    const view=document.querySelector('folio-ink');
    const c=view?.shadowRoot?.querySelector('canvas');
    return c && c.width===view.clientWidth && c.height===view.clientHeight;
  });
  const {thumbnailSession}=await state();
  assert(thumbnailSession,'No committed thumbnail presentation');
  await page.waitForFunction(({count,stamp})=>{
    const images=[...document.querySelectorAll('folio-thumbnail')].map(el=>el.shadowRoot?.querySelector('img'));
    return images.length===count && images.every(img=>img?.complete && img.naturalWidth>0 &&
      img.dataset.presentation===stamp);
  },{count,stamp:thumbnailSession});
}

export const readThumbnail=img=>img.evaluate(el=>{
  const canvas=document.createElement('canvas');
  canvas.width=el.naturalWidth;
  canvas.height=el.naturalHeight;
  const ctx=canvas.getContext('2d');
  ctx.drawImage(el,0,0);
  const {data,width,height}=ctx.getImageData(0,0,canvas.width,canvas.height);
  const colors=new Set();
  for(let i=0;i<data.length;i+=4){
    const rgb=data[i]*65536+data[i+1]*256+data[i+2];
    if(rgb===0xffffff) continue;
    const x=i/4%width,y=Math.floor(i/4/width);
    colors.add(rgb+' '+(x<width/2?'left':'right')+' '+(y<height/2?'high':'low'));
  }
  return {colors:[...colors].sort(),png:el.src.split(',')[1]};
});

export async function exercise(mode, host) {
  const {page,get,send,state,mounted,shelf,requests,inventory,out} = host;
  const blue=0x1e52ad, red=0xb12828;
  const record=join(out,'organizer.json');
  const card=id=>get('open-page-'+id);
  const img=id=>card(id).locator('folio-thumbnail img');
  const expectInk=async (id,color)=>{
    const live=await mounted();
    assert.equal(live.active,id);
    assert.deepEqual(await send({fixture:'inspect'}),{drawing:color ? Array(9).fill(color) : [],input:true});
    return live;
  };
  const choose=async (id,color)=>{
    const box=await img(id).boundingBox();
    assert(box && box.width>=30 && box.height>=36);
    // The thumbnail must not intercept its parent button.
    await page.mouse.click(box.x+box.width/2,box.y+box.height/2);
    await get('page-list').waitFor({state:'detached'});
    return expectInk(id,color);
  };
  const capture=async label=>page.screenshot({path:join(out,'organizer-'+label+'.png')});
  const pixels=id=>readThumbnail(img(id));
  // Read the composited screenshot as well as the underlying PNG. A hidden,
  // occluded or accidentally transparent preview must not pass this check.
  const visible=async (shot,pages)=>{
    const boxes=await Promise.all(pages.map(p=>img(p.id).boundingBox()));
    const result=await page.evaluate(async ({png,boxes})=>{
      const frame=new Image();
      frame.src='data:image/png;base64,'+png;
      await frame.decode();
      const canvas=document.createElement('canvas');
      canvas.width=frame.width;
      canvas.height=frame.height;
      const ctx=canvas.getContext('2d');
      ctx.drawImage(frame,0,0);
      return boxes.map(({x,y,width,height})=>{
        const {data}=ctx.getImageData(Math.round(x),Math.round(y),width,height);
        const colors=new Set();
        for(let i=0;i<data.length;i+=4){
          const [r,g,b]=[data[i],data[i+1],data[i+2]];
          const hue=b-r>50 && b-g>25 ? 'blue' : r-b>65 && r-g>65 ? 'red' : '';
          if(hue) colors.add(hue+' '+(i/4%width<width/2?'left':'right')+' '+(i/4/width<height/2?'high':'low'));
        }
        return [...colors].sort();
      });
    },{png:shot.toString('base64'),boxes});
    assert.deepEqual(result,[['blue left high'],['red right low'],[]],'Incorrect pixels in the visible page cards');
  };
  const open=async label=>{
    const prior=await state(), before=inventory();
    await get('pages').click();
    await get('page-list').waitFor();
    if(label==='initial') await capture('initial-opened');
    assert.equal(await get('page-list').locator('folio-thumbnail').count(),prior.pages.length,
      'Pages mounted only generic icons, not committed thumbnail views');
    await currentThumbnails(page,state,prior.pages.length);
    assert.equal(await get('current-page-mark').count(),1);
    assert.equal(await card(prior.active).getAttribute('aria-current'),'page');
    assert(await card(prior.active).isDisabled());
    assert.equal(await get('page-position').innerText(),prior.pages.find(p=>p.id===prior.active).title+' of '+prior.pages.length);
    const shot=await capture(label);
    const images=await Promise.all(prior.pages.map(p=>pixels(p.id)));
    if(!prior.fixedPages) {
      assert.deepEqual(images.map(i=>i.colors),[[blue+' left high'],[red+' right low'],[]]);
      await visible(shot,prior.pages);
    }
    assert.deepEqual(inventory(),before,'Showing previews must not write');
    return images;
  };
  // A positive direct probe deliberately takes over a page's one live
  // binding. Verify the displaced image clears, then mount the app's own
  // tiles again and check all composited pixels before the next real tap.
  const afterProbe=async (id,label)=>{
    await img(id).waitFor({state:'detached'});
    await get('pages').click();
    await get('page-list').waitFor({state:'detached'});
    await open(label);
  };
  const props=id=>requests.findLast(r=>r.fixture==='tile' && r.number>0 && r.props.pageId===id).props;
  const probe=async (props,extra={})=>(await send({fixture:'tile',number:-1,props,...extra})).png;
  const originals=()=>Object.fromEntries(Object.entries(inventory()).filter(([p])=>
    p.endsWith('.folio-page') || p.endsWith('/source.pdf') || p.endsWith('/source.plist')));
  const mark=async (value,x,y)=>{
    const before=await mounted();
    // Each synthetic sample uses the real canvas delegate and file commit.
    for(let i=0;i<9;i++) assert((await send({fixture:'stroke',value,x:x+i*3,y:y+i*4,width:182})).ok);
    const after=await mounted();
    assert.equal(BigInt(after.revision),BigInt(before.revision)+9n);
    assert.equal(after.visibleStrokeCount,before.visibleStrokeCount+9);
  };
  const turn=async n=>{
    assert((await send({fixture:'gesture',mode:'left'})).ok);
    const s=await mounted();
    assert.equal(s.pages.length,n);
    assert.equal(s.pages[n-1].id,s.active);
    assert.equal(s.visibleStrokeCount,0);
    return s;
  };
  const first=await mounted();
  if(mode==='organizer'){
    assert.equal(first.pages.length,1);
    await mark(blue,68,108);
    const second=await turn(2);
    // Right of center in the measured 1024pt landscape writer as well as portrait.
    await mark(red,560,714);
    const third=await turn(3);
    const ids=[first.active,second.active,third.active], files=originals();
    assert.equal(Object.keys(files).length,3);
    const images=await open('initial');
    const a=props(ids[0]),b=props(ids[1]);
    assert((await probe(a))===images[0].png,'Current blue tile refused');
    for(const field of ['bookId','visitId','pageId','sourceId','sourceRevision','presentation']) {
      const wrong=field==='sourceRevision'?'999':crypto.randomUUID().toUpperCase();
      assert.equal(await probe({...a,[field]:wrong}),'','Accepted wrong '+field);
    }
    assert((await probe(a,{replace:b}))===images[1].png,'Reused tile painted its old page');
    assert.equal(await probe(a,{destroy:true}),'','Destroyed tile repainted');
    await afterProbe(ids[1],'restored');
    await choose(ids[1],red);
    assert.equal(await probe(a),'');
    await open('selected');
    await choose(ids[2],null);
    await open('returned');
    assert.notEqual(props(ids[0]).visitId,a.visitId);
    assert.equal(await probe(a),'','Old visit revived after a return to the same page');
    assert((await probe(props(ids[0])))===images[0].png,'Fresh visit failed to show stored blue marks');
    await afterProbe(ids[0],'fresh');
    await choose(ids[0],blue);
    assert.deepEqual(originals(),files);
    console.log('PASS blue high left, red low right, blank, pointer selection, invalid props, tile reuse, retirement and A-B-A');

    // Through the real #165 folder editor and child path, not a projected shelf.
    await shelf();
    await get('library-edit-'+first.book).click();
    await get('library-edit-title').fill('Dynamics');
    await get('library-to-new').click();
    await get('library-edit-folder').fill('Lab');
    await get('library-edit-save').click();
    await get('library-edit-title').waitFor({state:'detached'});
    const folder=(await state()).shelf.items.find(i=>i.title==='Lab' && i.kind==='folder');
    await get('library-open-'+folder.id).click();
    await get('library-open-'+first.book).click();
    await expectInk(ids[0],blue);
    await open('filed');
    await choose(ids[1],red);
    assert.deepEqual(originals(),files);
    writeFileSync(record,JSON.stringify({ids,files,book:first.book,visit:(await state()).visit}),{flag:'wx'});
    console.log('PASS saved folder and child open on blue, selected red for restart, all three archives identical');
  } else {
    const {ids,files,book,visit}=JSON.parse(readFileSync(record));
    assert.equal(first.book,book);
    assert.notEqual(first.visit,visit);
    await expectInk(ids[1],red);
    await page.setViewportSize({width:768,height:1024});
    await page.emulateMedia({colorScheme:'dark'});
    await open('cold');
    const old=props(ids[1]);
    await choose(ids[0],blue);
    assert.deepEqual(originals(),files);
    await shelf();
    assert.equal(await get('continue-target').innerText(),'Dynamics · Page 1');
    await get('library-continue').click();
    await expectInk(ids[0],blue);
    console.log('PASS cold red selection and marks, dark portrait, blue via Continue, archives unchanged');

    await shelf();
    await get('library-import-pdf').click();
    const pdf=await mounted();
    assert(pdf.fixedPages && pdf.book!==book);
    const saved=originals();
    assert.equal(Object.keys(saved).length,7); // Five pages, PDF copy and source receipt.
    const images=await open('pdf');
    assert(images[0].colors.some(c=>c.startsWith('16711680 ')) && images[1].colors.some(c=>c.startsWith('255 ')),
      'Missing PDF source landmarks on one of the two backgrounds');
    assert.equal(await probe(old),'');
    assert.equal(await probe({...props(pdf.active),pageId:ids[0]}),'');
    await choose(pdf.pages[1].id,null);
    await open('rotated');
    assert.deepEqual(originals(),saved);
    console.log('PASS imported and rotated source previews, foreign book refused, original PDF and page archives identical');

    // Deliberately change just the active page. A reply from its original
    // revision must not paint, even with the same book, visit and page.
    const before=await mounted(), prior=props(before.active);
    assert((await send({fixture:'stroke',value:blue,x:32,y:45,width:126})).ok);
    const after=await mounted();
    assert.equal(after.visit,before.visit);
    assert.equal(after.active,before.active);
    assert.equal(BigInt(after.revision),BigInt(before.revision)+1n);
    await page.waitForFunction(previous=>{
      const images=[...document.querySelectorAll('folio-thumbnail')].map(el=>el.shadowRoot?.querySelector('img'));
      return images.length===2 && images.every(i=>i?.complete && i.naturalWidth>0) &&
        !images[1].src.endsWith(previous);
    },images[1].png);
    const fresh=props(after.active);
    assert.notEqual(fresh.presentation,prior.presentation);
    assert.equal(fresh.sourceRevision,after.revision);
    assert.equal(await probe(prior),'','Old presentation revived after an edit');
    assert.equal(await probe({...fresh,sourceRevision:prior.sourceRevision}),'','Old revision painted after an edit');
    const updated=await pixels(after.active);
    assert(updated.colors.includes(blue+' left high'));
    assert(updated.colors.some(c=>c.startsWith('255 ')),'Lost rotated PDF source');
    await capture('revised');
    assert((await probe(fresh))===updated.png,'Current revision was refused');
    assert((await pixels(pdf.pages[0].id)).png===images[0].png,'Neighbor preview changed');
    const final=originals();
    assert.deepEqual(Object.keys(final).sort(),Object.keys(saved).sort());
    const changed=Object.keys(final).filter(p=>final[p]!==saved[p]);
    assert(changed.length===1 && changed[0].endsWith('/'+after.active+'.folio-page'));
    console.log('PASS same visit new revision, old presentation and revision rejected, one edited archive, neighbor unchanged');
  }
}
