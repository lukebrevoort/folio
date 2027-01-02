// Fixture only. Supply no browser drawing, controls, navigation or state.
// Exact's real entry sends its native requests and surface properties to Swift.
export const abi = 1;
export const roster = { 'folio-ink': {}, 'folio-board': {} };
export function connect({changed}) { window.addEventListener('fixture-writing', () => changed('writing')); }
export function later(packet) { return window.folioFixture(packet); }
export function create(name, element, props) {
  // Record the native mount boundary only. Never paint or handle Board input here.
  if (name === 'folio-board') {
    element.dataset.boardVisit = JSON.parse(props).visitId;
    element.dataset.resumeId = JSON.parse(props).resumeId;
    element.dataset.createMode = JSON.parse(props).createMode;
    element.dataset.initialTitle = JSON.parse(props).initialTitle;
    return element;
  }
  if (name !== 'folio-ink') throw new Error('unexpected factory');
  setProps(element, props);
  return element;
}
export function setProps(element, props) {
  if (element.dataset.boardVisit) {
    element.dataset.boardVisit = JSON.parse(props).visitId;
    element.dataset.resumeId = JSON.parse(props).resumeId;
    element.dataset.createMode = JSON.parse(props).createMode;
    element.dataset.initialTitle = JSON.parse(props).initialTitle;
    return;
  }
  window.folioFixture({fixture: 'props', props: JSON.parse(props)});
}
export function destroy(element) { if (!element?.dataset?.boardVisit) window.folioFixture({fixture: 'detach'}); }
