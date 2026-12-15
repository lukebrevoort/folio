import assert from 'node:assert/strict';
import { test } from 'node:test';
import { answer } from '../app.ts';

const tool = { color: '#8730c1', width: 5.5, custom: ['#8730c1'], recents: ['#8730c1'] };
const book = '936592E4-4ECE-4B97-880F-2466DDC6D789';
const page = 'B7897238-692A-4996-A7CE-F717CDBA2238';
const visit = 'FA2F9036-53B6-468A-8B7B-882E4BA4A055';
const next = '2938C045-CA76-4941-952D-4E6D5ED0AA5B';
const edit = 'AC29F43D-6161-45D1-A1FC-9ACEBB61CE89';
const source = { book, page, visit, revision: '9007199254740993', edit, grid: '' };
const shelf = { book: '', page: '', visit, revision: '', edit: '', grid: '' };
const opened = { ...source, visit: next, edit: '' };
const saved = { ...opened, visit, revision: '9007199254740994' };
const receipt = {book, page, visit, from: source.revision, edit, revision: saved.revision};
const proof = { captured: edit, saved: receipt };
const ticket = '1676D4E0-35B1-4ECD-9F32-CA52011A8547';
const send = (op, scope, reply, revision = '') => answer('write',
  [op, book, page, revision, scope, '#23272c', 3.35, [], [], '', false], null, null,
  { available: true, later: reply });

const state = {
  ready: true, canvasMounted: true, visibleStrokeCount: 2, error: '',
  inLibrary: false, positions: [], items: [], recentID: book, recovery: false, scope: source,
  pages: [{ id: page, title: 'Page 1', revision: source.revision }],
  previews: [], ticket: '', canvasVisit: next, erasing: false, rtl: false,
  active: page, tool, dirty: true, failed: true, canUndo: true, canRedo: false,
};
const call = (source, args, native = null) => answer(source, args, null, null, native);
const command = (op, target, native, scope = source, rev = '', key = ticket, erasing = false) =>
  call('write', [op, book, target, rev, scope, tool.color, tool.width, tool.custom, tool.recents, key, erasing], native);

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
  const clean = { ...source, edit: '' };
  const grid = { ...clean, grid: next };
  const changed = { ...clean, revision: saved.revision };
  const cases = [
    ['library', clean, page, '', { ...shelf, visit: next }],
    ['showPages', clean, page, '', grid],
    ['dismissPages', grid, page, '', clean],
    ['openPage', grid, edit, '4', { ...opened, page: edit, revision: '4' }],
    ['undo', clean, page, '', changed], ['redo', clean, page, '', changed],
    ['retry', source, page, '', changed], ['saveTool', clean, page, '', clean],
    ['usePen', clean, page, '', clean], ['useEraser', clean, page, '', clean],
  ];
  for (const [op, from, target, revision, selected] of cases) {
    const sent = [];
    const native = { available: true, later: request => { sent.push(request); return { ok: true, request, selected, ...proof, tool, erasing: op === 'useEraser' }; } };
    assert.deepEqual(await command(op, target, native, from, revision), { ok: true, error: '' });
    const expected = { op, book, page: target, revision, source: from };
    if (['undo', 'redo', 'usePen', 'useEraser', 'saveTool'].includes(op)) expected.ticket = ticket;
    if (op === 'saveTool') Object.assign(expected, { tool, erasing: false });
    assert.deepEqual(sent, [expected]);
  }
});

test('native refusal and transport failure cannot become successful saves', async () => {
  const refusal = { ok: false, error: 'Unsaved ink' };
  const refused = { available: true, later: () => refusal };
  assert.deepEqual(await command('retry', page, refused), refusal);
  const refusedWithoutDetail = { available: true, later: () => ({}) };
  assert.equal((await command('retry', page, refusedWithoutDetail)).ok, false);
  const broken = { available: true, watch() {}, later: () => Promise.reject(new Error('offline')) };
  assert.equal((await command('retry', page, broken)).ok, false);
  assert.equal((await call('writingState', ['ios'], broken)).ready, false);
  assert.equal((await command('unknown', page, refused)).ok, false);
});

test('open acknowledges the original shelf visit and both destination IDs', async () => {
  const result = await send('openNotebook', shelf, request => {
    assert.deepEqual(request, { op: 'openNotebook', book, page, revision: '', source: shelf });
    return { ok: true, request, selected: opened };
  });
  assert.deepEqual(result, { ok: true, error: '' });
});

