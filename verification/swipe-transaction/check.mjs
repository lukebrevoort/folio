// Bounded swipe transaction. Run with node check.mjs or bun check.mjs.
// The controller is a model, never linked to the app. See README.md.
const LIMIT = { downs: 5, edits: 2, retries: 1 };
if (LIMIT.downs > 30) throw Error('The sent-request bitset needs a larger representation');

function initial(order, ink) {
  return {
    // Input history. cut records how many downs preceded the one reactivation.
    order, downs: 0, cut: -1, fit: true, edit: 1, retries: 0,
    // Ink state and the independent saved source snapshot.
    ink, durable: ink === 'saved' ? 1 : 0, revision: ink === 'saved' ? 1 : 0,
    // A positive save ID is a turn. A negative ID is a save-only Retry.
    finger: 0, captured: 0, save: 0, sent: 0, armed: false,
    // Publication is separate from requesting an append.
    phase: 'open', issued: 0, reserved: '', interrupted: false,
    ids: order, active: 'B', neighbor: 'A@1:mark', blank: null, blankRevision: null, writes: 0,
    // Monitor only. Never consulted by the controller.
    witness: 0, origin: 0,
  };
}

// Each physical attempt has a unique ordinal. Its local counter repeats after
// a new visit to B. A blocked attempt can still deliver a raw lift later.
function local(s, id) {
  return s.cut >= 0 && id > s.cut ? id - s.cut : id;
}

function* inputs(s) {
  // Deliveries can arrive late, repeatedly, or while a new request is live.
  for (let i = 1; i <= s.downs; ++i) {
    yield ['lift', i];
    if (i === s.finger) yield ['stale-context', i];
    if (s.sent & (1 << i)) {
      yield ['ok', i];
      yield ['refuse', i];
    }
    if (s.issued) yield ['publish', i];
  }
  for (let i = 1; i <= s.retries; ++i) {
    yield ['ok', -i];
    yield ['refuse', -i];
  }
  if (s.downs < LIMIT.downs) yield ['down'];
  if (s.phase === 'issued') {
    yield ['cancel'];
    yield ['lost-before', s.issued];
    yield ['lost-after', s.issued];
  }
  if (s.phase !== 'open') return;
  yield [s.fit ? 'zoom' : 'fit'];
  yield ['cancel'];
  yield ['pencil'];
  yield ['mixed'];
  if (s.save) {
    // Correct invocation, malformed result. Different from an old invocation.
    for (const kind of ['wrong-edit', 'wrong-visit', 'wrong-page', 'no-advance']) {
      yield [kind, s.save];
    }
  } else {
    if (s.cut < 0 && s.downs) yield ['reactivate'];
    if (s.edit < LIMIT.edits) yield ['edit'];
    if (s.ink === 'refused') {
      if (s.retries < LIMIT.retries) yield ['retry'];
      yield ['offer-draft'];
    }
  }
}

