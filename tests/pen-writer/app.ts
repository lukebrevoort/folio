import type { Answer, Result, Sources } from './app.contract.d.ts';

export const grants = 'net.fetch http://127.0.0.1:8941';

async function send(request: object): Promise<Result<'sheet'>> {
  const response = await fetch('http://127.0.0.1:8941/edit', {
    method: 'POST',
    headers: { 'content-type': 'application/json' },
    body: JSON.stringify(request),
  });
  if (!response.ok) throw new Error('Writer unavailable');
  return await response.json() as Result<'sheet'>;
}

export const sources: Sources = {
  async sheet() { return send({ op: 'state' }); },
  async edit([op, scope, color, penWidth, width, height, path]) {
    if (!path) return send({ op, scope });
    const points = path.split(' ').map(pair => pair.split(',').map(Number));
    return send({ op, scope, color, penWidth, width, height, points });
  },
};

export const answer: Answer = (name, args, store, storage, native) =>
  sources[name](args, store, storage, native);
