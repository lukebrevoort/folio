import type { Answer, Result, Sources } from './app.contract.d.ts';

// Only this fixture can talk to the disposable Swift process.
export const grants = 'net.fetch http://127.0.0.1:8916';

async function invoke<T>(request: object): Promise<T> {
  const response = await fetch('http://127.0.0.1:8916/edit', {
    method: 'POST',
    headers: { 'content-type': 'application/json' },
    body: JSON.stringify(request),
  });
  if (!response.ok) throw new Error('Sketch unavailable');
  return await response.json() as T;
}

export const sources: Sources = {
  async sketch() {
    return invoke<Result<'sketch'>>({ op: 'state' });
  },
  async applyEdit([op, scope, path, dx, dy]) {
    const points = path ? path.split(' ').map(pair => pair.split(',').map(Number)) : [];
    return invoke<Result<'applyEdit'>>({ op, scope, points, dx, dy });
  },
};

export const answer: Answer = (source, args, store, storage, native) =>
  sources[source](args, store, storage, native);
