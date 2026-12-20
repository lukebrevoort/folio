import type { Answer, Result, Sources } from './app.contract.d.ts';

export const grants = '';

const offline = (error: string): Result<'writingState'> => ({
  ready: false,
  inLibrary: false,
  swipeAvailable: false,
  shelf: { visit: '', items: [], positions: [], recent: null },
  book: '',
  visit: '',
  revision: '',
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

const operations = new Set(['openNotebook', 'returnToLibrary', 'newPage', 'openPage', 'undo', 'redo', 'retry', 'saveTool']);

const uuid = (id: string) => typeof id === 'string' &&
  /^[a-f0-9]{8}-[a-f0-9]{4}-[a-f0-9]{4}-[a-f0-9]{4}-[a-f0-9]{12}$/i.test(id);
const version = (id: string) => typeof id === 'string' && /^(0|[1-9]\d{0,19})$/.test(id) &&
  (id.length < 20 || id <= '18446744073709551615');

export const sources: Sources = {
  async writingState([platform], _store, _storage, native) {
    if (platform !== 'ios' || !native?.available) return offline('Writing is unavailable on this host.');
    native.watch('writing');
    try {
      // Exact validates the reply against the WritingState shape above the native bridge.
      return await native.later({ op: 'state' }) as Result<'writingState'>;
    } catch {
      return offline('Couldn’t open the notebook.');
    }
  },
  async write([op, page, color, width, custom, recents, book, visit, source, revision, folder], _store, _storage, native) {
    if (!native?.available || !operations.has(op)) return { ok: false, error: 'Writing action is unavailable.' };
    // Never turn an absent folder into root or infer an owner from a page.
    const scopeOK = op === 'openNotebook'
      ? source === '' && revision === '' && (folder === '' || uuid(folder))
      : folder === '' && uuid(source) && version(revision) && (op === 'openPage' || source === page);
    if (!scopeOK || !uuid(book) || !uuid(visit) || !uuid(page)) {
      return { ok: false, error: 'That notebook or page is unavailable.' };
    }
    const scope = { op, page, book, visit, source, revision, folder };
    const request = op === 'saveTool' ? { ...scope, tool: { color, width, custom, recents } } : scope;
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
