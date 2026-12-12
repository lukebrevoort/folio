import type { Answer, Result, Sources } from './app.contract.d.ts';

export const grants = '';

const offline = (error: string): Result<'writingState'> => ({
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

export const sources: Sources = {
  async zoomState([platform], _store, _storage, native) {
    const unavailable = { ticket: '', magnification: 1, disabled: true };
    if (platform !== 'ios' || !native?.available) return unavailable;
    native.watch('viewport');
    try {
      return await native.later({ op: 'viewport' }) as Result<'zoomState'>;
    } catch {
      return unavailable;
    }
  },
  async zoomPage([page, ticket, command], _store, _storage, native) {
    if (!native?.available || !page || !ticket || !['in', 'out', 'fit'].includes(command)) return { ok: false };
    try {
      const result = await native.later({ op: 'zoom', page, ticket, command });
      return { ok: result.ok === true };
    } catch {
      return { ok: false };
    }
  },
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
