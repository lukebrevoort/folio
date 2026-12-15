import assert from 'node:assert/strict';
import { test } from 'node:test';
import { answer } from '../../app.ts';

const call = (name, args, native) => answer(name, args, null, null, native);

test('viewport invalidation and four page-scoped commands stay separate from ink writes', async () => {
  const events = [];
  const state = { ticket: 'mount', disabled: false, magnification: 1 };
  const native = {
    available: true,
    watch: topic => events.push(topic),
    later(request) {
      events.push(request);
      return request.op === 'viewport' ? state : { ok: request.ticket === 'mount' };
    },
  };
  assert.deepEqual(await call('zoomState', ['ios'], native), state);
  const commands = ['in', 'out', 'in', 'fit'];
  for (const command of commands) {
    assert.deepEqual(await call('zoomPage', ['A', 'mount', command], native), { ok: true });
  }
  assert.deepEqual(events, ['viewport', { op: 'viewport' },
    ...commands.map(command => ({ op: 'zoom', page: 'A', ticket: 'mount', command }))]);
  assert.deepEqual(await call('zoomPage', ['A', 'old', 'in'], native), { ok: false });
});

test('unknown command, absent identity or host and failed RPC refuse zoom', async () => {
  let requests = 0;
  const native = { available: true, watch() {}, later() { requests++; throw new Error('offline'); } };
  assert.equal((await call('zoomState', ['web'], native)).disabled, true);
  for (const args of [['A', 'mount', 'openPage'], ['', 'mount', 'in'], ['A', '', 'in']]) {
    assert.deepEqual(await call('zoomPage', args, native), { ok: false });
  }
  assert.equal(requests, 0);
  assert.equal((await call('zoomState', ['ios'], native)).disabled, true);
  assert.deepEqual(await call('zoomPage', ['A', 'mount', 'out'], native), { ok: false });
  assert.equal(requests, 2);
});
