import assert from 'node:assert/strict';
import { test } from 'node:test';
import { answer } from '../app.ts';

const tool = { color: '#8730c1', width: 5.5, custom: ['#8730c1'], recents: ['#8730c1'] };
const state = {
  ready: true, inLibrary: false, canvasMounted: true, visibleStrokeCount: 2, error: '', pages: [{ id: 'a', title: 'Page 1' }, { id: 'b', title: 'Page 2' }],
  active: 'b', tool, dirty: true, failed: true, canUndo: true, canRedo: false,
};
const call = (source, args, native = null) => answer(source, args, null, null, native);
const command = (op, page, native) =>
  call('write', [op, page, tool.color, tool.width, tool.custom, tool.recents], native);

test('unsupported hosts report unavailable and never call the module', async () => {
  const never = () => assert.fail('unsupported host called the native module');
  const native = { available: true, watch: never, later: never };
  assert.equal((await call('writingState', ['web'], native)).ready, false);
  const unavailable = await call('writingState', ['ios']);
  assert.equal(unavailable.ready, false);
  assert.equal(unavailable.canvasMounted, false);
});

test('native state is observed and unsaved or undo state is preserved', async () => {
  const events = [];
  const native = {
    available: true,
    watch: topic => events.push(topic),
    later: request => { events.push(request); return state; },
  };
  assert.deepEqual(await call('writingState', ['ios'], native), state);
  assert.deepEqual(events, ['writing', { op: 'state' }]);
});

test('page-scoped commands and tool changes reach native with only their expected fields', async () => {
  const sent = [];
  const native = { available: true, later: request => { sent.push(request); return { ok: true }; } };
  for (const [op, page] of [['recoverPage', 'a'], ['continueWriting', 'b'], ['libraryHome', 'b'], ['newPage', 'a'], ['openPage', 'b'], ['undo', 'b'], ['redo', 'b'], ['retry', 'b'], ['saveTool', 'b']]) {
    assert.deepEqual(await command(op, page, native), { ok: true, error: '' });
  }
  assert.deepEqual(sent, [
    { op: 'recoverPage', page: 'a' }, { op: 'continueWriting', page: 'b' }, { op: 'libraryHome', page: 'b' },
    { op: 'newPage', page: 'a' }, { op: 'openPage', page: 'b' }, { op: 'undo', page: 'b' },
    { op: 'redo', page: 'b' }, { op: 'retry', page: 'b' }, { op: 'saveTool', page: 'b', tool },
  ]);
});

test('native refusal and transport failure cannot become successful saves', async () => {
  const refusal = { ok: false, error: 'Unsaved ink' };
  const refused = { available: true, later: () => refusal };
  assert.deepEqual(await command('retry', 'b', refused), refusal);
  const refusedWithoutDetail = { available: true, later: () => ({}) };
  assert.equal((await command('retry', 'b', refusedWithoutDetail)).ok, false);
  const broken = { available: true, watch() {}, later: () => Promise.reject(new Error('offline')) };
  assert.equal((await command('retry', 'b', broken)).ok, false);
  assert.equal((await call('writingState', ['ios'], broken)).ready, false);
  assert.equal((await command('unknown', 'b', refused)).ok, false);
});

test('empty catalog offers recovery without presenting a replacement page', async () => {
  const native = { available: true, watch() {}, later: () => ({ catalogRecoveryRequired: true }) };
  const recovery = await call('writingState', ['ios'], native);
  assert.equal(recovery.ready, false);
  assert.equal(recovery.active, '');
  assert.deepEqual(recovery.pages, []);
  assert.match(recovery.error, /Restore the notebook files, then try again/);
});
