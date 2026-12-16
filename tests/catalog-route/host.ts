import type { Answer, NativeModule } from './app.contract.d.ts';
import { answer as dispatch } from './bridge';

// Test boundary only. Playwright intercepts all requests here. No fake product controls or canvas.
export const grants = 'net.fetch http://127.0.0.1:__PORT__';
const fixture: NativeModule = {
  available: true,
  watch() {},
  call() { throw new Error("Unexpected synchronous call"); },
  async later(request) {
    const response = await fetch('http://127.0.0.1:__PORT__/__fixture', {
      method: 'POST', body: JSON.stringify(request),
    });
    if (!response.ok) throw new Error("Fixture refused");
    return response.json();
  },
};
export const answer: Answer = (name, args, store, storage) => dispatch(name, args, store, storage, fixture);
