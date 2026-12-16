import type { Answer, Result, Sources } from './app.contract.d.ts';

export const grants = '';

const offline = (error: string): Result<'writingState'> => ({
  catalog: null,
  ready: false,
  canvasMounted: false,
  visibleStrokeCount: 0,
  error,
  pages: [],
  active: '',
  tool: { color: '#23272c', width: 3.35, custom: [], recents: [] },
  dirty: false,
  failed: false,
  canUndo: false,
  canRedo: false,
});

const operations = new Set(['newPage', 'openPage', 'undo', 'redo', 'retry', 'saveTool']);

type Writing = Result<'writingState'>;
type Catalog = NonNullable<Writing['catalog']>;
type Snapshot = Writing & { catalog: Catalog };
const protocol = 'folio-catalog/1';
const uuid = (id: string) => typeof id === 'string' && /^[0-9A-F]{8}(?:-[0-9A-F]{4}){3}-[0-9A-F]{12}$/.test(id);
const revision = (n: string) => typeof n === 'string' && /^(0|[1-9][0-9]{0,19})$/.test(n)
  && (n.length < 20 || n <= '18446744073709551615');
const distinct = (ids: string[]) => new Set(ids).size === ids.length;
const equal = (a: string[], b: string[]) => a.length === b.length && a.every((s, i) => s === b[i]);
function requireState(ok: unknown): asserts ok {
  if (!ok) throw new Error('Unconfirmed catalog state.');
}

// Validate the complete projection before sending an intent or exposing a writer.
function snapshot(value: unknown, visit: string, book: string, page: string): Snapshot {
  const state = value as Snapshot;
  const c = state.catalog;
  requireState(c.protocol === protocol && uuid(c.visit) && (!visit || c.visit === visit)
    && c.book === book && state.active === page && state.ready === !!book
    && typeof state.canvasMounted === 'boolean'
    && typeof state.dirty === 'boolean' && typeof state.failed === 'boolean' && (!state.failed || state.dirty)
    && (state.dirty ? uuid(c.edit) : c.edit === '') && revision(c.revision)
    && typeof c.canCreate === 'boolean' && Array.isArray(c.items) && Array.isArray(c.positions));
  const items = new Map(c.items.map(row => [row.id, row]));
  const pages = c.items.flatMap(row => row.pageIDs);
  requireState(items.size === c.items.length && distinct(pages) && pages.every(uuid)
    && (c.recent === null || items.get(c.recent)?.kind === 'notebook'));
  for (const row of c.items) {
    requireState(uuid(row.id) && typeof row.title === 'string' && Array.isArray(row.pageIDs)
      && (row.kind === 'notebook' || (row.kind === 'folder' && !row.pageIDs.length)));
    const path = new Set([row.id]);
    let parent = row.parentID;
    while (parent !== null) {
      const folder = items.get(parent);
      requireState(folder?.kind === 'folder' && !path.has(parent));
      path.add(parent);
      parent = folder.parentID;
    }
  }
  requireState(distinct(c.positions.map(p => p.notebookID)) && c.positions.every(p =>
    typeof p.reachable === 'boolean' && items.get(p.notebookID)?.pageIDs.includes(p.pageID)));
  if (c.firstPage !== null) {
    const offer = c.firstPage;
    const target = items.get(offer.notebookID);
    requireState(target?.kind === 'notebook' && c.recent !== offer.notebookID
      && !c.positions.some(p => p.notebookID === offer.notebookID)
      && equal(target.pageIDs, offer.pageID === null ? [] : [offer.pageID]));
  }
  if (book) {
    const target = items.get(book);
    requireState(target?.kind === 'notebook' && c.recent === book && target.pageIDs.includes(page)
      && equal(target.pageIDs, state.pages.map(p => p.id))
      && c.positions.some(p => p.reachable && p.notebookID === book && p.pageID === page));
  } else {
    requireState(!page && !state.dirty && !state.canvasMounted && state.pages.length === 0);
  }
  return state;
}