function step(s, [kind, id], bug) {
  const n = { ...s };
  function interrupt() {
    n.finger = n.captured = 0;
    if (bug !== 'revive-canceled') n.armed = false;
    if (bug === 'cancel-reserve' && s.save) n.reserved = 'C';
  }
  function issue(ticket) {
    n.phase = 'issued';
    n.issued = ticket;
    n.reserved = bug === 'reserve-existing' ? 'A' : 'C';
    if (bug === 'select-early') n.active = 'C';
  }

  // InkNotebook.create may already have written. Late cancellation cannot
  // withdraw its reservation or let a second writer try again.
  if (kind === 'publish' || kind === 'lost-after' || kind === 'lost-before') {
    if (id !== s.issued && bug !== 'foreign-publication') {
      if (bug === 'foreign-lock' && s.phase === 'issued') n.phase = 'reconcile';
      return n;
    }
    if (s.phase !== 'issued' && !(bug === 'publish-twice' && s.phase === 'selected')) return n;
    if (kind !== 'lost-before' && bug !== 'drop-publish') {
      const page = bug === 'wrong-uuid' ? 'D' : s.reserved;
      n.ids += page;
      n.writes++;
      if (bug === 'touch-source') n.durable = 0;
      n.active = bug === 'select-old' ? 'B' : page;
      n.blank = bug === 'copy-ink' ? 'mark' : '';
      n.blankRevision = bug === 'copy-revision' ? s.revision : 0;
      if (bug === 'touch-neighbor') n.neighbor = 'A@2:mark';
      n.reserved = '';
    }
    n.phase = kind === 'publish' && (!s.interrupted || bug === 'late-select')
      ? 'selected' : 'reconcile';
    return n;
  }
  if (s.phase !== 'open') {
    if (s.phase === 'issued' && kind === 'cancel' &&
        !(bug === 'lost-later-cancel' && s.downs >= 2)) n.interrupted = true;
    if (s.phase === 'reconcile' && bug === 'reuse-uncertain' && kind === 'down') n.phase = 'open';
    return n;
  }

  switch (kind) {
    case 'reactivate':
      n.cut = s.downs;
      interrupt();
      break;
    case 'edit':
      n.edit++;
      n.ink = 'draft';
      break;
    case 'zoom':
      n.fit = false;
      if (bug !== 'forget-zoom' && !(bug === 'forget-zoom-await' && s.armed)) interrupt();
      break;
    case 'fit':
      n.fit = true;
      break;
    case 'pencil':
    case 'mixed':
    case 'cancel':
      if (bug !== 'forget-pencil' || kind !== 'pencil') interrupt();
      break;
    case 'down':
      n.downs++;
      if (s.finger) {
        interrupt(); // Second live contact.
      } else if ((!s.save || (bug === 'admit-busy' && !s.armed)) &&
                 (s.ink !== 'refused' || bug === 'take-refused') &&
                 (s.fit || bug === 'admit-zoom')) {
        n.finger = n.downs;
        n.captured = s.edit;
        if (bug === 'take-refused' && s.ink === 'refused') n.ink = 'draft';
      }
      break;
    case 'stale-context': // Wrong notebook, page or order in the live context at lift.
    case 'lift':
      if (!s.finger || s.save) break;
      if (id !== s.finger && bug === 'drop-fresh-finger') n.finger = n.captured = 0;
      if (id !== s.finger && bug !== 'reuse-pointer' &&
          !(bug === 'reuse-serial' && local(s, id) === local(s, s.finger))) break;
      n.finger = n.captured = 0;
      if (kind === 'stale-context' && bug !== 'stale-context') break;
      if ((!s.fit && bug !== 'admit-zoom') ||
          (s.edit !== s.captured && bug !== 'ignore-edit')) break;
      if (s.order !== 'AB' && bug !== 'any-page') {
        n.phase = 'existing'; // Stop at the existing-page branch, before its own save/open.
        break;
      }
      if (s.ink === 'saved' && s.durable === s.edit && bug !== 'drop-turn') issue(id);
      if (s.ink === 'draft') {
        n.sent |= 1 << id;
        n.save = bug === 'drop-fifth-save' && s.downs === 5 ? 0 : id;
        if (bug === 'pending-reserve') n.reserved = 'C';
        n.armed = true;
        if (bug === 'early-issue') issue(id);
      }
      break;
    case 'offer-draft':
      n.ink = 'draft';
      break;
    case 'retry':
      n.save = -(++n.retries);
      n.armed = bug === 'retry-turn';
      break;
    case 'ok': case 'refuse': case 'wrong-edit': case 'wrong-page':
    case 'wrong-visit': case 'no-advance': {
      // A wrong invocation must not consume the current invocation.
      if (!s.save || (s.save !== id && bug !== 'replace-ack')) {
        if (bug === 'stale-reoffer' && !s.save && kind === 'ok' && s.ink === 'refused')
          n.ink = 'draft';
        if (bug === 'stale-lock' && !s.save && kind === 'refuse' && s.ink === 'saved' && !s.finger)
          n.ink = 'refused';
        if (bug === 'replay-save' && kind === 'ok') n.revision++;
        break;
      }
      n.save = 0;
      n.armed = false;
      if (kind === 'refuse') {
        n.ink = bug === 'lose-later-refusal' && s.save > 1 ? 'draft' : 'refused';
        if (bug === 'refuse-turn') issue(id);
        break;
      }
      // A write can succeed even though the returned edit is wrong.
      // The save fence freezes edit and visit during the await. A stale
      // receipt can name this same page, but an earlier edit or visit.
      const visit = s.cut < 0 ? 1 : 2;
      const pageID = kind === 'wrong-page' ? 'A' : 'B';
      const editID = kind === 'wrong-edit' ? s.edit - 1 : s.edit;
      const session = kind === 'wrong-visit' ? visit - 1 : visit;
      const exact = (pageID === s.active || bug === 'wrong-page') &&
        (editID === s.edit || bug === 'wrong-edit') &&
        (session === visit || bug === 'wrong-visit');
      if (kind !== 'no-advance') {
        n.revision++;
        n.durable = s.edit;
        n.ink = 'saved';
      } else {
        n.ink = 'refused';
      }
      if (exact && (n.revision > s.revision || bug === 'no-advance') &&
          s.armed && s.fit && s.order === 'AB') issue(id);
      break;
    }
    default: throw Error('Unknown input ' + kind);
  }
  return n;
}

