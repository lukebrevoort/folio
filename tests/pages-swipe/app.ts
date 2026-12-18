import type { Answer, Result, Sources } from './app.contract.d.ts';

// Only this fixture can talk to the disposable Swift process.
export const grants = 'net.fetch http://127.0.0.1:8921';

async function invoke<T>(request: object): Promise<T> {
  const response = await fetch('http://127.0.0.1:8921/edit', {
    method: 'POST',
    headers: { 'content-type': 'application/json' },
    body: JSON.stringify(request),
  });
  if (!response.ok) throw new Error('Pages preview unavailable');
  return await response.json() as T;
}

export const sources: Sources = {
  async writingState() { return invoke<Result<'writingState'>>({op:'state'}); },
  async write([op, arg]) { return invoke<Result<'write'>>({op, arg}); },
};
export const answer: Answer = (source, args, store, storage, native) =>
  sources[source](args, store, storage, native);
