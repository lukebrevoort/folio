import assert from 'node:assert/strict';
import { test } from 'node:test';
import { answer } from '../../app.ts';

const save = (page, id, native, session = 's1') => answer('savePaper', [page, session, id], null, null, native);

test('paper requests carry the captured session, page and stable template values', async () => {
  const sent = [];
  const native = { available: true, later: request => { sent.push(request); return { ok: true }; } };
  const ids = ['blank', 'ruled', 'grid', 'dot-grid'];
  for (const id of ids) assert.equal((await save('page-a', id, native)).ok, true);
  assert.equal((await save('', 'grid', native)).ok, false);
  assert.equal((await save('page-a', 'future', native)).ok, false);
  assert.equal((await save('page-a', 'grid', native, '')).ok, false);
  assert.deepEqual(sent, ids.map(templateId => ({ op: 'savePaper', page: 'page-a', session: 's1', templateId })));
});

test('unavailable, refused, malformed and rejected paper saves never succeed', async () => {
  for (const later of [() => ({ ok: false }), () => ({}), () => Promise.reject(new Error())]) {
    assert.equal((await save('page-b', 'ruled', { available: true, later })).ok, false);
  }
  assert.equal((await save('page-b', 'ruled', null)).ok, false);
});
