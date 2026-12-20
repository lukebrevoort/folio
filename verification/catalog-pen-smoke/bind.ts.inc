
// The catalog owns all files. The pen source supplies only its point parser and UI.
import type { Result, Sources } from './app.contract.d.ts';
import { sources as catalog } from './bridge';

type Writing = Result<'writingState'>;
type Mounted = Writing & { catalog: NonNullable<Writing['catalog']> };
type Line = { color: string, points: number[][] };
type Input = { op: string, scope?: string, color?: string, width?: number, height?: number, points?: number[][] };

function owner(state: Writing | null): Mounted {
  if (!state?.catalog?.book || !state.ready) throw Error('No writer');
  return { ...state, catalog: state.catalog };
}

let selected: Mounted, handle: number, serial: number, folder: string, lines: Line[];
let width = 0, height = 0;
let read: () => Promise<Mounted>, retry: () => Promise<Mounted>;
const scope = () => [selected.catalog.visit, selected.catalog.revision, selected.catalog.edit].join('/');

async function send(input: Input): Promise<Result<'sheet'>> {
  const { book, visit } = selected.catalog;
  const page = selected.active;
  if (input.op === 'state') {
    const surface = await fixture.later({ test: 'attach', book, page, visit });
    if (surface.revision !== selected.catalog.revision || typeof surface.handle !== 'number'
        || typeof surface.archive !== 'string') throw Error('Stale surface');
    handle = surface.handle;
    lines = JSON.parse(surface.archive);
    selected = await read();
  } else if (input.scope !== scope()) {
    throw Error('Stale input');
  } else if (input.op === 'pen' && input.width && input.height && input.color && input.points) {
    width = input.width;
    height = input.height;
    const next = [...lines, {color: input.color, points: input.points}];
    const {value: edit} = await fixture.later({test: 'capture', handle, ink: JSON.stringify(next)});
    if (typeof edit !== 'string') throw Error('Missing edit');
    const saved = await fixture.later({test: 'save', handle, edit}).then(r => r.value, () => null);
    selected = await read();
    if (saved === null ? !(selected.dirty && selected.failed && selected.catalog.edit === edit)
                       : selected.dirty || selected.catalog.revision !== saved) throw Error('Save mismatch');
    lines = next;
  } else if (input.op === 'retry') {
    selected = await retry();
  } else throw Error('Unexpected operation');
  if (!selected.canvasMounted || selected.catalog.visit !== visit || selected.catalog.book !== book ||
      selected.active !== page) throw Error('Wrong owner');
  return {scope: scope(), revision: selected.catalog.revision, error: '', width, height, penWidth: 3.35,
    paths: lines.map(({color, points}, id) => ({id, color, points: points.map(p => p.join(',')).join(' ')})),
    pending: selected.failed, canUndo: false, canRedo: false, faultArmed: false, accepted: true};
}

export const answer: Answer = (name, args, store, storage) => sources[name](args, store, storage, fixture);
const sources: Sources = {
  writingState: catalog.writingState,
  write: catalog.write,
  async route(args, store, storage) {
    const result = await catalog.route(args, store, storage, fixture);
    if (result.confirmed) {
      selected = owner(result.confirmed);
      serial = result.serial;
      folder = args[5];
      read = async () => owner(await catalog.writingState(['ios', selected], store, storage, fixture));
      retry = async () => owner((await catalog.route([++serial, selected, 'retry', selected.catalog.book,
        selected.active, folder, ''], store, storage, fixture)).confirmed);
    }
    return result;
  },
