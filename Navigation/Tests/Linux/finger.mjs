// Test only. The product receives its actual Exact button press and the Swift
// recognizer receives synthetic touches. No fixture operation requests a page.
import assert from 'node:assert/strict';

export async function exerciseChoice({ current, first, custom, gesture, check, file, recorded }) {
  const c = current();
  const state = mode => c.wait(s => s.fingerMode === mode && s.fingerTicket && s.canvasMounted &&
    !s.dirty && !s.failed, 'no live input choice for ' + mode);
  const packet = s => ({op:'fingerInput', mode:s.fingerMode === 'draw' ? 'swipe' : 'draw',
    ticket:s.fingerTicket, book:s.book, visit:s.visit, revision:s.revision,
    page:s.active, source:s.active, folder:''});
  const owners = async (draw,same) => {
    const value = await custom('inputOwners');
    assert.equal(value.count,1);
    assert.equal(value.enabled,true);
    assert.equal(value.draw,draw);
    assert.equal(value.turn,!draw);
    assert.equal(value.anyInput,draw);
    if (same !== undefined) assert.equal(value.same,same);
  };
  const change = async target => {
    const from = await state(target==='draw' ? 'swipe' : 'draw');
    const original = file(from.active);
    await c.get('finger-mode').click();
    const now = await state(target);
    assert.equal(now.swipeAvailable,target==='swipe');
    assert.notEqual(now.fingerTicket,from.fingerTicket);
    for (const key of ['visit','book','active','pages','revision','tool','canUndo','canRedo','visibleStrokeCount'])
      assert.deepEqual(now[key],from[key], 'mode change altered ' + key);
    const sent = recorded.findLast(r => r.sent.op === 'fingerInput' && r.reply.ok).sent;
    assert.deepEqual(sent,packet(from));
    assert.ok(file(from.active).equals(original));
    await owners(target==='draw');
    assert.equal((await c.send(sent)).ok,false);
    return now;
  };
  assert.equal(first.pages.length,1);
  const initial = await state('draw');
  assert.equal(initial.swipeAvailable,false);
  assert.equal(await c.get('new-page').count(),0);
  const start = packet(initial);
  await owners(true);
  await gesture('left');
  assert.equal((await c.state()).pages.length,1);
  assert.equal((await c.send({...start,op:'newPage'})).ok,false);
  for (const bad of [{mode:'draw'},{mode:'left'},{ticket:''},{book:crypto.randomUUID()},
    {visit:crypto.randomUUID()},{page:crypto.randomUUID()},{revision:'1'}]) {
    assert.equal((await c.send({...start,...bad})).ok,false);
    assert.equal((await c.state()).fingerTicket,start.ticket);
  }
  check((await c.state()).fingerMode==='draw','default Draw, one dormant recognizer, no New page or foreign switch');
  assert.deepEqual(await custom('strokeBarriers',{packet:start}),
    {touching:false, using:false, settling:false});
  assert.equal((await c.send(start)).ok,false);
  const before = await state('draw');
  assert.ok((await custom('unreported')).ok);
  assert.equal((await c.send(packet(before))).ok,false);
  await owners(true);
  assert.ok((await custom('reportStroke')).ok);
  const saved = await c.wait(s=>s.revision==='1' && !s.dirty && s.visibleStrokeCount===1,'last mark lost');
  const bytes = file(saved.active);
  check(saved.fingerMode==='draw','touch, live stroke, settlement and unreported ink all refuse a mode switch');
  assert.ok((await custom('holdCanvas')).ok);
  const swiping = await change('swipe');
  await owners(false,true);
  await c.get('swipe-mode').waitFor();
  await c.image('swipe');
  assert.equal((await custom('stroke',{value:91})).ok,false);
  for (const op of ['newPage','undo','returnToLibrary']) {
    assert.equal((await c.send({...packet(swiping),op})).ok,false);
  }
  for (const mode of ['zoomed','pan','pencil','multi','cancel','short','transient']) {
    await gesture(mode);
    assert.equal((await c.state()).pages.length,1);
  }
  const ready = await state('swipe');
  assert.ok((await custom('holdTurn')).ok);
  assert.equal((await c.state()).fingerTicket,'');
  assert.equal((await c.send(packet(ready))).ok,false);
  assert.ok((await custom('releaseTurn',{cancel:true})).ok);
  assert.equal((await c.state()).pages.length,1);
  const props = recorded.findLast(r=>r.sent.fixture==='props').sent.props;
  for (const key of ['visitId','bookId','pageId']) {
    assert.ok((await custom('holdTurn')).ok);
    await custom('props',{props:{...props,[key]:crypto.randomUUID()}});
    await custom('props',{props});
    assert.ok((await custom('releaseTurn')).ok);
    const rebound = await c.state();
    assert.equal(rebound.pages.length,1, 'obsolete swipe survived a ' + key + ' mismatch');
    assert.equal(rebound.visit,saved.visit);
    await owners(false,true);
  }
  check((await c.state()).active===first.active,'transient wrong visit, notebook or page cancels the original turn');
  // Reverse the order. A new contact can arrive after bad props and before
  // the host corrects them. Canceling only the earlier gesture is not enough.
  for (const wrong of [{visitId:crypto.randomUUID()}, {bookId:crypto.randomUUID()},
    {pageId:crypto.randomUUID()}, {inkTool:'lasso'}, {penColor:'#000000'}, {penWidth:'11.75'}]) {
    const prior = await state('swipe');
    await custom('props',{props:{...props,...wrong}});
    const quarantined = await c.state();
    assert.equal(quarantined.canvasMounted,false);
    assert.equal(quarantined.fingerTicket,'');
    assert.equal(quarantined.swipeAvailable,false);
    assert.equal((await custom('inputOwners')).enabled,false);
    await gesture('duplicate');
    assert.equal((await c.state()).pages.length,1);
    assert.equal((await c.send(packet(prior))).ok,false);
    await custom('props',{props});
    const rebound = await state('swipe');
    assert.notEqual(rebound.fingerTicket,prior.fingerTicket);
    assert.equal(rebound.visit,saved.visit);
    await owners(false,true);
  }
  check(file(first.active).equals(bytes),'a new contact under incorrect props cannot turn or write, correction rebinds the same canvas');
  await change('draw');
  await owners(true,true);
  assert.deepEqual(file(first.active),bytes);
  check((await c.state()).canUndo,'Swipe owns touch exclusively, canceled and zoomed turns add none, Draw restores the same canvas');
  const prior = await change('swipe');
  assert.ok((await custom('holdTurn')).ok);
  assert.ok((await custom('replace')).ok);
  const replacement = await state('draw');
  assert.ok((await custom('releaseTurn')).ok);
  assert.ok((await custom('late',{destroy:true})).ok);
  assert.equal((await c.send(packet(prior))).ok,false);
  assert.equal((await c.send(packet(saved))).ok,false);
  assert.equal(replacement.visit,saved.visit);
  assert.equal((await c.state()).pages.length,1);
  await owners(true,false);
  assert.deepEqual(file(first.active),bytes);
  check((await c.state()).canUndo,'replacement defaults to Draw, retired lift and command cannot advance or overwrite');
  return async () => {
    const live = await state('draw');
    await c.get('finger-mode').waitFor();
    assert.equal((await c.send({...packet(live),visit:crypto.randomUUID()})).ok,false);
    await change('swipe');
    assert.ok(!recorded.some(r=>r.sent.op==='newPage' && r.reply.ok));
  };
}