test('no bare or stale success, even for the same page in a later visit', async () => {
  assert.equal((await send('retry', source, () => ({ ok: true }))).ok, false);
  for (const change of [{ book: next }, { page: next }, { visit: next }, { edit: next },
                        { revision: '9007199254740992' }, { grid: next }]) {
    const result = await send('retry', source, request =>
      ({ ok: true, request: { ...request, source: { ...source, ...change } }, ...proof, selected: saved }));
    assert.equal(result.ok, false);
  }
  const result = await send('retry', source, request => ({ ok: true, request, ...proof, selected: saved }));
  assert.equal(result.ok, true);
});

test('the selected page must prove the requested open and the committed revision must advance', async () => {
  for (const change of [{ book: next }, { page: next }, { visit }, { edit }, { revision: '' }]) {
    assert.equal((await send('openNotebook', shelf, request =>
      ({ ok: true, request, selected: { ...opened, ...change } }))).ok, false);
  }
  for (const change of [{ visit: next }, { book: next }, { page: next }, { revision: source.revision },
                        { revision: '01' }, { revision: '18446744073709551616' }, { edit }]) {
    assert.equal((await send('retry', source, request =>
      ({ ok: true, request, ...proof, selected: { ...saved, ...change } }))).ok, false);
  }
});


test('a matching selection and newer revision alone cannot confirm the captured edit', async () => {
  for (const op of ['retry', 'undo', 'redo']) {
    const scope = op === 'retry' ? source : { ...source, edit: '' };
    const attempt = extra => command(op, page, { available: true, later: request =>
      ({ ok: true, request, selected: saved, ...extra }) }, scope);
    assert.equal((await attempt({})).ok, false);
    assert.equal((await attempt({ ...proof, captured: next })).ok, false);
    for (const mismatch of [{book: next}, {page: next}, {visit: next}, {from: '1'}, {edit: next}, {revision: '8'}])
      assert.equal((await attempt({ ...proof, saved: {...receipt, ...mismatch} })).ok, false);
    if (op === 'retry') assert.equal((await attempt({captured: next, saved: {...receipt, edit: next}})).ok, false);
    assert.equal((await attempt(proof)).ok, true);
  }
});

test('controls require fresh tickets and exact mode, style, and owner echoes', async () => {
  const clean = { ...source, edit: '' };
  let calls = 0;
  const never = { available: true, later: () => { calls++; } };
  for (const op of ['undo', 'redo', 'usePen', 'useEraser', 'saveTool']) {
    for (const key of ['', 'old', null]) assert.equal((await command(op, page, never, clean, '', key)).ok, false);
    for (const scope of [source, { ...clean, grid: next }]) assert.equal((await command(op, page, never, scope)).ok, false);
    const stale = { available: true, later: request => ({ ok: true, request: { ...request, ticket: next },
      selected: op === 'undo' || op === 'redo' ? saved : clean, ...proof, tool, erasing: op === 'useEraser' }) };
    assert.equal((await command(op, page, stale, clean)).ok, false);
  }
  assert.equal((await command('newPage', page, never, clean)).ok, false);
  assert.equal(calls, 0);
  const style = (changed, echoed = {}) => command('saveTool', page, { available: true, later: request =>
    ({ ok: true, request: { ...request, ...echoed }, selected: clean, tool, erasing: false, ...changed }) }, clean);
  for (const change of [{ width: 3 }, { color: '#ffffff' }, { custom: [] }, { recents: [] }]) {
    assert.equal((await style({ tool: { ...tool, ...change } })).ok, false);
    assert.equal((await style({}, { tool: { ...tool, ...change } })).ok, false);
  }
  assert.equal((await style({ erasing: true })).ok, false);
  assert.equal((await style({})).ok, true);
});

test('a wrong image owner, revision or duplicate is unavailable before a tap', async () => {
  const scope = { ...source, edit: '', grid: next };
  const preview = { book, page, revision: source.revision, image: 'data:image/png;base64,AA==', blank: false };
  const target = { ...state, scope, previewStart: 0, dirty: false, failed: false };
  const read = reply => call('writingState', ['ios'], { available: true, watch() {}, later: () => reply });
  assert.deepEqual((await read({ ...target, previews: [preview] })).previews, [preview]);
  for (const difference of [{book: next}, {revision: '1'}, {page: edit}]) {
    const answer = await read({ ...target, previews: [{ ...preview, ...difference }] });
    assert.deepEqual(answer.previews, [{ ...preview, image: '', revision: '' }]);
  }
  assert.equal((await read({ ...target, previewStart: 1, previews: [preview] })).previews.length, 0);
  const duplicate = await read({ ...target, pages: [...target.pages, { ...target.pages[0], id: edit }],
    previews: [preview, preview] });
  assert.equal(duplicate.previews.filter(row => row.image !== '').length, 0);
});

