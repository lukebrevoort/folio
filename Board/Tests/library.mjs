// Exercise the real Library and its native handoff. SwiftUI is tested separately.
import assert from 'node:assert/strict';
import {join} from 'node:path';

export async function exercise(_, {page,get,mounted,shelf,state,inventory,out}) {
  const first=await mounted();
  assert.equal(await get('library-boards').count(),0);
  const library=await shelf();
  const files=inventory();
  for (const width of [1024,320]) {
    await page.setViewportSize({width,height:768});
    await get('notebook-action').click();
    await get('notebook-name').fill('Orbit');
    const board=get('new-board');
    assert(await board.evaluate(el=>el.getBoundingClientRect().right<=innerWidth && el.getBoundingClientRect().height>=44));
    await page.screenshot({path:join(out,'new-'+width+'.png')});
    await board.press('Enter');
    const creation=get('board-workspace');
    await creation.waitFor();
    assert.equal(await creation.getAttribute('data-create-mode'),'new');
    assert.equal(await creation.getAttribute('data-initial-title'),'Orbit');
    assert.equal(await creation.getAttribute('data-board-visit'),library.visit);
    await creation.evaluate(el=>el.dispatchEvent(new CustomEvent('exact-native',{detail:{kind:'submit',value:''}})));
    await get('library-continue').waitFor();
    assert.deepEqual(inventory(),files);
    const trigger=get('library-boards');
    await trigger.waitFor();
    assert(await trigger.isEnabled());
    assert(await trigger.evaluate(el=>el.getBoundingClientRect().right<=innerWidth));
    await page.screenshot({path:join(out,'library-'+width+'.png')});
    await trigger.click();
    const host=get('board-workspace');
    await host.waitFor();
    assert.equal(await host.getAttribute('data-create-mode'),'');
    assert.equal(await host.getAttribute('data-initial-title'),'');
    assert.equal(await host.getAttribute('data-board-visit'),library.visit);
    assert.equal(await get('folio-ink').count(),0);
    assert.equal(await get('pages').count(),0);
    assert.equal((await state()).canvasMounted,false);
    // The sole Board-to-Library event carries no page ID.
    await host.evaluate(el=>el.dispatchEvent(new CustomEvent('exact-native',{detail:{kind:'submit',value:''}})));
    await get('library-continue').waitFor();
    assert.deepEqual(inventory(),files);
  }
  await get('library-continue').click();
  const again=await mounted();
  assert.equal(again.active,first.active);
  assert.equal(again.book,first.book);
  console.log('PASS Board mount, notebook isolation, return without file changes');
}
