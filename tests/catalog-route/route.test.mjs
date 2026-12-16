import assert from 'node:assert/strict';
import { test } from 'node:test';
import { answer } from '../../app.ts';

// No storage model. Vary a single claimed fact at each boundary of a real bridge call.
const [a, b, one, two, adjacent, v, next, edit] =
  Array.from({ length: 8 }, (_, n) => "ABCDEF12-3456-4789-8567-00000000000" + n);
const protocol = 'folio-catalog/1';
const item = (id, pageIDs) => ({ kind: 'notebook', id, title: 'Same title', parentID: null, pageIDs });
const position = (notebookID, pageID) => ({ notebookID, pageID, reachable: true });
const active = (visit, page) => ({
  ready: true, canvasMounted: true, dirty: false, failed: false, active: page,
  pages: [one, two].map((id, i) => ({ id, title: 'Page ' + (i+1) })),
  catalog: { protocol, visit, book: a, items: [item(a, [one, two]), item(b, [adjacent])],
    positions: [position(a, page), position(b, adjacent)], firstPage: null, recent: a, canCreate: true,
    edit: '', revision: '9007199254740993' },
});

async function attempt(fault = () => {}, retry = false) {
  const before = active(v, one), after = active(retry ? v : next, retry ? one : two);
  const args = [12, null, retry ? 'retry' : 'openPage', a, after.active, '', ''];
  const receipt = { ok: true, serial: 12, action: args[2], fromVisit: v, toVisit: after.catalog.visit,
    book: a, page: after.active };
  if (retry) {
    before.failed = before.dirty = true;
    before.catalog.edit = receipt.savedEdit = edit;
    receipt.revision = after.catalog.revision = '9007199254740994';
  }
  args[1] = structuredClone(before);
  fault({ before, after, args, receipt });
  const calls = [];
  const native = { available: true, async later(q) {
    calls.push(q);
    if (q.op === 'catalogAction') return receipt;
    return { phase: q.phase, serial: q.serial, state: q.phase === 'before' ? before : after };
  }};
  const result = await answer('route', args, null, null, native);
  assert.ok(calls.every(q => ['catalogAction','catalogState'].includes(q.op) && q.protocol === protocol));
  return { result, actions: calls.filter(q => q.op === 'catalogAction') };
}

test('exact catalog owner accepted, no legacy or second operation', async () => {
  const { result, actions } = await attempt();
  assert.deepEqual(result, { serial:12, fromVisit:v, confirmed:active(next, two), error:'' });
  assert.deepEqual(actions, [{ op:'catalogAction', protocol, fromVisit:v, serial:12, action:'openPage',
    book:a, page:one, target:a, destination:two, folder:'', title:'', edit:'', revision:'9007199254740993' }]);
});

test('stale visit or page, other book, malformed state and dirty changes never reach an effect', async () => {
  for (const change of [
    x => x.before.catalog.visit = next, x => x.before.catalog.book = b, x => x.before.active = two,
    x => x.args[3] = b, x => x.args[4] = adjacent, x => x.before.catalog.protocol = 'unsupported',
    x => x.before.canvasMounted = false, x => x.before.catalog.revision = '9007199254740992',
    x => x.before.catalog.items[1].pageIDs.push(two), x => x.before.catalog.positions[1].pageID = one,
    x => x.before.catalog.positions[1].reachable = false, x => x.before.catalog.items[1].parentID = b, x => x.before.catalog.items.length = 0,
    x => { x.before.dirty = true; x.before.catalog.edit = edit; },
    x => x.args[2] = 'newPage', x => x.args[2] = 'undo', x => x.args[2] = 'saveTool',
  ]) {
    const { result, actions } = await attempt(change);
    assert.ok(result.error && !result.confirmed && !actions.length, change.toString());
  }
});

test('reject stale success and changed neighbors on the post-effect read', async () => {
  for (const change of [
    x => x.receipt.serial--, x => x.receipt.fromVisit = next, x => x.receipt.action = 'retry',
    x => x.receipt.toVisit = v, x => x.receipt.book = b, x => x.receipt.page = one,
    x => x.after.catalog.visit = v, x => x.after.catalog.recent = b, x => x.after.catalog.positions[0].pageID = one,
    x => x.after.catalog.items[1].pageIDs.push(edit),
    x => { x.after.catalog.items.pop(); x.after.catalog.positions.pop(); },
    x => x.after.catalog.positions[1].reachable = false,
    x => { x.after.catalog.items[0].pageIDs.reverse(); x.after.pages.reverse(); },
    x => { x.after.dirty = true; x.after.catalog.edit = edit; },
  ]) {
    const { result, actions } = await attempt(change);
    assert.ok(result.error && !result.confirmed && actions.length === 1, change.toString());
  }
});

test('retry binds captured edit and exact increasing decimal revision on the same visit', async () => {
  assert.equal((await attempt(undefined, true)).result.confirmed.catalog.visit, v);
  for (const change of [
    x => x.receipt.savedEdit = next, x => x.receipt.revision = '9007199254740995',
    x => x.receipt.revision = x.after.catalog.revision = '9007199254740992',
    x => x.receipt.revision = x.after.catalog.revision = '18446744073709551616',
    x => x.receipt.toVisit = x.after.catalog.visit = next,
    x => { x.after.dirty = true; x.after.catalog.edit = next; },
  ]) assert.ok((await attempt(change, true)).result.error, change.toString());
});

test('pinned current reads refuse a neighbor change or rollback and allow a pending pen edit', async () => {
  const pinned = active(next, one);
  const read = async mutate => {
    const current = structuredClone(pinned);
    mutate(current);
    const calls = [];
    const native = { available:true, watch() {}, async later(q) {
      calls.push(q);
      return { phase:'current', serial:0, state:current };
    }};
    try {
      return await answer('writingState', ['ios', pinned], null, null, native);
    } finally {
      assert.deepEqual(calls, [{ op:'catalogState', protocol, phase:'current', serial:0, visit:next }]);
    }
  };
  for (const change of [
    s => s.catalog.positions[1].reachable = false, s => s.catalog.items[1].pageIDs.push(edit),
    s => s.catalog.revision = '9007199254740992', s => s.catalog.visit = v,
    s => s.catalog.items[1].title = 'Changed', s => delete s.catalog,
  ]) await assert.rejects(read(change), undefined, change.toString());
  const edited = await read(s => { s.dirty = true; s.catalog.edit = edit; });
  assert.equal(edited.catalog.edit, edit);
  assert.equal(edited.dirty, true);
});
