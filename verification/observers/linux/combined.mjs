// One production entry. Pointer events target Exact's actual overlay. Mark
// values are test-only geometry at the Linux drawing boundary, never pixels.
import assert from 'node:assert/strict';

export async function combined({ current, first, gesture, mark, resume, file, onPage, recorded, check, restart, chooseSwipe }) {
  const c = current();
  await mark(17);
  const neighbor = file(first.active);
  if (chooseSwipe) await chooseSwipe();
  await gesture('duplicate');
  const blank = await onPage(2);
  assert.equal(blank.pages.length, 2);
  assert.equal(blank.revision, '0');
  await resume(blank, false);
  const start = await onPage(2);
  const id = start.active;
  const original = [[31,100,100,4,4], [32,96,111,220,4], [33,135,130,4,4], [34,400,180,4,4]];
  const moved = [[31,200,145,4,4], original[1], [33,235,175,4,4], original[3]];
  const pasted = [...moved, [31,220,165,4,4], [33,255,195,4,4]];
  const geometry = async (revision, expected, page = id) => {
    const actual = current();
    const s = await actual.wait(w => !w.dirty && w.canvasMounted && w.active === page &&
      w.revision === String(revision) && w.visibleStrokeCount === expected.length, 'missing committed edit ' + revision);
    assert.equal(s.book, first.book);
    assert.deepEqual(await actual.send({fixture:'geometry', page}),
      {page, revision:String(revision), live:expected, saved:expected});
    assert.deepEqual(file(first.active), neighbor);
    return s;
  };
  for (const [value,x,y,width] of original) await mark(value, false, {x,y,width});
  const written = await geometry(4,original);
  check(written.visit === start.visit, 'Continue to Page 2 then four synthetic marks in the same visit, matching archive');
  const pristine = file(id);
  await c.get('lasso').click();
  await c.get('lasso-input').waitFor();
  const {x,y} = await c.get('lasso-input').boundingBox();
  const mouse = c.page.mouse;
  const point = (a,b) => mouse.move(x+a,y+b);
  const press = async (a,b) => { await point(a,b); await mouse.down(); };
  const selectable = await c.wait(s=>s.selection.ticket, 'no live Lasso');
  assert.ok(await c.get('lasso-cut').isDisabled(), 'Cut available without a selection');
  if (chooseSwipe) {
    assert.equal(selectable.fingerTicket, '');
    assert.ok(await c.get('finger-mode').isDisabled());
  }
  assert.equal((await c.send({fixture:'stroke', value:88})).ok, false);
  const packet = {op:'lasso', action:'select', path:'80,80 160,80 160,160 80,160 80,80',
    page:id, source:id, folder:'', book:start.book, visit:start.visit,
    revision:'4', ticket:selectable.selection.ticket};
  // Even a genuine current ticket cannot supply missing navigation authority.
  for (const foreign of [{visit:blank.visit}, {source:first.active}, {page:first.active},
    {book:crypto.randomUUID()}, {revision:'3'}]) {
    assert.equal((await c.send({...packet,...foreign})).ok,false);
    assert.deepEqual((await c.state()).selection, selectable.selection);
  }
  await press(80,80);
  await point(160,80);
  await point(160,160);
  await point(80,160);
  await c.image('lasso-loop');
  await point(80,80);
  await mouse.up();
  await c.get('lasso-count').waitFor();
  assert.equal((await c.get('lasso-count').innerText()).trim(),'2 selected');
  const selected = await c.wait(s => s.selection.count===2, 'wrong selection');
  assert.equal(selected.selection.left,92);
  assert.equal(selected.selection.top,92);
  assert.deepEqual(file(id),pristine);
  await c.image('lasso-selected');
  await press(103,103);
  await point(203,148);
  await c.page.waitForFunction(() => document.querySelector('[data-testid="return-library"]')?.disabled);
  for (const name of ['return-library','pages','undo','lasso-done','lasso-copy','lasso-cut']) {
    assert.ok(await c.get(name).isDisabled(), 'held Lasso allowed ' + name);
  }
  await gesture('duplicate');
  const dragging = await geometry(4, original);
  assert.deepEqual(dragging.pages, start.pages);
  assert.equal(dragging.visit,start.visit);
  await c.image('lasso-drag');
  await mouse.up();
  const after = await geometry(5, moved);
  assert.equal(after.selection.left,192);
  assert.equal(after.selection.top,137);
  const move = recorded.findLast(r=>r.sent.action==='move' && r.reply.ok).sent;
  assert.equal(move.visit,start.visit);
  assert.equal(move.ticket,selected.selection.ticket);
  assert.equal((await c.send(move)).ok,false);
  check(after.visit===start.visit, 'drag owns input, duplicate turn and used ticket refused, only enclosed midpoints moved');
  const beforeCopy = file(id);
  await c.get('lasso-copy').click();
  await c.wait(s=>s.selection.canPaste, 'no local clipboard');
  await geometry(5,moved);
  assert.deepEqual(file(id),beforeCopy);
  await c.get('lasso-paste').click();
  await geometry(6,pasted);
  await c.image('lasso-pasted');
  for (const [op,rev,marks] of [['undo',7,moved],['undo',8,original],['redo',9,moved],['redo',10,pasted]]) {
    await c.get(op).click();
    const result = await geometry(rev,marks);
    assert.equal(result.visit,start.visit);
    assert.equal(result.selection.count,0);
  }
  check((await c.state()).canUndo && !(await c.state()).canRedo, 'Copy preserved file, Paste and four history actions matched live and saved geometry, revisions 6–10');
  await c.get('lasso-done').click();
  await c.get('lasso-input').waitFor({state:'detached'});
  await c.wait(s=>!s.selection.ticket, 'Lasso retained the writer');
  const stored = file(id);
  if (chooseSwipe) await chooseSwipe();
  await gesture('duplicate');
  const next = await onPage(3);
  assert.equal(next.pages.length,3);
  assert.equal(next.revision,'0');
  assert.equal(next.visibleStrokeCount,0);
  if (chooseSwipe) assert.equal(next.fingerMode,'draw');
  assert.equal((await c.send(move)).ok,false);
  const third = file(next.active);
  await c.get('pages').click();
  await c.get('open-page-'+id).click();
  const back = await onPage(2);
  assert.notEqual(back.visit,start.visit);
  assert.equal((await c.send(move)).ok,false);
  assert.deepEqual(file(id),stored);
  check(back.canUndo && !back.canRedo, 'one blank after Done, Page 2 retained history and rejected late commands on both visits');
  for (let i=0;i<2;i++) {
    await restart();
    const cold = await onPage(2);
    assert.deepEqual(cold.pages,next.pages);
    assert.equal(cold.book,start.book);
    assert.notEqual(cold.visit,back.visit);
    if (chooseSwipe) assert.equal(cold.fingerMode,'draw');
    const edited = [...pasted,[35,50,50,4,4]];
    await geometry(10+i,i ? edited : pasted);
    if (!i) {
      assert.deepEqual(file(id),stored);
      await mark(35);
      await geometry(11,edited);
    }
    await current().image('reopened-'+(i+1));
    check(file(next.active).equals(third), 'cold '+(i+1)+' restored Page 2, both neighbors byte-identical, new Pen edit at 11');
  }

  // Re-select only the two pasted strokes after the second cold start.
  // The notch leaves the nearby original at (237,177) outside the loop.
  const ink = current();
  await ink.get('lasso').click();
  await ink.wait(s => s.selection.ticket && !s.selection.canPaste, 'clipboard survived relaunch');
  const origin = await ink.get('lasso-input').boundingBox();
  const pen = ink.page.mouse;
  const moveTo = (x,y) => pen.move(origin.x+x, origin.y+y);
  await moveTo(214,160);
  await pen.down();
  for (const [x,y] of [[231,160],[231,183],[265,183],[265,206],[214,206],[214,160]]) await moveTo(x,y);
  await pen.up();
  await ink.get('lasso-count').waitFor();
  const word = await ink.wait(s => s.selection.count === 2, 'wrong Cut group');
  assert.equal(word.selection.left, 212);
  assert.equal(word.selection.top, 157);
  await ink.image('cut-selected');
  await ink.get('lasso-cut').click();
  const remaining = [...moved,[35,50,50,4,4]];
  const cut = await geometry(12, remaining);
  assert.equal(cut.selection.count,0);
  assert.equal(cut.selection.canPaste,true);
  const issued = recorded.findLast(r => r.sent.action==='cut' && r.reply.ok).sent;
  assert.deepEqual(issued,{...packet, action:'cut', path:'', visit:word.visit, revision:'11', ticket:word.selection.ticket});
  assert.equal((await ink.send(issued)).ok,false);
  await ink.image('cut-committed');
  await ink.get('undo').click();
  await geometry(13,[...pasted,[35,50,50,4,4]]);
  await ink.get('redo').click();
  await geometry(14,remaining);
  assert.deepEqual(file(next.active),third);
  const afterCut = file(id);
  check((await ink.state()).canUndo, 'Cut once, stale ticket refused, Undo restored the exact group, Redo removed it again');
  await ink.get('lasso-done').click();
  await ink.get('pages').click();
  await ink.get('open-page-'+next.active).click();
  await onPage(3);
  await ink.get('lasso').click();
  await ink.wait(s => s.selection.ticket && s.selection.canPaste && !s.selection.count, 'missing page-local Paste');
  assert.equal((await ink.send(issued)).ok,false);
  assert.deepEqual(file(next.active),third);
  const transferred = [[31,240,185,4,4],[33,275,215,4,4]];
  for (const [op,rev,expected] of [['lasso-paste',1,transferred], ['undo',2,[]], ['redo',3,transferred]]) {
    await ink.get(op).click();
    await geometry(rev,expected,next.active);
    assert.deepEqual(file(id),afterCut);
    if (rev === 1) await ink.image('cut-pasted-on-next-page');
  }
  await restart();
  await onPage(3);
  await geometry(3,transferred,next.active);
  check(file(id).equals(afterCut),'Page 3 Paste, Undo, Redo and cold reopen matched editable archives and unchanged Pages 1 and 2');
  const reopened = current();
  await reopened.get('lasso').click();
  await reopened.wait(s => s.selection.ticket && !s.selection.canPaste, 'clipboard survived cold reopen');
  const bounds = await reopened.get('lasso-input').boundingBox();
  assert.ok(bounds, 'cold reopened Lasso overlay missing');
  const pointer = reopened.page.mouse;
  const reopenedPoint = (x,y) => pointer.move(bounds.x+x,bounds.y+y);
  await reopenedPoint(230,175);
  await pointer.down();
  for (const [x,y] of [[290,175],[290,230],[230,230],[230,175]]) await reopenedPoint(x,y);
  await pointer.up();
  await reopened.wait(s => s.selection.count === 2, 'cold pasted strokes not selectable');
  await reopened.page.waitForFunction(() =>
    document.querySelector('[data-testid="lasso-count"]')?.innerText.trim() === '2 selected' &&
    document.querySelector('[data-testid="lasso-cut"]')?.disabled === false);
  await reopenedPoint(244,189);
  await pointer.down();
  await reopenedPoint(264,204);
  await pointer.up();
  const translated = [[31,260,200,4,4],[33,295,230,4,4]];
  await geometry(4,translated,next.active);
  assert.deepEqual(file(id),afterCut);
  await reopened.get('undo').click();
  await geometry(5,transferred,next.active);
  await reopened.get('redo').click();
  await geometry(6,translated,next.active);
  await reopened.image('cold-paste-reselected-moved');
  await restart();
  await onPage(3);
  await geometry(6,translated,next.active);
  assert.deepEqual(file(id),afterCut);
  check(true,'cross-page pasted ink reselected and moved after cold reopen; Undo/Redo and second reopen preserve editable geometry and neighbors');
}
