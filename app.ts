import { fileNotebook } from './Library/fileNotebook.ts';
import { lasso, unavailableSelection, uuid, version } from './lasso.ts';
import type { Answer, NativeModule, Result, Sources } from './app.contract.d.ts';

export const grants = '';

async function confirmedSelection(native: NativeModule, expected: Record<string, string>, denied: {ok: boolean, error: string}) {
  try {
    const result = await native.later({ ...expected });
    const receipt = result.receipt;
    if (result.ok !== true || result.error !== '' || !receipt || typeof receipt !== 'object' ||
        Array.isArray(receipt) || Object.keys(receipt).length !== Object.keys(expected).length ||
        !Object.entries(expected).every(([key, value]) =>
          (receipt as Record<string, unknown>)[key] === value)) return denied;
    return { ok: true, error: '' };
  } catch {
    return denied;
  }
}

const offline = (error: string): Result<'writingState'> => ({
  ready: false,
  selection: unavailableSelection,
  inLibrary: false,
  boardReturn: "",
  canFile: false,
  thumbnailSession: '',
  paperStyle: '',
  paperTicket: '',
  paperChoosing: false,
  exportTicket: '',
  notebookTicket: '', insertTicket: '', insertTitle: '', inserting: false, pdfSheet: false,
  pdfChoosing: false,
  pdfSelection: [],
  pageRecovery: false, pageTicket: '', pageSelecting: false, selectedPages: [], pageTrash: '',
  swipeAvailable: false,
  fixedPages: false,
  paperArea: {left: 0, top: 0, width: 0, height: 0},
  fingerMode: '',
  fingerTicket: '',
  eraserMode: '', eraserTicket: '', fitTicket: '',
  shelf: { visit: '', items: [], positions: [], recent: null, recoveryBook: null },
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
  undoTicket: '',
  redoTicket: '',
  bookTitle: '',
});

const operations = new Set(['openNotebook', 'returnToLibrary', 'newPage', 'openPage', 'retry', 'saveTool']);

async function exportCopy(args: readonly string[], native?: NativeModule | null, pageIDs?: string) {
  const [ticket, page, book, visit, revision] = args;
  const denied = 'Couldn’t export this PDF. Check that your changes are saved and try again.';
  const scope = { book, visit, page, revision };
  if (!native?.available || args.length !== 5 || !uuid(ticket) || !uuid(page) ||
      !uuid(book) || !uuid(visit) || !version(revision)) return { ...scope, message: denied };
  const request = { op: 'exportPDF', ticket, ...scope, source: page, folder: '',
    ...(pageIDs === undefined ? {} : {pageIDs}) };
  try {
    // Files owns the destination. Only the exact live request can confirm a copy.
    const reply = await native.later({ ...request });
    const receipt = reply.receipt;
    if (reply.ok === true && reply.error === '' && typeof reply.copied === 'boolean' &&
        receipt && typeof receipt === 'object' && !Array.isArray(receipt) &&
        Object.keys(receipt).length === Object.keys(request).length &&
        Object.entries(request).every(([k,v]) => (receipt as Record<string, unknown>)[k] === v)) {
      return { ...scope, message: reply.copied ? 'PDF copy saved.' : 'Export canceled.' };
    }
  } catch {
    // Do not expose provider diagnostics, paths or notebook titles.
  }
  return { ...scope, message: denied };
}