test('a page range change preserves selection and retires the old grid', async () => {
  const grid = { ...source, edit: '', grid: next };
  for (const op of ['earlierPages', 'laterPages']) {
    const select = selected => command(op, page, { available: true, later: request =>
      ({ ok: true, selected, request }) }, grid);
    assert.equal((await select(grid)).ok, false);
    assert.equal((await select({ ...grid, grid: ticket, page: edit })).ok, false);
    assert.equal((await select({ ...grid, grid: ticket })).ok, true);
  }
});

test('first-page creation and interrupted first open require their own Library receipt', async () => {
  const issue = (target, delta = {}) => command('openFirstPage', target, { available: true, later: request =>
    ({ok: true, request, selected: { ...opened, revision: '0' }, firstPage: {notebookID: book, pageID: page}, ...delta}) }, shelf);
  for (const target of ['', page]) {
    assert.equal((await issue(target)).ok, true);
    for (const forged of [
      { firstPage: null }, { firstPage: {notebookID: edit, pageID: page} },
      { firstPage: {notebookID: book, pageID: edit} }, { selected: { ...opened, visit } },
      { selected: { ...opened, grid: ticket } }, { selected: { ...opened, edit } },
      { selected: { ...opened, page: edit, revision: '0' } },
      { request: {op: 'openNotebook', book, page: target, source: shelf, revision: ''} },
      { request: {op: 'openFirstPage', book, page: target, source: {...shelf, visit: ticket}, revision: ''} },
    ]) assert.equal((await issue(target, forged)).ok, false);
  }
  assert.equal((await issue('', { selected: opened })).ok, false);
  assert.equal((await issue(edit)).ok, false);
  let calls = 0;
  const forbidden = {available: true, later() { calls++; throw new Error('invalid request'); }};
  for (const [op, target, scope, revision] of [
    ['openNotebook', '', shelf, ''], ['openFirstPage', '', source, ''],
    ['openFirstPage', 'bad', shelf, ''], ['openFirstPage', page, shelf, '1'],
    ['openFirstPage', '', {...shelf, grid: next}, ''], ['retry', '', shelf, ''],
  ]) assert.equal((await command(op, target, forbidden, scope, revision)).ok, false);
  assert.equal(calls, 0);
});

test('only a fresh catalog receipt for this sheet and folder can confirm placement', async () => {
  const args = ['submit', 'notebook', '', 'Field notes', [page], shelf];
  const accepted = { ok: true, selected: {...shelf, visit: next},
    catalog: { path: [page], draft: '', created: book, offered: book } };
  const issue = (transform, input = args) => call('catalogAction', input, {
    available: true, later: request => transform({ ...accepted, request }) });
  assert.deepEqual(await issue(a => a), {ok: true, error: ''});
  for (const transform of [
    a => ({...a, selected: shelf}), a => ({...a, selected: opened}),
    a => ({...a, catalog: null}),
    ...[{draft: 'notebook'}, {path: []}, {created: ''}, {offered: edit}].map(delta =>
      a => ({...a, catalog: {...a.catalog, ...delta}})),
    ...[{source: {...shelf, visit: next}}, {title: 'Other'}, {path: []}, {kind: 'folder'},
      {destination: edit}, {verb: 'cancel'}].map(delta => a => ({...a, request: {...a.request, ...delta}}))
  ]) assert.equal((await issue(transform)).ok, false);
  let count = 0;
  const native = {available: true, later: () => { count++; return {ok: false}; }};
  for (const [index, value] of [[0, 'move'], [1, 'file'], [2, page], [3, ' '], [4, null], [4, ['bad']],
                               [4, [page, page]], [5, source]]) {
    assert.equal((await call('catalogAction', args.with(index, value), native)).ok, false);
  }
  assert.equal((await command('newPage', page, native, {...source, edit: '', grid: next})).ok, false);
  assert.equal(count, 0);
});
