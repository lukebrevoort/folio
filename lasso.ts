import type { NativeModule, Result } from './app.contract.d.ts';

export const unavailableSelection = {
  ticket: '', count: 0, canPaste: false, left: 0, top: 0, right: 0, bottom: 0,
};

const actions = new Set(['select', 'move', 'copy', 'paste', 'cancel']);

// Keep the page, ticket and path from the original event.
// The native reply authorizes no local edit. Exact refreshes writingState.
export async function lasso(
  args: readonly string[], _store: unknown, _storage: unknown, native?: NativeModule | null,
): Promise<Result<'write'>> {
  const [page, action, ticket, path] = args;
  const needsPath = action === 'select' || action === 'move';
  if (!native?.available || args.length !== 4 || !args.every(arg => typeof arg === 'string')
    || !page || !ticket || !actions.has(action) || needsPath !== (path.length > 0)) {
    return { ok: false, error: 'Selection unavailable.' };
  }
  try {
    const result = await native.later({ op: 'lasso', page, action, ticket, path });
    if (result.ok === true) return { ok: true, error: '' };
    if (typeof result.error === 'string' && result.error) return { ok: false, error: result.error };
  } catch {
    // A transport failure has no authority to change the displayed selection.
  }
  return { ok: false, error: 'Couldn’t finish the selection action.' };
}