// These routes never reorder pages, move notebooks or update a neighbor's position.
function unchangedNeighbors(prior: Catalog, next: Catalog, action: string, target: string, page: string) {
  const items = new Map(next.items.map(row => [row.id, row]));
  requireState(items.size === prior.items.length + Number(action === 'createNotebook'));
  for (const row of prior.items) {
    const other = items.get(row.id);
    const pages = action === 'openFirstPage' && row.id === target ? [page] : row.pageIDs;
    requireState(other && row.title === other.title && row.kind === other.kind && row.parentID === other.parentID
      && equal(pages, other.pageIDs));
  }
  const changed = ['openFirstPage', 'openNotebook', 'openPage'].includes(action) ? target : '';
  const others = (c: Catalog) => c.positions.filter(p => p.notebookID !== changed);
  const positions = new Map(others(next).map(p => [p.notebookID, p]));
  requireState(positions.size === others(prior).length && others(prior).every(p => {
    const current = positions.get(p.notebookID);
    return current?.pageID === p.pageID && current.reachable === p.reachable;
  }));
}

function sameCatalog(prior: Catalog, current: Catalog) {
  requireState(prior.visit === current.visit && prior.book === current.book && prior.recent === current.recent
    && prior.canCreate === current.canCreate && prior.firstPage?.notebookID === current.firstPage?.notebookID
    && prior.firstPage?.pageID === current.firstPage?.pageID);
  unchangedNeighbors(prior, current, 'current', '', '');
}

const route: Sources['route'] = async ([serial, shown, action, target, destination, folder, title],
  _store, _storage, native) => {
  const {visit: fromVisit = '', book = '', edit = '', revision: saved = ''} = shown?.catalog ?? {};
  const page = shown?.active;
  const refused = {serial, fromVisit, confirmed: null, error: 'Couldn’t confirm this change. Try again.'};
  if (!native?.available || !uuid(fromVisit) || !Number.isSafeInteger(serial) || serial < 1) return refused;
  const read = async (phase: string, visit: string, owner: string, selected: string) => {
    const result = await native.later({ op: 'catalogState', protocol, phase, serial, visit });
    requireState(result.phase === phase && result.serial === serial);
    return snapshot(result.state, visit, owner, selected);
  };
  try {
    const displayed = snapshot(shown, fromVisit, book, page);
    const before = await read('before', fromVisit, book, page);
    const c = before.catalog;
    sameCatalog(displayed.catalog, c);
    requireState(displayed.failed === before.failed && (!book || displayed.canvasMounted));
    const item = c.items.find(row => row.id === target && row.kind === 'notebook');
    requireState(c.edit === edit && c.revision === saved && (!book || before.canvasMounted === true));
    requireState(action === 'retry' ? before.failed && before.dirty : !before.dirty);
    if (action !== 'createNotebook') requireState(title === '');
    if (folder) requireState(c.items.some(row => row.id === folder && row.kind === 'folder'));
    switch (action) {
      case 'createNotebook':
        requireState(!book && !target && !destination && c.canCreate && !c.firstPage
          && title.trim() && title === title.trim() && title !== '.' && title !== '..' && !/[\\/\x00-\x1f]/.test(title));
        break;
      case 'openFirstPage':
        requireState(!book && item && (item.parentID ?? '') === folder && c.firstPage?.notebookID === target
          && (c.firstPage.pageID ?? '') === destination);
        break;
      case 'openNotebook':
        requireState(!book && item && ((item.parentID ?? '') === folder || (!folder && c.recent === target))
          && c.positions.some(p => p.reachable && p.notebookID === target && p.pageID === destination));
        break;
      case 'openPage':
        requireState(book && target === book && item?.pageIDs.includes(destination));
        break;
      case 'retry':
        requireState(book && target === book && destination === page && uuid(edit));
        break;
      case 'returnToLibrary':
        requireState(book && !target && !destination);
        break;
      default: return refused;
    }
    // Never send a catalog UUID through the legacy openPage or newPage operations.
    const ack = await native.later({ op: 'catalogAction', protocol, fromVisit, serial, action, book, page,
      target, destination, folder, title, edit, revision: saved });
    if (ack.ok !== true) return refused;
    const toVisit = ack.toVisit;
    requireState(ack.fromVisit === fromVisit && ack.serial === serial && ack.action === action
      && typeof toVisit === 'string' && uuid(toVisit) && (action === 'retry' ? toVisit === fromVisit : toVisit !== fromVisit));
    const selected = action === 'openFirstPage' && !destination ? ack.page : destination;
    requireState(typeof selected === 'string' && ack.page === selected && ack.book === target);
    const after = await read('after', toVisit, target, selected);
    requireState(!after.dirty);
    unchangedNeighbors(c, after.catalog, action, target, selected);
    if (action === 'returnToLibrary') requireState(after.catalog.recent === book);
    if (action === 'createNotebook') {
      const added = after.catalog.items.find(row => row.id === after.catalog.firstPage?.notebookID);
      requireState(added && !c.items.some(row => row.id === added.id) && added.title === title
        && (added.parentID ?? '') === folder && !added.pageIDs.length);
    }
    if (action === 'openFirstPage') {
      requireState(after.pages.length === 1 && !c.items.some(row => row.id !== target && row.pageIDs.includes(selected)));
    }
    if (action === 'retry') {
      requireState(ack.savedEdit === edit && ack.revision === after.catalog.revision
        && (ack.revision.length > saved.length || (ack.revision.length === saved.length && ack.revision > saved)));
    }
    return {serial, fromVisit, confirmed: after, error: ''};
  } catch {
    return refused;
  }
};

