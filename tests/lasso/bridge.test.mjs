import assert from 'node:assert/strict';
import { test } from 'node:test';
import { lasso, unavailableSelection } from '../../lasso.ts';

const run = (args, later) => lasso(args, null, null, { available: true, later });

test('the exact captured path, original page and one ticket cross the native boundary', async () => {
  const sent = [];
  for (const [action, path] of [['select', '20,20 70,20 70,65 20,65 20,20'], ['move', '30,32 70,52'],
    ['copy', ''], ['paste', ''], ['cancel', '']]) {
    const args = ['A', action, 'down', path];
    const result = await run(args, request => { sent.push(request); return { ok: true }; });
    assert.deepEqual(result, { ok: true, error: '' });
    assert.deepEqual(sent.pop(), { op: 'lasso', page: 'A', action, ticket: 'down', path });
  }
});

test('missing ownership, wrong operation, stray paths and unavailable hosts cannot dispatch', async () => {
  let calls = 0;
  const later = () => { calls++; return { ok: true }; };
  for (const args of [['A', 'move', 'down', ''], ['', 'copy', 'down', ''], ['A', 'undo', 'down', ''],
    ['A', 'paste', unavailableSelection.ticket, ''], ['A', 'copy', 'down', '0,0'], ['A', 'copy', 'down']]) {
    assert.equal((await run(args, later)).ok, false);
  }
  assert.equal((await lasso(['A', 'copy', 'down', ''], null, null, { available: false, later })).ok, false);
  assert.equal(calls, 0);
});

test('refusal, missing response and transport failure cannot become successful moves', async () => {
  const args = ['A', 'move', 'down', '30,32 70,52'];
  const refusal = { ok: false, error: 'Selection changed.' };
  assert.deepEqual(await run(args, () => refusal), refusal);
  assert.equal((await run(args, () => ({}))).ok, false);
  assert.equal((await run(args, () => { throw new Error('disconnected'); })).ok, false);
});