// A raw lift or obsolete callback must not disturb even an unrelated
// fresh request. Authorize the lift by the monitor's history, not the finger.
function ignored(s, [kind, id]) {
  if (kind === 'ok' || kind === 'refuse') return id !== s.save;
  if (kind === 'publish') return s.phase !== 'issued' || id !== s.issued;
  if (kind === 'lift') return id !== s.witness;
  return false;
}

// History monitor. A positive witness is a valid down. A negative witness is
// the gesture whose matching lift requested a save. Never arm on Retry.
function monitor(s, [kind, id], n) {
  let w = s.witness;
  let issue = false;
  if (s.phase === 'open') {
    if (['cancel', 'pencil', 'mixed', 'zoom', 'reactivate'].includes(kind)) w = 0;
    if (kind === 'down' && !s.save) {
      w = !w && s.fit && s.ink !== 'refused' ? s.downs + 1 : 0;
      n.origin = s.edit;
    }
    if (kind === 'stale-context' && id === w) w = 0;
    if (kind === 'lift' && id === w) {
      const valid = s.order.endsWith(s.active) && s.fit && s.edit === s.origin;
      issue = valid && s.ink === 'saved' && s.durable === s.edit;
      w = valid && s.ink === 'draft' ? -id : 0;
    }
    if (s.save && id === s.save && kind !== 'lift' && kind !== 'stale-context') {
      issue = kind === 'ok' && id > 0 && w === -id && s.fit && s.edit === s.origin;
      w = 0;
    }
  }
  n.witness = w;
  if (!w) n.origin = 0;

  if (!s.issued && n.issued) {
    if (!issue || id !== n.issued) return 'unauthorized reservation';
    if (n.reserved !== 'C') return 'reservation identity';
    if (n.ink !== 'saved' || n.durable !== n.edit || n.save || n.revision < 1)
      return 'unconfirmed source';
  } else if (issue) return 'lost fresh swipe';
  if (n.phase === 'issued' && (!n.issued || n.reserved !== 'C' || n.durable !== n.edit))
    return 'lost reservation';
  if (!n.issued && n.reserved !== '') return 'premature reservation';
  if (s.issued && s.issued !== n.issued) return 'reused owner';
  if (n.interrupted !== (s.interrupted || (s.phase === 'issued' && kind === 'cancel')))
    return 'lost cancellation';
  if (w < 0 && (n.save !== -w || !n.armed)) return 'missing save request';
  if (kind === 'refuse' && id === s.save && n.ink !== 'refused') return 'lost refusal';
  if (s.phase === 'open' && s.save && id !== undefined && id !== s.save &&
      (n.save !== s.save || n.durable !== s.durable || n.armed !== s.armed))
    return 'stale delivery changed save';
  if (n.writes > 1) return 'duplicate append';
  if (s.phase === 'issued' && id === s.issued &&
      ['publish', 'lost-before', 'lost-after'].includes(kind)) {
    if (n.writes !== Number(kind !== 'lost-before')) return 'publication count';
    const reported = kind === 'publish' && !s.interrupted;
    if (n.phase !== (reported ? 'selected' : 'reconcile')) return 'publication disposition';
  }
  if (n.neighbor !== 'A@1:mark') return 'neighbor changed';
  if (n.writes !== s.writes) {
    if (s.phase !== 'issued' || id !== s.issued || !['publish', 'lost-after'].includes(kind))
      return 'wrong publication';
    if (n.durable !== s.durable || n.revision !== s.revision || n.reserved !== '')
      return 'source or reservation changed';
  }
  if (n.order !== s.order || n.ids !== s.order + (n.writes ? 'C' : '') ||
      n.active !== (n.writes ? 'C' : 'B')) return 'identity or selection';
  if (n.blank !== (n.writes ? '' : null) || n.blankRevision !== (n.writes ? 0 : null))
    return 'blank content';
  const persisted = s.save !== 0 && id === s.save &&
    ['ok', 'wrong-page', 'wrong-visit', 'wrong-edit'].includes(kind);
  if (n.revision !== s.revision + Number(persisted) ||
      n.durable !== (persisted ? s.edit : s.durable)) return 'unmatched source update';
  if (n.phase === 'selected' && (!n.writes || n.interrupted)) return 'unsafe acknowledgment';
  if (s.phase === 'reconcile' && n.phase !== 'reconcile') return 'uncertain owner reused';
  if (ignored(s, [kind, id]) && (Object.keys(s).length !== Object.keys(n).length ||
      Object.keys(s).some(key => s[key] !== n[key])))
    return 'ignored delivery changed state';
  return '';
}

