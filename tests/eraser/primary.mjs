// Run Navigation/Tests/Linux/replay.mjs with mode eraser. The real selector
// drives the native tool. Only PencilKit's post-contact drawing is synthetic.
import assert from 'node:assert/strict';

export async function exerciseEraser({current, first, gesture, mark, file, onPage, recorded, restart}) {
  const click = id => current().get(id).click();
  const choice = () => current().send({op:'state', eraserModes:true});
  const mode = async expected => {
    const c = current();
    await c.page.locator(`[data-testid="eraser-${expected}"][aria-pressed="true"]:enabled`).waitFor();
    const other = expected === 'stroke' ? 'pixel' : 'stroke';
    assert.equal(await c.get('eraser-'+other).getAttribute('aria-pressed'), 'false');
    const state = await choice();
    assert.equal(state.eraserMode, expected);
    assert.ok(state.eraserTicket);
    return state;
  };
  await mark(17);
  const neighbor = file(first.active);
  await gesture('left');
  const second = await onPage(2);
  const page = second.active;
  const verify = async (revision, masked) => {
    await current().wait(s => s.active === page && s.canvasMounted && !s.dirty &&
      s.revision === String(revision), 'missing edit '+revision);
    assert.deepEqual(await current().send({fixture:'masks', page}), {matches:true, masked});
    assert.deepEqual(file(first.active), neighbor);
  };
  const erase = async () => assert.equal((await current().send({fixture:'eraseLast'})).ok, true);
  const viewport = (options={}) => current().send({fixture:'viewport', ...options});
  const fit = await viewport();
  await mark(31);
  const saved = file(page);
  const sheet = await current().get('folio-ink').boundingBox();
  await click('eraser');
  await mode('stroke');
  await current().image('stroke');
  current().stale('eraserMode');
  await click('eraser-pixel');
  await current().get('operation-error').waitFor();
  await mode('stroke');
  assert.deepEqual(file(page), saved);
  await current().get('eraser-pixel').press('Enter');
  await mode('pixel');
  await current().get('operation-error').waitFor({state:'detached'});
  assert.deepEqual(await current().get('folio-ink').boundingBox(), sheet);
  const accepted = recorded.findLast(r => r.sent.op === 'eraserMode' && r.reply.ok);
  assert.deepEqual(accepted.reply.receipt, accepted.sent);
  assert.equal((await current().send(accepted.sent)).ok, false);
  assert.ok(await current().get('eraser-tools').evaluate(el => el === document.activeElement));
  await current().image('pixel');
  assert.deepEqual(file(page), saved);
  console.log('PASS default Stroke, wrong visit refused, keyboard Pixel confirmed, replay refused, no writes');
  const zoom = await viewport({zoom:1.5,x:20,y:18});
  await erase();
  await verify(2,[true]);
  await click('undo');
  await verify(3,[false]);
  await click('redo');
  await verify(4,[true]);
  await mode('pixel');
  assert.deepEqual(await viewport(), zoom);
  await click('lasso');
  await current().get('lasso-input').waitFor();
  assert.equal(await current().get('eraser-tools').count(), 0);
  await click('lasso-done');
  await mode('pixel');
  await click('eraser-stroke');
  await mode('stroke');
  await erase();
  await verify(5,[]);
  await click('undo');
  await verify(6,[true]);
  console.log('PASS Pixel notch, zoomed history, Lasso Done, whole Stroke and Undo with unchanged neighbor');
  await click('eraser-pixel');
  await mode('pixel');
  await restart();
  await verify(6,[true]);
  assert.deepEqual(await viewport(), fit);
  await click('eraser');
  await mode('stroke');
  console.log('PASS cold writer restores editable masked ink at fit and defaults to Stroke');
}
