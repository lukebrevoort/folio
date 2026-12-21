// Fixture only. Supply no browser drawing, controls, navigation or state.
// Exact's real entry sends its native requests and surface properties to Swift.
export const abi = 1;
export const roster = { 'folio-ink': {} };
export function connect({changed}) { window.addEventListener('fixture-writing', () => changed('writing')); }
export function later(packet) { return window.folioFixture(packet); }
export function create(name, element, props) {
  if (name !== 'folio-ink') throw new Error('unexpected factory');
  setProps(element, props);
  return element;
}
export function setProps(element, props) {
  window.folioFixture({fixture: 'props', props: JSON.parse(props)});
}
export function destroy() { window.folioFixture({fixture: 'detach'}); }