function describe([kind, id]) {
  return id === undefined ? kind : kind + '(' + id + ')';
}

// Breadth first with exact state keys. Check every edge before deduplication.
function search(bug = '') {
  const queue = [];
  const seen = new Set();
  const counts = [];
  let edges = 0, ignoredEdges = 0, publications = 0, reservations = 0;
  function enqueue(state, parent, label, depth) {
    const key = JSON.stringify(state);
    if (seen.has(key)) return;
    seen.add(key);
    counts[depth] = (counts[depth] || 0) + 1;
    queue.push({ state, parent, label, depth });
  }
  for (const order of ['AB', 'BA']) for (const ink of ['saved', 'draft']) {
    enqueue(initial(order, ink), -1, order + '/' + ink, 0);
  }
  for (let i = 0; i < queue.length; ++i) {
    const { state: s, depth } = queue[i];
    for (const input of inputs(s)) {
      const n = step(s, input, bug);
      const reason = monitor(s, input, n);
      edges++;
      if (reason) {
        const trace = [describe(input)];
        for (let j = i; j >= 0; j = queue[j].parent) trace.push(queue[j].label);
        return { reason, trace: trace.reverse(), steps: depth + 1 };
      }
      if (ignored(s, input)) ignoredEdges++;
      if (!s.issued && n.issued) reservations++;
      if (n.writes > s.writes) publications++;
      enqueue(n, i, describe(input), depth + 1);
    }
  }
  return { bounds: LIMIT, states: seen.size, depth: counts.length - 1,
           counts, edges, ignoredEdges, reservations, publications };
}

function check(condition, message) {
  if (!condition) throw Error(message);
}

// Named traces use only events from the search. Check visible boundaries as
// well as every intervening edge, even after a late or duplicate callback.
function replay(name, steps, order = 'AB', ink = 'draft') {
  let s = initial(order, ink);
  for (const [words, expected] of steps) {
    for (const word of words.trim().split(/\s+/)) {
      const input = [...inputs(s)].find(a => describe(a) === word);
      check(input, name + ' unreachable input ' + word);
      const n = step(s, input);
      const error = monitor(s, input, n);
      check(!error, name + ' at ' + word + ': ' + error);
      s = n;
    }
    for (const [key, value] of Object.entries(expected)) {
      check(s[key] === value, name + ' after ' + words + ' ' + key + '=' + s[key]);
    }
  }
  console.log('PASS ' + name);
}

const unchanged = { ids: 'AB', active: 'B', issued: 0, writes: 0 };
const created = { ids: 'ABC', active: 'C', writes: 1, blank: '', phase: 'selected' };
replay('#119 canceled save and 32 duplicate lifts', [
  ['down lift(1) refuse(1)', { ...unchanged, ink: 'refused' }],
  ['offer-draft down lift(2) down cancel down', { ...unchanged, save: 2, armed: false }],
  ['ok(2) lift(2) lift(1) lift(3) lift(4)', { ...unchanged, durable: 1, revision: 1 }],
  ['down lift(2) lift(5)', { phase: 'issued', reserved: 'C', active: 'B', writes: 0 }],
  ['publish(5)' + ' lift(5)'.repeat(32) + ' publish(5)', created],
]);
replay('#124 refusal, Retry, pan exclusion and fresh turn', [
  ['down lift(1) down lift(2)', { ...unchanged, save: 1 }],
  ['refuse(1) down lift(3)', { ...unchanged, ink: 'refused' }],
  ['retry ok(-1)', { ...unchanged, ink: 'saved' }],
  ['zoom down lift(4) fit', unchanged],
  ['down lift(5) publish(5) lift(5)', created],
]);
replay('fresh dirty save survives older replies on B', [
  ['down lift(1) wrong-edit(1)', { ...unchanged, durable: 1 }],
  ['edit down lift(2) ok(1) refuse(1)', { ...unchanged, save: 2 }],
  ['down lift(3) ok(2) publish(2)', { ...created, revision: 2, durable: 2 }],
]);
replay('reused local gesture number on reactivation', [
  ['down reactivate down lift(1)', { ...unchanged, finger: 2 }],
  ['lift(2) publish(2)', created],
], 'AB', 'saved');
replay('interruptions latch after return to fit or idle', [
  ['down zoom fit lift(1) down pencil lift(2) down mixed lift(3)', unchanged],
  ['down lift(4) zoom fit ok(4)', { ...unchanged, durable: 1 }],
  ['down lift(5) publish(5)', created],
]);
replay('late cancellation reconciles an issued append', [
  ['down lift(1) ok(1) cancel publish(1) down publish(1)', { ...created, phase: 'reconcile' }],
]);
replay('lost response before publication', [
  ['down lift(1) ok(1) lost-before(1) publish(1) down', { active: 'B', writes: 0, phase: 'reconcile' }],
]);
replay('lost response after publication', [
  ['down lift(1) ok(1) lost-after(1) publish(1) down', { ...created, phase: 'reconcile' }],
]);
replay('existing neighbor is outside the append path', [
  ['down lift(1)', { phase: 'existing', issued: 0, ids: 'BA' }],
], 'BA', 'saved');

