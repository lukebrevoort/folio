// Appended to the public catalog's seed and protocol helpers in scratch only.
const scenario = process.argv[3];
const fault = scenario === 'save' || scenario === 'retry';
const stale = scenario.startsWith('stale-');
const [[a, a1], [b, b1]] = books;
const ink = 'Studio B2 post-write';
const marker = join(root, 'hit-' + scenario);
let h = await start(pair);
const home = await request(h);
const studio = home.catalog.items.find(i => i.id === b).parentID;
assert.equal(home.catalog.items.find(i => i.id === studio).title, 'Studio');
assert.deepEqual([a, b].map(id => home.catalog.items.find(i => i.id === id).title), ['Field notes', 'Field notes']);
assert.equal(home.catalog.items.find(i => i.id === a).parentID ?? '', '');
await mounted(await accept(home, 'openFirstPage', b, b1, studio), 'B');
await h.close();
const b2 = seed(pair, 'append', b);
const target = file(pair, b, b2);
const key = target.slice(pair.length + 1);
const bookDir = join(catalog(pair), 'folio-library', b);
const stored = () => JSON.parse(execFileSync('python3', ['-IB', '-c', [
  'import json,plistlib,sys', 'p=plistlib.loads(sys.stdin.buffer.read())',
  'print(json.dumps([p["id"],p["revision"],p["ink"].decode()]))'
].join('\n')], {input: readFileSync(target)}));
process.env.FOLIO_POSTWRITE_MARKER = marker;
if (fault || scenario === 'plain') process.env.FOLIO_POSTWRITE_TARGET = b2;

h = await start(pair);
let live = await mounted(await accept(await request(h), 'openNotebook', b, b1), 'B');
live = await mounted(await accept(live, 'openPage', b, b2), 'neighbor');
assert.deepEqual(live.catalog.items.find(i => i.id === b).pageIDs, [b1, b2]);
const initial = disk(pair);
assert.ok(existsSync(file(pair, a, a1)) && existsSync(file(pair, b, b1)));
assert.deepEqual(stored(), [b2, 0, 'neighbor']);

async function preWrite(edit) {
  const prior = disk(pair);
  const mode = statSync(bookDir).mode & 0o777;
  chmodSync(bookDir, 0o500);
  try { await assert.rejects(save(edit), /receiver refused/); }
  finally { chmodSync(bookDir, mode); }
  unchanged(pair, prior);
  const failed = await request(h, live);
  assert.deepEqual([failed.dirty, failed.failed, failed.catalog.edit], [true, true, edit]);
  return failed;
}

// A real positive receipt from this very visit gives us an old edit and revision.
const previous = await capture('Studio B2 previous');
live = await accept(await preWrite(previous), 'retry', b, b2);
const positive = h.ack;
assert.deepEqual([positive.ok, positive.savedEdit, positive.revision, positive.toVisit], [true, previous, '1', live.catalog.visit]);
assert.deepEqual(stored(), [b2, 1, 'Studio B2 previous']);
assert.equal(existsSync(marker), false);
const prior = disk(pair);
assert.deepEqual(prior, {...initial, [key]: prior[key]});
const edit = await capture(ink);
assert.notEqual(edit, previous);

async function attempt(displayed, alter = '') {
  const sent = [];
  let packet, ack, after, refusal, replayed = false;
  function replay() {
    replayed = true;
    return positive;
  }
  const response = await answer('route', [++serial, displayed, 'retry', b, b2, '', ''], null, null, {
    ...h, async later(q) {
      sent.push(q.phase ?? q.action);
      if (q.op === 'catalogAction') packet = q;
      const value = await h.later(q).catch(error => {
        if (q.op !== 'catalogAction') throw error;
        refusal = error.message;
        if (alter === 'late-positive') return replay();
        throw error;
      });
      if (q.op === 'catalogAction') {
        if (refusal) return value;
        ack = value;
        if (alter === 'stale-replay') return replay();
        if (alter === 'stale-edit') return {...ack, savedEdit: positive.savedEdit};
        if (alter === 'stale-revision') return {...ack, revision: positive.revision};
      }
      if (q.phase === 'after') {
        after = value.state;
        if (alter === 'stale-readback')
          return {...value, state: {...after, catalog: {...after.catalog, revision: positive.revision}}};
      }
      return value;
    }
  });
  assert.deepEqual([packet.target, packet.destination, packet.edit, packet.revision], [b, b2, edit, '1']);
  assert.equal(existsSync(marker), fault);
  assert.equal(response.serial, serial);
  assert.ok(response.error);
  assert.equal(response.confirmed, null);
  assert.ok(packet.serial > positive.serial);
  assert.equal(replayed, alter === 'late-positive' || alter === 'stale-replay');
  const readback = stale && alter !== 'stale-replay';
  assert.deepEqual(sent, readback ? ['before', 'retry', 'after'] : ['before', 'retry']);
  if (stale) {
    if (!readback) {
      assert.equal(after, undefined);
      // Inspect the real success independently after the bridge stopped on the old serial.
      after = (await h.later(read(displayed, 'after', packet.serial))).state;
    }
    assert.deepEqual([ack.ok, ack.savedEdit, ack.revision, after.catalog.revision, after.dirty],
      [true, edit, '2', '2', false]);
  } else {
    assert.equal(refusal, 'receiver refused');
    assert.equal(ack, undefined);
    assert.equal(after, undefined);
  }
  return packet;
}