export const sources: Sources = {
  route,
  async writingState([platform, confirmed = null], _store, _storage, native) {
    if (platform !== 'ios' || !native?.available) {
      requireState(!confirmed);
      return offline('Writing is unavailable on this host.');
    }
    if (confirmed) {
      requireState(confirmed.catalog);
      const {visit, book} = confirmed.catalog;
      const pinned = snapshot(confirmed, visit, book, confirmed.active);
      // Library stays on the confirmed snapshot. Every action re-reads and
      // revalidates it before admission, including a previously refused open.
      if (!book) return pinned;
      native.watch('writing');
      const result = await native.later({ op: 'catalogState', protocol, phase: 'current', serial: 0, visit });
      requireState(result.phase === 'current' && result.serial === 0);
      const current = snapshot(result.state, visit, book, confirmed.active);
      sameCatalog(pinned.catalog, current.catalog);
      const a = pinned.catalog.revision, b = current.catalog.revision;
      requireState(b.length > a.length || (b.length === a.length && b >= a));
      return current;
    }
    native.watch('writing');
    let state;
    try {
      state = await native.later({ op: 'state' });
    } catch {
      return offline('Couldn’t open the notebook.');
    }
    if (!state) return offline('Couldn’t open the notebook.');
    if (state.catalog !== undefined) return snapshot(state, '', '', '');
    return { ...state, catalog: null } as Writing;
  },
  async write([op, page, color, width, custom, recents], _store, _storage, native) {
    if (!native?.available || !operations.has(op)) return { ok: false, error: 'Writing action is unavailable.' };
    const request = op === 'saveTool'
      ? { op, page, tool: { color, width, custom, recents } }
      : { op, page };
    try {
      const result = await native.later(request);
      return result.ok === true
        ? { ok: true, error: '' }
        : { ok: false, error: typeof result.error === 'string' ? result.error : 'Couldn’t save that change.' };
    } catch {
      return { ok: false, error: 'Couldn’t complete that writing action.' };
    }
  },
};

export const answer: Answer = (source, args, store, storage, native) => sources[source](args, store, storage, native);
