import type { Answer, Args, Result, Sources } from './app.contract.d.ts';

export const grants = '';

const offline = (error: string): Result<'writingState'> => ({
  canCreate: false, folderPath: [], folderID: null, draftKind: '',
  ready: false, inLibrary: false, items: [], positions: [], recentID: null, firstPage: null, recovery: false,
  scope: { book: '', page: '', visit: '', revision: '', edit: '', grid: '' },
  previewStart: 0, previews: [], ticket: '', canvasVisit: '', erasing: false, rtl: false,
  canvasMounted: false, visibleStrokeCount: 0, error, pages: [], active: '',
  tool: { color: '#23272c', width: 3.35, custom: [], recents: [] },
  dirty: false, failed: false, canUndo: false, canRedo: false,
});

type Scope = Args<'write'>[4];
type Tool = Result<'writingState'>['tool'];
type Action = { op: string, book: string, page: string, revision: string, source: Scope,
                ticket?: string, tool?: Tool, erasing?: boolean };
const controls = new Set(['undo', 'redo', 'saveTool', 'usePen', 'useEraser']);
const operations = new Set(['openNotebook', 'openFirstPage', 'library', 'showPages', 'dismissPages', 'earlierPages', 'laterPages',
                            'openPage', 'retry', ...controls]);
const id = (value: string) => typeof value === 'string' &&
  /^[0-9A-F]{8}-[0-9A-F]{4}-[0-9A-F]{4}-[0-9A-F]{4}-[0-9A-F]{12}$/.test(value);

// UInt64 revisions must survive a JS round trip, including adjacent values above 2^53.
const later = (a: string, b: string) => a.length > b.length || (a.length === b.length && a > b);
const revisionOK = (r: string) => typeof r === 'string' && /^(0|[1-9][0-9]{0,19})$/.test(r)
  && !later(r, '18446744073709551615');
const same = (a: Scope, b: Scope) => a.book === b.book && a.page === b.page && a.visit === b.visit
  && a.revision === b.revision && a.edit === b.edit && a.grid === b.grid;
const shelf = (s: Scope) => id(s.visit) && s.book === '' && s.page === '' && s.revision === ''
  && s.edit === '' && s.grid === '';

function valid({ op, book, page, revision, source: s, ticket }: Action): boolean {
  if (!operations.has(op) || !s || !id(book) || !id(s.visit)) return false;
  if (op === 'openFirstPage') return shelf(s) && revision === '' && (page === '' || id(page));
  if (!id(page)) return false;
  if (controls.has(op) && (!ticket || !id(ticket))) return false;
  if (op === 'openNotebook') return shelf(s) && revision === '';
  if (s.book !== book || !id(s.page) || !revisionOK(s.revision)) return false;
  if (op === 'openPage') return id(s.grid) && s.edit === '' && revisionOK(revision);
  if (s.page !== page || revision !== '') return false;
  if (op === 'retry') return id(s.edit) && (s.grid === '' || id(s.grid));
  const withinGrid = ['dismissPages', 'earlierPages', 'laterPages'].includes(op);
  return s.edit === '' && (withinGrid ? id(s.grid) : s.grid === '');
}

function sameTool(a: Tool, b: Tool | undefined) {
  const equal = (x: string[], y: string[]) => Array.isArray(y) && x.length === y.length
    && x.every((value, index) => value === y[index]);
  return !!b && a.color === b.color && a.width === b.width && equal(a.custom, b.custom) && equal(a.recents, b.recents);
}

function acknowledged(action: Action, response: Record<string, unknown>): boolean {
  const { op, book, page, revision, source } = action;
  const sent = response.request as Action | undefined;
  const next = response.selected as Scope | undefined;
  if (!sent?.source || sent.op !== op || sent.book !== book || sent.page !== page
      || sent.ticket !== action.ticket || sent.revision !== revision || !same(source, sent.source) || !next || !id(next.visit)) return false;
  if (op === 'library') return shelf(next) && next.visit !== source.visit;
  if (next.book !== book || !revisionOK(next.revision) || next.edit !== '') return false;
  if (op === 'openFirstPage') {
    const published = response.firstPage as Record<string, string> | undefined;
    return next.visit !== source.visit && next.grid === '' && id(next.page)
      && published?.notebookID === book && published.pageID === next.page
      && (page === '' ? next.revision === '0' : next.page === page);
  }
  if (next.page !== page) return false;
  if (op === 'openPage' || op === 'openNotebook') return next.visit !== source.visit
    && next.grid === '' && (op === 'openNotebook' || next.revision === revision);
  if (next.visit !== source.visit) return false;
  if (op === 'showPages' || op === 'earlierPages' || op === 'laterPages')
    return id(next.grid) && next.grid !== source.grid && next.revision === source.revision;
  if (op === 'dismissPages') return next.grid === '' && next.revision === source.revision;
  if (next.grid !== source.grid) return false;
  if (op === 'saveTool' || op === 'usePen' || op === 'useEraser') {
    const erasing = op === 'saveTool' ? action.erasing : op === 'useEraser';
    return next.revision === source.revision && response.erasing === erasing && (op !== 'saveTool'
      || (sent.erasing === erasing && !!action.tool && sameTool(action.tool, sent.tool)
          && sameTool(action.tool, response.tool as Tool)));
  }
  const saved = response.saved as Record<string, string> | undefined;
  return !!saved && saved.book === book && saved.page === page && saved.visit === source.visit
    && saved.from === source.revision && saved.revision === next.revision && later(next.revision, source.revision)
    && id(saved.edit) && saved.edit === response.captured && (op !== 'retry' || saved.edit === source.edit);
}

