// Primary app in separate processes, numeric Linux marks and a fresh local catalog.
import assert from 'node:assert/strict';
import {readFileSync,writeFileSync} from 'node:fs';
import {join} from 'node:path';
import {currentThumbnails, validPaint} from '../../Thumbnails/Tests/primary.mjs';

export async function exercise(mode,{page,get,send,state,mounted,shelf,requests,inventory,out}) {
  const record=join(out,'pages.json');
  const order=s=>s.pages.map(p=>p.id);
  const archives=()=>Object.fromEntries(Object.entries(inventory()).filter(([p])=>p.endsWith('.folio-page')));
  const button=name=>get('pages-'+name);
  const card=id=>get('open-page-'+id);
  const shot=name=>page.screenshot({path:join(out,'pages-'+name+'.png')});
  const open=async n=>{
    await get('pages').click();
    await get('page-list').waitFor();
    const sample=await currentThumbnails(page,state,n);
    if(mode==='pages-cold') {
      // Challenge the same validator with copies of this five-page paint.
      const stale=structuredClone(sample), missing=structuredClone(sample);
      for(const card of stale.screen.cards) card.stamp='retired';
      missing.screen.cards.pop();
      assert(!validPaint(stale),'Accepted thumbnails from a different session');
      assert(!validPaint(missing),'Accepted an incomplete thumbnail set');
    }
  };
  const closed=async ()=>{
    await get('page-list').waitFor({state:'detached'});
    return mounted();
  };
  const select=async ()=>{
    await button('select').click();
    await button('cancel').waitFor();
    assert.equal((await send({fixture:'inspect'})).input,false);
    assert(await button('duplicate').isDisabled());
  };
  const toggle=async id=>{
    // Keyboard activation does not auto-wait for a pending writer reply.
    await page.waitForFunction(id=>document.querySelector('[data-testid="open-page-'+id+'"]:enabled'),id);
    await card(id).press('Enter');
    await page.waitForFunction(id=>document.querySelector('[data-testid="open-page-'+id+'"]')?.getAttribute('aria-pressed')==='true',id);
  };
  const refused=async packet=>{
    const before=inventory();
    assert.equal((await send(packet)).ok,false);
    assert.deepEqual(inventory(),before);
  };
  const inspect=async value=>assert.deepEqual(await send({fixture:'inspect'}),{drawing:[value],input:true});
  if(mode==='pages-held'){
    await get('operation-error').waitFor();
    const s=await state();
    assert(s.ready && s.inLibrary && s.pageRecovery && !s.canFile && !s.canvasMounted);
    assert.match(await get('operation-error').innerText(),/reopen Folio/);
    assert.equal(await get('library-continue').count(),0);
    assert.equal(await get('folio-ink').count(),0);
    assert.equal(s.shelf.items.length,2);
    assert.deepEqual(s.shelf.positions,[]);
    for(const item of s.shelf.items) assert(await get('library-open-'+item.id).isDisabled());
    await refused({op:'importPDF',visit:s.shelf.visit});
    await shot('blocked');
    console.log('PASS unresolved transaction shows read-only Library, no substitute writer, no Continue or import');
    return;
  }
  const first=await mounted();
  if(mode==='pages'){
    assert.equal(first.pageTicket,'');
    await shelf();
    await get('notebook-action').click();
    await get('notebook-name').fill('Page order');
    await get('notebook-save').click();
    const opened = await mounted();
    await shelf();
    const book=(await state()).shelf.items.find(i=>i.title==='Page order').id;
    assert.equal(opened.book,book);
    await get('library-open-'+book).click();
    const ids=[];
    for(const value of [17,34,51]){
      if(ids.length) assert((await send({fixture:'gesture',mode:'left'})).ok);
      const s=await mounted();
      assert.equal(s.book,book);
      assert.equal(s.pages.length,ids.push(s.active));
      assert((await send({fixture:'stroke',value,x:50,y:90})).ok);
      await mounted();
      await inspect(value);
    }
    const [a,b,c]=ids;
    await open(3);
    await get('paper-open').click();
    await get('paper-grid').click();
    await get('paper-open').waitFor();
    const before=inventory();
    await select();
    await toggle(a);
    assert(await button('trash').isDisabled() && await button('move').isDisabled());
    const stale=requests.findLast(r=>r.op==='organizePages');
    await button('cancel').click();
    await button('select').waitFor();
    await refused(stale);
    assert.deepEqual(inventory(),before);
    await select();
    await toggle(c);
    assert(await button('trash').isDisabled());
    await toggle(b);
    assert.deepEqual((await state()).selectedPages,[b,c]);
    await shot('selected');
    const prior=archives();
    await button('duplicate').click();
    const s=await closed();
    assert.equal(s.active,c);
    await inspect(51);
    const [,,x,,y]=order(s);
    assert.equal(new Set(order(s)).size,5);
    assert.deepEqual(order(s),[a,b,x,c,y]);
    const files=archives();
    for(const [path,hash] of Object.entries(prior)) assert.equal(files[path],hash);
    const duplicate=requests.findLast(r=>r.op==='organizePages');
    assert.equal(duplicate.action,'duplicate');
    await refused(duplicate);
    writeFileSync(record,JSON.stringify({book,a,b,c,x,y,files,visit:s.visit}));
    console.log('PASS new book, keyboard multi-select, first/current protection, cancel, duplicate in source order, unchanged originals and stale ticket refusal');
    return;
  }
  const data=JSON.parse(readFileSync(record));
  const {book,a,b,c,x,y,files,visit}=data;
  assert.equal(first.book,book);
  assert.equal(first.active,c);
  assert.notEqual(first.visit,visit);
  await inspect(51);
  assert.deepEqual(archives(),files);
  const moved=[a,x,y,b,c];
  if(mode==='pages-move'){
    assert.deepEqual(order(first),[a,b,x,c,y]);
    await open(5);
    await select();
    await toggle(y);
    await toggle(x);
    await button('move').click();
    await button('move-end').waitFor();
    assert(await card(a).isDisabled());
    await card(b).click();
    assert.deepEqual(order(await closed()),moved);
    await open(5);
    await select();
    await toggle(x);
    await toggle(y);
    await button('trash').click();
    await button('trash-confirm').click();
    const s=await closed();
    assert.deepEqual(order(s),[a,b,c]);
    assert.equal(s.active,c);
    assert(s.pageTrash);
    assert.deepEqual(archives(),files);
    writeFileSync(record,JSON.stringify({...data,trash:s.pageTrash}));
    console.log('PASS cold duplicate, multi-page move before anchor, confirmed Trash, unchanged archives');
  } else if(mode==='pages-restore'){
    const before=inventory();
    assert((await send({fixture:'gesture',mode:'left'})).ok);
    assert.deepEqual(order(await mounted()),[a,b,c]);
    assert.deepEqual(inventory(),before);
    assert.equal(first.pageTrash,data.trash);
    assert.deepEqual(order(first),[a,b,c]);
    await open(3);
    await get('pages-held').waitFor();
    await shot('restore');
    await button('restore').click();
    const s=await closed();
    assert.equal(s.pageTrash,'');
    assert.deepEqual(order(s),moved);
    assert.equal(s.active,c);
    await refused(requests.findLast(r=>r.op==='organizePages'));
    assert.deepEqual(archives(),files);
    console.log('PASS cold recovery at original positions, retained focus and single-use restore');
  } else {
    assert.deepEqual(order(first),moved);
    for(const [id,mark,style] of [[x,34,'blank'],[y,51,'grid'],[a,17,'blank']]){
      await open(5);
      await card(id).click();
      const s=await closed();
      assert.equal(s.active,id);
      assert.equal(s.paperStyle,style);
      await inspect(mark);
    }
    assert.deepEqual(archives(),files);
    console.log('PASS restored order cold reopen, copied marks, grid and blank paper, original first page and unchanged archive hashes');
  }
}
