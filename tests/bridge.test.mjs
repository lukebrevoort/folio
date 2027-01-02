import assert from 'node:assert/strict';
import { test } from 'node:test';
import { answer } from '../app.ts';

const tool = { color: '#8730c1', width: 5.5, custom: ['#8730c1'], recents: ['#8730c1'] };
const book = '00112233-4455-4677-8899-AABBCCDDEEFF';
const visit = '00112233-4455-4677-8899-AABBCCDDEEFA';
const a = '00112233-4455-4677-8899-AABBCCDDEEFB';
const b = '00112233-4455-4677-8899-AABBCCDDEEFC';
const scope = { book, visit, source: b, revision: '18446744073709551614', folder: '' };
const state = {
  ready: true, canvasMounted: true, visibleStrokeCount: 2, error: '', pages: [{ id: a, title: 'Page 1' }, { id: b, title: 'Page 2' }],
  active: b, book, visit, revision: scope.revision, tool, dirty: true, failed: true, canUndo: true, canRedo: false,
};
const call = (source, args, native = null) => answer(source, args, null, null, native);
const command = (op, page, native, fields = scope) =>
  call('write', [op, page, tool.color, tool.width, tool.custom, tool.recents,
    fields.book, fields.visit, fields.source, fields.revision, fields.folder], native);

test('Simulator choice binds one exact visit and never dispatches a page command', async () => {
  const sent = [];
  const change = (args, native) => call('fingerInput',args,native);
  const host = { available:true, later:packet => { sent.push(packet); return {ok:true}; } };
  const valid = ['swipe', a, b, book, visit, scope.revision];
  for (const [index,value] of [[0,'newPage'], [1,''], [2,'a'], [3,''], [4,'old'],
    [5,'18446744073709551616'], [5,1], [5,'00']]) {
    assert.equal((await change(valid.with(index,value),host)).ok,false);
  }
  assert.equal((await change(valid)).ok,false);
  assert.equal((await change([...valid,'newPage'],host)).ok,false);
  assert.equal((await change(valid,{available:true,later:()=>({})})).ok,false);
  assert.equal((await change(valid,{available:true,later:()=>{throw Error('offline');}})).ok,false);
  for (const mode of ['swipe','draw']) assert.equal((await change(valid.with(0,mode),host)).ok,true);
  assert.deepEqual(sent,['swipe','draw'].map(mode=>({op:'fingerInput',mode,ticket:a,page:b,...scope})));
});

test('unsupported hosts report unavailable and never call the module', async () => {
  const never = () => assert.fail('unsupported host called the native module');
  const native = { available: true, watch: never, later: never };
  assert.equal((await call('writingState', ['web'], native)).ready, false);
  const unavailable = await call('writingState', ['ios']);
  assert.equal(unavailable.ready, false);
  assert.equal(unavailable.canvasMounted, false);
  assert.equal(unavailable.undoTicket, '');
  assert.equal(unavailable.redoTicket, '');
});

test('native state is observed and unsaved or undo state is preserved', async () => {
  const events = [];
  const native = {
    available: true,
    watch: topic => events.push(topic),
    later: request => { events.push(request); return state; },
  };
  assert.deepEqual(await call('writingState', ['ios'], native), state);
  assert.deepEqual(events, ['writing', { op: 'state', eraserModes: true, fitPage: true, boardLinks: true }]);
});

test('page-scoped commands and tool changes reach native with only their expected fields', async () => {
  const sent = [];
  const native = { available: true, later: request => { sent.push(request); return { ok: true }; } };
  for (const [op, page] of [['newPage', b], ['openPage', a], ['retry', b], ['saveTool', b], ['returnToLibrary', b]]) {
    assert.deepEqual(await command(op, page, native), { ok: true, error: '' });
  }
  const cover = { book, visit, source: '', revision: '', folder: a };
  assert.equal((await command('openNotebook', b, native, cover)).ok, true);
  assert.deepEqual(sent, [
    { op: 'newPage', page: b, ...scope }, { op: 'openPage', page: a, ...scope },
    { op: 'retry', page: b, ...scope }, { op: 'saveTool', page: b, ...scope, tool },
    { op: 'returnToLibrary', page: b, ...scope }, { op: 'openNotebook', page: b, ...cover },
  ]);
});

