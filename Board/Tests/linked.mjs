// Synthetic card activation at the native boundary. The owner, writer queue,
// Library, notebook switching, ink persistence and return UI are production.
import assert from 'node:assert/strict';
import {randomUUID} from 'node:crypto';
import {join} from 'node:path';

export async function exercise(_, {page,get,mounted,shelf,state,inventory,send,out}) {
  const original=await mounted();
  await shelf();
  await get('notebook-action').click();
  await get('notebook-name').fill('Orbital paths');
  await get('notebook-save').click();
  const first=await mounted();
  assert.notEqual(first.book,original.book);
  const mark=async value=>assert((await send({fixture:'stroke',value,x:39,y:49})).ok);
  await mark(17);
  await mounted();
  assert((await send({fixture:'gesture',mode:'left'})).ok);
  const second=await mounted();
  assert.notEqual(first.active,second.active);
  await mark(42);
  await mounted();
  assert((await send({fixture:'gesture',mode:'left'})).ok);
  const third=await mounted();
  assert.notEqual(second.active,third.active);
  await mark(51);
  await mounted();
  const archives=()=>Object.entries(inventory()).filter(([k])=>k.endsWith('.folio-page')).sort();
  const before=archives();
  assert.equal(before.length,4);
  // Observe the original presses without adding a wait between them. A
  // selection-induced paper resize can retire previews mid-press and
  // disable Move before pointerup, suppressing the browser's click.
  const presses=await page.evaluateHandle(id=>{
    const samples=[];
    const observe=event=>{
      const button=event.target.closest('button');
      const key=button?.dataset.testid;
      if(key!==id && key!=='pages-move') return;
      const move=document.querySelector('[data-testid="pages-move"]');
      samples.push({key,event:event.type,disabled:button.disabled,
        top:move.getBoundingClientRect().top,height:document.querySelector('folio-ink').clientHeight});
    };
    const events=['pointerdown','pointerup','click'];
    for(const type of events) document.addEventListener(type,observe,true);
    return ()=> {
      for(const type of events) document.removeEventListener(type,observe,true);
      return samples;
    };
  },'open-page-'+third.active);
  await get('pages').click();
  await get('pages-select').click();
  await get('pages-cancel').waitFor();
  await get('open-page-'+third.active).click();
  await get('pages-move').click();
  await get('pages-move-end').waitFor();
  await get('open-page-'+second.active).click();
  await get('page-list').waitFor({state:'detached'});
  assert.deepEqual((await mounted()).pages.map(p=>p.id),[first.active,third.active,second.active]);
  const samples=await presses.evaluate(finish=>finish());
  await presses.dispose();
  const [selection,...move]=samples.filter(s=>s.event==='pointerdown' || s.key==='pages-move');
  assert.equal(selection.key,'open-page-'+third.active);
  assert.deepEqual(move.map(s=>s.event),['pointerdown','pointerup','click']);
  for(const press of move) {
    assert.equal(press.disabled,false);
    assert.equal(press.top,selection.top,'Move shifted during selection');
    assert.equal(press.height,selection.height,'Selection resized the writing surface');
  }
  await shelf();
  await get('library-edit-'+first.book).click();
  await get('library-edit-title').fill('Physics');
  await get('library-edit-save').click();
  await get('library-edit-title').waitFor({state:'detached'});
  await get('library-open-'+original.book).click();
  assert.equal((await mounted()).book,original.book);
  const library=await shelf();
  await get('library-boards').click();
  const host=get('board-workspace');
  await host.waitFor();
  const board=randomUUID().toUpperCase();
  const follow={fixture:'boardJump',board,visit:library.visit,book:first.book,page:second.active};
  assert.equal((await send({...follow,page:randomUUID()})).ok,false);
  assert.equal((await send({...follow,visit:randomUUID()})).ok,false);
  assert.equal((await state()).inLibrary,true);
  assert.equal((await send(follow)).ok,true);
  const target=await mounted();
  assert.equal(target.book,first.book);
  assert.equal(await get('writer-book').innerText(),'Physics');
  assert.equal(await get('writer-position').innerText(),'Page 3 of 3');
  assert.deepEqual(await send({fixture:'inspect'}),{drawing:[42],input:true});
  assert.equal(target.active,second.active);
  assert.equal(await get('return-library').getAttribute('aria-label'),'Back to board');
  await page.screenshot({path:join(out,'linked-writer.png')});
  await get('return-library').click();
  await host.waitFor();
  assert.equal(await host.getAttribute('data-resume-id'),board);
  assert.notEqual(await host.getAttribute('data-board-visit'),library.visit);
  assert.equal((await send(follow)).ok,false);
  assert.deepEqual(archives(),before);
  await host.evaluate(el=>el.dispatchEvent(new CustomEvent('exact-native',{detail:{kind:'submit',value:''}})));
  await get('library-continue').waitFor();
  console.log('PASS writer queue rejects missing/stale, opens exact non-parked target, returns to Board UUID, preserves all four archives across rename, move and switch');
}