let offered;
if (scenario === 'retry-ok') {
  const clean = await accept(await preWrite(edit), 'retry', b, b2);
  assert.deepEqual([h.ack.savedEdit, clean.catalog.revision, clean.dirty], [edit, '2', false]);
} else if (scenario === 'retry' || stale) {
  const pending = await preWrite(edit);
  offered = await attempt(pending, stale ? scenario : '');
} else if (fault) {
  await assert.rejects(save(edit), /receiver refused/);
} else {
  assert.equal(await save(edit), '2');
}
assert.equal(existsSync(marker), fault);
if (fault) {
  assert.equal(readFileSync(marker, 'utf8'), 'AFTER_WRITE ' + b2 + ' 2');
  console.log(scenario, readFileSync(marker, 'utf8'));
}
assert.deepEqual(stored(), [b2, 2, ink]);
const written = disk(pair);
assert.notEqual(prior[key], written[key]);
assert.deepEqual(written, {...prior, [key]: written[key]});
let actual = await request(h, live);
assert.deepEqual([actual.catalog.book, actual.active, actual.catalog.visit], [b, b2, live.catalog.visit]);
console.log(scenario, 'first report', JSON.stringify({failed: actual.failed, dirty: actual.dirty,
  editRetained: actual.catalog.edit === edit, activeRevision: actual.catalog.revision, disk: stored()}));

if (fault) {
  assert.deepEqual([actual.dirty, actual.failed, actual.catalog.edit, actual.catalog.revision], [true, true, edit, '1']);
  async function spent(packet) {
    await refused(packet);
    await refused(read(actual, 'after', packet.serial));
    assert.deepEqual(await request(h, actual), actual);
    unchanged(pair, written);
  }
  const first = offered ?? await attempt(actual);
  await spent(first);
  const fresh = await attempt(actual);
  assert.ok(fresh.serial > first.serial);
  await spent(fresh);
  await spent(await attempt(actual, 'late-positive'));
  // Replacing the surface must recover the pending bytes under the original visit.
  const retired = await h.later({test: 'retire'});
  actual = await mounted(await request(h, actual), ink);
  assert.deepEqual([actual.catalog.visit, actual.catalog.edit], [live.catalog.visit, edit]);
  await assert.rejects(save(edit, retired), /receiver refused/);
  await assert.rejects(save(edit), /receiver refused/);
  assert.equal((await route(actual, 'returnToLibrary')).confirmed, null);
  assert.deepEqual(await request(h, actual), actual);
  console.log('OBSERVED', scenario, 'duplicate and fresh Retry refused, stale success unconfirmed, no matching readback');
} else {
  assert.deepEqual([actual.dirty, actual.failed, actual.catalog.edit, actual.catalog.revision], [false, false, '', '2']);
  if (stale) console.log('CONTROL', scenario, 'real successful Retry, bridge refused mismatched confirmation');
}
const previousPid = h.pid;
await h.close();
unchanged(pair, written);
h = await start(pair);
assert.notEqual(h.pid, previousPid);
const cold = await request(h);
assert.equal(cold.catalog.recent, b);
assert.equal(cold.catalog.positions.find(p => p.notebookID === b).pageID, b2);
const resumed = await mounted(await accept(cold, 'openNotebook', b, b2), ink);
assert.notEqual(resumed.catalog.visit, actual.catalog.visit);
assert.deepEqual([resumed.catalog.book, resumed.active, resumed.catalog.revision, resumed.dirty, resumed.failed],
  [b, b2, '2', false, false]);
await h.close();
unchanged(pair, written);
console.log('PASS cold reopen', scenario, previousPid, h.pid, 'only B2 changed');