test('history requires the current action ticket and an exact one-action receipt', async () => {
  const sent = [];
  const native = { available: true, later: packet => {
    sent.push(packet);
    return { ok: true, error: '', receipt: { ...packet } };
  }};
  const args = ['undo', b, book, visit, scope.revision, a];
  for (const op of ['undo', 'redo']) assert.equal((await command(op, b, native)).ok, false);
  for (const [index,value] of [[0,'openPage'], [1,''], [2,null], [3,'x'], [4,'01'], [5,''], [5,2]]) {
    assert.equal((await call('stepHistory', args.with(index, value), native)).ok, false);
  }
  for (const bad of [args.slice(0,-1), [...args, 'extra']]) {
    assert.equal((await call('stepHistory', bad, native)).ok, false);
  }
  assert.equal(sent.length, 0);
  const packet = { op:'undo', page:b, ...scope, ticket:a };
  const second = '00112233-4455-4677-8899-AABBCCDDEEF1';
  assert.deepEqual(await call('stepHistory', args, native), { ok:true, error:'' });
  assert.deepEqual(await call('stepHistory', args.with(0,'redo').with(5,second), native), { ok:true, error:'' });
  assert.deepEqual(sent, [packet, {...packet, op:'redo', ticket:second}]);
  const stale = { available:true, later: captured => {
    captured.ticket = a;
    return {ok:true, error:'', receipt:captured};
  }};
  assert.equal((await call('stepHistory', args.with(5,second), stale)).ok, false);

  const receive = reply => call('stepHistory', args, {available:true, later:() => reply});
  for (const patch of [{op:'redo'}, {page:a}, {source:a}, {book:a}, {visit:a}, {revision:'4'},
    {folder:a}, {ticket:b}, {ticket:undefined}, {extra:true}]) {
    assert.equal((await receive({ok:true, error:'', receipt:{...packet, ...patch}})).ok, false);
  }
  for (const reply of [{ok:true}, {ok:true, error:'', receipt:null}, {ok:false, receipt:packet},
    {ok:1, error:'', receipt:packet}, {ok:true, error:'not saved', receipt:packet}]) {
    assert.equal((await receive(reply)).ok, false);
  }
});

test('missing ownership, invalid revision, mixed surfaces and fabricated gesture commands never reach native', async () => {
  let calls = 0;
  const native = { available: true, later: () => { calls++; return { ok: true }; } };
  for (const bad of [{book: ''}, {visit: 'stale'}, {source: a}, {folder: a}, {revision: 2}, {revision: '01'}, {revision: '18446744073709551616'}]) {
    assert.equal((await command('returnToLibrary', b, native, {...scope, ...bad})).ok, false);
  }
  assert.equal((await command('openNotebook', b, native)).ok, false);
  assert.equal((await command('openNotebook', b, native, {...scope, source:'', revision:'', folder:'bad'})).ok, false);
  assert.equal((await command('swipe', b, native)).ok, false);
  assert.equal((await call('write', ['openPage', a, tool.color, tool.width, [], []], native)).ok, false);
  assert.equal(calls, 0);
});

test('native refusal and transport failure cannot become successful saves', async () => {
  const refusal = { ok: false, error: 'Unsaved ink' };
  const refused = { available: true, later: () => refusal };
  assert.deepEqual(await command('retry', b, refused), refusal);
  const refusedWithoutDetail = { available: true, later: () => ({}) };
  assert.equal((await command('retry', b, refusedWithoutDetail)).ok, false);
  const broken = { available: true, watch() {}, later: () => Promise.reject(new Error('offline')) };
  assert.equal((await command('retry', b, broken)).ok, false);
  assert.equal((await call('writingState', ['ios'], broken)).ready, false);
  assert.equal((await command('unknown', b, refused)).ok, false);
});

test('Eraser mode requires an exact visit-bound receipt and refuses malformed packets', async () => {
  const args = ['pixel', a, b, book, visit, scope.revision];
  const packet = {op:'eraserMode', mode:'pixel', ticket:a, page:b, book, visit, revision:scope.revision};
  const change = (fields, later) => call('setEraserMode', fields, {available:true, later});
  let calls = 0;
  for (const [i, value] of [[0,'bitmap'], [1,''], [2,''], [3,''], [4,''], [5,'00'], [5,'18446744073709551616']]) {
    assert.equal((await change(args.with(i,value), () => calls++)).ok,false);
  }
  assert.equal((await change([...args,'extra'], () => calls++)).ok,false);
  assert.equal(calls,0);
  for (const receipt of [null, {}, {...packet, extra:''}, ...Object.keys(packet).map(k => ({...packet,[k]:'wrong'}))]) {
    assert.equal((await change(args, () => ({ok:true,error:'',receipt}))).ok,false);
  }
  for (const mode of ['stroke','pixel']) {
    const result = await change(args.with(0,mode), request => {
      assert.deepEqual(request,{...packet, mode});
      return {ok:true, error:'', receipt:request};
    });
    assert.deepEqual(result,{ok:true,error:''});
  }
});

test('Fit requires a single scoped request and an exact host acknowledgement', async () => {
  const args = [a,b,book,visit,scope.revision];
  const packet = {op:'fitPage',ticket:a,page:b,book,visit,revision:scope.revision};
  const fit = (fields, later) => call('fitPage', fields, {available:true, later});
  for (const fields of [...args.map((_,i) => args.with(i,'')),args.with(4,'01'),[...args,'extra']]) {
    let calls = 0;
    assert.equal((await fit(fields, () => calls++)).ok,false);
    assert.equal(calls,0);
  }
  for (const receipt of [null,{}, {...packet,extra:''}, ...Object.keys(packet).map(k => ({...packet,[k]:'wrong'}))]) {
    assert.equal((await fit(args, () => ({ok:true,error:'',receipt}))).ok,false);
  }
  assert.deepEqual(await fit(args, request => {
    assert.deepEqual(request,packet);
    return {ok:true,error:'',receipt:request};
  }), {ok:true,error:''});
});
