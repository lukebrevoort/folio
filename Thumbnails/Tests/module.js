// Exact test host only. Relay the original ink fixture unchanged. The pixels
// for a thumbnail must come from its Swift instance, never a page number.
import * as ink from './ink.js';
export const abi = ink.abi;
export const roster = {...ink.roster, 'folio-thumbnail': {}};
export const {connect, later} = ink;
let next = 0;

export function create(name, element, json) {
  if (name !== 'folio-thumbnail') return ink.create(name, element, json);
  const root = element.shadowRoot ?? element.attachShadow({mode:'open'});
  const handle = {root, number: ++next, generation: 0};
  setProps(handle, json);
  return handle;
}

export function setProps(handle, json) {
  if (!handle.number) return ink.setProps(handle, json);
  const stamp = ++handle.generation;
  handle.root.replaceChildren();
  const props=JSON.parse(json);
  window.folioFixture({fixture:'tile', number:handle.number, props}).then(reply=>{
    if (stamp !== handle.generation || !reply.png) return;
    const image = document.createElement('img');
    image.alt = '';
    image.dataset.presentation = props.presentation;
    image.style.cssText = 'display:block;width:100%;height:100%;object-fit:contain;pointer-events:none';
    image.src = 'data:image/png;base64,'+reply.png;
    handle.root.replaceChildren(image);
  });
}

export function destroy(handle) {
  if (!handle.number) return ink.destroy(handle);
  handle.generation++;
  handle.root.replaceChildren();
  window.folioFixture({fixture:'retireTile', number:handle.number});
}
