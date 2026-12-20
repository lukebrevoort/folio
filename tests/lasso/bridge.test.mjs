import assert from 'node:assert/strict';
import { test } from 'node:test';
import { lasso, unavailableSelection } from '../../lasso.ts';

const page = '12345678-1234-4234-8234-123456789012';
const book = '12345678-1234-8234-8234-123456789012';
const visit = '90abcdef-1234-4234-8234-123456789012';
const revision = '18446744073709551615';
const scope = [book, visit, revision];
const run = (args, later) => lasso(args, null, null, { available: true, later });

test('the exact captured path, original page and one ticket cross the native boundary', async () => {
  const sent = [];
  for (const [action, path] of [['select', '20,20 70,20 70,65 20,65 20,20'], ['move', '30,32 70,52'],
    ['copy', ''], ['cut', ''], ['paste', ''], ['cancel', '']]) {
    const args = [page, action, 'down', path, ...scope];
    const result = await run(args, request => { sent.push(request); return { ok: true }; });
    assert.deepEqual(result, { ok: true, error: '' });
    assert.deepEqual(sent.pop(), { op: 'lasso', page, action, ticket: 'down', path, book, visit, revision, source: page, folder: '' });
  }
});

test('missing ownership, wrong operation, stray paths and unavailable hosts cannot dispatch', async () => {
  let calls = 0;
  const later = () => { calls++; return { ok: true }; };
  for (const args of [[page, 'move', 'down', ''], ['', 'copy', 'down', ''], [page, 'undo', 'down', ''],
    [page, 'paste', unavailableSelection.ticket, ''], [page, 'copy', 'down', '0,0'],
    [page, 'cut', 'down', '0,0'], [page, 'cut', '', ''], [page, 'copy', 'down']]) {
    assert.equal((await run([...args, ...scope], later)).ok, false);
  }
  for (const fields of [[], [book, '', '0'], ['bad', visit, '0'], [book, visit, '01'],
    [book, visit, '18446744073709551616'], [book, visit, 1]]) {
    assert.equal((await run([page, 'copy', 'down', '', ...fields], later)).ok, false);
  }
  assert.equal((await lasso([page, 'copy', 'down', '', ...scope], null, null, { available: false, later })).ok, false);
  assert.equal(calls, 0);
});

test('refusal, missing response and transport failure cannot become successful moves', async () => {
  const args = [page, 'move', 'down', '30,32 70,52', ...scope];
  const refusal = { ok: false, error: 'Selection changed.' };
  assert.deepEqual(await run(args, () => refusal), refusal);
  assert.equal((await run(args, () => ({}))).ok, false);
  assert.equal((await run(args, () => { throw new Error('disconnected'); })).ok, false);
});
