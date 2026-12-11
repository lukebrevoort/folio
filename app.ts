import type { Answer, Result, Sources } from './app.contract.d.ts';

export const grants = '';

const offline = (error: string): Result<'writingState'> => ({
  ready: false,
  inLibrary: false,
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

const operations = new Set(['recoverPage', 'continueWriting', 'libraryHome', 'newPage', 'openPage', 'undo', 'redo', 'retry', 'saveTool']);

export const sources: Sources = {
  async writingState([platform], _store, _storage, native) {
    if (platform !== 'ios' || !native?.available) return offline('Writing is unavailable on this host.');
    native.watch('writing');
    try {
      // Exact validates the reply against the WritingState shape above the native bridge.
      const state = await native.later({ op: 'state' });
      if (state.catalogRecoveryRequired === true) {
        return offline('No pages were found in this notebook. Restore the notebook files, then try again. No replacement page was created.');
      }
      return state as Result<'writingState'>;
    } catch {
      return offline('Couldn’t open the notebook.');
    }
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
