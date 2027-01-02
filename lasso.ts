import type { NativeModule, Result } from './app.contract.d.ts';

export const unavailableSelection = {
  ticket: '', count: 0, canPaste: false, left: 0, top: 0, right: 0, bottom: 0, pasted: false,
};

export const uuid = (id: string) => typeof id === 'string' &&
  /^[a-f0-9]{8}-[a-f0-9]{4}-[a-f0-9]{4}-[a-f0-9]{4}-[a-f0-9]{12}$/i.test(id);
export const version = (id: string) => typeof id === 'string' && /^(0|[1-9]\d{0,19})$/.test(id) &&
  (id.length < 20 || id <= '18446744073709551615');

const actions = new Set(['select', 'move', 'copy', 'cut', 'paste', 'cancel']);

// Keep the page, ticket and path from the original event.
// The native reply authorizes no local edit. Exact refreshes writingState.
export async function lasso(
  args: readonly string[], _store: unknown, _storage: unknown, native?: NativeModule | null,
): Promise<Result<'write'>> {
  const [page, action, ticket, path, book, visit, revision] = args;
  const needsPath = action === 'select' || action === 'move';
  if (!native?.available || args.length !== 7 || !args.every(arg => typeof arg === 'string')
    || !uuid(page) || !uuid(book) || !uuid(visit) || !version(revision)
    || !ticket || !actions.has(action) || needsPath !== (path.length > 0)) {
    return { ok: false, error: 'Selection unavailable.' };
  }
  try {
    const result = await native.later({ op: 'lasso', page, action, ticket, path, book, visit, revision, source: page, folder: '' });
    if (result.ok === true) return { ok: true, error: '' };
    if (typeof result.error === 'string' && result.error) return { ok: false, error: result.error };
  } catch {
    // A transport failure has no authority to change the displayed selection.
  }
  return { ok: false, error: 'Couldn’t finish the selection action.' };
}