export const sources: Sources = {
  lasso,
  fileNotebook,
  async insertPDF(args, _store, _storage, native) {
    const [ticket, action, page, book, visit, revision] = args;
    const scope = { book, visit, page, revision };
    const failed = { ...scope, message: 'Couldn’t insert PDF.' };
    if (!native?.available || args.length !== 6 || !uuid(ticket) || !uuid(page) ||
        !uuid(book) || !uuid(visit) || !version(revision) ||
        !['begin','cancel','after','end'].includes(action)) return failed;
    const request = {op: 'insertPDF', ticket, action, ...scope};
    try {
      const reply = await native.later({...request});
      const receipt = reply.receipt;
      if (reply.ok !== true || reply.error !== '' || !receipt || typeof receipt !== 'object' ||
          Array.isArray(receipt) || Object.keys(receipt).length !== Object.keys(request).length ||
          !Object.entries(request).every(([k,v]) => (receipt as Record<string, unknown>)[k] === v)) return failed;
      if (action === 'begin' || action === 'cancel') return {...scope, message: ''};
      if (reply.cancelled === true) return {...scope, message: 'Insertion canceled.'};
      if (reply.cancelled === false && typeof reply.next === 'string' && uuid(reply.next) && reply.next !== visit)
        return {...scope, visit: reply.next, message: 'PDF inserted.'};
    } catch {
      // Files owns the transient input. Keep provider details out of the UI.
    }
    return failed;
  },
  async importPDF(args, _store, _storage, native) {
    const [visit] = args;
    const refused = { ok: false, error: 'Couldn’t import this PDF. Choose an unlocked PDF up to 16 MB and 100 pages.' };
    if (!native?.available || args.length !== 1 || !uuid(visit)) return refused;
    // Only the Library visit crosses the bridge. Files and the source stay native.
    try {
      const reply = await native.later({ op: 'importPDF', visit });
      if (reply.ok === true && reply.error === '') return { ok: true, error: '' };
    } catch {
      // Never expose a picker path, title or provider diagnostic in an error.
    }
    return refused;
  },
  async exportPDF(args, _store, _storage, native) {
    return exportCopy(args, native);
  },
  async exportSelectedPDF(args, _store, _storage, native) {
    const ids = typeof args[5] === 'string' ? args[5].split(',') : [];
    if (args.length !== 6 || ids.length < 1 || ids.length > 100 || !ids.every(uuid) ||
        new Set(ids.map(id => id.toLowerCase())).size !== ids.length) {
      return exportCopy(args.slice(0,5), null);
    }
    return exportCopy(args.slice(0,5), native, args[5]);
  },
  async selectPDF(args, _store, _storage, native) {
    const [ticket, action, id] = args;
    const denied = {ok: false, error: 'Couldn’t select PDF pages.'};
    if (!native?.available || args.length !== 3 || !uuid(ticket) ||
        !(['begin','cancel'].includes(action) && id === '' ||
          ['select','deselect'].includes(action) && uuid(id))) return denied;
    const request = {op: 'selectPDF', ticket, action, id};
    try {
      const reply = await native.later({...request});
      const receipt = reply.receipt;
      if (reply.ok === true && reply.error === '' && receipt && typeof receipt === 'object' &&
          !Array.isArray(receipt) && Object.keys(receipt).length === 4 &&
          Object.entries(request).every(([k,v]) => (receipt as Record<string, unknown>)[k] === v)) {
        return {ok: true, error: ''};
      }
    } catch {
      return denied;
    }
    return denied;
  },
  async organizePages(args, _store, _storage, native) {
    const [action, value, ticket, page, book, visit, revision] = args;
    const denied = { ok: false, error: 'Pages could not be changed. Reopen Pages and try again.' };
    if (!native?.available || args.length !== 7 || !uuid(ticket) || !uuid(page) ||
        !uuid(book) || !uuid(visit) || !version(revision) ||
        !['begin', 'toggle', 'move', 'duplicate', 'trash', 'restore', 'cancel'].includes(action) ||
        (value === '' ? ['toggle','restore'].includes(action)
                      : !['toggle','move','restore'].includes(action) || !uuid(value))) return denied;
    const request = { op: 'organizePages', action, value, ticket, page, book, visit, revision, source: page, folder: '' };
    try {
      const result = await native.later({ ...request });
      const receipt = result.receipt;
      if (result.ok === true && result.error === '' && receipt && typeof receipt === 'object' &&
          !Array.isArray(receipt) && Object.keys(receipt).length === Object.keys(request).length &&
          Object.entries(request).every(([k,v]) => (receipt as Record<string, unknown>)[k] === v)) {
        return { ok: true, error: '' };
      }
    } catch { /* Only the writer can confirm a new order. */ }
    return denied;
  },
  async changePaper(args, _store, _storage, native) {
    const [action, ticket, page, book, visit, revision] = args;
    const denied = { ok: false, error: 'Paper could not be changed. Reopen Pages and try again.' };
    if (!native?.available || args.length !== 6 ||
        !['begin', 'cancel', 'blank', 'ruled', 'grid', 'dot'].includes(action) ||
        !uuid(ticket) || !uuid(page) || !uuid(book) || !uuid(visit) || !version(revision)) return denied;
    const request = { op: 'paper', action, ticket, page, book, visit, revision, source: page, folder: '' };
    try {
      const reply = await native.later({ ...request });
      const receipt = reply.receipt;
      if (reply.ok !== true || reply.error !== '' || !receipt || typeof receipt !== 'object' ||
          Array.isArray(receipt) || Object.keys(receipt).length !== Object.keys(request).length ||
          !Object.entries(request).every(([k,v]) => (receipt as Record<string, unknown>)[k] === v)) return denied;
      return { ok: true, error: '' };
    } catch {
      return denied;
    }
  },
  async stepHistory(args, _store, _storage, native) {
    const [op, page, book, visit, revision, ticket] = args;
    const denied = { ok: false, error: 'The drawing changed. Try again.' };
    if (!native?.available || args.length !== 6 || (op !== 'undo' && op !== 'redo') ||
        !uuid(page) || !uuid(book) || !uuid(visit) || !version(revision) || !uuid(ticket)) return denied;

    // Capture once. A later state refresh must never retarget this press.
    const expected = { op, page, book, visit, revision, ticket, source: page, folder: '' };
    try {
      const result = await native.later({ ...expected });
      if (result.ok === false && typeof result.error === 'string' && result.error) {
        return { ok: false, error: result.error };
      }
      const receipt = result.receipt;
      if (result.ok !== true || result.error !== '' || !receipt || typeof receipt !== 'object' ||
          Array.isArray(receipt) || Object.keys(receipt).length !== Object.keys(expected).length ||
          !Object.entries(expected).every(([key, value]) =>
            (receipt as Record<string, unknown>)[key] === value)) return denied;
      return { ok: true, error: '' };
    } catch {
      return denied;
    }
  },
  async fitPage(args, _store, _storage, native) {
    const [ticket, page, book, visit, revision] = args;
    const denied = { ok: false, error: 'Finish the current gesture and try Fit again.' };
    if (!native?.available || args.length !== 5 || !uuid(ticket) || !uuid(page) ||
        !uuid(book) || !uuid(visit) || !version(revision)) return denied;
    const expected = { op: 'fitPage', ticket, page, book, visit, revision };
    return confirmedSelection(native, expected, denied);
  },
  async setEraserMode(args, _store, _storage, native) {
    const [mode, ticket, page, book, visit, revision] = args;
    const denied = { ok: false, error: 'Check the eraser mode and try again.' };
    if (!native?.available || args.length !== 6 || (mode !== 'stroke' && mode !== 'pixel') ||
        !uuid(ticket) || !uuid(page) || !uuid(book) || !uuid(visit) || !version(revision)) return denied;
    const expected = { op: 'eraserMode', mode, ticket, page, book, visit, revision };
    return confirmedSelection(native, expected, denied);
  },
  async fingerInput(args, _store, _storage, native) {
    const [mode, ticket, page, book, visit, revision] = args;
    const denied = { ok: false, error: 'Finish the current gesture before switching input.' };
    if (!native?.available || args.length !== 6 || (mode !== 'draw' && mode !== 'swipe') ||
        !uuid(ticket) || !uuid(page) || !uuid(book) || !uuid(visit) || !version(revision)) return denied;
    try {
      const result = await native.later({ op: 'fingerInput', mode, ticket, page, book, visit,
        revision, source: page, folder: '' });
      return result.ok === true ? { ok: true, error: '' } : denied;
    } catch {
      return denied;
    }
  },
  async writingState([platform], _store, _storage, native) {
    if (platform !== 'ios' || !native?.available) return offline('Writing is unavailable on this host.');
    native.watch('writing');
    try {
      // Exact validates the reply against the WritingState shape above the native bridge.
      return await native.later({ op: 'state', eraserModes: true, fitPage: true, boardLinks: true }) as Result<'writingState'>;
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
