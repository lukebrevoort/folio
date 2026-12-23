// Exact test host only. Swift controls admission and publishes the image
// asynchronously. This adapter never reads the viewport or chooses pages.
import * as ink from './ink.js';
export const abi = ink.abi;
export const roster = {...ink.roster, 'folio-thumbnail': {}};
export const {connect, later} = ink;
let next = 0;
const handles = new Map();

window.addEventListener('fixture-thumbnail',({detail:{number,version,png}})=>{
  const handle = handles.get(number);
  if (!handle || handle.generation!==version) return;
  handle.root.replaceChildren();
  if (!png) return;
  const image = document.createElement('img');
  image.alt = '';
  image.dataset.presentation = handle.presentation;
  image.style.cssText = 'display:block;width:100%;height:100%;object-fit:contain;pointer-events:none';
  image.src = 'data:image/png;base64,'+png;
  handle.root.replaceChildren(image);
});

export function create(name, element, json) {
  if (name !== 'folio-thumbnail') return ink.create(name, element, json);
  const root = element.shadowRoot ?? element.attachShadow({mode:'open'});
  const handle = {root, number: ++next, generation: 0};
  handles.set(handle.number,handle);
  setProps(handle, json);
  return handle;
}

export function setProps(handle, json) {
  if (!handle.number) return ink.setProps(handle, json);
  handle.root.replaceChildren();
  const props=JSON.parse(json);
  handle.presentation=props.presentation;
  window.folioFixture({fixture:'tile',number:handle.number,props,observe:++handle.generation});
}

export function destroy(handle) {
  if (!handle.number) return ink.destroy(handle);
  handles.delete(handle.number);
  handle.root.replaceChildren();
  window.folioFixture({fixture:'retireTile', number:handle.number});
}