export const sources: Sources = {
  async writingState([platform], _store, _storage, native) {
    if (platform !== 'ios' || !native?.available) return offline('Writing is unavailable on this host.');
    native.watch('writing');
    try {
      const state = await native.later({ op: 'state' }) as Result<'writingState'>;
      if (!state.scope.grid) return state;
      // A stale image must never appear on a current tile, even if the tap
      // would be rejected. Preserve its place as explicitly unavailable.
      const { previews, previewStart, pages, scope } = state;
      if (!Number.isSafeInteger(previewStart) || previewStart < 0 || previewStart + previews.length > pages.length)
        return { ...state, previews: [] };
      return { ...state, previews: previews.map((item, i) => {
        const page = pages[previewStart + i];
        return item.book === scope.book && item.page === page.id && item.revision === page.revision
          && revisionOK(item.revision) && previews.filter(other => other.page === page.id).length === 1
          ? item : { book: scope.book, page: page.id, revision: '', image: '', blank: false };
      }) };
    } catch {
      return offline('Couldn’t open the notebook.');
    }
  },
  async catalogAction([verb, kind, destination, title, path, source], _store, _storage, native) {
    const refused = { ok: false, error: 'Couldn’t confirm that Library change.' };
    const creating = verb === 'submit';
    const browsing = verb === 'browse';
    const up = path?.length > 0 && destination === (path[path.length - 2] ?? '');
    if (!native?.available || !source || !shelf(source) || !Array.isArray(path)
        || !path.every(id) || new Set(path).size !== path.length || typeof title !== 'string'
        || !['begin', 'cancel', 'submit', 'browse'].includes(verb)
        || (creating ? !title.trim() : title !== '')
        || (browsing ? kind !== '' || (!up && (!id(destination) || path.includes(destination)))
                     : destination !== '' || !['notebook', 'folder'].includes(kind))) return refused;
    const command = {op: 'catalog', verb, kind, destination, title, path, source};
    const expected = !browsing ? path : up ? path.slice(0, -1) : [...path, destination];
    const matches = (value: string[], correct: string[]) => Array.isArray(value)
      && value.length === correct.length && correct.every((item, i) => item === value[i]);
    try {
      const result = await native.later(command);
      if (result.ok !== true) return typeof result.error === 'string' && result.error
        ? {ok: false, error: result.error} : refused;
      const echo = result.request as typeof command | undefined;
      const next = result.selected as Scope | undefined;
      const placed = result.catalog as {path: string[], draft: string, created: string, offered: string} | undefined;
      if (!echo?.source || echo.op !== 'catalog' || echo.verb !== verb || echo.kind !== kind
          || echo.destination !== destination || echo.title !== title || !matches(echo.path, path)
          || !same(echo.source, source) || !next || !shelf(next) || next.visit === source.visit
          || !placed || !matches(placed.path, expected) || placed.draft !== (verb === 'begin' ? kind : '')
          || (creating ? !id(placed.created) || path.includes(placed.created) : placed.created !== '')
          || placed.offered !== (creating && kind === 'notebook' ? placed.created : '')) return refused;
      return {ok: true, error: ''};
    } catch { return refused; }
  },
  async write([op, book, page, revision, source, color, width, custom, recents, ticket, erasing], _store, _storage, native) {
    const action: Action = { op, book, page, revision, source };
    if (controls.has(op)) action.ticket = ticket;
    if (op === 'saveTool') {
      if (typeof erasing !== 'boolean') return { ok: false, error: 'Invalid pen mode.' };
      action.erasing = erasing;
      action.tool = { color, width, custom, recents };
    }
    if (!native?.available || !valid(action)) return { ok: false, error: 'Writing action is unavailable.' };
    try {
      const result = await native.later(action);
      return result.ok === true && acknowledged(action, result)
        ? { ok: true, error: '' }
        : { ok: false, error: typeof result.error === 'string' && result.error || 'Couldn’t confirm that change.' };
    } catch {
      return { ok: false, error: 'Couldn’t complete that writing action.' };
    }
  },
};

export const answer: Answer = (source, args, store, storage, native) => sources[source](args, store, storage, native);