const result = search();
check(!result.reason && result.publications > 0 && result.reservations > 0,
  'Unexpected result ' + JSON.stringify(result));
console.log('PASS reachable graph ' + JSON.stringify(result));

// Pin both the violated invariant and the minimum number of input events.
const mutants = [
  ['any-page', 'unauthorized reservation', 2],
  ['early-issue', 'unauthorized reservation', 2],
  ['pending-reserve', 'premature reservation', 2],
  ['cancel-reserve', 'premature reservation', 3],
  ['drop-fifth-save', 'missing save request', 6],
  ['lost-later-cancel', 'lost cancellation', 5],
  ['lose-later-refusal', 'lost refusal', 5],
  ['drop-turn', 'lost fresh swipe', 2],
  ['admit-busy', 'unauthorized reservation', 6],
  ['take-refused', 'ignored delivery changed state', 5],
  ['refuse-turn', 'unauthorized reservation', 3],
  ['retry-turn', 'unauthorized reservation', 5],
  ['revive-canceled', 'unauthorized reservation', 4],
  ['admit-zoom', 'unauthorized reservation', 3],
  ['forget-zoom', 'ignored delivery changed state', 3],
  ['forget-zoom-await', 'unauthorized reservation', 5],
  ['forget-pencil', 'unauthorized reservation', 3],
  ['reuse-pointer', 'unauthorized reservation', 4],
  ['reuse-serial', 'unauthorized reservation', 4],
  ['ignore-edit', 'unauthorized reservation', 4],
  ['stale-context', 'unauthorized reservation', 2],
  ['wrong-page', 'unauthorized reservation', 3],
  ['wrong-edit', 'unauthorized reservation', 3],
  ['wrong-visit', 'unauthorized reservation', 3],
  ['no-advance', 'unauthorized reservation', 3],
  ['drop-fresh-finger', 'ignored delivery changed state', 4],
  ['stale-reoffer', 'ignored delivery changed state', 4],
  ['stale-lock', 'ignored delivery changed state', 4],
  ['foreign-lock', 'ignored delivery changed state', 5],
  ['replace-ack', 'stale delivery changed save', 5],
  ['reserve-existing', 'reservation identity', 2],
  ['select-early', 'identity or selection', 2],
  ['foreign-publication', 'wrong publication', 5],
  ['publish-twice', 'duplicate append', 4],
  ['wrong-uuid', 'identity or selection', 3],
  ['select-old', 'identity or selection', 3],
  ['copy-ink', 'blank content', 3],
  ['copy-revision', 'blank content', 3],
  ['replay-save', 'unmatched source update', 4],
  ['touch-neighbor', 'neighbor changed', 3],
  ['touch-source', 'source or reservation changed', 3],
  ['drop-publish', 'publication count', 3],
  ['late-select', 'publication disposition', 4],
  ['reuse-uncertain', 'uncertain owner reused', 4],
];
for (const [name, reason, steps] of mutants) {
  const found = search(name);
  check(found.reason === reason && found.steps === steps, name + ' ' + JSON.stringify(found));
  console.log('CAUGHT ' + name + ' (' + reason + ') ' + found.trace.join(' -> '));
}
console.log('PASS ' + mutants.length + ' mutants');
