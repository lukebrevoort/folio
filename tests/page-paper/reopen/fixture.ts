import type { Answer, Sources } from './app.contract.d.ts';

// The test launcher inserts only its ephemeral local fixture port.
export const grants = 'net.fetch http://127.0.0.1:__PORT__';
const origin = 'http://127.0.0.1:__PORT__';

export const sources: Sources = {
  async paperState() {
    return (await fetch(origin + '/state')).json();
  },
  async savePaper([page, session, templateId]) {
    const body = JSON.stringify({ page, session, templateId });
    return (await fetch(origin + '/save', { method: 'POST', body })).json();
  },
};

export const answer: Answer = (source, args, store, storage, native) =>
  sources[source](args, store, storage, native);
